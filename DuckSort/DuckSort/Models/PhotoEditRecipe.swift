//
//  PhotoEditRecipe.swift
//  DuckSort
//
//  Photomator-faithful non-destructive layer-based edit recipe persisted in
//  paired `.duckedit` JSON sidecar files. Originals (RAW, JPEG, HEIF, DNG, ARW,
//  etc.) are never modified.
//
//  Every layer (`base` / Image Layer and every selective mask layer) owns a full
//  `AdjustmentSet` with per-card enable toggles and Photomator-calibrated ranges:
//  - Exposure: -200%...+200% (asymptotic filmic highlight roll-off)
//  - Grain Size: 0%...200%
//  - All other bipolar adjustments: -100%...+100%
//  - All unipolar adjustments: 0%...100%
//

import CoreGraphics
import Foundation

// MARK: - Photomator-Calibrated Slider Bounds

enum EditSliderRange {
    /// Exposure uses Photomator's extended ±200% scale with soft filmic roll-off.
    static let exposure: ClosedRange<Double> = -200...200
    /// Grain size uses Photomator's 0...200% scale.
    static let grainSize: ClosedRange<Double> = 0...200
    /// All other bipolar adjustments are capped at ±100%.
    static let bipolar: ClosedRange<Double> = -100...100
    /// Unipolar adjustments (fade, grain intensity, sharpen, softness, opacity, intensity) are capped at 0...100%.
    static let unipolar: ClosedRange<Double> = 0...100
    /// Vignette size scale (10% tight spotlight ... 150% wide edge wash).
    static let vignetteSize: ClosedRange<Double> = 10...150
    /// Vignette rotation angle in degrees.
    static let rotationDegrees: ClosedRange<Double> = -180...180
    /// Straighten angle in degrees.
    static let straighten: ClosedRange<Double> = -45...45

    static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

// MARK: - Crop & Overlay Enums (Photomator Crop Panel)

enum CropOverlayStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case ruleOfThirds = "ruleOfThirds"
    case grid         = "grid"
    case diagonal     = "diagonal"
    case triangle     = "triangle"
    case goldenRatio  = "goldenRatio"
    case goldenSpiral = "goldenSpiral"
    case center       = "center"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ruleOfThirds: return "Rule of Thirds"
        case .grid:         return "Grid"
        case .diagonal:     return "Diagonal"
        case .triangle:     return "Triangle"
        case .goldenRatio:  return "Golden Ratio"
        case .goldenSpiral: return "Golden Spiral"
        case .center:       return "Center"
        }
    }

    var systemImage: String {
        switch self {
        case .ruleOfThirds: return "squareshape.split.3x3"
        case .grid:         return "grid"
        case .diagonal:     return "xmark.square"
        case .triangle:     return "triangle"
        case .goldenRatio:  return "rectangle.split.3x3"
        case .goldenSpiral: return "hurricane"
        case .center:       return "plus.square"
        }
    }
}

enum CropOverlayVisibility: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto   = "auto"
    case always = "always"
    case never  = "never"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto:   return "Auto Show Overlay"
        case .always: return "Always Show Overlay"
        case .never:  return "Never Show Overlay"
        }
    }
}

enum CropAspectPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case original      = "original"
    case freeform      = "freeform"
    case square        = "square"
    case fourByFive    = "fourByFive"
    case threeByTwo    = "threeByTwo"
    case fourByThree   = "fourByThree"
    case sixteenByNine = "sixteenByNine"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .original:      return "Original"
        case .freeform:      return "Freeform"
        case .square:        return "1:1 Square"
        case .fourByFive:    return "4:5 Portrait"
        case .threeByTwo:    return "3:2 Photo"
        case .fourByThree:   return "4:3 Classic"
        case .sixteenByNine: return "16:9 Wide"
        }
    }

    /// Target width/height ratio (nil for Original / Freeform).
    var ratio: Double? {
        switch self {
        case .original, .freeform: return nil
        case .square:              return 1.0
        case .fourByFive:          return 4.0 / 5.0
        case .threeByTwo:          return 3.0 / 2.0
        case .fourByThree:         return 4.0 / 3.0
        case .sixteenByNine:       return 16.0 / 9.0
        }
    }
}

// MARK: - Normalized Geometry & Brush Strokes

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

    mutating func clampToUnit() {
        width = min(max(width, 0.05), 1.0)
        height = min(max(height, 0.05), 1.0)
        x = min(max(x, 0.0), 1.0 - width)
        y = min(max(y, 0.0), 1.0 - height)
    }
}

struct BrushStroke: Identifiable, Codable, Hashable, Sendable {
    var id: UUID = UUID()
    var points: [NormalizedPoint]
    var radius: Double
    var softness: Double
    var isErase: Bool
}

// MARK: - Selective Adjustment Masks

enum SelectiveMaskKind: String, Codable, CaseIterable, Hashable, Sendable {
    case adjustments     = "adjustments"
    case subject         = "subject"
    case sky             = "sky"
    case background      = "background"
    case brush           = "brush"
    case linearGradient  = "linearGradient"
    case radialGradient  = "radialGradient"
    case colorRange      = "colorRange"
    case luminanceRange  = "luminanceRange"
    case peopleAll       = "peopleAll"
    case peopleFaces     = "peopleFaces"
    case peoplePerson    = "peoplePerson"
    case objectSelect    = "objectSelect"

    var displayName: String {
        switch self {
        case .adjustments:    return "Adjustments"
        case .subject:        return "Select Subject"
        case .sky:            return "Select Sky"
        case .background:     return "Select Background"
        case .brush:          return "Brush"
        case .linearGradient: return "Linear Gradient"
        case .radialGradient: return "Radial Gradient"
        case .colorRange:     return "Color Range"
        case .luminanceRange: return "Luminance Range"
        case .peopleAll:      return "All People"
        case .peopleFaces:    return "Faces"
        case .peoplePerson:   return "Select Person"
        case .objectSelect:   return "Select Object"
        }
    }

    var shortName: String {
        switch self {
        case .adjustments:    return "Adjustments"
        case .subject:        return "Subject"
        case .sky:            return "Sky"
        case .background:     return "Background"
        case .brush:          return "Brush"
        case .linearGradient: return "Linear Gradient"
        case .radialGradient: return "Radial Gradient"
        case .colorRange:     return "Color Range"
        case .luminanceRange: return "Luminance Range"
        case .peopleAll:      return "All People"
        case .peopleFaces:    return "Faces"
        case .peoplePerson:   return "Person"
        case .objectSelect:   return "Object"
        }
    }

