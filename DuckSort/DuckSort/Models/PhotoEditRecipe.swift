//
//  PhotoEditRecipe.swift
//  DuckSort
//
//  Non-destructive, Photomator-calibrated edit recipe persisted in paired
//  `.duckedit` JSON sidecar files. Originals (RAW, JPEG, HEIF, DNG, ARW, etc.)
//  are never modified.
//

import Foundation
import CoreGraphics

// MARK: - Photomator-Calibrated Slider Bounds

enum EditSliderRange {
    /// Exposure uses Photomator's extended ±200% scale with soft filmic roll-off.
    static let exposure: ClosedRange<Double> = -200...200
    /// All other bipolar adjustments are tastefully capped at ±100%.
    static let bipolar: ClosedRange<Double> = -100...100
    /// Unipolar adjustments (fade, grain, sharpen, softness, opacity) are capped at 0...100%.
    static let unipolar: ClosedRange<Double> = 0...100
    /// Straighten angle in degrees.
    static let straighten: ClosedRange<Double> = -45...45

    static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

// MARK: - Selective Adjustment Masks

enum SelectiveMaskKind: String, Codable, CaseIterable, Hashable, Sendable {
    case subject         = "subject"
    case sky             = "sky"
    case background      = "background"
    case linearGradient  = "linearGradient"
    case radialGradient  = "radialGradient"
    case colorRange      = "colorRange"
    case luminanceRange  = "luminanceRange"
    case peopleAll       = "peopleAll"
    case peopleFaces     = "peopleFaces"

    var displayName: String {
        switch self {
        case .subject:        return "Subject"
        case .sky:            return "Sky"
        case .background:     return "Background"
        case .linearGradient: return "Linear Gradient"
        case .radialGradient: return "Radial / Vignette"
        case .colorRange:     return "Color Range"
        case .luminanceRange: return "Luminance Range"
        case .peopleAll:      return "All People"
        case .peopleFaces:    return "Faces"
        }
    }

    var systemImage: String {
        switch self {
        case .subject:        return "person.crop.rectangle"
        case .sky:            return "cloud.sun"
        case .background:     return "rectangle.dashed"
        case .linearGradient: return "rectangle.lefthalf.inset.filled"
        case .radialGradient: return "circle.dashed"
        case .colorRange:     return "eyedropper.halffull"
        case .luminanceRange: return "sun.max.trianglebadge.exclamationmark"
        case .peopleAll:      return "person.2"
        case .peopleFaces:    return "face.smiling"
        }
    }
}

struct NormalizedPoint: Codable, Hashable, Sendable {
    var x: Double
    var y: Double
}

struct NormalizedRect: Codable, Hashable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    static let full = NormalizedRect(x: 0, y: 0, width: 1, height: 1)

    var isFull: Bool {
        abs(x) < 0.0005 && abs(y) < 0.0005 && abs(width - 1) < 0.0005 && abs(height - 1) < 0.0005
    }
}

/// Local color/tone adjustments applied inside a selective mask layer.
struct MaskAdjustments: Codable, Hashable, Sendable {
    var exposure: Double = 0          // -200...200
    var brightness: Double = 0        // -100...100
    var contrast: Double = 0          // -100...100
    var highlights: Double = 0        // -100...100
    var shadows: Double = 0           // -100...100
    var temperature: Double = 0       // -100...100
    var tint: Double = 0              // -100...100
    var saturation: Double = 0        // -100...100
    var vibrance: Double = 0          // -100...100
    var clarity: Double = 0           // -100...100
    var sharpen: Double = 0           // 0...100

    var isIdentity: Bool {
        exposure == 0 && brightness == 0 && contrast == 0 &&
        highlights == 0 && shadows == 0 && temperature == 0 &&
        tint == 0 && saturation == 0 && vibrance == 0 &&
        clarity == 0 && sharpen == 0
    }

