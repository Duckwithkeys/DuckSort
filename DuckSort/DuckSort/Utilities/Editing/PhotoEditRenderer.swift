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

    // MARK: - Custom CoreImage Kernels

    private static let filmicExposureKernel: CIColorKernel? = {
        let source = """
        kernel vec4 filmicExposure(__sample s, float gain, float shoulder) {
            vec3 c = max(s.rgb, vec3(0.0)) * gain;
            if (shoulder > 0.0) {
                float knee = 0.35;
                float headroom = 0.65;
                vec3 over = max(c - vec3(knee), vec3(0.0));
                vec3 rollScale = vec3(headroom * (1.0 + shoulder * 0.45));
                vec3 compressed = vec3(knee) + headroom * (over / (over + rollScale));
                vec3 t = smoothstep(vec3(knee * 0.5), vec3(knee * 1.4), c);
                c = mix(c, compressed, t);
            }
            return vec4(c, s.a);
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

    private static let vignetteBlendKernel: CIColorKernel? = {
        let source = """
        kernel vec4 vignetteEffect(__sample s, __sample maskSample, float strength, float blackPoint) {
            float m = clamp(maskSample.r, 0.0, 1.0);
            vec3 c = max(s.rgb, vec3(0.0));
            if (strength < 0.0) {
                float factor = 1.0 + strength * 0.78 * m;
                factor = max(factor, 0.08 + blackPoint * 0.12);
                c *= factor;
            } else if (strength > 0.0) {
                float lift = strength * 0.85 * m;
                c = c + (vec3(1.0) - min(c, vec3(1.0))) * (lift * 0.78);
            }
            return vec4(c, s.a);
        }
        """
        return CIColorKernel(source: source)
    }()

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

    private static let grainKernel: CIColorKernel? = {
        let source = """
        kernel vec4 applyGrain(__sample s, __sample noise, float amount) {
            float g = (noise.r - 0.5) * amount * 0.22;
            vec3 c = clamp(s.rgb + vec3(g), 0.0, 1.0);
            return vec4(c, s.a);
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
        maxDimension: CGFloat = 1800
    ) -> CGImage? {
        let clamped = recipe.clamped()
        guard let base = cachedBaseImage(for: sourceURL, maxDimension: maxDimension, hdrEnabled: clamped.hdrEnabled) else {
            return nil
        }
        let masks = resolveMasks(for: base, sourceURL: sourceURL, layers: clamped.masks, cacheKeyPrefix: "prev-\(Int(maxDimension))")
        let output = apply(clamped, to: base, masks: masks)
        let extent = output.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }
        return ciContext.createCGImage(output, from: extent, format: .RGBA8, colorSpace: outputColorSpace)
    }

    func renderCGImage(
        from input: CIImage,
        recipe: PhotoEditRecipe,
        sourceURL: URL? = nil
    ) -> CGImage? {
        let clamped = recipe.clamped()
        let masks = resolveMasks(for: input, sourceURL: sourceURL, layers: clamped.masks, cacheKeyPrefix: "direct")
        let output = apply(clamped, to: input, masks: masks)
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
        guard let base = cachedBaseImage(for: sourceURL, maxDimension: maxDimension, hdrEnabled: recipe.hdrEnabled) else {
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
            let m = max(arr.max() ?? 1, 1)
            return arr.map { $0 / m }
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
        let clamped = recipe.clamped()
        guard let base = loadSourceImage(url: sourceURL, maxDimension: nil, hdrEnabled: clamped.hdrEnabled) else {
            throw PhotoEditRenderError.unreadableSource(sourceURL.lastPathComponent)
        }
        let masks = resolveMasks(for: base, sourceURL: sourceURL, layers: clamped.masks, cacheKeyPrefix: "export")
        let output = apply(clamped, to: base, masks: masks)
        let extent = output.extent.integral
        guard extent.width > 0, extent.height > 0,
              let cgImage = ciContext.createCGImage(output, from: extent, format: .RGBA8, colorSpace: outputColorSpace) else {
            throw PhotoEditRenderError.renderFailed(sourceURL.lastPathComponent)
        }

        var properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: min(max(quality, 0.1), 1.0),
            kCGImagePropertyOrientation: 1
        ]
        if let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
           let srcProps = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            for (k, v) in srcProps where k != kCGImagePropertyOrientation && k != kCGImagePropertyPixelWidth && k != kCGImagePropertyPixelHeight {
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
            UTType.jpeg.identifier as CFString,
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
        let tint = EditSliderRange.clamp((((r + b) * 0.5 - g) / mean) * 110.0, to: EditSliderRange.bipolar).rounded()
        return (temp, tint)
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
    }

    // MARK: - Source Decoding

    private func cachedBaseImage(for url: URL, maxDimension: CGFloat, hdrEnabled: Bool) -> CIImage? {
        let key = "\(url.standardizedFileURL.path)|\(Int(maxDimension))|\(hdrEnabled ? 1 : 0)"
        if let hit = previewBaseCache[key] { return hit }
        guard let loaded = loadSourceImage(url: url, maxDimension: maxDimension, hdrEnabled: hdrEnabled) else {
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

    private func loadSourceImage(url: URL, maxDimension: CGFloat?, hdrEnabled: Bool) -> CIImage? {
        let ext = url.pathExtension.lowercased()
        if FileExtension.rawOnlyExtensions.contains(ext),
           let rawFilter = CIRAWFilter(imageURL: url) {
            rawFilter.isGamutMappingEnabled = true
            rawFilter.colorNoiseReductionAmount = 0.25
            rawFilter.extendedDynamicRangeAmount = hdrEnabled ? 1.0 : 0.0
            let native = rawFilter.nativeSize
            if let maxDim = maxDimension, native.width > 0, native.height > 0 {
                let longest = max(native.width, native.height)
                if longest > maxDim {
                    rawFilter.scaleFactor = Float(maxDim / longest)
                }
            }
            if let output = rawFilter.outputImage { return output }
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
        masks: [UUID: CIImage]
    ) -> CIImage {
        var img = applyAdjustmentSet(recipe.base, to: input)

        for layer in recipe.masks where layer.isEnabled && !layer.adjustments.isIdentity && layer.opacity > 0 {
            let adjusted = applyAdjustmentSet(layer.adjustments, to: img)
            if layer.kind == .adjustments && !layer.inverted && layer.opacity >= 100 {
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

        img = applyGeometry(recipe, to: img)
        return img
    }

    func applyAdjustmentSet(_ adj: AdjustmentSet, to input: CIImage) -> CIImage {
        guard !adj.isIdentity else { return input }
        var img = input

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

        // 2. Basic (Filmic Exposure ±200%, Highlights/Shadows, Brightness/Contrast, Black Point/Whites, Texture, Clarity)
        if adj.basicEnabled {
            if adj.exposure != 0 {
                let ev = (adj.exposure / 100.0) * 1.45
                let gain = Float(pow(2.0, ev))
                let shoulder: Float = adj.exposure > 0 ? Float((adj.exposure / 200.0) * 1.35) : 0.0
                if let kernel = Self.filmicExposureKernel,
                   let out = kernel.apply(extent: img.extent, arguments: [img, gain, shoulder]) {
                    img = out
                }
            }
            if adj.highlights != 0 || adj.shadows != 0 {
                let hs = CIFilter.highlightShadowAdjust()
                hs.inputImage = img
                hs.highlightAmount = Float(min(max(1.0 + (adj.highlights / 100.0) * 0.65, 0.2), 1.35))
                hs.shadowAmount = Float((adj.shadows / 100.0) * 0.85)
                hs.radius = 8.0
                if let out = hs.outputImage { img = out }
            }
            if adj.brightness != 0 || adj.contrast != 0 {
                let cc = CIFilter.colorControls()
                cc.inputImage = img
                cc.brightness = Float((adj.brightness / 100.0) * 0.24)
                cc.contrast = Float(1.0 + (adj.contrast / 100.0) * 0.42)
                cc.saturation = 1.0
                if let out = cc.outputImage { img = out }
            }
            if adj.whites != 0 || adj.blackPoint != 0 {
                let tc = CIFilter.toneCurve()
                tc.inputImage = img
                let bp = (adj.blackPoint / 100.0) * 0.08
                let w = (adj.whites / 100.0) * 0.10
                tc.point0 = CGPoint(x: 0.0, y: min(max(bp * 0.55, 0.0), 0.22))
                tc.point1 = CGPoint(x: 0.25, y: min(max(0.25 + bp * 0.45, 0.05), 0.45))
                tc.point2 = CGPoint(x: 0.50, y: 0.50)
                tc.point3 = CGPoint(x: 0.75, y: min(max(0.75 + w * 0.45, 0.55), 0.95))
                tc.point4 = CGPoint(x: 1.0, y: min(max(1.0 + w * 0.55, 0.82), 1.0))
                if let out = tc.outputImage { img = out }
            }
            if adj.texture > 0 {
                let usm = CIFilter.unsharpMask()
                usm.inputImage = img; usm.radius = 2.8
                usm.intensity = Float((adj.texture / 100.0) * 0.55)
                if let out = usm.outputImage { img = out }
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
                if let out = usm.outputImage { img = out }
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

        // 3. Selective Clarity
        if adj.selectiveClarityEnabled {
            let combined = (adj.clarityShadows + adj.clarityMidtones + adj.clarityHighlights) / 3.0
            if combined > 0 {
                let usm = CIFilter.unsharpMask()
                usm.inputImage = img; usm.radius = 18.0
                usm.intensity = Float((combined / 100.0) * 0.35)
                if let out = usm.outputImage { img = out }
            }
        }

        // 4. Hue & Saturation
        if adj.hueSaturationEnabled {
            if adj.saturation != 0 {
                let cc = CIFilter.colorControls()
                cc.inputImage = img; cc.brightness = 0; cc.contrast = 1.0
                cc.saturation = Float(max(0.0, 1.0 + (adj.saturation / 100.0) * 0.85))
                if let out = cc.outputImage { img = out }
            }
            if adj.vibrance != 0 {
                let vib = CIFilter.vibrance()
                vib.inputImage = img
                vib.amount = Float((adj.vibrance / 100.0) * 0.85)
                if let out = vib.outputImage { img = out }
            }
            if adj.hue != 0 {
                let hue = CIFilter.hueAdjust()
                hue.inputImage = img
                hue.angle = Float((adj.hue / 100.0) * (.pi * 0.5))
                if let out = hue.outputImage { img = out }
            }
        }

        // 5. Selective Color (8-Band HSL)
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

        // 6. Color Balance (Master + 3-Way Wheels)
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

        // 7. Levels
        if adj.levelsEnabled && !adj.levels.isIdentity, let kernel = Self.levelsKernel {
            func gammaFromMid(_ mid: Double) -> Double {
                // mid 0.5 -> gamma 1.0; lower mid -> brighten (<1); higher mid -> darken (>1)
                let m = min(max(mid, 0.05), 0.95)
                return max(0.25, min(4.0, log(0.5) / log(m)))
            }
            let rB = adj.levels.rgb.black + adj.levels.red.black * 0.5
            let gB = adj.levels.rgb.black + adj.levels.green.black * 0.5
            let bB = adj.levels.rgb.black + adj.levels.blue.black * 0.5
            let rW = min(adj.levels.rgb.white, adj.levels.red.white)
            let gW = min(adj.levels.rgb.white, adj.levels.green.white)
            let bW = min(adj.levels.rgb.white, adj.levels.blue.white)
            let gM = gammaFromMid(adj.levels.rgb.mid)
            if let out = kernel.apply(
                extent: img.extent,
                arguments: [
                    img,
                    CIVector(x: rB, y: gB, z: bB),
                    CIVector(x: gM * gammaFromMid(adj.levels.red.mid), y: gM * gammaFromMid(adj.levels.green.mid), z: gM * gammaFromMid(adj.levels.blue.mid)),
                    CIVector(x: rW, y: gW, z: bW)
                ]
            ) {
                img = out
            }
        }

        // 8. Curves (Master + R/G/B)
        if adj.curvesEnabled && !adj.curves.isIdentity {
            let master = sampleCurve5(adj.curves.master)
            let tc = CIFilter.toneCurve()
            tc.inputImage = img
            tc.point0 = master[0]; tc.point1 = master[1]; tc.point2 = master[2]; tc.point3 = master[3]; tc.point4 = master[4]
            if let out = tc.outputImage { img = out }
        }

        // 9. Replace Color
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

        // 10. Fade (Blacks + Whites)
        if adj.fadeEnabled && (adj.fadeBlacks > 0 || adj.fadeWhites > 0) {
            let tc = CIFilter.toneCurve()
            tc.inputImage = img
            let lift = (adj.fadeBlacks / 100.0) * 0.16
            let drop = (adj.fadeWhites / 100.0) * 0.14
            tc.point0 = CGPoint(x: 0.0, y: lift)
            tc.point1 = CGPoint(x: 0.25, y: 0.25 + lift * 0.55)
            tc.point2 = CGPoint(x: 0.50, y: 0.50)
            tc.point3 = CGPoint(x: 0.75, y: 0.75 - drop * 0.55)
            tc.point4 = CGPoint(x: 1.0, y: 1.0 - drop)
            if let out = tc.outputImage { img = out }
        }

        // 11. Black & White (Red, Green, Blue, Tone, Intensity)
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

        // 12. Color Monochrome
        if adj.monochromeEnabled && adj.monochromeIntensity > 0 {
            let mono = CIFilter.colorMonochrome()
            mono.inputImage = img
            let nsColor = NSColor(hue: CGFloat(adj.monochromeHue / 360.0), saturation: 0.38, brightness: 0.85, alpha: 1.0)
            mono.color = CIColor(color: nsColor) ?? CIColor(red: 0.8, green: 0.7, blue: 0.55)
            mono.intensity = Float(adj.monochromeIntensity / 100.0)
            if let out = mono.outputImage { img = out }
        }

        // 13. Channel Mixer
        if adj.channelMixerEnabled && !adj.channelMixer.isIdentity {
            let cm = adj.channelMixer
            let mat = CIFilter.colorMatrix()
            mat.inputImage = img
            mat.rVector = CIVector(x: cm.redOutR / 100.0, y: cm.redOutG / 100.0, z: cm.redOutB / 100.0, w: 0)
            mat.gVector = CIVector(x: cm.greenOutR / 100.0, y: cm.greenOutG / 100.0, z: cm.greenOutB / 100.0, w: 0)
            mat.bVector = CIVector(x: cm.blueOutR / 100.0, y: cm.blueOutG / 100.0, z: cm.blueOutB / 100.0, w: 0)
            if let out = mat.outputImage { img = out }
        }

        // 14. Invert Colors
        if adj.invertColors {
            let inv = CIFilter.colorInvert()
            inv.inputImage = img
            if let out = inv.outputImage { img = out }
        }

        // 15. Sharpen
        if adj.sharpenEnabled && adj.sharpenIntensity > 0 {
            let sh = CIFilter.sharpenLuminance()
            sh.inputImage = img
            sh.sharpness = Float((adj.sharpenIntensity / 100.0) * 1.15)
            sh.radius = Float(adj.sharpenRadius)
            if let out = sh.outputImage { img = out }
        }

        // 16. Vignette (-100 dark ... +100 inverted bright vignette)
        if adj.vignetteEnabled && adj.vignetteExposure != 0 {
            let extent = img.extent
            let center = CGPoint(x: extent.midX, y: extent.midY)
            let maxR = hypot(extent.width, extent.height) * 0.5
            let softness = max(0.08, adj.vignetteSoftness / 100.0)
            let innerR = maxR * max(0.15, 0.72 - softness * 0.42)
            let grad = CIFilter.radialGradient()
            grad.center = center
            grad.radius0 = Float(innerR)
            grad.radius1 = Float(maxR * (0.95 + softness * 0.18))
            grad.color0 = CIColor(red: 0, green: 0, blue: 0, alpha: 1)
            grad.color1 = CIColor(red: 1, green: 1, blue: 1, alpha: 1)
            if let mask = grad.outputImage?.cropped(to: extent),
               let kernel = Self.vignetteBlendKernel,
               let out = kernel.apply(
                   extent: extent,
                   arguments: [img, mask, Float(adj.vignetteExposure / 100.0), Float(adj.vignetteBlackPoint / 100.0)]
               ) {
                img = out
            }
        }

        // 17. Grain (Size 0...200%, Intensity 0...100%)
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

        // 18. Blend by overall Layer Intensity (0...100%)
        if adj.intensity < 100 {
            let mix = CIFilter.dissolveTransition()
            mix.inputImage = input
            mix.targetImage = img
            mix.time = Float(adj.intensity / 100.0)
            if let out = mix.outputImage { img = out }
        }
        return img
    }

    private func sampleCurve5(_ points: [CurvePoint]) -> [CGPoint] {
        let sorted = points.sorted { $0.x < $1.x }
        guard sorted.count >= 2 else {
            return [CGPoint(x: 0, y: 0), CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.75, y: 0.75), CGPoint(x: 1, y: 1)]
        }
        return [0.0, 0.25, 0.5, 0.75, 1.0].map { x in
            if x <= sorted.first!.x { return CGPoint(x: x, y: min(max(sorted.first!.y, 0), 1)) }
            if x >= sorted.last!.x { return CGPoint(x: x, y: min(max(sorted.last!.y, 0), 1)) }
            for i in 0..<(sorted.count - 1) {
                let a = sorted[i], b = sorted[i + 1]
                if x >= a.x && x <= b.x {
                    let t = (b.x - a.x) > 0.0001 ? (x - a.x) / (b.x - a.x) : 0
                    return CGPoint(x: x, y: min(max(a.y + t * (b.y - a.y), 0), 1))
                }
            }
            return CGPoint(x: x, y: x)
        }
    }

    private func applyGeometry(_ recipe: PhotoEditRecipe, to input: CIImage) -> CIImage {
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
        if !recipe.cropRect.isFull {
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
        cacheKeyPrefix: String
    ) -> [UUID: CIImage] {
        var result: [UUID: CIImage] = [:]
        for layer in layers where layer.isEnabled && !layer.adjustments.isIdentity && layer.opacity > 0 {
            if let matte = buildFinalMatte(for: image, sourceURL: sourceURL, layer: layer, cacheKeyPrefix: cacheKeyPrefix) {
                result[layer.id] = matte
            }
        }
        return result
    }

    private func buildFinalMatte(
        for image: CIImage,
        sourceURL: URL?,
        layer: SelectiveMaskLayer,
        cacheKeyPrefix: String
    ) -> CIImage? {
        let extent = image.extent
        guard var matte = generateMask(for: image, sourceURL: sourceURL, layer: layer, cacheKeyPrefix: cacheKeyPrefix) else {
            return nil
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
        cacheKeyPrefix: String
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
            return kernel.apply(extent: extent, arguments: [image, Float(layer.targetHue), Float(layer.colorRangeSoftness / 100.0)])

        case .luminanceRange:
            guard let kernel = Self.luminanceRangeKernel else { return nil }
            return kernel.apply(extent: extent, arguments: [image, Float(layer.luminanceMin), Float(layer.luminanceMax), Float(max(0.02, layer.feather / 100.0 * 0.3))])

        case .sky:
            let cacheKey = sourceURL.map { "\(cacheKeyPrefix)|sky|\($0.standardizedFileURL.path)" }
            if let key = cacheKey, let hit = visionMaskCache[key] { return hit }
            guard let kernel = Self.skyHeuristicKernel,
                  var sky = kernel.apply(extent: extent, arguments: [image, Float(extent.height)]) else {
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
        }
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
            for pt in stroke.points {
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