    var systemImage: String {
        switch self {
        case .adjustments:    return "slider.horizontal.3"
        case .subject:        return "person.fill"
        case .sky:            return "photo.fill"
        case .background:     return "person.crop.rectangle"
        case .brush:          return "paintbrush.pointed.fill"
        case .linearGradient: return "rectangle.topthird.inset.filled"
        case .radialGradient: return "circle.inset.filled"
        case .colorRange:     return "circles.hexagonpath.fill"
        case .luminanceRange: return "sun.max.trianglebadge.exclamationmark"
        case .peopleAll:      return "person.2.fill"
        case .peopleFaces:    return "face.smiling.fill"
        case .peoplePerson:   return "person.crop.circle"
        case .objectSelect:   return "cursorarrow.rays"
        }
    }
}

enum WhiteBalancePreset: String, CaseIterable, Identifiable, Sendable {
    case asShot      = "As Shot"
    case daylight    = "Daylight"
    case cloudy      = "Cloudy"
    case shade       = "Shade"
    case tungsten    = "Tungsten"
    case fluorescent = "Fluorescent"
    case flash       = "Flash"

    var id: String { rawValue }

    var temperatureAndTint: (temperature: Double, tint: Double) {
        switch self {
        case .asShot:      return (0, 0)
        case .daylight:    return (8, 2)
        case .cloudy:      return (24, 6)
        case .shade:       return (38, 10)
        case .tungsten:    return (-42, -6)
        case .fluorescent: return (-12, 26)
        case .flash:       return (14, 4)
        }
    }
}

enum MaskCombineOperation: String, Codable, CaseIterable, Identifiable, Sendable {
    case add       = "add"
    case subtract  = "subtract"
    case intersect = "intersect"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .add:       return "Add"
        case .subtract:  return "Subtract"
        case .intersect: return "Intersect"
        }
    }

    var symbol: String {
        switch self {
        case .add:       return "+"
        case .subtract:  return "−"
        case .intersect: return "∩"
        }
    }
}

struct CompositeSubMask: Codable, Hashable, Identifiable, Sendable {
    var id: UUID = UUID()
    var operation: MaskCombineOperation = .add
    var kind: SelectiveMaskKind
    var inverted: Bool = false
    var brushStrokes: [BrushStroke] = []
    var startPoint: NormalizedPoint = NormalizedPoint(x: 0.5, y: 0.85)
    var endPoint: NormalizedPoint = NormalizedPoint(x: 0.5, y: 0.35)
    var center: NormalizedPoint = NormalizedPoint(x: 0.5, y: 0.5)
    var radiusX: Double = 0.42
    var radiusY: Double = 0.42
    var targetHue: Double = 0.55
    var colorRangeSoftness: Double = 35
    var luminanceMin: Double = 0.55
    var luminanceMax: Double = 1.0
    var objectPoints: [NormalizedPoint] = []
    var targetPersonName: String? = nil
}

struct RepairStroke: Codable, Hashable, Identifiable, Sendable {
    var id: UUID = UUID()
    var points: [NormalizedPoint]
    var radius: Double = 0.04
    var softness: Double = 0.65
}

struct CloneStroke: Codable, Hashable, Identifiable, Sendable {
    var id: UUID = UUID()
    var points: [NormalizedPoint]
    var sourceOffset: NormalizedPoint
    var radius: Double = 0.04
    var softness: Double = 0.65
    var opacity: Double = 1.0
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

    mutating func clampAll() {
        hue = hue.truncatingRemainder(dividingBy: 360)
        if hue < 0 { hue += 360 }
        saturation = EditSliderRange.clamp(saturation, to: EditSliderRange.unipolar)
        luminance = EditSliderRange.clamp(luminance, to: EditSliderRange.bipolar)
    }
}

struct ColorBalanceSettings: Codable, Hashable, Sendable {
    var master: ColorWheelValue = ColorWheelValue()
    var shadows: ColorWheelValue = ColorWheelValue()
    var midtones: ColorWheelValue = ColorWheelValue()
    var highlights: ColorWheelValue = ColorWheelValue()

    var isIdentity: Bool {
        master.isIdentity && shadows.isIdentity && midtones.isIdentity && highlights.isIdentity
    }

    mutating func clampAll() {
        master.clampAll()
        shadows.clampAll()
        midtones.clampAll()
        highlights.clampAll()
    }
}

struct HSLBandAdjustment: Codable, Hashable, Sendable {
    var hue: Double = 0         // -100...100
    var saturation: Double = 0  // -100...100
    var luminance: Double = 0   // -100...100

    var isIdentity: Bool { hue == 0 && saturation == 0 && luminance == 0 }

    mutating func clampAll() {
        hue = EditSliderRange.clamp(hue, to: EditSliderRange.bipolar)
        saturation = EditSliderRange.clamp(saturation, to: EditSliderRange.bipolar)
        luminance = EditSliderRange.clamp(luminance, to: EditSliderRange.bipolar)
    }
}

enum SelectiveColorBand: String, CaseIterable, Identifiable, Sendable {
    case red, orange, yellow, green, cyan, blue, purple, magenta
    var id: String { rawValue }

    /// Nominal hue center in 0...1.
    var hueCenter: Double {
        switch self {
        case .red:     return 0.00
        case .orange:  return 0.08
        case .yellow:  return 0.16
        case .green:   return 0.33
        case .cyan:    return 0.50
        case .blue:    return 0.66
        case .purple:  return 0.77
        case .magenta: return 0.88
        }
    }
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

    subscript(band: SelectiveColorBand) -> HSLBandAdjustment {
        get {
            switch band {
            case .red:     return red
            case .orange:  return orange
            case .yellow:  return yellow
            case .green:   return green
            case .cyan:    return cyan
            case .blue:    return blue
            case .purple:  return purple
            case .magenta: return magenta
            }
        }
        set {
            switch band {
            case .red:     red = newValue
            case .orange:  orange = newValue
            case .yellow:  yellow = newValue
            case .green:   green = newValue
            case .cyan:    cyan = newValue
            case .blue:    blue = newValue
            case .purple:  purple = newValue
            case .magenta: magenta = newValue
            }
        }
    }

    mutating func clampAll() {
        red.clampAll()
        orange.clampAll()
        yellow.clampAll()
        green.clampAll()
        cyan.clampAll()
        blue.clampAll()
        purple.clampAll()
        magenta.clampAll()
    }
}