    mutating func clampAll() {
        exposure = EditSliderRange.clamp(exposure, to: EditSliderRange.exposure)
        brightness = EditSliderRange.clamp(brightness, to: EditSliderRange.bipolar)
        contrast = EditSliderRange.clamp(contrast, to: EditSliderRange.bipolar)
        highlights = EditSliderRange.clamp(highlights, to: EditSliderRange.bipolar)
        shadows = EditSliderRange.clamp(shadows, to: EditSliderRange.bipolar)
        temperature = EditSliderRange.clamp(temperature, to: EditSliderRange.bipolar)
        tint = EditSliderRange.clamp(tint, to: EditSliderRange.bipolar)
        saturation = EditSliderRange.clamp(saturation, to: EditSliderRange.bipolar)
        vibrance = EditSliderRange.clamp(vibrance, to: EditSliderRange.bipolar)
        clarity = EditSliderRange.clamp(clarity, to: EditSliderRange.bipolar)
        sharpen = EditSliderRange.clamp(sharpen, to: EditSliderRange.unipolar)
    }
}

struct SelectiveMaskLayer: Identifiable, Codable, Hashable, Sendable {
    var id: UUID = UUID()
    var name: String
    var kind: SelectiveMaskKind
    var isEnabled: Bool = true
    var inverted: Bool = false
    /// Opacity / density (0...100).
    var opacity: Double = 100
    /// Feather softness (0...100).
    var feather: Double = 50

    // Geometry for Linear / Radial gradients (normalized 0...1 image coords)
    var startPoint: NormalizedPoint = NormalizedPoint(x: 0.5, y: 0.85)
    var endPoint: NormalizedPoint = NormalizedPoint(x: 0.5, y: 0.35)
    var center: NormalizedPoint = NormalizedPoint(x: 0.5, y: 0.5)
    var radiusX: Double = 0.42
    var radiusY: Double = 0.42

    // Range parameters for Color Range & Luminance Range masks
    var targetHue: Double = 0.55        // 0...1 hue
    var colorRangeSoftness: Double = 35 // 0...100
    var luminanceMin: Double = 0.5      // 0...1
    var luminanceMax: Double = 1.0      // 0...1

    var adjustments: MaskAdjustments = MaskAdjustments()

    static func makeDefault(kind: SelectiveMaskKind, inverted: Bool = false) -> SelectiveMaskLayer {
        switch kind {
        case .radialGradient:
            return SelectiveMaskLayer(
                name: inverted ? "Inverted Vignette" : "Radial Gradient",
                kind: kind,
                inverted: inverted,
                feather: 60,
                center: NormalizedPoint(x: 0.5, y: 0.5),
                radiusX: 0.42,
                radiusY: 0.42
            )
        case .linearGradient:
            return SelectiveMaskLayer(
                name: "Linear Gradient",
                kind: kind,
                inverted: inverted,
                feather: 50,
                startPoint: NormalizedPoint(x: 0.5, y: 0.9),
                endPoint: NormalizedPoint(x: 0.5, y: 0.4)
            )
        case .sky:
            return SelectiveMaskLayer(
                name: "Sky",
                kind: kind,
                inverted: inverted,
                feather: 25
            )
        case .subject:
            return SelectiveMaskLayer(
                name: "Subject",
                kind: kind,
                inverted: inverted,
                feather: 15
            )
        case .background:
            return SelectiveMaskLayer(
                name: "Background",
                kind: kind,
                inverted: inverted,
                feather: 15
            )
        case .colorRange:
            return SelectiveMaskLayer(
                name: "Color Range",
                kind: kind,
                inverted: inverted,
                feather: 35,
                targetHue: 0.58,
                colorRangeSoftness: 35
            )
        case .luminanceRange:
            return SelectiveMaskLayer(
                name: "Luminance Range",
                kind: kind,
                inverted: inverted,
                feather: 35,
                luminanceMin: 0.55,
                luminanceMax: 1.0
            )
        case .peopleAll:
            return SelectiveMaskLayer(
                name: "All People",
                kind: kind,
                inverted: inverted,
                feather: 15
            )
        case .peopleFaces:
            return SelectiveMaskLayer(
                name: "Faces",
                kind: kind,
                inverted: inverted,
                feather: 25
            )
        }
    }
}

// MARK: - Color Grading Sub-Structures

struct ColorWheelValue: Codable, Hashable, Sendable {
    /// Hue angle in degrees (0...360).
    var hue: Double = 0
    /// Intensity (0...100).
    var saturation: Double = 0
    /// Luminance offset (-100...100).
    var luminance: Double = 0

    var isIdentity: Bool { saturation == 0 && luminance == 0 }
}

