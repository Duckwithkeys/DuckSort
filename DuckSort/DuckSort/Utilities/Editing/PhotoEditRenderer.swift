//
//  PhotoEditRenderer.swift
//  DuckSort
//
//  GPU-accelerated (Metal + CoreImage) non-destructive editing pipeline using
//  a 16-bit half-float scene-referred linear working space (`RGBAh`).
//
//  Features:
//  - Universal input decoding (RAW via CIRAWFilter, JPEG/HEIF/HIF/PNG/TIFF/WebP via ImageIO/CoreImage)
//  - Photomator-calibrated exposure (-200%...+200%) with soft filmic highlight roll-off
//  - Full global color, tone, B&W, monochrome, vignette (incl. inverted bright vignette), grain, sharpen
//  - Layered selective masking (Linear, Radial/Inverted Vignette, Color Range, Luminance Range,
//    Subject, Background, Sky, All People, Faces) with Invert, Feather, Opacity
//  - One-click Auto Enhance returning real editable slider values
//  - Full-resolution JPEG exporter preserving EXIF & embedding keywords
//

import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreML
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import Vision

actor PhotoEditRenderer {
    static let shared = PhotoEditRenderer()

    private let ciContext: CIContext
    private let workingColorSpace: CGColorSpace
    private let outputColorSpace: CGColorSpace

    // Base preview cache (decoded once per source URL + maxDimension) for instant slider scrubbing.
    private var previewBaseCache: [String: CIImage] = [:]
    private var previewCacheOrder: [String] = []
    private let maxCachedPreviews = 6

    // Vision mask cache per source URL + mask kind for smooth 60 FPS scrubbing.
    private var visionMaskCache: [String: CIImage] = [:]
    private var visionMaskOrder: [String] = []
    private let maxCachedMasks = 24

    // Soft-shoulder filmic exposure kernel (prevents harsh clipping up to +200% EV)
    // and range-mask kernels compiled once lazily.
    private static let filmicExposureKernel: CIColorKernel? = {
        let source = """
        kernel vec4 filmicExposure(__sample s, float gain, float shoulder) {
            vec3 c = max(s.rgb, vec3(0.0)) * gain;
            if (shoulder > 0.0) {
                // Asymptotic filmic highlight roll-off: never hard-clips highlights to flat white
                // even at +200% exposure while preserving crisp tonal separation and lifted midtones.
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
            // Sky affinity: bluish hues OR bright low-sat clouds/overcast sky
            float blueBias = smoothstep(-0.02, 0.14, c.b - max(c.r, c.g * 0.92));
            float brightCloud = smoothstep(0.55, 0.85, l) * (1.0 - smoothstep(0.18, 0.45, sat));
            float colorScore = max(blueBias, brightCloud);
            // Prefer upper portion of frame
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
                // Inverted bright vignette with soft highlight cushion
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
        kernel vec4 bwMixer(__sample s, float wR, float wG, float wB, float contrastBoost) {
            vec3 c = s.rgb;
            float sum = max(wR + wG + wB, 0.001);
            float gray = (c.r * wR + c.g * wG + c.b * wB) / sum;
            gray = clamp((gray - 0.5) * contrastBoost + 0.5, 0.0, 1.0);
            return vec4(gray, gray, gray, s.a);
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

    /// Renders a live preview `CGImage` for `sourceURL` with `recipe` applied.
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

    /// Renders a `CIImage` through `recipe` directly (useful for unit tests and custom consumers).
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

    /// Exports a full-resolution edited JPEG atomically to `destinationURL`,
    /// preserving EXIF capture properties and embedding IPTC/XMP keywords if supplied.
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

        // Gather original EXIF/TIFF/GPS properties (orientation already baked into pixels).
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

    /// Analyzes the photo's histogram, color cast, and dynamic range and returns
    /// an editable Photomator-calibrated `PhotoEditRecipe` with real slider values.
    func autoEnhance(sourceURL: URL, preservingGeometryFrom existing: PhotoEditRecipe = .identity) -> PhotoEditRecipe {
        var result = PhotoEditRecipe()
        result.cropRect = existing.cropRect
        result.straightenAngle = existing.straightenAngle
        result.rotationQuarterTurns = existing.rotationQuarterTurns
        result.flipHorizontal = existing.flipHorizontal
        result.flipVertical = existing.flipVertical
        result.perspectiveVertical = existing.perspectiveVertical
        result.perspectiveHorizontal = existing.perspectiveHorizontal
        result.masks = existing.masks

        guard let base = cachedBaseImage(for: sourceURL, maxDimension: 512, hdrEnabled: existing.hdrEnabled) else {
            return result
        }
        return computeAutoEnhance(from: base, baseRecipe: result)
    }

    func autoEnhance(image: CIImage, baseRecipe: PhotoEditRecipe = .identity) -> PhotoEditRecipe {
        computeAutoEnhance(from: image, baseRecipe: baseRecipe)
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
        if let hit = previewBaseCache[key] {
            return hit
        }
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
            if let output = rawFilter.outputImage {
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

    // MARK: - CoreImage / Metal Filter Graph

    private func apply(
        _ recipe: PhotoEditRecipe,
        to input: CIImage,
        masks: [UUID: CIImage]
    ) -> CIImage {
        var img = input

        // 1. White balance (Temperature & Tint)
        if recipe.temperature != 0 || recipe.tint != 0 {
            let wb = CIFilter.temperatureAndTint()
            wb.inputImage = img
            wb.neutral = CIVector(x: 6500, y: 0)
            // +100 temperature warms (shifts target lower kelvin on CITemperatureAndTint?
            // Actually higher targetNeutral subtracts warmth, lower adds warmth.
            // Use Photomator convention: +temperature = warmer, +tint = magenta.
            let targetTemp = 6500.0 - (recipe.temperature / 100.0) * 2300.0
            let targetTint = -(recipe.tint / 100.0) * 70.0
            wb.targetNeutral = CIVector(x: targetTemp, y: targetTint)
            if let out = wb.outputImage { img = out }
        }

        // 2. Soft filmic Exposure (-200% ... +200%) with highlight roll-off
        if recipe.exposure != 0 {
            let ev = (recipe.exposure / 100.0) * 1.45
            let gain = Float(pow(2.0, ev))
            let shoulder: Float = recipe.exposure > 0 ? Float((recipe.exposure / 200.0) * 1.35) : 0.0
            if let kernel = Self.filmicExposureKernel,
               let out = kernel.apply(extent: img.extent, arguments: [img, gain, shoulder]) {
                img = out
            } else {
                let exp = CIFilter.exposureAdjust()
                exp.inputImage = img
                exp.ev = Float(ev)
                if let out = exp.outputImage { img = out }
            }
        }

        // 3. Highlights & Shadows (texture-aware recovery)
        if recipe.highlights != 0 || recipe.shadows != 0 {
            let hs = CIFilter.highlightShadowAdjust()
            hs.inputImage = img
            // CIHighlightShadowAdjust: highlightAmount 1 = neutral, 0 = max highlight recovery.
            let hNorm = recipe.highlights / 100.0
            hs.highlightAmount = Float(min(max(1.0 + hNorm * 0.65, 0.2), 1.35))
            // shadowAmount 0 = neutral, +1 = lift shadows, -1 = deepen shadows.
            hs.shadowAmount = Float((recipe.shadows / 100.0) * 0.85)
            hs.radius = 8.0
            if let out = hs.outputImage { img = out }
        }

        // 4. Brightness, Contrast, Saturation
        if recipe.brightness != 0 || recipe.contrast != 0 || recipe.saturation != 0 {
            let cc = CIFilter.colorControls()
            cc.inputImage = img
            cc.brightness = Float((recipe.brightness / 100.0) * 0.24)
            cc.contrast = Float(1.0 + (recipe.contrast / 100.0) * 0.42)
            cc.saturation = Float(max(0.0, 1.0 + (recipe.saturation / 100.0) * 0.85))
            if let out = cc.outputImage { img = out }
        }

        // 5. Whites, Black Point & Fade (smooth 5-point tone curve)
        if recipe.whites != 0 || recipe.blackPoint != 0 || recipe.fade != 0 {
            let tc = CIFilter.toneCurve()
            tc.inputImage = img
            let fadeLift = (recipe.fade / 100.0) * 0.14
            let bpShift = (recipe.blackPoint / 100.0) * 0.08
            let wShift = (recipe.whites / 100.0) * 0.10

            let p0y = min(max(fadeLift + bpShift * 0.55, 0.0), 0.28)
            let p1y = min(max(0.25 + fadeLift * 0.65 + bpShift * 0.45, 0.05), 0.48)
            let p2y = 0.50
            let p3y = min(max(0.75 + wShift * 0.45, 0.55), 0.95)
            let p4y = min(max(1.0 + wShift * 0.55, 0.82), 1.0)

            tc.point0 = CGPoint(x: 0.0, y: p0y)
            tc.point1 = CGPoint(x: 0.25, y: p1y)
            tc.point2 = CGPoint(x: 0.50, y: p2y)
            tc.point3 = CGPoint(x: 0.75, y: p3y)
            tc.point4 = CGPoint(x: 1.0, y: p4y)
            if let out = tc.outputImage { img = out }
        }

        // 6. Texture (fine radius) & Clarity (midtone micro-contrast)
        if recipe.texture > 0 {
            let usm = CIFilter.unsharpMask()
            usm.inputImage = img
            usm.radius = 2.8
            usm.intensity = Float((recipe.texture / 100.0) * 0.55)
            if let out = usm.outputImage { img = out }
        } else if recipe.texture < 0 {
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = img.clampedToExtent()
            blur.radius = Float((-recipe.texture / 100.0) * 2.5)
            if let blurred = blur.outputImage?.cropped(to: img.extent) {
                let mix = CIFilter.dissolveTransition()
                mix.inputImage = img
                mix.targetImage = blurred
                mix.time = Float((-recipe.texture / 100.0) * 0.45)
                if let out = mix.outputImage { img = out }
            }
        }

        if recipe.clarity != 0 {
            if recipe.clarity > 0 {
                let clarity = CIFilter.unsharpMask()
                clarity.inputImage = img
                clarity.radius = 22.0
                clarity.intensity = Float((recipe.clarity / 100.0) * 0.42)
                if let out = clarity.outputImage { img = out }
            } else {
                let blur = CIFilter.gaussianBlur()
                blur.inputImage = img.clampedToExtent()
                blur.radius = Float((-recipe.clarity / 100.0) * 8.0)
                if let blurred = blur.outputImage?.cropped(to: img.extent) {
                    let mix = CIFilter.dissolveTransition()
                    mix.inputImage = img
                    mix.targetImage = blurred
                    mix.time = Float((-recipe.clarity / 100.0) * 0.35)
                    if let out = mix.outputImage { img = out }
                }
            }
        }

        // 7. Vibrance & Hue
        if recipe.vibrance != 0 {
            let vib = CIFilter.vibrance()
            vib.inputImage = img
            vib.amount = Float((recipe.vibrance / 100.0) * 0.85)
            if let out = vib.outputImage { img = out }
        }

        if recipe.hue != 0 {
            let hue = CIFilter.hueAdjust()
            hue.inputImage = img
            hue.angle = Float((recipe.hue / 100.0) * (.pi * 0.5))
            if let out = hue.outputImage { img = out }
        }

        // 8. Black & White mixer / Monochrome / Invert
        if recipe.blackAndWhite.isEnabled {
            let bw = recipe.blackAndWhite
            let wR = Float(max(0.05, 0.299 + (bw.red / 100.0) * 0.25))
            let wG = Float(max(0.05, 0.587 + (bw.green / 100.0) * 0.25))
            let wB = Float(max(0.05, 0.114 + (bw.blue / 100.0) * 0.25))
            let contrast = Float(1.0 + (bw.contrast / 100.0) * 0.55)
            if let kernel = Self.bwMixerKernel,
               let out = kernel.apply(extent: img.extent, arguments: [img, wR, wG, wB, contrast]) {
                img = out
            }
        }

        if recipe.monochromeIntensity > 0 {
            let mono = CIFilter.colorMonochrome()
            mono.inputImage = img
            let nsColor = NSColor(
                hue: CGFloat(recipe.monochromeHue / 360.0),
                saturation: 0.38,
                brightness: 0.85,
                alpha: 1.0
            )
            mono.color = CIColor(color: nsColor) ?? CIColor(red: 0.8, green: 0.7, blue: 0.55)
            mono.intensity = Float(recipe.monochromeIntensity / 100.0)
            if let out = mono.outputImage { img = out }
        }

        if recipe.invertColors {
            let inv = CIFilter.colorInvert()
            inv.inputImage = img
            if let out = inv.outputImage { img = out }
        }

        // 9. Selective Mask Layers (stacked non-destructively)
        for layer in recipe.masks where layer.isEnabled && !layer.adjustments.isIdentity && layer.opacity > 0 {
            guard let matte = masks[layer.id] else { continue }
            let adjusted = applyMaskAdjustments(layer.adjustments, to: img)
            var finalMatte = matte
            if layer.opacity < 100 {
                let op = Float(layer.opacity / 100.0)
                finalMatte = finalMatte.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: CGFloat(op), y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: CGFloat(op), z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(op), w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
                ])
            }
            let blend = CIFilter.blendWithMask()
            blend.inputImage = adjusted
            blend.backgroundImage = img
            blend.maskImage = finalMatte.cropped(to: img.extent)
            if let out = blend.outputImage { img = out }
        }

        // 10. Sharpen
        if recipe.sharpen > 0 {
            let sh = CIFilter.sharpenLuminance()
            sh.inputImage = img
            sh.sharpness = Float((recipe.sharpen / 100.0) * 1.15)
            sh.radius = Float(recipe.sharpenRadius)
            if let out = sh.outputImage { img = out }
        }

        // 11. Vignette (-100 dark ... +100 inverted bright vignette)
        if recipe.vignette != 0 {
            let extent = img.extent
            let center = CGPoint(x: extent.midX, y: extent.midY)
            let maxR = hypot(extent.width, extent.height) * 0.5
            let softness = max(0.08, recipe.vignetteSoftness / 100.0)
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
                   arguments: [img, mask, Float(recipe.vignette / 100.0), Float(recipe.vignetteBlackPoint / 100.0)]
               ) {
                img = out
            }
        }

        // 12. Organic film grain
        if recipe.grain > 0 {
            let random = CIFilter.randomGenerator()
            if let rawNoise = random.outputImage {
                let monoNoise = rawNoise
                    .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.0])
                    .cropped(to: img.extent)
                if let kernel = Self.grainKernel,
                   let out = kernel.apply(extent: img.extent, arguments: [img, monoNoise, Float(recipe.grain / 100.0)]) {
                    img = out
                }
            }
        }

        // 13. Geometry (Rotate 90°, Flip, Straighten, Crop)
        img = applyGeometry(recipe, to: img)
        return img
    }

    private func applyMaskAdjustments(_ adj: MaskAdjustments, to input: CIImage) -> CIImage {
        var img = input
        if adj.temperature != 0 || adj.tint != 0 {
            let wb = CIFilter.temperatureAndTint()
            wb.inputImage = img
            wb.neutral = CIVector(x: 6500, y: 0)
            wb.targetNeutral = CIVector(
                x: 6500.0 - (adj.temperature / 100.0) * 2300.0,
                y: -(adj.tint / 100.0) * 70.0
            )
            if let out = wb.outputImage { img = out }
        }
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
            hs.radius = 6.0
            if let out = hs.outputImage { img = out }
        }
        if adj.brightness != 0 || adj.contrast != 0 || adj.saturation != 0 {
            let cc = CIFilter.colorControls()
            cc.inputImage = img
            cc.brightness = Float((adj.brightness / 100.0) * 0.24)
            cc.contrast = Float(1.0 + (adj.contrast / 100.0) * 0.42)
            cc.saturation = Float(max(0.0, 1.0 + (adj.saturation / 100.0) * 0.85))
            if let out = cc.outputImage { img = out }
        }
        if adj.vibrance != 0 {
            let vib = CIFilter.vibrance()
            vib.inputImage = img
            vib.amount = Float((adj.vibrance / 100.0) * 0.85)
            if let out = vib.outputImage { img = out }
        }
        if adj.clarity != 0 {
            let usm = CIFilter.unsharpMask()
            usm.inputImage = img
            usm.radius = 18.0
            usm.intensity = Float(max(0.0, (adj.clarity / 100.0) * 0.40))
            if let out = usm.outputImage { img = out }
        }
        if adj.sharpen > 0 {
            let sh = CIFilter.sharpenLuminance()
            sh.inputImage = img
            sh.sharpness = Float((adj.sharpen / 100.0) * 1.15)
            if let out = sh.outputImage { img = out }
        }
        return img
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
        if abs(recipe.straightenAngle) > 0.01 {
            let ext = img.extent
            let rad = CGFloat(recipe.straightenAngle) * (.pi / 180.0)
            let absCos = abs(cos(rad))
            let absSin = abs(sin(rad))
            // Auto-inscribe scale so rotated image never leaves black corners.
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
        let extent = image.extent
        for layer in layers where layer.isEnabled && !layer.adjustments.isIdentity && layer.opacity > 0 {
            guard var matte = generateMask(for: image, sourceURL: sourceURL, layer: layer, cacheKeyPrefix: cacheKeyPrefix) else {
                continue
            }
            if layer.inverted {
                let inv = CIFilter.colorInvert()
                inv.inputImage = matte
                if let out = inv.outputImage { matte = out }
            }
            let blurRadius = (layer.feather / 100.0) * min(extent.width, extent.height) * 0.035
            if blurRadius > 0.5 && layer.kind != .linearGradient && layer.kind != .radialGradient {
                let blur = CIFilter.gaussianBlur()
                blur.inputImage = matte.clampedToExtent()
                blur.radius = Float(blurRadius)
                if let out = blur.outputImage?.cropped(to: extent) {
                    matte = out
                }
            }
            result[layer.id] = matte.cropped(to: extent)
        }
        return result
    }

    private func generateMask(
        for image: CIImage,
        sourceURL: URL?,
        layer: SelectiveMaskLayer,
        cacheKeyPrefix: String
    ) -> CIImage? {
        let extent = image.extent
        switch layer.kind {
        case .linearGradient:
            let p0 = CGPoint(x: extent.minX + layer.startPoint.x * extent.width,
                             y: extent.minY + (1.0 - layer.startPoint.y) * extent.height)
            let p1 = CGPoint(x: extent.minX + layer.endPoint.x * extent.width,
                             y: extent.minY + (1.0 - layer.endPoint.y) * extent.height)
            let g = CIFilter.linearGradient()
            g.point0 = p0
            g.point1 = p1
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
            g.center = CGPoint(x: 0, y: 0)
            g.radius0 = Float(1.0 - featherFrac * 0.75)
            g.radius1 = 1.0
            g.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1)
            g.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 1)
            guard let raw = g.outputImage else { return nil }
            let transform = CGAffineTransform(translationX: c.x, y: c.y)
                .scaledBy(x: rx, y: ry)
            return raw.transformed(by: transform).cropped(to: extent)

        case .colorRange:
            guard let kernel = Self.colorRangeKernel else { return nil }
            return kernel.apply(
                extent: extent,
                arguments: [image, Float(layer.targetHue), Float(layer.colorRangeSoftness / 100.0)]
            )

        case .luminanceRange:
            guard let kernel = Self.luminanceRangeKernel else { return nil }
            return kernel.apply(
                extent: extent,
                arguments: [image, Float(layer.luminanceMin), Float(layer.luminanceMax), Float(max(0.02, layer.feather / 100.0 * 0.3))]
            )

        case .sky:
            let cacheKey = sourceURL.map { "\(cacheKeyPrefix)|sky|\($0.standardizedFileURL.path)" }
            if let key = cacheKey, let hit = visionMaskCache[key] { return hit }
            guard let kernel = Self.skyHeuristicKernel,
                  var sky = kernel.apply(extent: extent, arguments: [image, Float(extent.height)]) else {
                return nil
            }
            // Subtract detected foreground subject so people/objects in front of sky stay excluded.
            if let fg = generateForegroundMask(for: image, extent: extent) {
                let invFG = CIFilter.colorInvert()
                invFG.inputImage = fg
                if let bg = invFG.outputImage {
                    let mult = CIFilter.multiplyCompositing()
                    mult.inputImage = sky
                    mult.backgroundImage = bg
                    if let combined = mult.outputImage?.cropped(to: extent) {
                        sky = combined
                    }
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
                let inv = CIFilter.colorInvert()
                inv.inputImage = subject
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
                g.center = .zero
                g.radius0 = 0.45
                g.radius1 = 1.0
                g.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1)
                g.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 1)
                if let oval = g.outputImage?.transformed(by: CGAffineTransform(translationX: cx, y: cy).scaledBy(x: rx, y: ry)).cropped(to: extent) {
                    let maxBlend = CIFilter.maximumCompositing()
                    maxBlend.inputImage = oval
                    maxBlend.backgroundImage = composite
                    if let out = maxBlend.outputImage { composite = out }
                }
            }
            return composite
        } catch {
            return nil
        }
    }

    // MARK: - Auto Enhance Analyzer

    private func computeAutoEnhance(from image: CIImage, baseRecipe: PhotoEditRecipe) -> PhotoEditRecipe {
        var recipe = baseRecipe
        let extent = image.extent
        let targetDim: CGFloat = 128
        let scale = min(targetDim / max(extent.width, 1), targetDim / max(extent.height, 1))
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let sExt = small.extent.integral
        let w = Int(sExt.width)
        let h = Int(sExt.height)
        guard w > 0, h > 0 else { return recipe }

        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        ciContext.render(
            small,
            toBitmap: &pixels,
            rowBytes: w * 4,
            bounds: sExt,
            format: .RGBA8,
            colorSpace: outputColorSpace
        )

        var lumas: [Double] = []
        lumas.reserveCapacity(w * h)
        var sumR = 0.0, sumG = 0.0, sumB = 0.0
        var sumSat = 0.0
        let count = w * h

        for i in 0..<count {
            let r = Double(pixels[i * 4]) / 255.0
            let g = Double(pixels[i * 4 + 1]) / 255.0
            let b = Double(pixels[i * 4 + 2]) / 255.0
            let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
            lumas.append(l)
            sumR += r; sumG += g; sumB += b
            let cmax = max(r, max(g, b))
            let cmin = min(r, min(g, b))
            if cmax > 0.01 { sumSat += (cmax - cmin) / cmax }
        }

        lumas.sort()
        let p05 = lumas[min(count - 1, Int(Double(count) * 0.05))]
        let p50 = lumas[min(count - 1, Int(Double(count) * 0.50))]
        let p95 = lumas[min(count - 1, Int(Double(count) * 0.95))]
        let meanR = sumR / Double(count)
        let meanG = sumG / Double(count)
        let meanB = sumB / Double(count)
        let meanSat = sumSat / Double(count)

        // Translate histogram stats into natural Photomator-style slider positions.
        let targetMid = 0.46
        let expDelta = (targetMid - p50) * 145.0
        recipe.exposure = (min(max(expDelta, -65), 85)).rounded()

        // Pull overly bright highlights down gently; lift crushed shadows up.
        if p95 > 0.84 {
            recipe.highlights = (-min((p95 - 0.82) * 190.0, 52)).rounded()
        }
        if p05 < 0.14 {
            recipe.shadows = (min((0.16 - p05) * 210.0, 48)).rounded()
        }

        // Dynamic range & contrast
        let spread = p95 - p05
        if spread < 0.65 {
            recipe.contrast = (min((0.72 - spread) * 55.0, 26)).rounded()
        } else {
            recipe.contrast = 8
        }

        // Subtle white-balance neutralization (conservative so sunsets stay warm!)
        let avg = (meanR + meanG + meanB) / 3.0
        if avg > 0.05 {
            let warmCast = (meanR - meanB) / avg
            recipe.temperature = (min(max(-warmCast * 28.0, -18), 18)).rounded()
            let greenCast = (meanG - (meanR + meanB) * 0.5) / avg
            recipe.tint = (min(max(greenCast * 24.0, -12), 12)).rounded()
        }

        // Vibrance boost for slightly muted photos
        if meanSat < 0.45 {
            recipe.vibrance = (min((0.48 - meanSat) * 65.0, 24)).rounded()
        } else {
            recipe.vibrance = 6
        }

        recipe.clarity = 10
        recipe.sharpen = 12
        recipe.appliedPresetName = "Auto Enhance"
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