struct LevelsChannel: Codable, Hashable, Sendable {
    var black: Double = 0.0   // 0...0.95
    var mid: Double = 0.5     // 0.05...0.95
    var white: Double = 1.0   // 0.05...1.0

    var isIdentity: Bool {
        abs(black) < 0.001 && abs(mid - 0.5) < 0.001 && abs(white - 1.0) < 0.001
    }

    mutating func clampAll() {
        black = min(max(black, 0.0), 0.90)
        white = min(max(white, black + 0.05), 1.0)
        mid = min(max(mid, 0.05), 0.95)
    }
}

enum LevelsTargetChannel: String, CaseIterable, Identifiable, Sendable {
    case luminance = "Luminance"
    case rgb       = "RGB"
    case red       = "Red"
    case green     = "Green"
    case blue      = "Blue"
    var id: String { rawValue }
}

struct LevelsSettings: Codable, Hashable, Sendable {
    var rgb: LevelsChannel = LevelsChannel()
    var red: LevelsChannel = LevelsChannel()
    var green: LevelsChannel = LevelsChannel()
    var blue: LevelsChannel = LevelsChannel()

    var isIdentity: Bool {
        rgb.isIdentity && red.isIdentity && green.isIdentity && blue.isIdentity
    }

    subscript(channel: LevelsTargetChannel) -> LevelsChannel {
        get {
            switch channel {
            case .luminance, .rgb: return rgb
            case .red:             return red
            case .green:           return green
            case .blue:            return blue
            }
        }
        set {
            switch channel {
            case .luminance, .rgb: rgb = newValue
            case .red:             red = newValue
            case .green:           green = newValue
            case .blue:            blue = newValue
            }
        }
    }

    mutating func clampAll() {
        rgb.clampAll()
        red.clampAll()
        green.clampAll()
        blue.clampAll()
    }
}

struct CurvePoint: Codable, Hashable, Sendable {
    var x: Double // 0...1
    var y: Double // 0...1
}

enum CurvesTargetChannel: String, CaseIterable, Identifiable, Sendable {
    case rgb   = "RGB"
    case red   = "Red"
    case green = "Green"
    case blue  = "Blue"
    var id: String { rawValue }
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

    subscript(channel: CurvesTargetChannel) -> [CurvePoint] {
        get {
            switch channel {
            case .rgb:   return master
            case .red:   return red
            case .green: return green
            case .blue:  return blue
            }
        }
        set {
            switch channel {
            case .rgb:   master = newValue
            case .red:   red = newValue
            case .green: green = newValue
            case .blue:  blue = newValue
            }
        }
    }
}

struct ReplaceColorSettings: Codable, Hashable, Sendable {
    var isEnabled: Bool = false
    /// Source hue to replace (0...1).
    var fromHue: Double = 0.0
    /// Target replacement hue (0...1).
    var toHue: Double = 0.5
    /// Hue tolerance range (0...100).
    var range: Double = 50
    /// Replacement strength (0...100).
    var intensity: Double = 100

    var isIdentity: Bool { !isEnabled || intensity == 0 }

    mutating func clampAll() {
        fromHue = min(max(fromHue, 0), 1)
        toHue = min(max(toHue, 0), 1)
        range = EditSliderRange.clamp(range, to: EditSliderRange.unipolar)
        intensity = EditSliderRange.clamp(intensity, to: EditSliderRange.unipolar)
    }
}

struct ChannelMixerSettings: Codable, Hashable, Sendable {
    var redOutR: Double = 100
    var redOutG: Double = 0
    var redOutB: Double = 0
    var greenOutR: Double = 0
    var greenOutG: Double = 100
    var greenOutB: Double = 0
    var blueOutR: Double = 0
    var blueOutG: Double = 0
    var blueOutB: Double = 100

    var isIdentity: Bool {
        redOutR == 100 && redOutG == 0 && redOutB == 0 &&
        greenOutR == 0 && greenOutG == 100 && greenOutB == 0 &&
        blueOutR == 0 && blueOutG == 0 && blueOutB == 100
    }

    mutating func clampAll() {
        redOutR = EditSliderRange.clamp(redOutR, to: -200...200)
        redOutG = EditSliderRange.clamp(redOutG, to: -200...200)
        redOutB = EditSliderRange.clamp(redOutB, to: -200...200)
        greenOutR = EditSliderRange.clamp(greenOutR, to: -200...200)
        greenOutG = EditSliderRange.clamp(greenOutG, to: -200...200)
        greenOutB = EditSliderRange.clamp(greenOutB, to: -200...200)
        blueOutR = EditSliderRange.clamp(blueOutR, to: -200...200)
        blueOutG = EditSliderRange.clamp(blueOutG, to: -200...200)
        blueOutB = EditSliderRange.clamp(blueOutB, to: -200...200)
    }
}

struct BlackAndWhiteSettings: Codable, Hashable, Sendable {
    var isEnabled: Bool = false
    var red: Double = 0         // -100...100
    var green: Double = 0       // -100...100
    var blue: Double = 0        // -100...100
    var tone: Double = 0        // -100...100 (sepia/cool split tone)
    var intensity: Double = 100 // 0...100
    /// Contrast helper for preset compatibility (-100...100).
    var contrast: Double = 0

    var isIdentity: Bool { !isEnabled || intensity == 0 }

    mutating func clampAll() {
        red = EditSliderRange.clamp(red, to: EditSliderRange.bipolar)
        green = EditSliderRange.clamp(green, to: EditSliderRange.bipolar)
        blue = EditSliderRange.clamp(blue, to: EditSliderRange.bipolar)
        tone = EditSliderRange.clamp(tone, to: EditSliderRange.bipolar)
        intensity = EditSliderRange.clamp(intensity, to: EditSliderRange.unipolar)
        contrast = EditSliderRange.clamp(contrast, to: EditSliderRange.bipolar)
    }
}

// MARK: - AdjustmentSet (Full Photomator Adjustment Stack per Layer)

struct AdjustmentSet: Codable, Hashable, Sendable {
    // White Balance
    var whiteBalanceEnabled: Bool = true
    var temperature: Double = 0        // -100...100
    var tint: Double = 0               // -100...100

    // Basic (Lightness & Tone)
    var basicEnabled: Bool = true
    var exposure: Double = 0           // -200...200 (asymptotic filmic roll-off)
    var highlights: Double = 0         // -100...100
    var shadows: Double = 0            // -100...100
    var brightness: Double = 0         // -100...100
    var contrast: Double = 0           // -100...100
    var blackPoint: Double = 0         // -100...100
    var whites: Double = 0             // -100...100
    var texture: Double = 0            // -100...100
    var clarity: Double = 0            // -100...100