struct ColorBalanceSettings: Codable, Hashable, Sendable {
    var shadows: ColorWheelValue = ColorWheelValue()
    var midtones: ColorWheelValue = ColorWheelValue()
    var highlights: ColorWheelValue = ColorWheelValue()

    var isIdentity: Bool {
        shadows.isIdentity && midtones.isIdentity && highlights.isIdentity
    }
}

struct HSLBandAdjustment: Codable, Hashable, Sendable {
    var hue: Double = 0         // -100...100
    var saturation: Double = 0  // -100...100
    var luminance: Double = 0   // -100...100

    var isIdentity: Bool { hue == 0 && saturation == 0 && luminance == 0 }
}

struct SelectiveColorSettings: Codable, Hashable, Sendable {
    var red: HSLBandAdjustment = HSLBandAdjustment()
    var orange: HSLBandAdjustment = HSLBandAdjustment()
    var yellow: HSLBandAdjustment = HSLBandAdjustment()
    var green: HSLBandAdjustment = HSLBandAdjustment()
    var cyan: HSLBandAdjustment = HSLBandAdjustment()
    var blue: HSLBandAdjustment = HSLBandAdjustment()
    var purple: HSLBandAdjustment = HSLBandAdjustment()
    var magenta: HSLBandAdjustment = HSLBandAdjustment()

    var isIdentity: Bool {
        red.isIdentity && orange.isIdentity && yellow.isIdentity && green.isIdentity &&
        cyan.isIdentity && blue.isIdentity && purple.isIdentity && magenta.isIdentity
    }
}

struct CurvePoint: Codable, Hashable, Sendable {
    var x: Double // 0...1
    var y: Double // 0...1
}

struct CurvesSettings: Codable, Hashable, Sendable {
    var master: [CurvePoint] = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)]
    var red: [CurvePoint] = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)]
    var green: [CurvePoint] = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)]
    var blue: [CurvePoint] = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)]

    private static func isLinear(_ pts: [CurvePoint]) -> Bool {
        pts.count == 2 &&
        abs(pts[0].x) < 0.001 && abs(pts[0].y) < 0.001 &&
        abs(pts[1].x - 1) < 0.001 && abs(pts[1].y - 1) < 0.001
    }

    var isIdentity: Bool {
        Self.isLinear(master) && Self.isLinear(red) && Self.isLinear(green) && Self.isLinear(blue)
    }
}

struct BlackAndWhiteSettings: Codable, Hashable, Sendable {
    var isEnabled: Bool = false
    var red: Double = 0       // -100...100
    var green: Double = 0     // -100...100
    var blue: Double = 0      // -100...100
    var contrast: Double = 0  // -100...100

    var isIdentity: Bool { !isEnabled }
}

// MARK: - PhotoEditRecipe (Root Sidecar Model)

struct PhotoEditRecipe: Codable, Hashable, Sendable {
    var schemaVersion: Int = 1

    // MARK: Lightness & Tone (Photomator-calibrated ranges)
    /// Exposure (-200...200) with soft filmic highlight/shadow roll-off.
    var exposure: Double = 0
    /// Brightness (-100...100).
    var brightness: Double = 0
    /// Contrast (-100...100).
    var contrast: Double = 0
    /// Highlights recovery (-100...100).
    var highlights: Double = 0
    /// Shadows recovery (-100...100).
    var shadows: Double = 0
    /// Whites (-100...100).
    var whites: Double = 0
    /// Black point (-100...100).
    var blackPoint: Double = 0
    /// Fine texture detail (-100...100).
    var texture: Double = 0
    /// Midtone clarity (-100...100).
    var clarity: Double = 0
    /// Matte film fade (0...100).
    var fade: Double = 0

