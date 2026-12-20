//
//  PhotoEditRenderer.swift
//  DuckSort
//
//  GPU-accelerated (Metal + CoreImage) non-destructive Photomator-faithful
//  editing pipeline using a 16-bit half-float scene-referred linear working
//  space (`RGBAh`).
//
//  Every layer (`base` / Image Layer and every selective mask layer) runs the
//  full `AdjustmentSet` stack in Photomator order:
//  White Balance → Basic (with asymptotic filmic ±200% exposure roll-off) →
//  Selective Clarity → Hue & Saturation → 8-Band Selective Color (HSL) →
//  Color Balance (Master + 3-Way Wheels) → Levels → Curves → Replace Color →
//  Fade → Black & White → Color Monochrome → Channel Mixer → Invert Colors →
//  Sharpen → Vignette (incl. Inverted Vignette) → Grain → Layer Intensity.
//

import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import Vision

// MARK: - Live Histogram Data

struct HistogramData: Sendable, Equatable {
    let red: [Float]         // 128 bins normalized 0...1
    let green: [Float]       // 128 bins normalized 0...1
    let blue: [Float]        // 128 bins normalized 0...1
    let luma: [Float]        // 128 bins normalized 0...1
    let hueSpectrum: [Float] // 64 bins normalized 0...1 (Selective Color bar)
}

enum AutoEnhanceCardKind: String, Sendable {
    case whiteBalance
    case basic
    case hueSaturation
    case full
}

// MARK: - PhotoEditRenderer