    // Selective Clarity
    var selectiveClarityEnabled: Bool = false
    var clarityShadows: Double = 0     // -100...100
    var clarityMidtones: Double = 0    // -100...100
    var clarityHighlights: Double = 0  // -100...100

    // Hue & Saturation
    var hueSaturationEnabled: Bool = true
    var hue: Double = 0                // -100...100
    var saturation: Double = 0         // -100...100
    var vibrance: Double = 0           // -100...100

    // Selective Color (8-Band HSL)
    var selectiveColorEnabled: Bool = true
    var selectiveColor: SelectiveColorSettings = SelectiveColorSettings()

    // Color Balance (Master + 3-Way Wheels)
    var colorBalanceEnabled: Bool = false
    var colorBalance: ColorBalanceSettings = ColorBalanceSettings()

    // Levels
    var levelsEnabled: Bool = false
    var levels: LevelsSettings = LevelsSettings()

    // Curves
    var curvesEnabled: Bool = false
    var curves: CurvesSettings = CurvesSettings()

    // Replace Color
    var replaceColor: ReplaceColorSettings = ReplaceColorSettings()

    // Fade
    var fadeEnabled: Bool = false
    var fadeBlacks: Double = 0         // 0...100
    var fadeWhites: Double = 0         // 0...100

    // Black & White
    var blackAndWhite: BlackAndWhiteSettings = BlackAndWhiteSettings()

    // Color Monochrome
    var monochromeEnabled: Bool = false
    var monochromeHue: Double = 38     // 0...360
    var monochromeIntensity: Double = 0 // 0...100

    // Channel Mixer
    var channelMixerEnabled: Bool = false
    var channelMixer: ChannelMixerSettings = ChannelMixerSettings()

    // LUT
    var lutEnabled: Bool = false
    var lutPath: String? = nil
    var lutIntensity: Double = 100     // 0...100

    // Vignette (-100 dark ... +100 inverted bright vignette)
    var vignetteEnabled: Bool = false
    var vignetteExposure: Double = 0   // -100...100
    var vignetteBlackPoint: Double = 0 // 0...100
    var vignetteSoftness: Double = 60  // 0...100
    var vignetteSize: Double = 100     // 10...150
    var vignetteRoundness: Double = 0  // -100 (elongated ellipse)...0 (image oval)...+100 (perfect circle)
    var vignetteRotation: Double = 0   // -180...180 degrees
    var vignetteCenterX: Double = 50   // 0...100
    var vignetteCenterY: Double = 50   // 0...100
    var vignetteHighlights: Double = 0 // 0...100 (protects bright corners from darkening)

    // Sharpen
    var sharpenEnabled: Bool = false
    var sharpenIntensity: Double = 0   // 0...100
    var sharpenRadius: Double = 1.4    // 0.5...4.0

    // Grain
    var grainEnabled: Bool = false
    var grainSize: Double = 50         // 0...200
    var grainIntensity: Double = 0     // 0...100

    // Denoise (Luminance + Color)
    var denoiseEnabled: Bool = false
    var denoiseLuminance: Double = 0   // 0...100
    var denoiseColor: Double = 0       // 0...100

    // Invert Colors
    var invertColors: Bool = false

    // Overall Layer Adjustment Blend Intensity (0...100)
    var intensity: Double = 100

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        whiteBalanceEnabled = try c.decodeIfPresent(Bool.self, forKey: .whiteBalanceEnabled) ?? true
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? 0
        tint = try c.decodeIfPresent(Double.self, forKey: .tint) ?? 0

        basicEnabled = try c.decodeIfPresent(Bool.self, forKey: .basicEnabled) ?? true
        exposure = try c.decodeIfPresent(Double.self, forKey: .exposure) ?? 0
        highlights = try c.decodeIfPresent(Double.self, forKey: .highlights) ?? 0
        shadows = try c.decodeIfPresent(Double.self, forKey: .shadows) ?? 0
        brightness = try c.decodeIfPresent(Double.self, forKey: .brightness) ?? 0
        contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 0
        blackPoint = try c.decodeIfPresent(Double.self, forKey: .blackPoint) ?? 0
        whites = try c.decodeIfPresent(Double.self, forKey: .whites) ?? 0
        texture = try c.decodeIfPresent(Double.self, forKey: .texture) ?? 0
        clarity = try c.decodeIfPresent(Double.self, forKey: .clarity) ?? 0

        selectiveClarityEnabled = try c.decodeIfPresent(Bool.self, forKey: .selectiveClarityEnabled) ?? false
        clarityShadows = try c.decodeIfPresent(Double.self, forKey: .clarityShadows) ?? 0
        clarityMidtones = try c.decodeIfPresent(Double.self, forKey: .clarityMidtones) ?? 0
        clarityHighlights = try c.decodeIfPresent(Double.self, forKey: .clarityHighlights) ?? 0

        hueSaturationEnabled = try c.decodeIfPresent(Bool.self, forKey: .hueSaturationEnabled) ?? true
        hue = try c.decodeIfPresent(Double.self, forKey: .hue) ?? 0
        saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 0
        vibrance = try c.decodeIfPresent(Double.self, forKey: .vibrance) ?? 0

        selectiveColorEnabled = try c.decodeIfPresent(Bool.self, forKey: .selectiveColorEnabled) ?? true
        selectiveColor = try c.decodeIfPresent(SelectiveColorSettings.self, forKey: .selectiveColor) ?? SelectiveColorSettings()

        colorBalanceEnabled = try c.decodeIfPresent(Bool.self, forKey: .colorBalanceEnabled) ?? false
        colorBalance = try c.decodeIfPresent(ColorBalanceSettings.self, forKey: .colorBalance) ?? ColorBalanceSettings()

        levelsEnabled = try c.decodeIfPresent(Bool.self, forKey: .levelsEnabled) ?? false
        levels = try c.decodeIfPresent(LevelsSettings.self, forKey: .levels) ?? LevelsSettings()

        curvesEnabled = try c.decodeIfPresent(Bool.self, forKey: .curvesEnabled) ?? false
        curves = try c.decodeIfPresent(CurvesSettings.self, forKey: .curves) ?? CurvesSettings()

        replaceColor = try c.decodeIfPresent(ReplaceColorSettings.self, forKey: .replaceColor) ?? ReplaceColorSettings()