    // MARK: Color
    /// White balance temperature (-100 cool ... +100 warm).
    var temperature: Double = 0
    /// White balance tint (-100 green ... +100 magenta).
    var tint: Double = 0
    /// Skin-tone-protecting vibrance (-100...100).
    var vibrance: Double = 0
    /// Global saturation (-100...100).
    var saturation: Double = 0
    /// Global hue shift (-100...100).
    var hue: Double = 0
    /// Color balance 3-way wheels.
    var colorBalance: ColorBalanceSettings = ColorBalanceSettings()
    /// 8-band HSL selective color.
    var selectiveColor: SelectiveColorSettings = SelectiveColorSettings()
    /// Tone curves.
    var curves: CurvesSettings = CurvesSettings()
    /// Black & White conversion.
    var blackAndWhite: BlackAndWhiteSettings = BlackAndWhiteSettings()
    /// Color monochrome tint intensity (0...100) and hue (0...360).
    var monochromeIntensity: Double = 0
    var monochromeHue: Double = 38
    /// Invert colors toggle.
    var invertColors: Bool = false

    // MARK: Detail, Vignette & Film
    /// Sharpen intensity (0...100).
    var sharpen: Double = 0
    /// Sharpen radius (0.5...4.0).
    var sharpenRadius: Double = 1.4
    /// Vignette (-100 dark vignette ... +100 inverted bright vignette).
    var vignette: Double = 0
    /// Vignette softness (0...100).
    var vignetteSoftness: Double = 60
    /// Vignette black point (0...100).
    var vignetteBlackPoint: Double = 0
    /// Organic film grain (0...100).
    var grain: Double = 0
    /// Smart deband toggle.
    var smartDeband: Bool = false
    /// HDR / EDR preview & export toggle.
    var hdrEnabled: Bool = false

    // MARK: Geometry & Crop
    var cropRect: NormalizedRect = .full
    var straightenAngle: Double = 0       // -45...45 degrees
    var rotationQuarterTurns: Int = 0     // 0, 1, 2, 3 (90° clockwise steps)
    var flipHorizontal: Bool = false
    var flipVertical: Bool = false
    var perspectiveVertical: Double = 0   // -100...100
    var perspectiveHorizontal: Double = 0 // -100...100

    // MARK: Selective Masks Stack
    var masks: [SelectiveMaskLayer] = []

    // MARK: Preset / LUT Metadata
    var appliedPresetName: String? = nil
    var lutPath: String? = nil
    var lutIntensity: Double = 100

    static let identity = PhotoEditRecipe()

    var isIdentity: Bool {
        exposure == 0 && brightness == 0 && contrast == 0 &&
        highlights == 0 && shadows == 0 && whites == 0 && blackPoint == 0 &&
        texture == 0 && clarity == 0 && fade == 0 &&
        temperature == 0 && tint == 0 && vibrance == 0 && saturation == 0 && hue == 0 &&
        colorBalance.isIdentity && selectiveColor.isIdentity && curves.isIdentity &&
        blackAndWhite.isIdentity && monochromeIntensity == 0 && !invertColors &&
        sharpen == 0 && vignette == 0 && grain == 0 && !smartDeband && !hdrEnabled &&
        cropRect.isFull && straightenAngle == 0 && (rotationQuarterTurns % 4 == 0) &&
        !flipHorizontal && !flipVertical &&
        perspectiveVertical == 0 && perspectiveHorizontal == 0 &&
        masks.isEmpty && lutPath == nil
    }