actor PhotoEditRenderer {
    static let shared = PhotoEditRenderer()

    private let ciContext: CIContext
    private let workingColorSpace: CGColorSpace
    private let outputColorSpace: CGColorSpace

    private var previewBaseCache: [String: CIImage] = [:]
    private var previewCacheOrder: [String] = []
    private let maxCachedPreviews = 6

    private var visionMaskCache: [String: CIImage] = [:]
    private var visionMaskOrder: [String] = []
    private let maxCachedMasks = 24

    private var fujiLensProfileCache: [String: FujifilmLensProfile?] = [:]

    // MARK: - Custom CoreImage Kernels

    private static let filmicExposureKernel: CIColorKernel? = {
        let source = """
        kernel vec4 filmicExposure(__sample s, float gain, float sFrac) {
            vec3 c = max(s.rgb, vec3(0.0)) * gain;
            if (sFrac > 0.0001) {
                float peak = max(c.r, max(c.g, c.b));
                float knee = mix(0.985, 0.42, pow(sFrac, 0.7));
                float headroom = max(1.0 - knee, 0.005);
                if (peak > knee) {
                    float over = peak - knee;
                    float newPeak = knee + headroom * (over / (over + headroom));
                    c *= (newPeak / peak);
                    if (over > headroom * 0.4) {
                        float desatT = clamp((over - headroom * 0.4) / (headroom * 2.5), 0.0, 0.35);
                        c = mix(c, vec3(newPeak), desatT);
                    }
                }
            }
            return vec4(c, s.a);
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let linearHighlightRecoveryKernel: CIColorKernel? = {
        let source = """
        kernel vec4 linearHighlightRecovery(__sample s, float amount) {
            vec3 c = max(s.rgb, vec3(0.0));
            if (amount <= 0.0001) { return vec4(c, s.a); }
            float peak = max(c.r, max(c.g, c.b));
            float knee = 0.65;
            if (peak > knee) {
                float over = peak - knee;
                float headroom = 0.35;
                float compressed = knee + headroom * (over / (over + headroom * (1.0 + amount * 1.4)));
                float target = mix(peak, min(compressed, peak), amount);
                c *= (target / max(peak, 0.0001));
            }
            return vec4(c, s.a);
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let fujifilmLensCorrectKernel: CIKernel? = {
        let source = """
        kernel vec4 fujiLensCorrect(sampler src, sampler lut, vec4 ext, float applyDist, float vigStrength, float applyCA) {
            vec2 center = vec2(ext.x + ext.z * 0.5, ext.y + ext.w * 0.5);
            float halfDiag = max(length(vec2(ext.z * 0.5, ext.w * 0.5)), 1.0);
            vec2 d = destCoord() - center;
            float r = clamp(length(d) / halfDiag, 0.0, 1.06);
            float u = (r / 1.06) * 255.0 + 0.5;
            vec4 lv = sample(lut, samplerTransform(lut, vec2(u, 0.5)));

            float distPct = applyDist > 0.5 ? (lv.r * 40.0 - 20.0) : 0.0;
            float baseScale = 1.0 - (distPct * 0.01);
            vec2 basePt = center + d * baseScale;

            vec4 px = sample(src, samplerTransform(src, basePt));
            if (applyCA > 0.5) {
                float dr = (lv.b * 0.02 - 0.01);
                float db = (lv.a * 0.02 - 0.01);
                if (abs(dr) > 0.000001) {
                    vec2 ptR = center + d * (baseScale + dr);
                    px.r = sample(src, samplerTransform(src, ptR)).r;
                }
                if (abs(db) > 0.000001) {
                    vec2 ptB = center + d * (baseScale + db);
                    px.b = sample(src, samplerTransform(src, ptB)).b;
                }
            }
            if (vigStrength > 0.001) {
                float rawGain = 1.0 / max(lv.g, 0.25);
                float gain = mix(1.0, rawGain, vigStrength);
                px.rgb *= gain;
            }
            return vec4(px.rgb, 1.0);
        }
        """
        return CIKernel(source: source)
    }()

    private static let manualLensDistortionKernel: CIKernel? = {
        let source = """
        kernel vec4 manualLensDistort(sampler src, vec4 ext, float k, float zoom) {
            vec2 center = vec2(ext.x + ext.z * 0.5, ext.y + ext.w * 0.5);
            float halfDiag = max(length(vec2(ext.z * 0.5, ext.w * 0.5)), 1.0);
            vec2 d = (destCoord() - center) * zoom;
            float r = length(d) / halfDiag;
            float scale = 1.0 + k * r * r;
            vec2 srcPt = center + d * scale;
            return sample(src, samplerTransform(src, srcPt));
        }
        """
        return CIKernel(source: source)
    }()

    private static let basicToneKernel: CIColorKernel? = {
        let source = """
        kernel vec4 basicTone(
            __sample s,
            __sample blurred,
            float highlights,
            float shadows,
            float brightness,
            float contrast,
            float blackPoint,
            float whites
        ) {
            vec3 c = clamp(s.rgb, 0.0, 1.0);
            vec3 b = clamp(blurred.rgb, 0.0, 1.0);
            float L = dot(c, vec3(0.2126, 0.7152, 0.0722));
            float Lloc = dot(b, vec3(0.2126, 0.7152, 0.0722));
            float detail = L - Lloc;
            float L2 = L;

            // Shadows (black-anchored, local-luminance selective lift preserving crisp shadow contrast)
            if (abs(shadows) > 0.0001) {
                float wS = pow(1.0 - smoothstep(0.02, 0.55, Lloc), 1.35);
                if (shadows > 0.0) {
                    float toe = smoothstep(0.0, 0.035, L);
                    float gain = pow(2.0, shadows * wS * 1.45);
                    float lifted = (L * gain) / (1.0 + (gain - 1.0) * pow(max(L, 0.0001), 0.85));
                    L2 = mix(L, lifted, toe) + detail * shadows * wS * 0.22;
                } else {
                    L2 = L * (1.0 + shadows * wS * 0.62);
                }
            }

            // Highlights (strictly targets bright regions, preserves local highlight texture)
            if (abs(highlights) > 0.0001) {
                float wH = pow(smoothstep(0.42, 0.95, Lloc), 1.25);
                if (highlights < 0.0) {
                    float pull = -highlights * wH;
                    L2 = L2 - pull * 0.34 * L2 * (1.0 - 0.25 * smoothstep(0.92, 1.0, L2)) + detail * pull * 0.16;
                } else {
                    L2 = 1.0 - (1.0 - L2) * (1.0 - highlights * wH * 0.45);
                }
            }

            // Black Point (positive deepens deep blacks, negative lifts them)
            if (abs(blackPoint) > 0.0001) {
                float wBP = pow(1.0 - smoothstep(0.0, 0.28, Lloc), 1.4);
                L2 = clamp(L2 - wBP * blackPoint * 0.16, 0.0, 1.0);
            }

            // Whites (targets bright whites >= 0.68)
            if (abs(whites) > 0.0001) {
                float wW = pow(smoothstep(0.68, 1.0, Lloc), 1.3);
                L2 = clamp(L2 + wW * whites * 0.18, 0.0, 1.0);
            }

            // Brightness (smooth midtone power curve preserving pure black & white)
            if (abs(brightness) > 0.0001 && L2 > 0.00001) {
                float expVal = exp(-brightness * 0.72);
                L2 = pow(clamp(L2, 0.0, 1.0), expVal);
            }

            // Contrast (smooth perceptual S-curve around 0.50)
            if (abs(contrast) > 0.0001) {
                if (contrast > 0.0) {
                    float p = 1.0 + contrast * 0.85;
                    float sc = L2 < 0.5
                        ? 0.5 * pow(max(2.0 * L2, 0.0001), p)
                        : 1.0 - 0.5 * pow(max(2.0 * (1.0 - L2), 0.0001), p);
                    L2 = mix(L2, sc, 0.75);
                } else {
                    L2 = 0.5 + (L2 - 0.5) * (1.0 + contrast * 0.55);
                }
            }

            L2 = clamp(L2, 0.0, 1.0);
            float baseScale = clamp(L2 / max(L, 0.01), 0.65, 1.15);
            float chromaScale = L > 0.02 ? baseScale : mix(0.0, baseScale, L / 0.02);
            vec3 chroma = c - vec3(L);
            vec3 outC = clamp(vec3(L2) + chroma * chromaScale, 0.0, 1.0);
            return vec4(outC, s.a);
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let selectiveClarityKernel: CIColorKernel? = {
        let source = """
        kernel vec4 selectiveClarity(
            __sample s,
            __sample blurred,
            float cShadows,
            float cMidtones,
            float cHighlights
        ) {
            vec3 c = clamp(s.rgb, 0.0, 1.0);
            vec3 b = clamp(blurred.rgb, 0.0, 1.0);
            float L = dot(c, vec3(0.2126, 0.7152, 0.0722));
            float wS = 1.0 - smoothstep(0.05, 0.45, L);
            float wH = smoothstep(0.55, 0.95, L);
            float wM = clamp(1.0 - wS - wH, 0.0, 1.0);
            float gain = (wS * cShadows + wM * cMidtones + wH * cHighlights) * 0.65;
            vec3 detail = c - b;
            return vec4(clamp(c + detail * gain, 0.0, 1.0), s.a);
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let hueSatVibranceKernel: CIColorKernel? = {
        let source = """
        kernel vec4 hueSatVibrance(__sample s, float hueShift, float satShift, float vibShift) {
            vec3 c = clamp(s.rgb, 0.0, 1.0);
            float cmax = max(c.r, max(c.g, c.b));
            float cmin = min(c.r, min(c.g, c.b));
            float delta = cmax - cmin;
            if (delta < 0.0005) { return vec4(c, s.a); }

            float h = 0.0;
            if (cmax == c.r) { h = mod((c.g - c.b) / delta, 6.0); }
            else if (cmax == c.g) { h = (c.b - c.r) / delta + 2.0; }
            else { h = (c.r - c.g) / delta + 4.0; }
            h /= 6.0;
            if (h < 0.0) h += 1.0;

            float l = (cmax + cmin) * 0.5;
            float sat = delta / max(1.0 - abs(2.0 * l - 1.0), 0.0001);

            h = fract(h + hueShift * 0.25);
            if (abs(satShift) > 0.0001) {
                sat = clamp(sat * (1.0 + satShift), 0.0, 1.0);
            }
            if (abs(vibShift) > 0.0001 && sat > 0.005) {
                float skinDist = abs(h - 0.065);
                skinDist = min(skinDist, 1.0 - skinDist);
                float skinProtect = 1.0 - 0.55 * (1.0 - smoothstep(0.02, 0.09, skinDist));
                float vibWeight = vibShift >= 0.0
                    ? (1.0 - sat * 0.72) * skinProtect
                    : (0.5 + 0.5 * sat);
                sat = clamp(sat + vibShift * 0.65 * vibWeight, 0.0, 1.0);
            }

            float ch = (1.0 - abs(2.0 * l - 1.0)) * sat;
            float x = ch * (1.0 - abs(mod(h * 6.0, 2.0) - 1.0));
            float m = l - ch * 0.5;
            vec3 rgb = vec3(0.0);
            float hs = h * 6.0;
            if (hs < 1.0) rgb = vec3(ch, x, 0.0);
            else if (hs < 2.0) rgb = vec3(x, ch, 0.0);
            else if (hs < 3.0) rgb = vec3(0.0, ch, x);
            else if (hs < 4.0) rgb = vec3(0.0, x, ch);
            else if (hs < 5.0) rgb = vec3(x, 0.0, ch);
            else rgb = vec3(ch, 0.0, x);
            return vec4(clamp(rgb + vec3(m), 0.0, 1.0), s.a);
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let curvesLutKernel: CIKernel? = {
        let source = """
        kernel vec4 curvesLUT(sampler src, sampler lut) {
            vec4 c = clamp(sample(src, samplerCoord(src)), 0.0, 1.0);
            float r = sample(lut, samplerTransform(lut, vec2(c.r * 255.0 + 0.5, 0.5))).r;
            float g = sample(lut, samplerTransform(lut, vec2(c.g * 255.0 + 0.5, 0.5))).g;
            float b = sample(lut, samplerTransform(lut, vec2(c.b * 255.0 + 0.5, 0.5))).b;
            return vec4(clamp(vec3(r, g, b), 0.0, 1.0), c.a);
        }
        """
        return CIKernel(source: source)
    }()

    private static let fadeKernel: CIColorKernel? = {
        let source = """
        kernel vec4 applyFade(__sample s, float lift, float drop) {
            vec3 c = clamp(s.rgb, 0.0, 1.0);
            return vec4(vec3(lift) + c * (1.0 - lift - drop), s.a);
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let colorMonochromeKernel: CIColorKernel? = {
        let source = """
        kernel vec4 colorMonochromeCustom(__sample s, vec3 tintColor, float intensity) {
            vec3 c = clamp(s.rgb, 0.0, 1.0);
            float l = dot(c, vec3(0.2126, 0.7152, 0.0722));
            vec3 mono = vec3(
                l < 0.5 ? (2.0 * l * tintColor.r) : (1.0 - 2.0 * (1.0 - l) * (1.0 - tintColor.r)),
                l < 0.5 ? (2.0 * l * tintColor.g) : (1.0 - 2.0 * (1.0 - l) * (1.0 - tintColor.g)),
                l < 0.5 ? (2.0 * l * tintColor.b) : (1.0 - 2.0 * (1.0 - l) * (1.0 - tintColor.b))
            );
            return vec4(mix(c, clamp(mono, 0.0, 1.0), intensity), s.a);
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let invertSRGBKernel: CIColorKernel? = {
        let source = """
        kernel vec4 invertSRGB(__sample s) {
            vec3 c = clamp(s.rgb, 0.0, 1.0);
            return vec4(vec3(1.0) - c, s.a);
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let colorRangeKernel: CIColorKernel? = {
        let source = """
        kernel vec4 colorRangeMask(__sample s, float targetHue, float softness) {
            vec3 c = clamp(s.rgb, 0.0, 1.0);
            float cmax = max(c.r, max(c.g, c.b));
            float cmin = min(c.r, min(c.g, c.b));
            float delta = cmax - cmin;
            float hue = 0.0;
            if (delta > 0.0001) {
                if (cmax == c.r) {
                    hue = mod((c.g - c.b) / delta, 6.0);
                } else if (cmax == c.g) {
                    hue = (c.b - c.r) / delta + 2.0;
                } else {
                    hue = (c.r - c.g) / delta + 4.0;
                }
                hue /= 6.0;
                if (hue < 0.0) hue += 1.0;
            }
            float sat = cmax > 0.0001 ? delta / cmax : 0.0;
            float dist = abs(hue - targetHue);
            dist = min(dist, 1.0 - dist);
            float halfWidth = max(0.02, softness * 0.28);
            float m = 1.0 - smoothstep(halfWidth * 0.35, halfWidth, dist);
            m *= smoothstep(0.06, 0.22, sat);
            return vec4(m, m, m, 1.0);
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let luminanceRangeKernel: CIColorKernel? = {
        let source = """
        kernel vec4 lumRangeMask(__sample s, float minL, float maxL, float feather) {
            float l = dot(clamp(s.rgb, 0.0, 1.0), vec3(0.2126, 0.7152, 0.0722));
            float f = max(0.02, feather);
            float lo = smoothstep(minL - f, minL + f * 0.5, l);
            float hi = 1.0 - smoothstep(maxL - f * 0.5, maxL + f, l);
            float m = clamp(lo * hi, 0.0, 1.0);
            return vec4(m, m, m, 1.0);
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let skyHeuristicKernel: CIColorKernel? = {
        let source = """
        kernel vec4 skyMask(__sample s, float height) {
            vec3 c = clamp(s.rgb, 0.0, 1.0);
            float l = dot(c, vec3(0.2126, 0.7152, 0.0722));
            float cmax = max(c.r, max(c.g, c.b));
            float cmin = min(c.r, min(c.g, c.b));
            float sat = cmax > 0.0001 ? (cmax - cmin) / cmax : 0.0;
            float blueBias = smoothstep(-0.02, 0.14, c.b - max(c.r, c.g * 0.92));
            float brightCloud = smoothstep(0.55, 0.85, l) * (1.0 - smoothstep(0.18, 0.45, sat));
            float colorScore = max(blueBias, brightCloud);
            float yNorm = clamp(destCoord().y / max(height, 1.0), 0.0, 1.0);
            float spatial = smoothstep(0.22, 0.62, yNorm);
            float m = clamp(colorScore * spatial, 0.0, 1.0);
            return vec4(m, m, m, 1.0);
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let vignetteParametricKernel: CIColorKernel? = {
        let source = """
        kernel vec4 vignetteParametric(
            __sample s,
            vec4 extentRect,
            vec4 shapeParams,
            vec4 effectParams,
            vec2 centerNorm
        ) {
            vec3 c = clamp(s.rgb, 0.0, 1.0);
            vec2 center = vec2(
                extentRect.x + centerNorm.x * extentRect.z,
                extentRect.y + centerNorm.y * extentRect.w
            );
            vec2 d = destCoord() - center;
            vec2 rot = vec2(
                d.x * shapeParams.z - d.y * shapeParams.w,
                d.x * shapeParams.w + d.y * shapeParams.z
            );
            float dist = length(vec2(
                rot.x / max(shapeParams.x, 1.0),
                rot.y / max(shapeParams.y, 1.0)
            ));
            float soft = max(0.04, effectParams.z);
            float inner = max(0.05, 0.85 - soft * 0.72);
            float outer = inner + max(0.08, soft * 1.05);
            float m = smoothstep(inner, outer, dist);
            float strength = effectParams.x;
            if (strength < 0.0) {
                float L = dot(c, vec3(0.2126, 0.7152, 0.0722));
                float hiProtect = 1.0 - effectParams.w * smoothstep(0.55, 0.98, L) * 0.85;
                float effM = m * hiProtect;
                float factor = max(1.0 + strength * 0.82 * effM, 0.02);
                c *= factor;
                c = max(c - vec3(effectParams.y * 0.18 * effM * abs(strength)), vec3(0.0));
            } else if (strength > 0.0) {
                float lift = strength * 0.85 * m;
                c = c + (vec3(1.0) - c) * (lift * 0.78);
            }
            return vec4(c, s.a);
        }
        """
        return CIColorKernel(source: source)
    }()

    nonisolated static func vignetteRadii(
        width: CGFloat,
        height: CGFloat,
        size: Double,
        roundness: Double
    ) -> (rx: CGFloat, ry: CGFloat) {
        let baseRx = max(width, 1) * 0.5
        let baseRy = max(height, 1) * 0.5
        let circleR = min(width, height) * 0.5
        var rx: CGFloat
        var ry: CGFloat
        if roundness >= 0 {
            let t = CGFloat(min(max(roundness / 100.0, 0), 1))
            rx = baseRx + (circleR - baseRx) * t
            ry = baseRy + (circleR - baseRy) * t
        } else {
            let t = CGFloat(min(max(-roundness / 100.0, 0), 1))
            rx = baseRx * (1.0 + 0.55 * t)
            ry = baseRy * (1.0 - 0.55 * t)
        }
        let scale = CGFloat(max(0.1, size / 100.0))
        return (max(1.0, rx * scale), max(1.0, ry * scale))
    }

    nonisolated static func interpolatedBrushPoints(
        from points: [NormalizedPoint],
        spacing: Double
    ) -> [NormalizedPoint] {
        guard let first = points.first else { return [] }
        guard points.count > 1 else { return [first] }
        let step = max(0.002, spacing)
        var result: [NormalizedPoint] = [first]
        result.reserveCapacity(points.count * 3)
        for i in 1..<points.count {
            let a = points[i - 1]
            let b = points[i]
            let dx = b.x - a.x
            let dy = b.y - a.y
            let dist = hypot(dx, dy)
            if dist > step {
                let count = Int(ceil(dist / step))
                for k in 1...count {
                    let t = Double(k) / Double(count)
                    result.append(NormalizedPoint(x: a.x + dx * t, y: a.y + dy * t))
                }
            } else {
                result.append(b)
            }
        }
        return result
    }

    private static let bwMixerKernel: CIColorKernel? = {
        let source = """
        kernel vec4 bwMixer(__sample s, float wR, float wG, float wB, float contrastBoost, float tone, float intensity) {
            vec3 c = clamp(s.rgb, 0.0, 1.0);
            float sum = max(wR + wG + wB, 0.001);
            float gray = (c.r * wR + c.g * wG + c.b * wB) / sum;
            gray = clamp((gray - 0.5) * contrastBoost + 0.5, 0.0, 1.0);
            vec3 bw = vec3(gray);
            if (abs(tone) > 0.001) {
                vec3 warm = vec3(gray * 1.08, gray * 1.0, gray * 0.86);
                vec3 cool = vec3(gray * 0.88, gray * 0.96, gray * 1.08);
                bw = tone > 0.0 ? mix(bw, warm, tone) : mix(bw, cool, -tone);
            }
            vec3 outC = mix(c, clamp(bw, 0.0, 1.0), intensity);
            return vec4(outC, s.a);
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let smartDebandKernel: CIColorKernel? = {
        let source = """
        kernel vec4 smartDeband(__sample orig, __sample blurred) {
            vec3 c = clamp(orig.rgb, 0.0, 1.0);
            vec3 b = clamp(blurred.rgb, 0.0, 1.0);
            vec3 diff = abs(c - b);
            float maxDiff = max(diff.r, max(diff.g, diff.b));
            // Smooth only subtle gradient bands (< ~0.04) so edges stay razor sharp.
            float weight = smoothstep(0.045, 0.004, maxDiff);
            vec2 p = destCoord();
            float dither = (fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453) - 0.5) * 0.0035;
            vec3 outC = mix(c, b, weight * 0.85) + vec3(dither * weight);
            return vec4(clamp(outC, 0.0, 1.0), orig.a);
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let chromaDenoiseKernel: CIColorKernel? = {
        let source = """
        kernel vec4 chromaDenoise(__sample orig, __sample blurred, float strength) {
            vec3 c = clamp(orig.rgb, 0.0, 1.0);
            vec3 b = clamp(blurred.rgb, 0.0, 1.0);
            float yOrig = dot(c, vec3(0.2126, 0.7152, 0.0722));
            float yBlur = dot(b, vec3(0.2126, 0.7152, 0.0722));
            vec3 chromaOrig = c - vec3(yOrig);
            vec3 chromaBlur = b - vec3(yBlur);
            vec3 mixedChroma = mix(chromaOrig, chromaBlur, clamp(strength, 0.0, 1.0));
            return vec4(clamp(vec3(yOrig) + mixedChroma, 0.0, 1.0), orig.a);
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let clippingOverlayKernel: CIColorKernel? = {
        let source = """
        kernel vec4 clippingOverlay(__sample s) {
            vec3 c = clamp(s.rgb, 0.0, 1.0);
            float hi = max(c.r, max(c.g, c.b));
            float lo = min(c.r, min(c.g, c.b));
            if (hi >= 0.995) {
                return vec4(1.0, 0.14, 0.12, s.a);
            }
            if (lo <= 0.005) {
                return vec4(0.14, 0.45, 1.0, s.a);
            }
            return s;
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let maskCombineKernel: CIColorKernel? = {
        let source = """
        kernel vec4 combineMask(__sample a, __sample b, float mode) {
            float va = clamp(a.r, 0.0, 1.0);
            float vb = clamp(b.r, 0.0, 1.0);
            float outV = va;
            if (mode < 0.5) {
                outV = max(va, vb);
            } else if (mode < 1.5) {
                outV = clamp(va - vb, 0.0, 1.0);
            } else {
                outV = min(va, vb);
            }
            return vec4(outV, outV, outV, 1.0);
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let colorSimilaritySeedKernel: CIColorKernel? = {
        let source = """
        kernel vec4 colorSimMask(__sample s, vec3 seed, float tol) {
            vec3 d = s.rgb - seed;
            float dist = sqrt(dot(d, d));
            float m = 1.0 - smoothstep(tol * 0.45, tol, dist);
            return vec4(m, m, m, 1.0);
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let grainKernel: CIColorKernel? = {
        let source = """
        kernel vec4 applyGrain(__sample s, __sample noise, float amount) {
            vec3 c = clamp(s.rgb, 0.0, 1.0);
            float l = dot(c, vec3(0.2126, 0.7152, 0.0722));
            float midWeight = 0.35 + 0.65 * (1.0 - abs(2.0 * l - 1.0));
            float g = (noise.r - 0.5) * amount * 0.22 * midWeight;
            return vec4(clamp(c + vec3(g), 0.0, 1.0), s.a);
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let hslBandKernel: CIColorKernel? = {
        let source = """
        kernel vec4 hslBandShift(__sample s, float centerHue, float halfWidth, float hShift, float sShift, float lShift) {
            vec3 c = clamp(s.rgb, 0.0, 1.0);
            float cmax = max(c.r, max(c.g, c.b));
            float cmin = min(c.r, min(c.g, c.b));
            float delta = cmax - cmin;
            if (delta < 0.0005) { return vec4(c, s.a); }
            float h = 0.0;
            if (cmax == c.r) { h = mod((c.g - c.b) / delta, 6.0); }
            else if (cmax == c.g) { h = (c.b - c.r) / delta + 2.0; }
            else { h = (c.r - c.g) / delta + 4.0; }
            h /= 6.0;
            if (h < 0.0) h += 1.0;
            float l = (cmax + cmin) * 0.5;
            float sat = delta / max(1.0 - abs(2.0 * l - 1.0), 0.0001);

            float dist = abs(h - centerHue);
            dist = min(dist, 1.0 - dist);
            float w = 1.0 - smoothstep(halfWidth * 0.25, halfWidth, dist);
            w *= smoothstep(0.03, 0.14, sat);
            if (w < 0.001) { return vec4(c, s.a); }

            h = fract(h + hShift * w);
            sat = clamp(sat * (1.0 + sShift * w), 0.0, 1.0);
            l = clamp(l + lShift * w, 0.0, 1.0);

            float ch = (1.0 - abs(2.0 * l - 1.0)) * sat;
            float x = ch * (1.0 - abs(mod(h * 6.0, 2.0) - 1.0));
            float m = l - ch * 0.5;
            vec3 rgb = vec3(0.0);
            float hs = h * 6.0;
            if (hs < 1.0) rgb = vec3(ch, x, 0.0);
            else if (hs < 2.0) rgb = vec3(x, ch, 0.0);
            else if (hs < 3.0) rgb = vec3(0.0, ch, x);
            else if (hs < 4.0) rgb = vec3(0.0, x, ch);
            else if (hs < 5.0) rgb = vec3(x, 0.0, ch);
            else rgb = vec3(ch, 0.0, x);
            return vec4(clamp(rgb + vec3(m), 0.0, 1.0), s.a);
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let colorBalanceKernel: CIColorKernel? = {
        let source = """
        kernel vec4 colorBalanceWheels(
            __sample s,
            vec4 masterV,
            vec4 shadowV,
            vec4 midV,
            vec4 highV
        ) {
            vec3 c = clamp(s.rgb, 0.0, 1.0);
            float l = dot(c, vec3(0.2126, 0.7152, 0.0722));
            float wS = 1.0 - smoothstep(0.0, 0.55, l);
            float wH = smoothstep(0.45, 1.0, l);
            float wM = clamp(1.0 - wS - wH, 0.0, 1.0);
            vec3 shift = masterV.rgb + shadowV.rgb * wS + midV.rgb * wM + highV.rgb * wH;
            float lShift = masterV.a + shadowV.a * wS + midV.a * wM + highV.a * wH;
            return vec4(clamp(c + shift + vec3(lShift), 0.0, 1.0), s.a);
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let levelsKernel: CIColorKernel? = {
        let source = """
        kernel vec4 applyLevels(__sample s, vec3 blacks, vec3 gammas, vec3 whites) {
            vec3 c = clamp(s.rgb, 0.0, 1.0);
            vec3 denom = max(whites - blacks, vec3(0.01));
            vec3 n = clamp((c - blacks) / denom, 0.0, 1.0);
            vec3 outC = pow(n, gammas);
            return vec4(clamp(outC, 0.0, 1.0), s.a);
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let replaceColorKernel: CIColorKernel? = {
        let source = """
        kernel vec4 replaceColor(__sample s, float fromHue, float toHue, float range, float intensity) {
            vec3 c = clamp(s.rgb, 0.0, 1.0);
            float cmax = max(c.r, max(c.g, c.b));
            float cmin = min(c.r, min(c.g, c.b));
            float delta = cmax - cmin;
            if (delta < 0.001) { return vec4(c, s.a); }
            float h = 0.0;
            if (cmax == c.r) { h = mod((c.g - c.b) / delta, 6.0); }
            else if (cmax == c.g) { h = (c.b - c.r) / delta + 2.0; }
            else { h = (c.r - c.g) / delta + 4.0; }
            h /= 6.0;
            if (h < 0.0) h += 1.0;
            float l = (cmax + cmin) * 0.5;
            float sat = delta / max(1.0 - abs(2.0 * l - 1.0), 0.0001);

            float dist = abs(h - fromHue);
            dist = min(dist, 1.0 - dist);
            float halfW = max(0.02, range * 0.30);
            float w = (1.0 - smoothstep(halfW * 0.35, halfW, dist)) * smoothstep(0.06, 0.18, sat) * intensity;
            if (w < 0.001) { return vec4(c, s.a); }

            float dHue = toHue - fromHue;
            if (dHue > 0.5) dHue -= 1.0;
            if (dHue < -0.5) dHue += 1.0;
            float newH = fract(h + dHue * w);

            float ch = (1.0 - abs(2.0 * l - 1.0)) * sat;
            float x = ch * (1.0 - abs(mod(newH * 6.0, 2.0) - 1.0));
            float m = l - ch * 0.5;
            vec3 rgb = vec3(0.0);
            float hs = newH * 6.0;
            if (hs < 1.0) rgb = vec3(ch, x, 0.0);
            else if (hs < 2.0) rgb = vec3(x, ch, 0.0);
            else if (hs < 3.0) rgb = vec3(0.0, ch, x);
            else if (hs < 4.0) rgb = vec3(0.0, x, ch);
            else if (hs < 5.0) rgb = vec3(x, 0.0, ch);
            else rgb = vec3(ch, 0.0, x);
            return vec4(clamp(rgb + vec3(m), 0.0, 1.0), s.a);
        }
        """
        return CIColorKernel(source: source)
    }()

    private static let rubylithOverlayKernel: CIColorKernel? = {
        let source = """
        kernel vec4 rubylith(__sample maskSample, float alpha) {
            float m = clamp(maskSample.r, 0.0, 1.0);
            return vec4(1.0, 0.22, 0.18, m * alpha);
        }
        """
        return CIColorKernel(source: source)
    }()

    init() {
        let working = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            ?? CGColorSpace(name: CGColorSpace.linearSRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        let output = CGColorSpace(name: CGColorSpace.displayP3)
            ?? CGColorSpace(name: CGColorSpace.sRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        self.workingColorSpace = working
        self.outputColorSpace = output

        let options: [CIContextOption: Any] = [
            .workingColorSpace: working,
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: true,
            .priorityRequestLow: false
        ]
        if let device = MTLCreateSystemDefaultDevice() {
            self.ciContext = CIContext(mtlDevice: device, options: options)
        } else {
            self.ciContext = CIContext(options: options)
        }
    }

    // MARK: - Public Rendering API

    func renderPreview(
        sourceURL: URL,
        recipe: PhotoEditRecipe,
        maxDimension: CGFloat = 1800,
        skipCropRect: Bool = false,
        showClippingOverlay: Bool = false,
        personRegions: [String: [CGRect]] = [:]
    ) -> CGImage? {
        let clamped = recipe.clamped()
        guard let base = cachedBaseImage(
            for: sourceURL,
            maxDimension: maxDimension,
            hdrEnabled: clamped.hdrEnabled,
            lensCorrectionEnabled: clamped.lensCorrectionEnabled,
            lensVignetteCorrection: clamped.lensVignetteCorrection,
            chromaticAberrationEnabled: clamped.chromaticAberrationEnabled
        ) else {
            return nil
        }
        let masks = resolveMasks(
            for: base,
            sourceURL: sourceURL,
            layers: clamped.masks,
            cacheKeyPrefix: "prev-\(Int(maxDimension))",
            personRegions: personRegions
        )
        var output = apply(clamped, to: base, masks: masks, skipCropRect: skipCropRect, isPreview: true, maxPreviewDim: maxDimension)
        if showClippingOverlay {
            output = applyClippingOverlay(to: output)
        }
        let extent = output.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }
        return ciContext.createCGImage(output, from: extent, format: .RGBA8, colorSpace: outputColorSpace)
    }

    func renderCGImage(
        from input: CIImage,
        recipe: PhotoEditRecipe,
        sourceURL: URL? = nil,
        showClippingOverlay: Bool = false,
        personRegions: [String: [CGRect]] = [:]
    ) -> CGImage? {
        let clamped = recipe.clamped()
        let masks = resolveMasks(
            for: input,
            sourceURL: sourceURL,
            layers: clamped.masks,
            cacheKeyPrefix: "direct",
            personRegions: personRegions
        )
        var output = apply(clamped, to: input, masks: masks, isPreview: false, maxPreviewDim: nil)
        if showClippingOverlay {
            output = applyClippingOverlay(to: output)
        }
        let extent = output.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }
        return ciContext.createCGImage(output, from: extent, format: .RGBA8, colorSpace: outputColorSpace)
    }

    /// Renders a semi-transparent Photomator red rubylith mask overlay for the active mask layer.
    func renderMaskOverlay(
        sourceURL: URL,
        recipe: PhotoEditRecipe,
        layer: SelectiveMaskLayer,
        maxDimension: CGFloat = 1200
    ) -> CGImage? {
        guard let base = cachedBaseImage(
            for: sourceURL,
            maxDimension: maxDimension,
            hdrEnabled: recipe.hdrEnabled,
            lensCorrectionEnabled: recipe.lensCorrectionEnabled,
            lensVignetteCorrection: recipe.lensVignetteCorrection,
            chromaticAberrationEnabled: recipe.chromaticAberrationEnabled
        ) else {
            return nil
        }
        let baseAdjusted = applyAdjustmentSet(recipe.base, to: base)
        guard let matte = buildFinalMatte(for: baseAdjusted, sourceURL: sourceURL, layer: layer, cacheKeyPrefix: "ov-\(Int(maxDimension))") else {
            return nil
        }
        let geomMatte = applyGeometry(recipe, to: matte)
        let extent = geomMatte.extent.integral
        guard extent.width > 0, extent.height > 0,
              let kernel = Self.rubylithOverlayKernel,
              let overlay = kernel.apply(extent: extent, arguments: [geomMatte, Float(0.46)]) else {
            return nil
        }
        return ciContext.createCGImage(overlay, from: extent, format: .RGBA8, colorSpace: outputColorSpace)
    }

    /// Renders a 64×64 crisp black-and-white thumbnail representing a mask layer for the Layers popover.
    func renderMaskThumbnail(
        sourceURL: URL,
        layer: SelectiveMaskLayer
    ) -> CGImage? {
        guard let base = cachedBaseImage(for: sourceURL, maxDimension: 256, hdrEnabled: false) else {
            return nil
        }
        guard let matte = buildFinalMatte(for: base, sourceURL: sourceURL, layer: layer, cacheKeyPrefix: "thumb-256") else {
            return nil
        }
        let extent = matte.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }
        let side: CGFloat = 64
        let scale = max(side / extent.width, side / extent.height)
        let scaled = matte.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let sExt = scaled.extent
        let cropRect = CGRect(x: sExt.midX - side / 2, y: sExt.midY - side / 2, width: side, height: side)
        return ciContext.createCGImage(scaled.cropped(to: cropRect), from: cropRect, format: .RGBA8, colorSpace: outputColorSpace)
    }

    /// Computes RGB + luminance histogram (128 bins) and hue spectrum (64 bins) for any `CGImage`.
    nonisolated static func computeHistogram(from cgImage: CGImage) -> HistogramData {
        let targetW = 128
        let targetH = max(1, Int(Double(cgImage.height) / Double(max(cgImage.width, 1)) * Double(targetW)))
        var pixels = [UInt8](repeating: 0, count: targetW * targetH * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: targetW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return HistogramData(
                red: Array(repeating: 0, count: 128),
                green: Array(repeating: 0, count: 128),
                blue: Array(repeating: 0, count: 128),
                luma: Array(repeating: 0, count: 128),
                hueSpectrum: Array(repeating: 0, count: 64)
            )
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))

        var rBins = [Float](repeating: 0, count: 128)
        var gBins = [Float](repeating: 0, count: 128)
        var bBins = [Float](repeating: 0, count: 128)
        var lBins = [Float](repeating: 0, count: 128)
        var hBins = [Float](repeating: 0, count: 64)

        let count = targetW * targetH
        for i in 0..<count {
            let r = Int(pixels[i * 4])
            let g = Int(pixels[i * 4 + 1])
            let b = Int(pixels[i * 4 + 2])
            rBins[r >> 1] += 1
            gBins[g >> 1] += 1
            bBins[b >> 1] += 1
            let l = Int(min(255, max(0, 0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b))))
            lBins[l >> 1] += 1

            let rf = Float(r) / 255.0
            let gf = Float(g) / 255.0
            let bf = Float(b) / 255.0
            let cmax = max(rf, max(gf, bf))
            let cmin = min(rf, min(gf, bf))
            let delta = cmax - cmin
            if delta > 0.08 {
                var h: Float = 0
                if cmax == rf { h = ((gf - bf) / delta).truncatingRemainder(dividingBy: 6) }
                else if cmax == gf { h = (bf - rf) / delta + 2 }
                else { h = (rf - gf) / delta + 4 }
                h /= 6
                if h < 0 { h += 1 }
                let idx = min(63, max(0, Int(h * 64)))
                hBins[idx] += delta
            }
        }

        func normalize(_ arr: [Float]) -> [Float] {
            let interiorMax = arr.count > 2 ? (arr[1..<(arr.count - 1)].max() ?? 0) : 0
            let scale = interiorMax > 0 ? interiorMax : max(arr.max() ?? 1, 1)
            return arr.map { min($0 / scale, 1.0) }
        }
        return HistogramData(
            red: normalize(rBins),
            green: normalize(gBins),
            blue: normalize(bBins),
            luma: normalize(lBins),
            hueSpectrum: normalize(hBins)
        )
    }

    func renderToJPEG(
        sourceURL: URL,
        recipe: PhotoEditRecipe,
        destinationURL: URL,
        quality: Double = 0.92,
        tagNames: Set<String> = []
    ) throws -> Int {
        try renderToFile(
            sourceURL: sourceURL,
            recipe: recipe,
            destinationURL: destinationURL,
            format: .jpeg,
            quality: quality,
            tagNames: tagNames
        )
    }

    func renderToFile(
        sourceURL: URL,
        recipe: PhotoEditRecipe,
        destinationURL: URL,
        format: ExportImageFormat = .jpeg,
        quality: Double = 0.92,
        tagNames: Set<String> = []
    ) throws -> Int {
        let clamped = recipe.clamped()
        guard let base = loadSourceImage(
            url: sourceURL,
            maxDimension: nil,
            hdrEnabled: clamped.hdrEnabled,
            lensCorrectionEnabled: clamped.lensCorrectionEnabled,
            lensVignetteCorrection: clamped.lensVignetteCorrection,
            chromaticAberrationEnabled: clamped.chromaticAberrationEnabled
        ) else {
            throw PhotoEditRenderError.unreadableSource(sourceURL.lastPathComponent)
        }
        let masks = resolveMasks(for: base, sourceURL: sourceURL, layers: clamped.masks, cacheKeyPrefix: "export")
        let output = apply(clamped, to: base, masks: masks, isPreview: false, maxPreviewDim: nil)
        let extent = output.extent.integral
        let exportColorSpace: CGColorSpace
        let pixelFormat: CIFormat
        if clamped.hdrEnabled && (format == .heic || format == .heif || format == .tiff) {
            exportColorSpace = CGColorSpace(name: CGColorSpace.extendedDisplayP3) ?? outputColorSpace
            pixelFormat = .RGBAh
        } else {
            exportColorSpace = outputColorSpace
            pixelFormat = (format == .tiff) ? .RGBA16 : .RGBA8
        }
        guard extent.width > 0, extent.height > 0,
              let cgImage = ciContext.createCGImage(output, from: extent, format: pixelFormat, colorSpace: exportColorSpace) else {
            throw PhotoEditRenderError.renderFailed(sourceURL.lastPathComponent)
        }

        var properties: [CFString: Any] = [
            kCGImagePropertyOrientation: 1
        ]
        if format.supportsQuality {
            properties[kCGImageDestinationLossyCompressionQuality] = min(max(quality, 0.1), 1.0)
        }
        if let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
           let srcProps = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            for (k, v) in srcProps where k != kCGImagePropertyOrientation && k != kCGImagePropertyPixelWidth && k != kCGImagePropertyPixelHeight && k != kCGImagePropertyDepth {
                properties[k] = v
            }
        }
        if !tagNames.isEmpty {
            let sortedTags = tagNames.sorted()
            var iptc = (properties[kCGImagePropertyIPTCDictionary] as? [CFString: Any]) ?? [:]
            iptc[kCGImagePropertyIPTCKeywords] = sortedTags
            properties[kCGImagePropertyIPTCDictionary] = iptc
        }

        let fm = FileManager.default
        let destDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)

        let tempURL = destDir.appendingPathComponent(".\(destinationURL.lastPathComponent).tmp-\(UUID().uuidString)")
        guard let destination = CGImageDestinationCreateWithURL(
            tempURL as CFURL,
            format.utType.identifier as CFString,
            1,
            nil
        ) else {
            throw PhotoEditRenderError.exportWriteFailed(destinationURL.lastPathComponent)
        }
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? fm.removeItem(at: tempURL)
            throw PhotoEditRenderError.exportWriteFailed(destinationURL.lastPathComponent)
        }

        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: destinationURL)
        }
        return Int(extent.width * extent.height)
    }

    // MARK: - Auto Enhance, Grey Eyedropper & Auto Straighten

    func autoEnhance(sourceURL: URL, preservingGeometryFrom existing: PhotoEditRecipe = .identity) -> PhotoEditRecipe {
        var result = existing
        result.base = AdjustmentSet()
        guard let base = cachedBaseImage(for: sourceURL, maxDimension: 512, hdrEnabled: existing.hdrEnabled) else {
            return result
        }
        return computeAutoEnhance(from: base, baseRecipe: result, card: .full)
    }

    func autoEnhance(image: CIImage, baseRecipe: PhotoEditRecipe = .identity) -> PhotoEditRecipe {
        computeAutoEnhance(from: image, baseRecipe: baseRecipe, card: .full)
    }

    func autoEnhanceCard(sourceURL: URL, card: AutoEnhanceCardKind, current: AdjustmentSet) -> AdjustmentSet {
        guard let base = cachedBaseImage(for: sourceURL, maxDimension: 512, hdrEnabled: false) else {
            return current
        }
        var temp = PhotoEditRecipe()
        temp.base = current
        return computeAutoEnhance(from: base, baseRecipe: temp, card: card).base
    }

    func sampleGreyBalance(sourceURL: URL, at point: NormalizedPoint) -> (temperature: Double, tint: Double)? {
        guard let base = cachedBaseImage(for: sourceURL, maxDimension: 512, hdrEnabled: false) else { return nil }
        let ext = base.extent
        let pxX = ext.minX + point.x * ext.width
        let pxY = ext.minY + (1.0 - point.y) * ext.height
        let sampleRect = CGRect(x: pxX - 4, y: pxY - 4, width: 8, height: 8).intersection(ext)
        guard !sampleRect.isEmpty else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        let avg = base.cropped(to: sampleRect).applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: sampleRect)])
        ciContext.render(avg, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: outputColorSpace)
        let r = Double(px[0]) / 255.0
        let g = Double(px[1]) / 255.0
        let b = Double(px[2]) / 255.0
        let mean = max((r + g + b) / 3.0, 0.01)
        let temp = EditSliderRange.clamp(((b - r) / mean) * 110.0, to: EditSliderRange.bipolar).rounded()
        let tint = EditSliderRange.clamp(((g - (r + b) * 0.5) / mean) * 110.0, to: EditSliderRange.bipolar).rounded()
        return (temp, tint)
    }

    func sampleSelectiveColorBand(sourceURL: URL, at point: NormalizedPoint) -> SelectiveColorBand? {
        guard let base = cachedBaseImage(for: sourceURL, maxDimension: 512, hdrEnabled: false) else { return nil }
        let ext = base.extent
        let pxX = ext.minX + point.x * ext.width
        let pxY = ext.minY + (1.0 - point.y) * ext.height
        let sampleRect = CGRect(x: pxX - 3, y: pxY - 3, width: 6, height: 6).intersection(ext)
        guard !sampleRect.isEmpty else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        let avg = base.cropped(to: sampleRect).applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: sampleRect)])
        ciContext.render(avg, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: outputColorSpace)
        return Self.classifySelectiveColorBand(
            r: Double(px[0]) / 255.0,
            g: Double(px[1]) / 255.0,
            b: Double(px[2]) / 255.0
        )
    }

    nonisolated static func classifySelectiveColorBand(r: Double, g: Double, b: Double) -> SelectiveColorBand {
        let cmax = max(r, max(g, b))
        let cmin = min(r, min(g, b))
        let delta = cmax - cmin
        guard delta > 0.001 else { return .red }
        var hue: Double = 0
        if cmax == r {
            hue = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
        } else if cmax == g {
            hue = 60.0 * (((b - r) / delta) + 2.0)
        } else {
            hue = 60.0 * (((r - g) / delta) + 4.0)
        }
        if hue < 0 { hue += 360.0 }
        switch hue {
        case 0..<22, 338...360: return .red
        case 22..<48:           return .orange
        case 48..<72:           return .yellow
        case 72..<162:          return .green
        case 162..<202:         return .cyan
        case 202..<258:         return .blue
        case 258..<295:         return .purple
        default:                return .magenta
        }
    }

    func autoComposeCrop(sourceURL: URL) -> NormalizedRect {
        guard let base = cachedBaseImage(for: sourceURL, maxDimension: 1024, hdrEnabled: false),
              let cg = ciContext.createCGImage(base, from: base.extent) else {
            return .full
        }
        let salReq = VNGenerateAttentionBasedSaliencyImageRequest()
        let faceReq = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do {
            try handler.perform([salReq, faceReq])
            var unionBox: CGRect? = nil
            if let salObs = salReq.results?.first?.salientObjects {
                for obj in salObs {
                    unionBox = unionBox.map { $0.union(obj.boundingBox) } ?? obj.boundingBox
                }
            }
            if let faces = faceReq.results {
                for face in faces {
                    unionBox = unionBox.map { $0.union(face.boundingBox) } ?? face.boundingBox
                }
            }
            guard let box = unionBox, box.width > 0.05, box.height > 0.05 else {
                return .full
            }
            // Convert Vision bottom-left origin to top-left NormalizedRect with generous headroom.
            let padX = max(0.08, box.width * 0.25)
            let padY = max(0.08, box.height * 0.25)
            let x = max(0.0, Double(box.minX - padX))
            let topY = max(0.0, Double(1.0 - box.maxY - padY * 0.9))
            let w = min(1.0 - x, Double(box.width + padX * 2))
            let h = min(1.0 - topY, Double(box.height + padY * 2))
            var rect = NormalizedRect(x: x, y: topY, width: w, height: h)
            rect.clampToUnit()
            return (rect.width > 0.96 && rect.height > 0.96) ? .full : rect
        } catch {
            return .full
        }
    }

    func autoStraighten(sourceURL: URL) -> Double {
        guard let base = cachedBaseImage(for: sourceURL, maxDimension: 1024, hdrEnabled: false),
              let cg = ciContext.createCGImage(base, from: base.extent) else {
            return 0
        }
        let req = VNDetectHorizonRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do {
            try handler.perform([req])
            guard let obs = req.results?.first else { return 0 }
            let deg = Double(obs.angle) * 180.0 / .pi
            return EditSliderRange.clamp(deg, to: EditSliderRange.straighten)
        } catch {
            return 0
        }
    }

    func clearCaches() {
        previewBaseCache.removeAll()
        previewCacheOrder.removeAll()
        visionMaskCache.removeAll()
        visionMaskOrder.removeAll()
        fujiLensProfileCache.removeAll()
    }

    // MARK: - Source Decoding

    private func cachedBaseImage(
        for url: URL,
        maxDimension: CGFloat,
        hdrEnabled: Bool,
        lensCorrectionEnabled: Bool = true,
        lensVignetteCorrection: Double = 100,
        chromaticAberrationEnabled: Bool = true
    ) -> CIImage? {
        let key = "\(url.standardizedFileURL.path)|\(Int(maxDimension))|\(hdrEnabled ? 1 : 0)|\(lensCorrectionEnabled ? 1 : 0)|\(Int(lensVignetteCorrection.rounded()))|\(chromaticAberrationEnabled ? 1 : 0)"
        if let hit = previewBaseCache[key] { return hit }
        guard let loaded = loadSourceImage(
            url: url,
            maxDimension: maxDimension,
            hdrEnabled: hdrEnabled,
            lensCorrectionEnabled: lensCorrectionEnabled,
            lensVignetteCorrection: lensVignetteCorrection,
            chromaticAberrationEnabled: chromaticAberrationEnabled
        ) else {
            return nil
        }
        previewBaseCache[key] = loaded
        previewCacheOrder.append(key)
        while previewCacheOrder.count > maxCachedPreviews {
            let evicted = previewCacheOrder.removeFirst()
            previewBaseCache.removeValue(forKey: evicted)
        }
        return loaded
    }

    private func cachedFujifilmProfile(for url: URL) -> FujifilmLensProfile? {
        let key = url.standardizedFileURL.path
        if let hit = fujiLensProfileCache[key] { return hit }
        let parsed = FujifilmLensProfileParser.parse(url: url)
        fujiLensProfileCache[key] = parsed
        return parsed
    }

    func applyFujifilmLensProfile(
        _ profile: FujifilmLensProfile,
        to image: CIImage,
        applyDistortion: Bool,
        vignetteStrength: Double,
        applyCA: Bool
    ) -> CIImage {
        let useDist = applyDistortion && profile.hasDistortion
        let useVig = vignetteStrength > 0.001 && profile.hasVignetting
        let useCA = applyCA && profile.hasChromaticAberration
        guard (useDist || useVig || useCA), let kernel = Self.fujifilmLensCorrectKernel else {
            return image
        }

        let count = 256
        var lutFloats = [Float](repeating: 0, count: count * 4)
        for i in 0..<count {
            let r = (Double(i) / Double(count - 1)) * 1.06
            let distPct = useDist ? profile.distortionPercent(at: r) : 0.0
            let vigGain = useVig ? profile.vignettingGain(at: r) : 1.0
            let vigPctNorm = 1.0 / max(vigGain, 0.25)
            let ca: (red: Double, blue: Double) = useCA ? profile.caOffsets(at: r) : (0.0, 0.0)
            lutFloats[i * 4] = Float(min(max((distPct + 20.0) / 40.0, 0.0), 1.0))
            lutFloats[i * 4 + 1] = Float(min(max(vigPctNorm, 0.25), 1.5))
            lutFloats[i * 4 + 2] = Float(min(max((ca.red + 0.01) / 0.02, 0.0), 1.0))
            lutFloats[i * 4 + 3] = Float(min(max((ca.blue + 0.01) / 0.02, 0.0), 1.0))
        }
        let lutData = lutFloats.withUnsafeBufferPointer { Data(buffer: $0) }
        let lutCI = CIImage(
            bitmapData: lutData,
            bytesPerRow: count * 16,
            size: CGSize(width: count, height: 1),
            format: .RGBAf,
            colorSpace: nil
        )
        let ext = image.extent
        let extVec = CIVector(x: ext.minX, y: ext.minY, z: ext.width, w: ext.height)
        return kernel.apply(
            extent: ext,
            roiCallback: { index, _ in
                index == 1 ? CGRect(x: 0, y: 0, width: count, height: 1) : ext
            },
            arguments: [
                image.clampedToExtent(),
                lutCI,
                extVec,
                Float(useDist ? 1.0 : 0.0),
                Float(min(max(vignetteStrength, 0.0), 1.0)),
                Float(useCA ? 1.0 : 0.0)
            ]
        )?.cropped(to: ext) ?? image
    }

    private func loadSourceImage(
        url: URL,
        maxDimension: CGFloat?,
        hdrEnabled: Bool,
        lensCorrectionEnabled: Bool = true,
        lensVignetteCorrection: Double = 100,
        chromaticAberrationEnabled: Bool = true
    ) -> CIImage? {
        let ext = url.pathExtension.lowercased()
        if FileExtension.rawOnlyExtensions.contains(ext),
           let rawFilter = CIRAWFilter(imageURL: url) {
            rawFilter.isGamutMappingEnabled = true
            rawFilter.isLensCorrectionEnabled = lensCorrectionEnabled
            rawFilter.colorNoiseReductionAmount = 0.25
            rawFilter.extendedDynamicRangeAmount = hdrEnabled ? 1.0 : 0.0
            let native = rawFilter.nativeSize
            if let maxDim = maxDimension, native.width > 0, native.height > 0 {
                let longest = max(native.width, native.height)
                if longest > maxDim {
                    rawFilter.scaleFactor = Float(maxDim / longest)
                }
            }
            if var output = rawFilter.outputImage {
                if lensCorrectionEnabled, ext == "raf", let profile = cachedFujifilmProfile(for: url) {
                    output = applyFujifilmLensProfile(
                        profile,
                        to: output,
                        applyDistortion: !rawFilter.isLensCorrectionSupported,
                        vignetteStrength: lensVignetteCorrection / 100.0,
                        applyCA: chromaticAberrationEnabled
                    )
                }
                return output
            }
        }

        guard var image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
            return nil
        }
        if let maxDim = maxDimension {
            let extent = image.extent
            let longest = max(extent.width, extent.height)
            if longest > maxDim, longest > 0 {
                let scale = maxDim / longest
                image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
        }
        return image
    }

    // MARK: - Recipe & AdjustmentSet Pipeline

    private func apply(
        _ recipe: PhotoEditRecipe,
        to input: CIImage,
        masks: [UUID: CIImage],
        skipCropRect: Bool = false,
        isPreview: Bool = false,
        maxPreviewDim: CGFloat? = nil
    ) -> CIImage {
        var img = input

        // 0. Non-destructive Repair & Clone retouching before global tone/color grading
        if !recipe.repairStrokes.isEmpty || !recipe.cloneStrokes.isEmpty {
            img = applyRetouchStrokes(
                repair: recipe.repairStrokes,
                clone: recipe.cloneStrokes,
                to: img
            )
        }

        img = applyAdjustmentSet(recipe.base, to: img)

        for layer in recipe.masks where layer.isEnabled && !layer.adjustments.isIdentity && layer.opacity > 0 {
            let adjusted = applyAdjustmentSet(layer.adjustments, to: img)
            if layer.kind == .adjustments && !layer.inverted && layer.opacity >= 100 && layer.subMasks.isEmpty {
                img = adjusted
                continue
            }
            guard var matte = masks[layer.id] else { continue }
            if layer.opacity < 100 {
                let op = Float(layer.opacity / 100.0)
                matte = matte.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: CGFloat(op), y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: CGFloat(op), z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(op), w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
                ])
            }
            let blend = CIFilter.blendWithMask()
            blend.inputImage = adjusted
            blend.backgroundImage = img
            blend.maskImage = matte.cropped(to: img.extent)
            if let out = blend.outputImage { img = out }
        }

        // Smart Deband (edge-preserving gradient smoothing + dither in perceptual sRGB)
        if recipe.smartDeband, let kernel = Self.smartDebandKernel {
            let srgb = img.applyingFilter("CILinearToSRGBToneCurve")
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = srgb.clampedToExtent()
            blur.radius = 6.0
            if let bOut = blur.outputImage?.cropped(to: srgb.extent),
               let debanded = kernel.apply(extent: srgb.extent, arguments: [srgb, bOut]) {
                img = debanded.applyingFilter("CISRGBToneCurveToLinear")
            }
        }

        img = applyGeometry(recipe, to: img, skipCropRect: skipCropRect)

        // Super Resolution 2× (true 2× on export; capped crisp detail enhancement on preview)
        if recipe.superResolutionEnabled {
            let ext = img.extent
            let maxSide = max(ext.width, ext.height)
            let targetScale: CGFloat
            if isPreview, let cap = maxPreviewDim, maxSide > 0 {
                targetScale = min(2.0, max(1.0, (cap * 1.15) / maxSide))
            } else {
                targetScale = 2.0
            }
            let lanczos = CIFilter.lanczosScaleTransform()
            lanczos.inputImage = img
            lanczos.scale = Float(targetScale)
            lanczos.aspectRatio = 1.0
            if let up = lanczos.outputImage {
                let sh = CIFilter.sharpenLuminance()
                sh.inputImage = up
                sh.sharpness = 0.35
                sh.radius = 1.2
                img = sh.outputImage ?? up
            }
        }

        return img
    }

    private func applyClippingOverlay(to linearImage: CIImage) -> CIImage {
        guard let kernel = Self.clippingOverlayKernel else { return linearImage }
        let srgb = linearImage.applyingFilter("CILinearToSRGBToneCurve")
        guard let flagged = kernel.apply(extent: srgb.extent, arguments: [srgb]) else { return linearImage }
        return flagged.applyingFilter("CISRGBToneCurveToLinear")
    }

    private func applyRetouchStrokes(
        repair: [RepairStroke],
        clone: [CloneStroke],
        to image: CIImage
    ) -> CIImage {
        let extent = image.extent
        var current = image

        // 1. Repair strokes: fill from blurred surrounding neighborhood inside stroke matte.
        if !repair.isEmpty {
            let brushEquivalent = repair.map {
                BrushStroke(points: $0.points, radius: $0.radius, softness: $0.softness, isErase: false)
            }
            let matte = rasterizeBrushStrokes(brushEquivalent, extent: extent)
            let avgRadius = Float(max(8.0, min(60.0, (repair.map(\.radius).reduce(0, +) / Double(repair.count)) * Double(min(extent.width, extent.height)) * 0.85)))
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = current.clampedToExtent()
            blur.radius = avgRadius
            if let patch = blur.outputImage?.cropped(to: extent) {
                let blend = CIFilter.blendWithMask()
                blend.inputImage = patch
                blend.backgroundImage = current
                blend.maskImage = matte
                if let out = blend.outputImage { current = out }
            }
        }

        // 2. Clone strokes: copy offset source pixels through feathered stroke mask scaled by opacity.
        for stroke in clone {
            let matteBase = rasterizeBrushStrokes(
                [BrushStroke(points: stroke.points, radius: stroke.radius, softness: stroke.softness, isErase: false)],
                extent: extent
            )
            let op = CGFloat(min(max(stroke.opacity, 0.0), 1.0))
            let matte = op < 0.999 ? matteBase.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: op, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: op, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: op, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
            ]) : matteBase
            let dx = CGFloat(-stroke.sourceOffset.x) * extent.width
            // Normalized coords use y-down; CoreImage uses y-up.
            let dy = CGFloat(stroke.sourceOffset.y) * extent.height
            let shifted = current.clampedToExtent()
                .transformed(by: CGAffineTransform(translationX: dx, y: dy))
                .cropped(to: extent)
            let blend = CIFilter.blendWithMask()
            blend.inputImage = shifted
            blend.backgroundImage = current
            blend.maskImage = matte
            if let out = blend.outputImage { current = out }
        }

        return current
    }

    func applyAdjustmentSet(_ adj: AdjustmentSet, to input: CIImage) -> CIImage {
        guard !adj.isIdentity else { return input }
        var img = input

        // ── Stage 1: Linear Working Space ────────────────────────────────────

        // 1. White Balance
        if adj.whiteBalanceEnabled && (adj.temperature != 0 || adj.tint != 0) {
            let wb = CIFilter.temperatureAndTint()
            wb.inputImage = img
            wb.neutral = CIVector(x: 6500, y: 0)
            wb.targetNeutral = CIVector(
                x: 6500.0 - (adj.temperature / 100.0) * 2300.0,
                y: -(adj.tint / 100.0) * 70.0
            )
            if let out = wb.outputImage { img = out }
        }

        // 2. Exposure (C¹-continuous, peak/hue-preserving filmic ±200% roll-off)
        if adj.basicEnabled && adj.exposure != 0 {
            let ev = (adj.exposure / 100.0) * 1.45
            let gain = Float(pow(2.0, ev))
            let sFrac: Float = adj.exposure > 0 ? Float(min(max(adj.exposure / 200.0, 0.0), 1.0)) : 0.0
            if let kernel = Self.filmicExposureKernel,
               let out = kernel.apply(extent: img.extent, arguments: [img, gain, sFrac]) {
                img = out
            }
        }

        // 2b. Linear Highlight Headroom Recovery (pulls real >1.0 RAW highlight detail before sRGB encoding)
        if adj.basicEnabled && adj.highlights < 0,
           let kernel = Self.linearHighlightRecoveryKernel,
           let out = kernel.apply(extent: img.extent, arguments: [img, Float(-adj.highlights / 100.0)]) {
            img = out
        }

        // Check whether any perceptual sRGB stage adjustment is active
        let needsPerceptualStage =
            (adj.basicEnabled && (adj.highlights != 0 || adj.shadows != 0 || adj.brightness != 0 || adj.contrast != 0 || adj.blackPoint != 0 || adj.whites != 0 || adj.texture != 0 || adj.clarity != 0)) ||
            (adj.selectiveClarityEnabled && (adj.clarityShadows != 0 || adj.clarityMidtones != 0 || adj.clarityHighlights != 0)) ||
            (adj.hueSaturationEnabled && (adj.hue != 0 || adj.saturation != 0 || adj.vibrance != 0)) ||
            (adj.selectiveColorEnabled && !adj.selectiveColor.isIdentity) ||
            (adj.colorBalanceEnabled && !adj.colorBalance.isIdentity) ||
            (adj.levelsEnabled && !adj.levels.isIdentity) ||
            (adj.curvesEnabled && !adj.curves.isIdentity) ||
            (adj.replaceColor.isEnabled && adj.replaceColor.intensity > 0) ||
            (adj.fadeEnabled && (adj.fadeBlacks > 0 || adj.fadeWhites > 0)) ||
            !adj.blackAndWhite.isIdentity ||
            (adj.monochromeEnabled && adj.monochromeIntensity > 0) ||
            (adj.channelMixerEnabled && !adj.channelMixer.isIdentity) ||
            adj.invertColors ||
            (adj.sharpenEnabled && adj.sharpenIntensity > 0) ||
            (adj.vignetteEnabled && adj.vignetteExposure != 0) ||
            (adj.grainEnabled && adj.grainIntensity > 0) ||
            (adj.denoiseEnabled && (adj.denoiseLuminance > 0 || adj.denoiseColor > 0)) ||
            (adj.lutEnabled && adj.lutPath != nil)

        guard needsPerceptualStage else {
            if adj.intensity < 100 {
                let mix = CIFilter.dissolveTransition()
                mix.inputImage = input
                mix.targetImage = img
                mix.time = Float(adj.intensity / 100.0)
                if let out = mix.outputImage { img = out }
            }
            return img
        }

        // ── Stage 2: Perceptual sRGB [0, 1] Space ────────────────────────────
        let inputSRGB = input.applyingFilter("CILinearToSRGBToneCurve")
        img = img.applyingFilter("CILinearToSRGBToneCurve")

        // 3. Basic Tone (local-luminance, black-anchored perceptual kernel: Highlights, Shadows, Brightness, Contrast, Black Point, Whites)
        if adj.basicEnabled {
            let hasTone = adj.highlights != 0 || adj.shadows != 0 || adj.brightness != 0 || adj.contrast != 0 || adj.blackPoint != 0 || adj.whites != 0
            if hasTone, let kernel = Self.basicToneKernel {
                let blurredBase: CIImage
                if adj.shadows != 0 || adj.highlights != 0 {
                    let radius = Float(max(12.0, min(img.extent.width, img.extent.height) * 0.025))
                    let blur = CIFilter.gaussianBlur()
                    blur.inputImage = img.clampedToExtent()
                    blur.radius = radius
                    blurredBase = blur.outputImage?.cropped(to: img.extent) ?? img
                } else {
                    blurredBase = img
                }
                if let out = kernel.apply(
                    extent: img.extent,
                    arguments: [
                        img,
                        blurredBase,
                        Float(adj.highlights / 100.0),
                        Float(adj.shadows / 100.0),
                        Float(adj.brightness / 100.0),
                        Float(adj.contrast / 100.0),
                        Float(adj.blackPoint / 100.0),
                        Float(adj.whites / 100.0)
                    ]
                ) {
                    img = out
                }
            }

            if adj.texture > 0 {
                let usm = CIFilter.unsharpMask()
                usm.inputImage = img; usm.radius = 2.8
                usm.intensity = Float((adj.texture / 100.0) * 0.55)
                if let out = usm.outputImage { img = clamp01(out) }
            } else if adj.texture < 0 {
                let blur = CIFilter.gaussianBlur()
                blur.inputImage = img.clampedToExtent()
                blur.radius = Float((-adj.texture / 100.0) * 2.5)
                if let b = blur.outputImage?.cropped(to: img.extent) {
                    let mix = CIFilter.dissolveTransition()
                    mix.inputImage = img; mix.targetImage = b
                    mix.time = Float((-adj.texture / 100.0) * 0.45)
                    if let out = mix.outputImage { img = out }
                }
            }

            if adj.clarity > 0 {
                let usm = CIFilter.unsharpMask()
                usm.inputImage = img; usm.radius = 22.0
                usm.intensity = Float((adj.clarity / 100.0) * 0.42)
                if let out = usm.outputImage { img = clamp01(out) }
            } else if adj.clarity < 0 {
                let blur = CIFilter.gaussianBlur()
                blur.inputImage = img.clampedToExtent()
                blur.radius = Float((-adj.clarity / 100.0) * 8.0)
                if let b = blur.outputImage?.cropped(to: img.extent) {
                    let mix = CIFilter.dissolveTransition()
                    mix.inputImage = img; mix.targetImage = b
                    mix.time = Float((-adj.clarity / 100.0) * 0.35)
                    if let out = mix.outputImage { img = out }
                }
            }
        }

        // 4. Selective Clarity (real per-tonal-zone local contrast, supports ±100%)
        if adj.selectiveClarityEnabled && (adj.clarityShadows != 0 || adj.clarityMidtones != 0 || adj.clarityHighlights != 0),
           let kernel = Self.selectiveClarityKernel {
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = img.clampedToExtent()
            blur.radius = 18.0
            if let b = blur.outputImage?.cropped(to: img.extent),
               let out = kernel.apply(
                extent: img.extent,
                arguments: [
                    img,
                    b,
                    Float(adj.clarityShadows / 100.0),
                    Float(adj.clarityMidtones / 100.0),
                    Float(adj.clarityHighlights / 100.0)
                ]
               ) {
                img = out
            }
        }

        // 5. Hue & Saturation (with skin-protected Vibrance)
        if adj.hueSaturationEnabled && (adj.hue != 0 || adj.saturation != 0 || adj.vibrance != 0),
           let kernel = Self.hueSatVibranceKernel {
            if let out = kernel.apply(
                extent: img.extent,
                arguments: [
                    img,
                    Float(adj.hue / 100.0),
                    Float(adj.saturation / 100.0),
                    Float(adj.vibrance / 100.0)
                ]
            ) {
                img = out
            }
        }

        // 6. Selective Color (8-Band HSL)
        if adj.selectiveColorEnabled && !adj.selectiveColor.isIdentity, let kernel = Self.hslBandKernel {
            for band in SelectiveColorBand.allCases {
                let b = adj.selectiveColor[band]
                guard !b.isIdentity else { continue }
                if let out = kernel.apply(
                    extent: img.extent,
                    arguments: [
                        img,
                        Float(band.hueCenter),
                        Float(0.10),
                        Float((b.hue / 100.0) * 0.14),
                        Float((b.saturation / 100.0) * 0.75),
                        Float((b.luminance / 100.0) * 0.28)
                    ]
                ) {
                    img = out
                }
            }
        }

        // 7. Color Balance (Master + 3-Way Wheels)
        if adj.colorBalanceEnabled && !adj.colorBalance.isIdentity, let kernel = Self.colorBalanceKernel {
            func wheelVec(_ w: ColorWheelValue) -> CIVector {
                let rad = w.hue * .pi / 180.0
                let mag = (w.saturation / 100.0) * 0.18
                let dr = cos(rad) * mag
                let dg = cos(rad - 2.094395) * mag
                let db = cos(rad + 2.094395) * mag
                let dl = (w.luminance / 100.0) * 0.16
                return CIVector(x: dr, y: dg, z: db, w: dl)
            }
            if let out = kernel.apply(
                extent: img.extent,
                arguments: [
                    img,
                    wheelVec(adj.colorBalance.master),
                    wheelVec(adj.colorBalance.shadows),
                    wheelVec(adj.colorBalance.midtones),
                    wheelVec(adj.colorBalance.highlights)
                ]
            ) {
                img = out
            }
        }

        // 8. Levels (Master RGB pass, then independent Red/Green/Blue passes)
        if adj.levelsEnabled && !adj.levels.isIdentity, let kernel = Self.levelsKernel {
            func gammaFromMid(_ mid: Double) -> Double {
                let m = min(max(mid, 0.05), 0.95)
                return max(0.25, min(4.0, log(0.5) / log(m)))
            }
            if !adj.levels.rgb.isIdentity {
                let m = adj.levels.rgb
                let gm = gammaFromMid(m.mid)
                if let out = kernel.apply(
                    extent: img.extent,
                    arguments: [
                        img,
                        CIVector(x: m.black, y: m.black, z: m.black),
                        CIVector(x: gm, y: gm, z: gm),
                        CIVector(x: m.white, y: m.white, z: m.white)
                    ]
                ) {
                    img = out
                }
            }
            if !adj.levels.red.isIdentity || !adj.levels.green.isIdentity || !adj.levels.blue.isIdentity {
                let r = adj.levels.red, g = adj.levels.green, b = adj.levels.blue
                if let out = kernel.apply(
                    extent: img.extent,
                    arguments: [
                        img,
                        CIVector(x: r.black, y: g.black, z: b.black),
                        CIVector(x: gammaFromMid(r.mid), y: gammaFromMid(g.mid), z: gammaFromMid(b.mid)),
                        CIVector(x: r.white, y: g.white, z: b.white)
                    ]
                ) {
                    img = out
                }
            }
        }

        // 9. Curves (Master + Independent Red, Green, Blue monotone cubic spline 256×1 LUT)
        if adj.curvesEnabled && !adj.curves.isIdentity,
           let kernel = Self.curvesLutKernel,
           let lutImage = makeCurvesLUTImage(adj.curves) {
            let extent = img.extent
            if let out = kernel.apply(
                extent: extent,
                roiCallback: { index, rect in
                    index == 1 ? CGRect(x: 0, y: 0, width: 256, height: 1) : rect
                },
                arguments: [img, lutImage]
            ) {
                img = out
            }
        }

        // 10. Replace Color
        if adj.replaceColor.isEnabled && adj.replaceColor.intensity > 0, let kernel = Self.replaceColorKernel {
            if let out = kernel.apply(
                extent: img.extent,
                arguments: [
                    img,
                    Float(adj.replaceColor.fromHue),
                    Float(adj.replaceColor.toHue),
                    Float(adj.replaceColor.range / 100.0),
                    Float(adj.replaceColor.intensity / 100.0)
                ]
            ) {
                img = out
            }
        }

        // 11. Fade (Blacks up to 0.18 perceptual, Whites down to 0.82 perceptual)
        if adj.fadeEnabled && (adj.fadeBlacks > 0 || adj.fadeWhites > 0), let kernel = Self.fadeKernel {
            let lift = Float((adj.fadeBlacks / 100.0) * 0.18)
            let drop = Float((adj.fadeWhites / 100.0) * 0.18)
            if let out = kernel.apply(extent: img.extent, arguments: [img, lift, drop]) {
                img = out
            }
        }

        // 12. Black & White (Red, Green, Blue, Tone, Intensity)
        if !adj.blackAndWhite.isIdentity, let kernel = Self.bwMixerKernel {
            let bw = adj.blackAndWhite
            let wR = Float(max(0.05, 0.299 + (bw.red / 100.0) * 0.25))
            let wG = Float(max(0.05, 0.587 + (bw.green / 100.0) * 0.25))
            let wB = Float(max(0.05, 0.114 + (bw.blue / 100.0) * 0.25))
            let contrast = Float(1.0 + (bw.contrast / 100.0) * 0.55)
            if let out = kernel.apply(
                extent: img.extent,
                arguments: [img, wR, wG, wB, contrast, Float(bw.tone / 100.0), Float(bw.intensity / 100.0)]
            ) {
                img = out
            }
        }

        // 13. Color Monochrome (perceptual soft-light luminance tint)
        if adj.monochromeEnabled && adj.monochromeIntensity > 0, let kernel = Self.colorMonochromeKernel {
            let nsColor = NSColor(hue: CGFloat(adj.monochromeHue / 360.0), saturation: 0.65, brightness: 0.90, alpha: 1.0)
                .usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0.85, green: 0.68, blue: 0.42, alpha: 1.0)
            let tint = CIVector(x: nsColor.redComponent, y: nsColor.greenComponent, z: nsColor.blueComponent)
            if let out = kernel.apply(extent: img.extent, arguments: [img, tint, Float(adj.monochromeIntensity / 100.0)]) {
                img = out
            }
        }

        // 14. Channel Mixer
        if adj.channelMixerEnabled && !adj.channelMixer.isIdentity {
            let cm = adj.channelMixer
            let mat = CIFilter.colorMatrix()
            mat.inputImage = img
            mat.rVector = CIVector(x: cm.redOutR / 100.0, y: cm.redOutG / 100.0, z: cm.redOutB / 100.0, w: 0)
            mat.gVector = CIVector(x: cm.greenOutR / 100.0, y: cm.greenOutG / 100.0, z: cm.greenOutB / 100.0, w: 0)
            mat.bVector = CIVector(x: cm.blueOutR / 100.0, y: cm.blueOutG / 100.0, z: cm.blueOutB / 100.0, w: 0)
            if let out = mat.outputImage { img = clamp01(out) }
        }

        // 15. Invert Colors (perceptual sRGB 1 - c)
        if adj.invertColors, let kernel = Self.invertSRGBKernel {
            if let out = kernel.apply(extent: img.extent, arguments: [img]) {
                img = out
            }
        }

        // 16. Sharpen
        if adj.sharpenEnabled && adj.sharpenIntensity > 0 {
            let sh = CIFilter.sharpenLuminance()
            sh.inputImage = img
            sh.sharpness = Float((adj.sharpenIntensity / 100.0) * 1.15)
            sh.radius = Float(adj.sharpenRadius)
            if let out = sh.outputImage { img = clamp01(out) }
        }

        // 17. Vignette (-100 dark ... +100 inverted bright vignette, parametric shape/rotation/center/highlights)
        if adj.vignetteEnabled && adj.vignetteExposure != 0, let kernel = Self.vignetteParametricKernel {
            let extent = img.extent
            let (rx, ry) = Self.vignetteRadii(
                width: extent.width,
                height: extent.height,
                size: adj.vignetteSize,
                roundness: adj.vignetteRoundness
            )
            // Positive rotation turns clockwise on screen; CoreImage y-up flips sign.
            let rotRad = adj.vignetteRotation * .pi / 180.0
            let extentVec = CIVector(x: extent.minX, y: extent.minY, z: extent.width, w: extent.height)
            let shapeVec = CIVector(x: rx, y: ry, z: CGFloat(cos(rotRad)), w: CGFloat(sin(rotRad)))
            let effectVec = CIVector(
                x: adj.vignetteExposure / 100.0,
                y: adj.vignetteBlackPoint / 100.0,
                z: adj.vignetteSoftness / 100.0,
                w: adj.vignetteHighlights / 100.0
            )
            let centerVec = CIVector(
                x: adj.vignetteCenterX / 100.0,
                y: 1.0 - (adj.vignetteCenterY / 100.0)
            )
            if let out = kernel.apply(
                extent: extent,
                arguments: [img, extentVec, shapeVec, effectVec, centerVec]
            ) {
                img = out
            }
        }

        // 18. Grain (Size 0...200%, Intensity 0...100%, midtone-weighted)
        if adj.grainEnabled && adj.grainIntensity > 0 {
            let random = CIFilter.randomGenerator()
            if let rawNoise = random.outputImage {
                let scale = max(1.0, 0.6 + (adj.grainSize / 100.0) * 1.4)
                let monoNoise = rawNoise
                    .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                    .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.0])
                    .cropped(to: img.extent)
                if let kernel = Self.grainKernel,
                   let out = kernel.apply(extent: img.extent, arguments: [img, monoNoise, Float(adj.grainIntensity / 100.0)]) {
                    img = out
                }
            }
        }

        // 18.5. Denoise (Luminance + Color)
        if adj.denoiseEnabled && (adj.denoiseLuminance > 0 || adj.denoiseColor > 0) {
            if adj.denoiseLuminance > 0 {
                let nr = CIFilter.noiseReduction()
                nr.inputImage = img
                nr.noiseLevel = Float((adj.denoiseLuminance / 100.0) * 0.08)
                nr.sharpness = Float(max(0.15, 0.55 - (adj.denoiseLuminance / 100.0) * 0.35))
                if let out = nr.outputImage?.cropped(to: img.extent) { img = out }
            }
            if adj.denoiseColor > 0, let kernel = Self.chromaDenoiseKernel {
                let blur = CIFilter.gaussianBlur()
                blur.inputImage = img.clampedToExtent()
                blur.radius = Float(1.5 + (adj.denoiseColor / 100.0) * 4.5)
                if let bOut = blur.outputImage?.cropped(to: img.extent),
                   let out = kernel.apply(extent: img.extent, arguments: [img, bOut, Float(adj.denoiseColor / 100.0)]) {
                    img = out
                }
            }
        }

        // 18.8. 3D .cube LUT (applied in perceptual sRGB, blended by lutIntensity)
        if adj.lutEnabled, let path = adj.lutPath, let lut = CubeLUTParser.cached(path: path),
           let cube = CIFilter(name: "CIColorCubeWithColorSpace") {
            let srgbCS = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            cube.setValue(img, forKey: kCIInputImageKey)
            cube.setValue(lut.dimension, forKey: "inputCubeDimension")
            cube.setValue(lut.rgbaData, forKey: "inputCubeData")
            cube.setValue(srgbCS, forKey: "inputColorSpace")
            if let lutOut = cube.outputImage?.cropped(to: img.extent) {
                if adj.lutIntensity < 100 {
                    let mix = CIFilter.dissolveTransition()
                    mix.inputImage = img
                    mix.targetImage = lutOut
                    mix.time = Float(adj.lutIntensity / 100.0)
                    if let blended = mix.outputImage { img = blended }
                } else {
                    img = lutOut
                }
            }
        }

        // 19. Blend by overall Layer Intensity (0...100%) in perceptual sRGB
        if adj.intensity < 100 {
            let mix = CIFilter.dissolveTransition()
            mix.inputImage = inputSRGB
            mix.targetImage = img
            mix.time = Float(adj.intensity / 100.0)
            if let out = mix.outputImage { img = out }
        }

        // ── Return to Linear Working Space ───────────────────────────────────
        return img.applyingFilter("CISRGBToneCurveToLinear")
    }

    private func clamp01(_ img: CIImage) -> CIImage {
        let clamp = CIFilter.colorClamp()
        clamp.inputImage = img
        clamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        clamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
        return clamp.outputImage ?? img
    }

    private func makeCurvesLUTImage(_ curves: CurvesSettings) -> CIImage? {
        let count = 256
        let masterLUT = Self.evaluateMonotoneCurve(curves.master, samples: count)
        let redLUT = Self.evaluateMonotoneCurve(curves.red, samples: count)
        let greenLUT = Self.evaluateMonotoneCurve(curves.green, samples: count)
        let blueLUT = Self.evaluateMonotoneCurve(curves.blue, samples: count)

        func sampleLUT(_ lut: [Float], at x: Float) -> Float {
            let pos = min(max(x, 0), 1) * Float(lut.count - 1)
            let i0 = Int(pos)
            let i1 = min(i0 + 1, lut.count - 1)
            let frac = pos - Float(i0)
            return lut[i0] + (lut[i1] - lut[i0]) * frac
        }

        var bytes = [UInt8](repeating: 255, count: count * 4)
        for i in 0..<count {
            let m = masterLUT[i]
            let r = sampleLUT(redLUT, at: m)
            let g = sampleLUT(greenLUT, at: m)
            let b = sampleLUT(blueLUT, at: m)
            bytes[i * 4] = UInt8(min(max((r * 255.0).rounded(), 0), 255))
            bytes[i * 4 + 1] = UInt8(min(max((g * 255.0).rounded(), 0), 255))
            bytes[i * 4 + 2] = UInt8(min(max((b * 255.0).rounded(), 0), 255))
            bytes[i * 4 + 3] = 255
        }

        let data = Data(bytes)
        return CIImage(
            bitmapData: data,
            bytesPerRow: count * 4,
            size: CGSize(width: count, height: 1),
            format: .RGBA8,
            colorSpace: nil
        )
    }

    nonisolated static func evaluateMonotoneCurve(_ rawPoints: [CurvePoint], samples: Int = 256) -> [Float] {
        // Deduplicate very close x coordinates and sort
        let sorted = rawPoints.sorted { $0.x < $1.x }
        var pts: [CurvePoint] = []
        for p in sorted {
            let clamped = CurvePoint(x: min(max(p.x, 0), 1), y: min(max(p.y, 0), 1))
            if let last = pts.last, abs(clamped.x - last.x) < 0.0005 {
                pts[pts.count - 1] = clamped
            } else {
                pts.append(clamped)
            }
        }
        guard pts.count >= 2 else {
            return (0..<samples).map { Float($0) / Float(max(samples - 1, 1)) }
        }

        let n = pts.count
        var secants = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            let dx = pts[i + 1].x - pts[i].x
            secants[i] = dx > 0.00001 ? (pts[i + 1].y - pts[i].y) / dx : 0
        }

        // Fritsch-Carlson monotone cubic tangents
        var tangents = [Double](repeating: 0, count: n)
        tangents[0] = secants[0]
        tangents[n - 1] = secants[n - 2]
        if n > 2 {
            for i in 1..<(n - 1) {
                if secants[i - 1] * secants[i] <= 0 {
                    tangents[i] = 0
                } else {
                    tangents[i] = (secants[i - 1] + secants[i]) * 0.5
                }
            }
            for i in 0..<(n - 1) {
                let d = secants[i]
                if abs(d) < 1e-8 {
                    tangents[i] = 0
                    tangents[i + 1] = 0
                } else {
                    let a = tangents[i] / d
                    let b = tangents[i + 1] / d
                    let h = hypot(a, b)
                    if h > 3.0 {
                        let tau = 3.0 / h
                        tangents[i] = tau * a * d
                        tangents[i + 1] = tau * b * d
                    }
                }
            }
        }

        return (0..<samples).map { idx in
            let x = Double(idx) / Double(max(samples - 1, 1))
            if x <= pts[0].x { return Float(pts[0].y) }
            if x >= pts[n - 1].x { return Float(pts[n - 1].y) }
            var seg = 0
            for i in 0..<(n - 1) {
                if x >= pts[i].x && x <= pts[i + 1].x {
                    seg = i
                    break
                }
            }
            let h = pts[seg + 1].x - pts[seg].x
            if h < 1e-6 { return Float(pts[seg].y) }
            let t = (x - pts[seg].x) / h
            let t2 = t * t
            let t3 = t2 * t
            let h00 = 2 * t3 - 3 * t2 + 1
            let h10 = t3 - 2 * t2 + t
            let h01 = -2 * t3 + 3 * t2
            let h11 = t3 - t2
            let y = h00 * pts[seg].y + h10 * h * tangents[seg] + h01 * pts[seg + 1].y + h11 * h * tangents[seg + 1]
            return Float(min(max(y, 0.0), 1.0))
        }
    }

    private func applyGeometry(_ recipe: PhotoEditRecipe, to input: CIImage, skipCropRect: Bool = false) -> CIImage {
        var img = input
        let turns = ((recipe.rotationQuarterTurns % 4) + 4) % 4
        if turns > 0 {
            let angle = -CGFloat(turns) * (.pi / 2.0)
            img = img.transformed(by: CGAffineTransform(rotationAngle: angle))
            img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        }
        if recipe.flipHorizontal || recipe.flipVertical {
            let sx: CGFloat = recipe.flipHorizontal ? -1 : 1
            let sy: CGFloat = recipe.flipVertical ? -1 : 1
            img = img.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        }
        if abs(recipe.lensDistortion) > 0.2, let kernel = Self.manualLensDistortionKernel {
            let ext = img.extent
            let k = Float((recipe.lensDistortion / 100.0) * 0.22)
            // Auto-zoom slightly for barrel/pincushion so corners never pull in empty pixels
            let zoom: Float = k > 0 ? (1.0 / (1.0 + k)) : (1.0 / max(1.0 + k * 0.35, 0.5))
            let extVec = CIVector(x: ext.minX, y: ext.minY, z: ext.width, w: ext.height)
            if let out = kernel.apply(
                extent: ext,
                roiCallback: { _, _ in ext },
                arguments: [img.clampedToExtent(), extVec, k, zoom]
            )?.cropped(to: ext) {
                img = out
            }
        }
        if abs(recipe.perspectiveVertical) > 0.2 || abs(recipe.perspectiveHorizontal) > 0.2 {
            let ext = img.extent
            let dx = (recipe.perspectiveVertical / 100.0) * ext.width * 0.14
            let dy = (recipe.perspectiveHorizontal / 100.0) * ext.height * 0.14
            let p = CIFilter.perspectiveTransform()
            p.inputImage = img
            p.topLeft     = CGPoint(x: ext.minX - dx, y: ext.maxY - dy)
            p.topRight    = CGPoint(x: ext.maxX + dx, y: ext.maxY + dy)
            p.bottomLeft  = CGPoint(x: ext.minX + dx, y: ext.minY + dy)
            p.bottomRight = CGPoint(x: ext.maxX - dx, y: ext.minY - dy)
            if let out = p.outputImage?.cropped(to: ext) { img = out }
        }
        if abs(recipe.straightenAngle) > 0.01 {
            let ext = img.extent
            let rad = CGFloat(recipe.straightenAngle) * (.pi / 180.0)
            let absCos = abs(cos(rad))
            let absSin = abs(sin(rad))
            let scaleX = (ext.width * absCos + ext.height * absSin) / max(ext.width, 1)
            let scaleY = (ext.height * absCos + ext.width * absSin) / max(ext.height, 1)
            let scale = max(scaleX, scaleY)
            var t = CGAffineTransform(translationX: -ext.midX, y: -ext.midY)
            t = t.concatenating(CGAffineTransform(rotationAngle: -rad))
            t = t.concatenating(CGAffineTransform(scaleX: scale, y: scale))
            t = t.concatenating(CGAffineTransform(translationX: ext.midX, y: ext.midY))
            img = img.transformed(by: t).cropped(to: ext)
        }
        if !skipCropRect && !recipe.cropRect.isFull {
            let ext = img.extent
            let r = recipe.cropRect
            let cropCGRect = CGRect(
                x: ext.minX + r.x * ext.width,
                y: ext.minY + (1.0 - r.y - r.height) * ext.height,
                width: max(1, r.width * ext.width),
                height: max(1, r.height * ext.height)
            ).intersection(ext)
            if !cropCGRect.isEmpty {
                img = img.cropped(to: cropCGRect)
                img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
            }
        }
        return img
    }

    // MARK: - Selective Mask Generation

    private func resolveMasks(
        for image: CIImage,
        sourceURL: URL?,
        layers: [SelectiveMaskLayer],
        cacheKeyPrefix: String,
        personRegions: [String: [CGRect]] = [:]
    ) -> [UUID: CIImage] {
        var result: [UUID: CIImage] = [:]
        for layer in layers where layer.isEnabled && !layer.adjustments.isIdentity && layer.opacity > 0 {
            if let matte = buildFinalMatte(for: image, sourceURL: sourceURL, layer: layer, cacheKeyPrefix: cacheKeyPrefix, personRegions: personRegions) {
                result[layer.id] = matte
            }
        }
        return result
    }

    private func buildFinalMatte(
        for image: CIImage,
        sourceURL: URL?,
        layer: SelectiveMaskLayer,
        cacheKeyPrefix: String,
        personRegions: [String: [CGRect]] = [:]
    ) -> CIImage? {
        let extent = image.extent
        guard var matte = generateMask(for: image, sourceURL: sourceURL, layer: layer, cacheKeyPrefix: cacheKeyPrefix, personRegions: personRegions) else {
            return nil
        }

        // Fold composite sub-masks sequentially (Add / Subtract / Intersect)
        for sub in layer.subMasks {
            let subLayer = SelectiveMaskLayer(
                name: sub.kind.shortName,
                kind: sub.kind,
                inverted: sub.inverted,
                feather: layer.feather,
                startPoint: sub.startPoint,
                endPoint: sub.endPoint,
                center: sub.center,
                radiusX: sub.radiusX,
                radiusY: sub.radiusY,
                targetHue: sub.targetHue,
                colorRangeSoftness: sub.colorRangeSoftness,
                luminanceMin: sub.luminanceMin,
                luminanceMax: sub.luminanceMax,
                brushStrokes: sub.brushStrokes,
                targetPersonName: sub.targetPersonName,
                objectPoints: sub.objectPoints
            )
            guard var subMatte = generateMask(for: image, sourceURL: sourceURL, layer: subLayer, cacheKeyPrefix: cacheKeyPrefix, personRegions: personRegions) else {
                continue
            }
            if sub.inverted {
                let inv = CIFilter.colorInvert()
                inv.inputImage = subMatte
                if let out = inv.outputImage { subMatte = out }
            }
            let modeVal: Float
            switch sub.operation {
            case .add:       modeVal = 0
            case .subtract:  modeVal = 1
            case .intersect: modeVal = 2
            }
            if let kernel = Self.maskCombineKernel,
               let combined = kernel.apply(extent: extent, arguments: [matte, subMatte, modeVal]) {
                matte = combined
            }
        }

        if layer.inverted {
            let inv = CIFilter.colorInvert()
            inv.inputImage = matte
            if let out = inv.outputImage { matte = out }
        }
        let blurRadius = (layer.feather / 100.0) * min(extent.width, extent.height) * 0.035
        if blurRadius > 0.5 && layer.kind != .linearGradient && layer.kind != .radialGradient && layer.kind != .adjustments {
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = matte.clampedToExtent()
            blur.radius = Float(blurRadius)
            if let out = blur.outputImage?.cropped(to: extent) { matte = out }
        }
        return matte.cropped(to: extent)
    }

    private func generateMask(
        for image: CIImage,
        sourceURL: URL?,
        layer: SelectiveMaskLayer,
        cacheKeyPrefix: String,
        personRegions: [String: [CGRect]] = [:]
    ) -> CIImage? {
        let extent = image.extent
        switch layer.kind {
        case .adjustments:
            return CIImage(color: .white).cropped(to: extent)

        case .brush:
            return rasterizeBrushStrokes(layer.brushStrokes, extent: extent)

        case .linearGradient:
            let p0 = CGPoint(x: extent.minX + layer.startPoint.x * extent.width,
                             y: extent.minY + (1.0 - layer.startPoint.y) * extent.height)
            let p1 = CGPoint(x: extent.minX + layer.endPoint.x * extent.width,
                             y: extent.minY + (1.0 - layer.endPoint.y) * extent.height)
            let g = CIFilter.linearGradient()
            g.point0 = p0; g.point1 = p1
            g.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1)
            g.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 1)
            return g.outputImage?.cropped(to: extent)

        case .radialGradient:
            let c = CGPoint(x: extent.minX + layer.center.x * extent.width,
                            y: extent.minY + (1.0 - layer.center.y) * extent.height)
            let rx = max(10, layer.radiusX * extent.width)
            let ry = max(10, layer.radiusY * extent.height)
            let featherFrac = max(0.05, layer.feather / 100.0)
            let g = CIFilter.radialGradient()
            g.center = .zero
            g.radius0 = Float(1.0 - featherFrac * 0.75)
            g.radius1 = 1.0
            g.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1)
            g.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 1)
            guard let raw = g.outputImage else { return nil }
            let transform = CGAffineTransform(translationX: c.x, y: c.y).scaledBy(x: rx, y: ry)
            return raw.transformed(by: transform).cropped(to: extent)

        case .colorRange:
            guard let kernel = Self.colorRangeKernel else { return nil }
            let srgb = image.applyingFilter("CILinearToSRGBToneCurve")
            return kernel.apply(extent: extent, arguments: [srgb, Float(layer.targetHue), Float(layer.colorRangeSoftness / 100.0)])

        case .luminanceRange:
            guard let kernel = Self.luminanceRangeKernel else { return nil }
            let srgb = image.applyingFilter("CILinearToSRGBToneCurve")
            return kernel.apply(extent: extent, arguments: [srgb, Float(layer.luminanceMin), Float(layer.luminanceMax), Float(max(0.02, layer.feather / 100.0 * 0.3))])

        case .sky:
            let cacheKey = sourceURL.map { "\(cacheKeyPrefix)|sky|\($0.standardizedFileURL.path)" }
            if let key = cacheKey, let hit = visionMaskCache[key] { return hit }
            let srgb = image.applyingFilter("CILinearToSRGBToneCurve")
            guard let kernel = Self.skyHeuristicKernel,
                  var sky = kernel.apply(extent: extent, arguments: [srgb, Float(extent.height)]) else {
                return nil
            }
            if let fg = generateForegroundMask(for: image, extent: extent) {
                let invFG = CIFilter.colorInvert(); invFG.inputImage = fg
                if let bg = invFG.outputImage {
                    let mult = CIFilter.multiplyCompositing()
                    mult.inputImage = sky; mult.backgroundImage = bg
                    if let combined = mult.outputImage?.cropped(to: extent) { sky = combined }
                }
            }
            if let key = cacheKey { storeVisionMask(sky, forKey: key) }
            return sky

        case .subject, .background:
            let cacheKey = sourceURL.map { "\(cacheKeyPrefix)|subject|\($0.standardizedFileURL.path)" }
            var fg: CIImage?
            if let key = cacheKey, let hit = visionMaskCache[key] {
                fg = hit
            } else if let generated = generateForegroundMask(for: image, extent: extent) {
                if let key = cacheKey { storeVisionMask(generated, forKey: key) }
                fg = generated
            }
            guard let subject = fg else { return nil }
            if layer.kind == .background {
                let inv = CIFilter.colorInvert(); inv.inputImage = subject
                return inv.outputImage?.cropped(to: extent)
            }
            return subject

        case .peopleAll:
            let cacheKey = sourceURL.map { "\(cacheKeyPrefix)|people|\($0.standardizedFileURL.path)" }
            if let key = cacheKey, let hit = visionMaskCache[key] { return hit }
            guard let mask = generatePersonMask(for: image, extent: extent) else { return nil }
            if let key = cacheKey { storeVisionMask(mask, forKey: key) }
            return mask

        case .peopleFaces:
            let cacheKey = sourceURL.map { "\(cacheKeyPrefix)|faces|\($0.standardizedFileURL.path)" }
            if let key = cacheKey, let hit = visionMaskCache[key] { return hit }
            guard let mask = generateFacesMask(for: image, extent: extent) else { return nil }
            if let key = cacheKey { storeVisionMask(mask, forKey: key) }
            return mask

        case .peoplePerson:
            let targetName = layer.targetPersonName ?? ""
            guard let personSeg = generatePersonMask(for: image, extent: extent) else {
                return generateFacesMask(for: image, extent: extent)
            }
            guard let boxes = personRegions[targetName], !boxes.isEmpty else {
                return personSeg
            }
            let ovalMask = rasterizeExpandedPersonRegions(boxes, extent: extent)
            let mult = CIFilter.multiplyCompositing()
            mult.inputImage = personSeg
            mult.backgroundImage = ovalMask
            return mult.outputImage?.cropped(to: extent) ?? personSeg

        case .objectSelect:
            return generateObjectSelectMask(for: image, extent: extent, points: layer.objectPoints)
        }
    }

    private func rasterizeExpandedPersonRegions(_ regions: [CGRect], extent: CGRect) -> CIImage {
        let w = max(1, Int(extent.width))
        let h = max(1, Int(extent.height))
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return CIImage(color: .white).cropped(to: extent)
        }
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(gray: 1, alpha: 1)
        for box in regions {
            // Expect top-left normalized face boxes; expand down to cover shoulders/torso.
            let cx = box.midX * CGFloat(w)
            let cy = (1.0 - (box.midY + box.height * 0.9)) * CGFloat(h)
            let rx = max(CGFloat(w) * 0.14, box.width * CGFloat(w) * 2.1)
            let ry = max(CGFloat(h) * 0.28, box.height * CGFloat(h) * 3.4)
            ctx.fillEllipse(in: CGRect(x: cx - rx * 0.5, y: cy - ry * 0.5, width: rx, height: ry))
        }
        guard let cg = ctx.makeImage() else { return CIImage(color: .white).cropped(to: extent) }
        return CIImage(cgImage: cg)
    }

    private func generateObjectSelectMask(for image: CIImage, extent: CGRect, points: [NormalizedPoint]) -> CIImage? {
        guard !points.isEmpty else {
            return CIImage(color: .black).cropped(to: extent)
        }
        if let cg = ciContext.createCGImage(image, from: extent) {
            if #available(macOS 14.0, *) {
                let req = VNGenerateForegroundInstanceMaskRequest()
                let handler = VNImageRequestHandler(cgImage: cg, options: [:])
                if (try? handler.perform([req])) != nil,
                   let obs = req.results?.first,
                   !obs.allInstances.isEmpty {
                    let instanceMap = obs.instanceMask
                    let mapW = CVPixelBufferGetWidth(instanceMap)
                    let mapH = CVPixelBufferGetHeight(instanceMap)
                    CVPixelBufferLockBaseAddress(instanceMap, .readOnly)
                    var selected = IndexSet()
                    if let baseAddr = CVPixelBufferGetBaseAddress(instanceMap) {
                        let bpr = CVPixelBufferGetBytesPerRow(instanceMap)
                        for pt in points {
                            let ix = min(max(Int(pt.x * Double(mapW)), 0), mapW - 1)
                            // Pixel buffer row 0 is top-left on Vision instance masks
                            let iy = min(max(Int(pt.y * Double(mapH)), 0), mapH - 1)
                            let label = baseAddr.advanced(by: iy * bpr).assumingMemoryBound(to: UInt8.self)[ix]
                            if label > 0 { selected.insert(Int(label)) }
                        }
                    }
                    CVPixelBufferUnlockBaseAddress(instanceMap, .readOnly)
                    if !selected.isEmpty,
                       let buf = try? obs.generateScaledMaskForImage(forInstances: selected, from: handler) {
                        let ci = CIImage(cvPixelBuffer: buf)
                        let sx = extent.width / max(ci.extent.width, 1)
                        let sy = extent.height / max(ci.extent.height, 1)
                        return ci.transformed(by: CGAffineTransform(scaleX: sx, y: sy)).cropped(to: extent)
                    }
                }
            }
        }

        // Color-similarity fallback around clicked seed point(s)
        guard let seedKernel = Self.colorSimilaritySeedKernel else { return nil }
        let srgb = image.applyingFilter("CILinearToSRGBToneCurve")
        let first = points[0]
        let pxX = extent.minX + first.x * extent.width
        let pxY = extent.minY + (1.0 - first.y) * extent.height
        let rect = CGRect(x: pxX - 3, y: pxY - 3, width: 6, height: 6).intersection(extent)
        var px = [UInt8](repeating: 0, count: 4)
        let avg = srgb.cropped(to: rect).applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: rect)])
        ciContext.render(avg, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: outputColorSpace)
        let seedVec = CIVector(x: CGFloat(px[0]) / 255.0, y: CGFloat(px[1]) / 255.0, z: CGFloat(px[2]) / 255.0)
        return seedKernel.apply(extent: extent, arguments: [srgb, seedVec, Float(0.26)])
    }

    private func rasterizeBrushStrokes(_ strokes: [BrushStroke], extent: CGRect) -> CIImage {
        let w = max(1, Int(extent.width))
        let h = max(1, Int(extent.height))
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return CIImage(color: .black).cropped(to: extent)
        }
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let minDim = CGFloat(min(w, h))
        for stroke in strokes {
            let r = max(4, CGFloat(stroke.radius) * minDim)
            let val: CGFloat = stroke.isErase ? 0.0 : 1.0
            let innerFrac = max(0.0, 1.0 - CGFloat(stroke.softness) * 0.85)
            let colors = [
                CGColor(gray: val, alpha: 1.0),
                CGColor(gray: val, alpha: 0.0)
            ] as CFArray
            let locations: [CGFloat] = [innerFrac, 1.0]
            guard let grad = CGGradient(colorsSpace: cs, colors: colors, locations: locations) else { continue }
            let spacing = max(0.002, stroke.radius * 0.22)
            let smoothPoints = Self.interpolatedBrushPoints(from: stroke.points, spacing: spacing)
            for pt in smoothPoints {
                let cx = CGFloat(pt.x) * CGFloat(w)
                // CoreGraphics context y=0 is bottom, normalized points use top-left y=0
                let cy = (1.0 - CGFloat(pt.y)) * CGFloat(h)
                ctx.drawRadialGradient(
                    grad,
                    startCenter: CGPoint(x: cx, y: cy),
                    startRadius: 0,
                    endCenter: CGPoint(x: cx, y: cy),
                    endRadius: r,
                    options: []
                )
            }
        }
        guard let cg = ctx.makeImage() else {
            return CIImage(color: .black).cropped(to: extent)
        }
        return CIImage(cgImage: cg)
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
            .cropped(to: extent)
    }

    private func storeVisionMask(_ mask: CIImage, forKey key: String) {
        visionMaskCache[key] = mask
        visionMaskOrder.append(key)
        while visionMaskOrder.count > maxCachedMasks {
            let evicted = visionMaskOrder.removeFirst()
            visionMaskCache.removeValue(forKey: evicted)
        }
    }

    private func generateForegroundMask(for image: CIImage, extent: CGRect) -> CIImage? {
        guard let cg = ciContext.createCGImage(image, from: extent) else { return nil }
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do {
            try handler.perform([request])
            guard let obs = request.results?.first, !obs.allInstances.isEmpty else { return nil }
            let buffer = try obs.generateScaledMaskForImage(forInstances: obs.allInstances, from: handler)
            return CIImage(cvPixelBuffer: buffer).resized(to: extent)
        } catch {
            return nil
        }
    }

    private func generatePersonMask(for image: CIImage, extent: CGRect) -> CIImage? {
        guard let cg = ciContext.createCGImage(image, from: extent) else { return nil }
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do {
            try handler.perform([request])
            guard let buffer = request.results?.first?.pixelBuffer else { return nil }
            return CIImage(cvPixelBuffer: buffer).resized(to: extent)
        } catch {
            return nil
        }
    }

    private func generateFacesMask(for image: CIImage, extent: CGRect) -> CIImage? {
        guard let cg = ciContext.createCGImage(image, from: extent) else { return nil }
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do {
            try handler.perform([request])
            guard let faces = request.results, !faces.isEmpty else { return nil }
            var composite = CIImage(color: .black).cropped(to: extent)
            for face in faces {
                let b = face.boundingBox
                let cx = extent.minX + b.midX * extent.width
                let cy = extent.minY + b.midY * extent.height
                let rx = max(12, b.width * extent.width * 0.68)
                let ry = max(12, b.height * extent.height * 0.78)
                let g = CIFilter.radialGradient()
                g.center = .zero; g.radius0 = 0.45; g.radius1 = 1.0
                g.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1)
                g.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 1)
                if let oval = g.outputImage?.transformed(by: CGAffineTransform(translationX: cx, y: cy).scaledBy(x: rx, y: ry)).cropped(to: extent) {
                    let maxBlend = CIFilter.maximumCompositing()
                    maxBlend.inputImage = oval; maxBlend.backgroundImage = composite
                    if let out = maxBlend.outputImage { composite = out }
                }
            }
            return composite
        } catch {
            return nil
        }
    }

    // MARK: - Auto Enhance Analyzer

    private func computeAutoEnhance(from image: CIImage, baseRecipe: PhotoEditRecipe, card: AutoEnhanceCardKind) -> PhotoEditRecipe {
        var recipe = baseRecipe
        let extent = image.extent
        let targetDim: CGFloat = 128
        let scale = min(targetDim / max(extent.width, 1), targetDim / max(extent.height, 1))
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let sExt = small.extent.integral
        let w = Int(sExt.width), h = Int(sExt.height)
        guard w > 0, h > 0 else { return recipe }

        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        ciContext.render(small, toBitmap: &pixels, rowBytes: w * 4, bounds: sExt, format: .RGBA8, colorSpace: outputColorSpace)

        var lumas: [Double] = []
        lumas.reserveCapacity(w * h)
        var sumR = 0.0, sumG = 0.0, sumB = 0.0, sumSat = 0.0
        let count = w * h

        for i in 0..<count {
            let r = Double(pixels[i * 4]) / 255.0
            let g = Double(pixels[i * 4 + 1]) / 255.0
            let b = Double(pixels[i * 4 + 2]) / 255.0
            lumas.append(0.2126 * r + 0.7152 * g + 0.0722 * b)
            sumR += r; sumG += g; sumB += b
            let cmax = max(r, max(g, b)), cmin = min(r, min(g, b))
            if cmax > 0.01 { sumSat += (cmax - cmin) / cmax }
        }

        lumas.sort()
        let p05 = lumas[min(count - 1, Int(Double(count) * 0.05))]
        let p50 = lumas[min(count - 1, Int(Double(count) * 0.50))]
        let p95 = lumas[min(count - 1, Int(Double(count) * 0.95))]
        let meanR = sumR / Double(count), meanG = sumG / Double(count), meanB = sumB / Double(count)
        let meanSat = sumSat / Double(count)

        if card == .basic || card == .full {
            recipe.base.basicEnabled = true
            recipe.base.exposure = min(max((0.46 - p50) * 145.0, -65), 85).rounded()
            recipe.base.highlights = p95 > 0.84 ? (-min((p95 - 0.82) * 190.0, 52)).rounded() : 0
            recipe.base.shadows = p05 < 0.14 ? (min((0.16 - p05) * 210.0, 48)).rounded() : 0
            let spread = p95 - p05
            recipe.base.contrast = spread < 0.65 ? (min((0.72 - spread) * 55.0, 26)).rounded() : 8
            if card == .full {
                recipe.base.clarity = 10
                recipe.base.sharpenEnabled = true
                recipe.base.sharpenIntensity = 12
                recipe.appliedPresetName = "Auto Enhance"
            }
        }

        if card == .whiteBalance || card == .full {
            let avg = (meanR + meanG + meanB) / 3.0
            if avg > 0.05 {
                recipe.base.whiteBalanceEnabled = true
                let warmCast = (meanR - meanB) / avg
                recipe.base.temperature = min(max(-warmCast * 28.0, -18), 18).rounded()
                let greenCast = (meanG - (meanR + meanB) * 0.5) / avg
                recipe.base.tint = min(max(greenCast * 24.0, -12), 12).rounded()
            }
        }

        if card == .hueSaturation || card == .full {
            recipe.base.hueSaturationEnabled = true
            recipe.base.vibrance = meanSat < 0.45 ? (min((0.48 - meanSat) * 65.0, 24)).rounded() : 6
        }

        recipe.clampAll()
        return recipe
    }
}

private extension CIImage {
    func resized(to targetExtent: CGRect) -> CIImage {
        guard extent.width > 0, extent.height > 0 else { return self }
        let sx = targetExtent.width / extent.width
        let sy = targetExtent.height / extent.height
        return transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .transformed(by: CGAffineTransform(translationX: targetExtent.minX, y: targetExtent.minY))
            .cropped(to: targetExtent)
    }
}

enum PhotoEditRenderError: LocalizedError {
    case unreadableSource(String)
    case renderFailed(String)
    case exportWriteFailed(String)

    var errorDescription: String? {
        switch self {
        case .unreadableSource(let name): return "Could not decode image \(name) for editing/export."
        case .renderFailed(let name): return "Failed to render edits for \(name)."
        case .exportWriteFailed(let name): return "Failed to write exported JPEG \(name)."
        }
    }
}