        fadeEnabled = try c.decodeIfPresent(Bool.self, forKey: .fadeEnabled) ?? false
        fadeBlacks = try c.decodeIfPresent(Double.self, forKey: .fadeBlacks) ?? 0
        fadeWhites = try c.decodeIfPresent(Double.self, forKey: .fadeWhites) ?? 0

        blackAndWhite = try c.decodeIfPresent(BlackAndWhiteSettings.self, forKey: .blackAndWhite) ?? BlackAndWhiteSettings()

        monochromeEnabled = try c.decodeIfPresent(Bool.self, forKey: .monochromeEnabled) ?? false
        monochromeHue = try c.decodeIfPresent(Double.self, forKey: .monochromeHue) ?? 38
        monochromeIntensity = try c.decodeIfPresent(Double.self, forKey: .monochromeIntensity) ?? 0

        channelMixerEnabled = try c.decodeIfPresent(Bool.self, forKey: .channelMixerEnabled) ?? false
        channelMixer = try c.decodeIfPresent(ChannelMixerSettings.self, forKey: .channelMixer) ?? ChannelMixerSettings()

        lutEnabled = try c.decodeIfPresent(Bool.self, forKey: .lutEnabled) ?? false
        lutPath = try c.decodeIfPresent(String.self, forKey: .lutPath)
        lutIntensity = try c.decodeIfPresent(Double.self, forKey: .lutIntensity) ?? 100

        vignetteEnabled = try c.decodeIfPresent(Bool.self, forKey: .vignetteEnabled) ?? false
        vignetteExposure = try c.decodeIfPresent(Double.self, forKey: .vignetteExposure) ?? 0
        vignetteBlackPoint = try c.decodeIfPresent(Double.self, forKey: .vignetteBlackPoint) ?? 0
        vignetteSoftness = try c.decodeIfPresent(Double.self, forKey: .vignetteSoftness) ?? 60
        vignetteSize = try c.decodeIfPresent(Double.self, forKey: .vignetteSize) ?? 100
        vignetteRoundness = try c.decodeIfPresent(Double.self, forKey: .vignetteRoundness) ?? 0
        vignetteRotation = try c.decodeIfPresent(Double.self, forKey: .vignetteRotation) ?? 0
        vignetteCenterX = try c.decodeIfPresent(Double.self, forKey: .vignetteCenterX) ?? 50
        vignetteCenterY = try c.decodeIfPresent(Double.self, forKey: .vignetteCenterY) ?? 50
        vignetteHighlights = try c.decodeIfPresent(Double.self, forKey: .vignetteHighlights) ?? 0

        sharpenEnabled = try c.decodeIfPresent(Bool.self, forKey: .sharpenEnabled) ?? false
        sharpenIntensity = try c.decodeIfPresent(Double.self, forKey: .sharpenIntensity) ?? 0
        sharpenRadius = try c.decodeIfPresent(Double.self, forKey: .sharpenRadius) ?? 1.4

        grainEnabled = try c.decodeIfPresent(Bool.self, forKey: .grainEnabled) ?? false
        grainSize = try c.decodeIfPresent(Double.self, forKey: .grainSize) ?? 50
        grainIntensity = try c.decodeIfPresent(Double.self, forKey: .grainIntensity) ?? 0

        denoiseEnabled = try c.decodeIfPresent(Bool.self, forKey: .denoiseEnabled) ?? false
        denoiseLuminance = try c.decodeIfPresent(Double.self, forKey: .denoiseLuminance) ?? 0
        denoiseColor = try c.decodeIfPresent(Double.self, forKey: .denoiseColor) ?? 0