    mutating func clampAll() {
        exposure = EditSliderRange.clamp(exposure, to: EditSliderRange.exposure)
        brightness = EditSliderRange.clamp(brightness, to: EditSliderRange.bipolar)
        contrast = EditSliderRange.clamp(contrast, to: EditSliderRange.bipolar)
        highlights = EditSliderRange.clamp(highlights, to: EditSliderRange.bipolar)
        shadows = EditSliderRange.clamp(shadows, to: EditSliderRange.bipolar)
        whites = EditSliderRange.clamp(whites, to: EditSliderRange.bipolar)
        blackPoint = EditSliderRange.clamp(blackPoint, to: EditSliderRange.bipolar)
        texture = EditSliderRange.clamp(texture, to: EditSliderRange.bipolar)
        clarity = EditSliderRange.clamp(clarity, to: EditSliderRange.bipolar)
        fade = EditSliderRange.clamp(fade, to: EditSliderRange.unipolar)

        temperature = EditSliderRange.clamp(temperature, to: EditSliderRange.bipolar)
        tint = EditSliderRange.clamp(tint, to: EditSliderRange.bipolar)
        vibrance = EditSliderRange.clamp(vibrance, to: EditSliderRange.bipolar)
        saturation = EditSliderRange.clamp(saturation, to: EditSliderRange.bipolar)
        hue = EditSliderRange.clamp(hue, to: EditSliderRange.bipolar)
        monochromeIntensity = EditSliderRange.clamp(monochromeIntensity, to: EditSliderRange.unipolar)

        sharpen = EditSliderRange.clamp(sharpen, to: EditSliderRange.unipolar)
        vignette = EditSliderRange.clamp(vignette, to: EditSliderRange.bipolar)
        vignetteSoftness = EditSliderRange.clamp(vignetteSoftness, to: EditSliderRange.unipolar)
        vignetteBlackPoint = EditSliderRange.clamp(vignetteBlackPoint, to: EditSliderRange.unipolar)
        grain = EditSliderRange.clamp(grain, to: EditSliderRange.unipolar)

        straightenAngle = EditSliderRange.clamp(straightenAngle, to: EditSliderRange.straighten)
        perspectiveVertical = EditSliderRange.clamp(perspectiveVertical, to: EditSliderRange.bipolar)
        perspectiveHorizontal = EditSliderRange.clamp(perspectiveHorizontal, to: EditSliderRange.bipolar)
        lutIntensity = EditSliderRange.clamp(lutIntensity, to: EditSliderRange.unipolar)

        for i in masks.indices {
            masks[i].opacity = EditSliderRange.clamp(masks[i].opacity, to: EditSliderRange.unipolar)
            masks[i].feather = EditSliderRange.clamp(masks[i].feather, to: EditSliderRange.unipolar)
            masks[i].adjustments.clampAll()
        }
    }

    func clamped() -> PhotoEditRecipe {
        var copy = self
        copy.clampAll()
        return copy
    }
}

// MARK: - Built-In Presets

struct DevelopPreset: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let subtitle: String
    let recipe: PhotoEditRecipe

    static let builtIns: [DevelopPreset] = [
        DevelopPreset(
            id: "natural-pop",
            name: "Natural Pop",
            subtitle: "Balanced light & crisp color",
            recipe: {
                var r = PhotoEditRecipe()
                r.contrast = 14
                r.highlights = -18
                r.shadows = 22
                r.clarity = 12
                r.vibrance = 18
                r.sharpen = 18
                r.appliedPresetName = "Natural Pop"
                return r
            }()
        ),
        DevelopPreset(
            id: "crisp-sports",
            name: "Crisp Sports",
            subtitle: "Punchy contrast & lifted shadows",
            recipe: {
                var r = PhotoEditRecipe()
                r.exposure = 12
                r.contrast = 20
                r.highlights = -25
                r.shadows = 30
                r.texture = 18
                r.clarity = 22
                r.vibrance = 15
                r.sharpen = 28
                r.appliedPresetName = "Crisp Sports"
                return r
            }()
        ),
        DevelopPreset(
            id: "warm-film",
            name: "Warm Film",
            subtitle: "Golden warmth & subtle grain",
            recipe: {
                var r = PhotoEditRecipe()
                r.contrast = 10
                r.highlights = -12
                r.shadows = 15
                r.fade = 14
                r.temperature = 16
                r.tint = 4
                r.vibrance = 10
                r.vignette = -18
                r.grain = 18
                r.appliedPresetName = "Warm Film"
                return r
            }()
        ),
        DevelopPreset(
            id: "classic-bw",
            name: "Classic B&W",
            subtitle: "Rich monochrome contrast",
            recipe: {
                var r = PhotoEditRecipe()
                r.contrast = 24
                r.highlights = -15
                r.shadows = 12
                r.clarity = 18
                r.blackAndWhite = BlackAndWhiteSettings(isEnabled: true, red: 15, green: 5, blue: -15, contrast: 15)
                r.vignette = -20
                r.grain = 12
                r.appliedPresetName = "Classic B&W"
                return r
            }()
        ),
        DevelopPreset(
            id: "soft-portrait",
            name: "Soft Portrait",
            subtitle: "Gentle skin tones & airy glow",
            recipe: {
                var r = PhotoEditRecipe()
                r.exposure = 10
                r.highlights = -14
                r.shadows = 20
                r.texture = -8
                r.temperature = 8
                r.vibrance = 12
                r.vignette = -12
                r.appliedPresetName = "Soft Portrait"
                return r
            }()
        )
    ]
}