        invertColors = try c.decodeIfPresent(Bool.self, forKey: .invertColors) ?? false
        intensity = try c.decodeIfPresent(Double.self, forKey: .intensity) ?? 100
    }

    var isIdentity: Bool {
        if intensity == 0 { return true }
        let wbClean = !whiteBalanceEnabled || (temperature == 0 && tint == 0)
        let basicClean = !basicEnabled || (
            exposure == 0 && highlights == 0 && shadows == 0 &&
            brightness == 0 && contrast == 0 && blackPoint == 0 &&
            whites == 0 && texture == 0 && clarity == 0
        )
        let scClarityClean = !selectiveClarityEnabled || (clarityShadows == 0 && clarityMidtones == 0 && clarityHighlights == 0)
        let hsClean = !hueSaturationEnabled || (hue == 0 && saturation == 0 && vibrance == 0)
        let scClean = !selectiveColorEnabled || selectiveColor.isIdentity
        let cbClean = !colorBalanceEnabled || colorBalance.isIdentity
        let lvClean = !levelsEnabled || levels.isIdentity
        let cvClean = !curvesEnabled || curves.isIdentity
        let rcClean = replaceColor.isIdentity
        let fadeClean = !fadeEnabled || (fadeBlacks == 0 && fadeWhites == 0)
        let bwClean = blackAndWhite.isIdentity
        let monoClean = !monochromeEnabled || monochromeIntensity == 0
        let cmClean = !channelMixerEnabled || channelMixer.isIdentity
        let lutClean = !lutEnabled || lutPath == nil
        let vigClean = !vignetteEnabled || vignetteExposure == 0
        let shClean = !sharpenEnabled || sharpenIntensity == 0
        let grClean = !grainEnabled || grainIntensity == 0
        let dnClean = !denoiseEnabled || (denoiseLuminance == 0 && denoiseColor == 0)
        return wbClean && basicClean && scClarityClean && hsClean && scClean &&
               cbClean && lvClean && cvClean && rcClean && fadeClean && bwClean &&
               monoClean && cmClean && lutClean && vigClean && shClean && grClean &&
               dnClean && !invertColors
    }

    mutating func clampAll() {
        temperature = EditSliderRange.clamp(temperature, to: EditSliderRange.bipolar)
        tint = EditSliderRange.clamp(tint, to: EditSliderRange.bipolar)

        exposure = EditSliderRange.clamp(exposure, to: EditSliderRange.exposure)
        highlights = EditSliderRange.clamp(highlights, to: EditSliderRange.bipolar)
        shadows = EditSliderRange.clamp(shadows, to: EditSliderRange.bipolar)
        brightness = EditSliderRange.clamp(brightness, to: EditSliderRange.bipolar)
        contrast = EditSliderRange.clamp(contrast, to: EditSliderRange.bipolar)
        blackPoint = EditSliderRange.clamp(blackPoint, to: EditSliderRange.bipolar)
        whites = EditSliderRange.clamp(whites, to: EditSliderRange.bipolar)
        texture = EditSliderRange.clamp(texture, to: EditSliderRange.bipolar)
        clarity = EditSliderRange.clamp(clarity, to: EditSliderRange.bipolar)

        clarityShadows = EditSliderRange.clamp(clarityShadows, to: EditSliderRange.bipolar)
        clarityMidtones = EditSliderRange.clamp(clarityMidtones, to: EditSliderRange.bipolar)
        clarityHighlights = EditSliderRange.clamp(clarityHighlights, to: EditSliderRange.bipolar)

        hue = EditSliderRange.clamp(hue, to: EditSliderRange.bipolar)
        saturation = EditSliderRange.clamp(saturation, to: EditSliderRange.bipolar)
        vibrance = EditSliderRange.clamp(vibrance, to: EditSliderRange.bipolar)

        selectiveColor.clampAll()
        colorBalance.clampAll()
        levels.clampAll()
        replaceColor.clampAll()

        fadeBlacks = EditSliderRange.clamp(fadeBlacks, to: EditSliderRange.unipolar)
        fadeWhites = EditSliderRange.clamp(fadeWhites, to: EditSliderRange.unipolar)

        blackAndWhite.clampAll()
        monochromeIntensity = EditSliderRange.clamp(monochromeIntensity, to: EditSliderRange.unipolar)
        channelMixer.clampAll()
        lutIntensity = EditSliderRange.clamp(lutIntensity, to: EditSliderRange.unipolar)

        vignetteExposure = EditSliderRange.clamp(vignetteExposure, to: EditSliderRange.bipolar)
        vignetteBlackPoint = EditSliderRange.clamp(vignetteBlackPoint, to: EditSliderRange.unipolar)
        vignetteSoftness = EditSliderRange.clamp(vignetteSoftness, to: EditSliderRange.unipolar)
        vignetteSize = EditSliderRange.clamp(vignetteSize, to: EditSliderRange.vignetteSize)
        vignetteRoundness = EditSliderRange.clamp(vignetteRoundness, to: EditSliderRange.bipolar)
        vignetteRotation = EditSliderRange.clamp(vignetteRotation, to: EditSliderRange.rotationDegrees)
        vignetteCenterX = EditSliderRange.clamp(vignetteCenterX, to: EditSliderRange.unipolar)
        vignetteCenterY = EditSliderRange.clamp(vignetteCenterY, to: EditSliderRange.unipolar)
        vignetteHighlights = EditSliderRange.clamp(vignetteHighlights, to: EditSliderRange.unipolar)

        sharpenIntensity = EditSliderRange.clamp(sharpenIntensity, to: EditSliderRange.unipolar)
        sharpenRadius = min(max(sharpenRadius, 0.5), 4.0)

        grainSize = EditSliderRange.clamp(grainSize, to: EditSliderRange.grainSize)
        grainIntensity = EditSliderRange.clamp(grainIntensity, to: EditSliderRange.unipolar)
        denoiseLuminance = EditSliderRange.clamp(denoiseLuminance, to: EditSliderRange.unipolar)
        denoiseColor = EditSliderRange.clamp(denoiseColor, to: EditSliderRange.unipolar)
        intensity = EditSliderRange.clamp(intensity, to: EditSliderRange.unipolar)
    }

    func clamped() -> AdjustmentSet {
        var copy = self
        copy.clampAll()
        return copy
    }
}

// MARK: - SelectiveMaskLayer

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

    // Geometry for Linear / Radial gradients (normalized 0...1 top-left origin image coords)
    var startPoint: NormalizedPoint = NormalizedPoint(x: 0.5, y: 0.85)
    var endPoint: NormalizedPoint = NormalizedPoint(x: 0.5, y: 0.35)
    var center: NormalizedPoint = NormalizedPoint(x: 0.5, y: 0.5)
    var radiusX: Double = 0.42
    var radiusY: Double = 0.42

    // Range parameters for Color Range & Luminance Range masks
    var targetHue: Double = 0.55        // 0...1 hue
    var colorRangeSoftness: Double = 35 // 0...100
    var luminanceMin: Double = 0.55     // 0...1
    var luminanceMax: Double = 1.0      // 0...1

    // Manual brush mask strokes
    var brushStrokes: [BrushStroke] = []

    // Specific person targeting (.peoplePerson) & click/box object points (.objectSelect)
    var targetPersonName: String? = nil
    var objectPoints: [NormalizedPoint] = []

    // Composite sub-masks combined sequentially (Add / Subtract / Intersect)
    var subMasks: [CompositeSubMask] = []

    // Full Photomator adjustment stack scoped to this layer
    var adjustments: AdjustmentSet = AdjustmentSet()

    init(
        id: UUID = UUID(),
        name: String,
        kind: SelectiveMaskKind,
        isEnabled: Bool = true,
        inverted: Bool = false,
        opacity: Double = 100,
        feather: Double = 50,
        startPoint: NormalizedPoint = NormalizedPoint(x: 0.5, y: 0.85),
        endPoint: NormalizedPoint = NormalizedPoint(x: 0.5, y: 0.35),
        center: NormalizedPoint = NormalizedPoint(x: 0.5, y: 0.5),
        radiusX: Double = 0.42,
        radiusY: Double = 0.42,
        targetHue: Double = 0.55,
        colorRangeSoftness: Double = 35,
        luminanceMin: Double = 0.55,
        luminanceMax: Double = 1.0,
        brushStrokes: [BrushStroke] = [],
        targetPersonName: String? = nil,
        objectPoints: [NormalizedPoint] = [],
        subMasks: [CompositeSubMask] = [],
        adjustments: AdjustmentSet = AdjustmentSet()
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.isEnabled = isEnabled
        self.inverted = inverted
        self.opacity = opacity
        self.feather = feather
        self.startPoint = startPoint
        self.endPoint = endPoint
        self.center = center
        self.radiusX = radiusX
        self.radiusY = radiusY
        self.targetHue = targetHue
        self.colorRangeSoftness = colorRangeSoftness
        self.luminanceMin = luminanceMin
        self.luminanceMax = luminanceMax
        self.brushStrokes = brushStrokes
        self.targetPersonName = targetPersonName
        self.objectPoints = objectPoints
        self.subMasks = subMasks
        self.adjustments = adjustments
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Mask"
        kind = try c.decodeIfPresent(SelectiveMaskKind.self, forKey: .kind) ?? .brush
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        inverted = try c.decodeIfPresent(Bool.self, forKey: .inverted) ?? false
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 100
        feather = try c.decodeIfPresent(Double.self, forKey: .feather) ?? 50
        startPoint = try c.decodeIfPresent(NormalizedPoint.self, forKey: .startPoint) ?? NormalizedPoint(x: 0.5, y: 0.85)
        endPoint = try c.decodeIfPresent(NormalizedPoint.self, forKey: .endPoint) ?? NormalizedPoint(x: 0.5, y: 0.35)
        center = try c.decodeIfPresent(NormalizedPoint.self, forKey: .center) ?? NormalizedPoint(x: 0.5, y: 0.5)
        radiusX = try c.decodeIfPresent(Double.self, forKey: .radiusX) ?? 0.42
        radiusY = try c.decodeIfPresent(Double.self, forKey: .radiusY) ?? 0.42
        targetHue = try c.decodeIfPresent(Double.self, forKey: .targetHue) ?? 0.55
        colorRangeSoftness = try c.decodeIfPresent(Double.self, forKey: .colorRangeSoftness) ?? 35
        luminanceMin = try c.decodeIfPresent(Double.self, forKey: .luminanceMin) ?? 0.55
        luminanceMax = try c.decodeIfPresent(Double.self, forKey: .luminanceMax) ?? 1.0
        brushStrokes = try c.decodeIfPresent([BrushStroke].self, forKey: .brushStrokes) ?? []
        targetPersonName = try c.decodeIfPresent(String.self, forKey: .targetPersonName)
        objectPoints = try c.decodeIfPresent([NormalizedPoint].self, forKey: .objectPoints) ?? []
        subMasks = try c.decodeIfPresent([CompositeSubMask].self, forKey: .subMasks) ?? []
        adjustments = try c.decodeIfPresent(AdjustmentSet.self, forKey: .adjustments) ?? AdjustmentSet()
    }

    static func makeDefault(kind: SelectiveMaskKind, inverted: Bool = false) -> SelectiveMaskLayer {
        switch kind {
        case .adjustments:
            return SelectiveMaskLayer(name: "Adjustments", kind: kind, inverted: false, feather: 0)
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
        case .brush:
            return SelectiveMaskLayer(
                name: "Brush",
                kind: kind,
                inverted: inverted,
                feather: 25
            )
        case .sky:
            return SelectiveMaskLayer(name: "Sky", kind: kind, inverted: inverted, feather: 25)
        case .subject:
            return SelectiveMaskLayer(name: "Subject", kind: kind, inverted: inverted, feather: 15)
        case .background:
            return SelectiveMaskLayer(name: "Background", kind: kind, inverted: inverted, feather: 15)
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
            return SelectiveMaskLayer(name: "All People", kind: kind, inverted: inverted, feather: 15)
        case .peopleFaces:
            return SelectiveMaskLayer(name: "Faces", kind: kind, inverted: inverted, feather: 25)
        case .peoplePerson:
            return SelectiveMaskLayer(name: "Person", kind: kind, inverted: inverted, feather: 18)
        case .objectSelect:
            return SelectiveMaskLayer(name: "Object", kind: kind, inverted: inverted, feather: 15)
        }
    }
}

// MARK: - PhotoEditRecipe (Root Sidecar Model)

struct PhotoEditRecipe: Codable, Hashable, Sendable {
    var schemaVersion: Int = 2

    /// Base "Image Layer" adjustments (Photomator's bottom layer).
    var base: AdjustmentSet = AdjustmentSet()

    /// Stacked selective adjustment & mask layers rendered on top of `base`.
    var masks: [SelectiveMaskLayer] = []

    // Geometry, Crop & Overlays
    var cropRect: NormalizedRect = .full
    var cropAspectPreset: CropAspectPreset = .original
    var cropOverlayStyle: CropOverlayStyle = .ruleOfThirds
    var cropOverlayVisibility: CropOverlayVisibility = .always
    var straightenAngle: Double = 0       // -45...45 degrees
    var rotationQuarterTurns: Int = 0     // 0, 1, 2, 3 (90° clockwise steps)
    var flipHorizontal: Bool = false
    var flipVertical: Bool = false
    var perspectiveVertical: Double = 0   // -100...100
    var perspectiveHorizontal: Double = 0 // -100...100

    // Processing Toggles
    var smartDeband: Bool = false
    var hdrEnabled: Bool = false
    var superResolutionEnabled: Bool = false
    var appliedPresetName: String? = nil

    // Non-Destructive Retouching Strokes (applied before tone/color adjustments)
    var repairStrokes: [RepairStroke] = []
    var cloneStrokes: [CloneStroke] = []

    // Camera & Lens Correction
    var lensCorrectionEnabled: Bool = true
    var lensVignetteCorrection: Double = 100     // 0...100%
    var chromaticAberrationEnabled: Bool = true
    var lensDistortion: Double = 0               // -100...100% (manual barrel ↔ pincushion)

    static let identity = PhotoEditRecipe()

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 2
        base = try c.decodeIfPresent(AdjustmentSet.self, forKey: .base) ?? AdjustmentSet()
        masks = try c.decodeIfPresent([SelectiveMaskLayer].self, forKey: .masks) ?? []
        cropRect = try c.decodeIfPresent(NormalizedRect.self, forKey: .cropRect) ?? .full
        cropAspectPreset = try c.decodeIfPresent(CropAspectPreset.self, forKey: .cropAspectPreset) ?? .original
        cropOverlayStyle = try c.decodeIfPresent(CropOverlayStyle.self, forKey: .cropOverlayStyle) ?? .ruleOfThirds
        cropOverlayVisibility = try c.decodeIfPresent(CropOverlayVisibility.self, forKey: .cropOverlayVisibility) ?? .always
        straightenAngle = try c.decodeIfPresent(Double.self, forKey: .straightenAngle) ?? 0
        rotationQuarterTurns = try c.decodeIfPresent(Int.self, forKey: .rotationQuarterTurns) ?? 0
        flipHorizontal = try c.decodeIfPresent(Bool.self, forKey: .flipHorizontal) ?? false
        flipVertical = try c.decodeIfPresent(Bool.self, forKey: .flipVertical) ?? false
        perspectiveVertical = try c.decodeIfPresent(Double.self, forKey: .perspectiveVertical) ?? 0
        perspectiveHorizontal = try c.decodeIfPresent(Double.self, forKey: .perspectiveHorizontal) ?? 0
        smartDeband = try c.decodeIfPresent(Bool.self, forKey: .smartDeband) ?? false
        hdrEnabled = try c.decodeIfPresent(Bool.self, forKey: .hdrEnabled) ?? false
        superResolutionEnabled = try c.decodeIfPresent(Bool.self, forKey: .superResolutionEnabled) ?? false
        appliedPresetName = try c.decodeIfPresent(String.self, forKey: .appliedPresetName)
        repairStrokes = try c.decodeIfPresent([RepairStroke].self, forKey: .repairStrokes) ?? []
        cloneStrokes = try c.decodeIfPresent([CloneStroke].self, forKey: .cloneStrokes) ?? []
        lensCorrectionEnabled = try c.decodeIfPresent(Bool.self, forKey: .lensCorrectionEnabled) ?? true
        lensVignetteCorrection = try c.decodeIfPresent(Double.self, forKey: .lensVignetteCorrection) ?? 100
        chromaticAberrationEnabled = try c.decodeIfPresent(Bool.self, forKey: .chromaticAberrationEnabled) ?? true
        lensDistortion = try c.decodeIfPresent(Double.self, forKey: .lensDistortion) ?? 0
    }

    // MARK: Ergonomic Forwarding Properties to `base` (Image Layer)

    var exposure: Double {
        get { base.exposure }
        set { base.exposure = newValue; if newValue != 0 { base.basicEnabled = true } }
    }
    var brightness: Double {
        get { base.brightness }
        set { base.brightness = newValue; if newValue != 0 { base.basicEnabled = true } }
    }
    var contrast: Double {
        get { base.contrast }
        set { base.contrast = newValue; if newValue != 0 { base.basicEnabled = true } }
    }
    var highlights: Double {
        get { base.highlights }
        set { base.highlights = newValue; if newValue != 0 { base.basicEnabled = true } }
    }
    var shadows: Double {
        get { base.shadows }
        set { base.shadows = newValue; if newValue != 0 { base.basicEnabled = true } }
    }
    var whites: Double {
        get { base.whites }
        set { base.whites = newValue; if newValue != 0 { base.basicEnabled = true } }
    }
    var blackPoint: Double {
        get { base.blackPoint }
        set { base.blackPoint = newValue; if newValue != 0 { base.basicEnabled = true } }
    }
    var texture: Double {
        get { base.texture }
        set { base.texture = newValue; if newValue != 0 { base.basicEnabled = true } }
    }
    var clarity: Double {
        get { base.clarity }
        set { base.clarity = newValue; if newValue != 0 { base.basicEnabled = true } }
    }
    var fade: Double {
        get { base.fadeBlacks }
        set { base.fadeBlacks = newValue; if newValue != 0 { base.fadeEnabled = true } }
    }
    var temperature: Double {
        get { base.temperature }
        set { base.temperature = newValue; if newValue != 0 { base.whiteBalanceEnabled = true } }
    }
    var tint: Double {
        get { base.tint }
        set { base.tint = newValue; if newValue != 0 { base.whiteBalanceEnabled = true } }
    }
    var vibrance: Double {
        get { base.vibrance }
        set { base.vibrance = newValue; if newValue != 0 { base.hueSaturationEnabled = true } }
    }
    var saturation: Double {
        get { base.saturation }
        set { base.saturation = newValue; if newValue != 0 { base.hueSaturationEnabled = true } }
    }
    var hue: Double {
        get { base.hue }
        set { base.hue = newValue; if newValue != 0 { base.hueSaturationEnabled = true } }
    }
    var blackAndWhite: BlackAndWhiteSettings {
        get { base.blackAndWhite }
        set { base.blackAndWhite = newValue }
    }
    var monochromeIntensity: Double {
        get { base.monochromeIntensity }
        set { base.monochromeIntensity = newValue; if newValue != 0 { base.monochromeEnabled = true } }
    }
    var invertColors: Bool {
        get { base.invertColors }
        set { base.invertColors = newValue }
    }
    var sharpen: Double {
        get { base.sharpenIntensity }
        set { base.sharpenIntensity = newValue; if newValue != 0 { base.sharpenEnabled = true } }
    }
    var vignette: Double {
        get { base.vignetteExposure }
        set { base.vignetteExposure = newValue; if newValue != 0 { base.vignetteEnabled = true } }
    }
    var vignetteSoftness: Double {
        get { base.vignetteSoftness }
        set { base.vignetteSoftness = newValue }
    }
    var vignetteBlackPoint: Double {
        get { base.vignetteBlackPoint }
        set { base.vignetteBlackPoint = newValue }
    }
    var grain: Double {
        get { base.grainIntensity }
        set { base.grainIntensity = newValue; if newValue != 0 { base.grainEnabled = true } }
    }
    var lutPath: String? {
        get { base.lutPath }
        set { base.lutPath = newValue; if newValue != nil { base.lutEnabled = true } }
    }
    var lutIntensity: Double {
        get { base.lutIntensity }
        set { base.lutIntensity = newValue }
    }

    var isIdentity: Bool {
        base.isIdentity && masks.isEmpty &&
        repairStrokes.isEmpty && cloneStrokes.isEmpty &&
        !smartDeband && !hdrEnabled && !superResolutionEnabled &&
        lensCorrectionEnabled && lensVignetteCorrection == 100 &&
        chromaticAberrationEnabled && lensDistortion == 0 &&
        cropRect.isFull && straightenAngle == 0 && (rotationQuarterTurns % 4 == 0) &&
        !flipHorizontal && !flipVertical &&
        perspectiveVertical == 0 && perspectiveHorizontal == 0
    }

    mutating func clampAll() {
        base.clampAll()
        for i in masks.indices {
            masks[i].opacity = EditSliderRange.clamp(masks[i].opacity, to: EditSliderRange.unipolar)
            masks[i].feather = EditSliderRange.clamp(masks[i].feather, to: EditSliderRange.unipolar)
            masks[i].adjustments.clampAll()
        }
        cropRect.clampToUnit()
        straightenAngle = EditSliderRange.clamp(straightenAngle, to: EditSliderRange.straighten)
        perspectiveVertical = EditSliderRange.clamp(perspectiveVertical, to: EditSliderRange.bipolar)
        perspectiveHorizontal = EditSliderRange.clamp(perspectiveHorizontal, to: EditSliderRange.bipolar)
        lensVignetteCorrection = EditSliderRange.clamp(lensVignetteCorrection, to: EditSliderRange.unipolar)
        lensDistortion = EditSliderRange.clamp(lensDistortion, to: EditSliderRange.bipolar)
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
                r.blackAndWhite = BlackAndWhiteSettings(isEnabled: true, red: 15, green: 5, blue: -15, tone: 0, intensity: 100, contrast: 15)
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
