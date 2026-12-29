//
//  UserPreferences.swift
//  PhotomatorSort
//
//  Keeps last-used source/destination folders and filter rule across launches.
//

import Foundation
import SwiftUI

enum HapticProfile: String, Codable, CaseIterable, Identifiable, Sendable {
    case lightTick = "Light Tick"
    case doubleClick = "Double Click"
    case heavyPulse = "Heavy Pulse"

    var id: String { rawValue }
}

enum GlassTranslucencyMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard = "Standard Liquid Glass"
    case subtle = "Subtle Blur"
    case ultraGlass = "Ultra Translucent"
    case opaque = "Solid Opaque"

    var id: String { rawValue }
}

enum AppIconStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case system = "Auto (System Light / Dark)"
    case light = "Always Light"
    case dark = "Always Dark"

    var id: String { rawValue }
}

enum CustomAccentColor: String, Codable, CaseIterable, Identifiable, Sendable {
    case system = "System Accent"
    case emerald = "Emerald Green"
    case ocean = "Ocean Blue"
    case amber = "Sunset Amber"
    case purple = "Electric Purple"
    case pink = "Neon Pink"

    var id: String { rawValue }

    @MainActor
    var color: SwiftUI.Color {
        switch self {
        case .system: return SwiftUI.Color.accentColor
        case .emerald: return SwiftUI.Color(red: 0.196, green: 0.776, blue: 0.408)
        case .ocean: return SwiftUI.Color(red: 0.040, green: 0.518, blue: 1.000)
        case .amber: return SwiftUI.Color(red: 1.000, green: 0.624, blue: 0.039)
        case .purple: return SwiftUI.Color(red: 0.749, green: 0.353, blue: 0.949)
        case .pink: return SwiftUI.Color(red: 1.000, green: 0.216, blue: 0.373)
        }
    }
}

@MainActor
final class UserPreferences: ObservableObject {
    static let shared = UserPreferences()

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    @Published var lastSourceDirectoryIDs: [String] = []
    @Published var lastLooseFilePaths: [String] = []
    @Published var lastDestinationDirectoryID: String?
    @Published var lastFilterRule: PhotoFilterRule = .allPhotos
    @Published var isInspectorOpen: Bool = true
    @Published var showAdvancedEXIF: Bool = false
    @Published var speedCullingEnabled: Bool = false {
        didSet { save() }
    }
    @Published var liveFolderWatchingEnabled: Bool = true {
        didSet { save() }
    }

    /// Whether the auto-advance flow should fire a haptic pulse on
    /// every rating / flag / tag change. Defaults to `false` so users
    /// with non-Force-Touch trackpads aren't surprised by a system
    /// sound. Has no effect unless `speedCullingEnabled` is also on.
    @Published var autoAdvanceHapticEnabled: Bool = false {
        didSet { save() }
    }

    /// Whether the auto-advance flow should play a short system sound
    /// on every rating / flag / tag change. Defaults to `false`; this
    /// is the reliable feedback channel for desktop Macs whose
    /// trackpad doesn't support `NSHapticFeedbackManager`. Has no
    /// effect unless `speedCullingEnabled` is also on.
    @Published var autoAdvanceSoundEnabled: Bool = false {
        didSet { save() }
    }

    /// Hotkey the user can press to toggle the master auto-advance
    /// switch without opening Settings. `nil` = no binding.
    @Published var autoAdvanceToggleHotkey: String? = nil {
        didSet { save() }
    }

    // MARK: - Appearance & Haptics
    @Published var appIconStyle: AppIconStyle = .system {
        didSet {
            save()
            DispatchQueue.main.async {
                AppIconManager.shared.updateDockIcon()
            }
        }
    }
    @Published var customAccent: CustomAccentColor = .system {
        didSet { save() }
    }
    @Published var glassTranslucency: GlassTranslucencyMode = .standard {
        didSet { save() }
    }
    @Published var highContrastEnabled: Bool = false {
        didSet { save() }
    }
    @Published var hapticProfileFlag: HapticProfile = .heavyPulse {
        didSet { save() }
    }
    @Published var hapticProfileReject: HapticProfile = .doubleClick {
        didSet { save() }
    }
    @Published var hapticProfileRating: HapticProfile = .lightTick {
        didSet { save() }
    }

    // MARK: - Auto Tagging

    /// Master toggle for auto-tagging. When enabled, suggestions are
    /// evaluated when a photo is focused in the large viewer.
    @Published var autoTaggingEnabled: Bool = true {
        didSet { save() }
    }

    /// ID of the tag pack the user has most recently activated. Empty when
    /// the user has never picked a pack or has cleared all tags manually.
    @Published var activeTagPackID: String = TagPack.defaultPackID

    /// Set to true once the first-launch onboarding flow finishes. Re-runnable
    /// any time from the Help menu (Show Welcome Guide…).
    @Published var hasCompletedOnboarding: Bool = false

    @Published var tagManagerHotkey: String = "cmd+t"
    @Published var ruleEditorHotkey: String = "cmd+r"
    @Published var openSourceHotkey: String = "cmd+o"
    @Published var aiVisionHotkey: String? = "cmd+shift+a"
    @Published var photomatorHotkey: String? = "e"
    @Published var duckDevelopHotkey: String? = "d"

    // MARK: - IPTC / Copyright Embedding
    //
    // When the master toggle is on, these values are embedded into every
    // XMP sidecar written by the export pipeline so downstream DAM tools,
    // Lightroom, Photomator, etc. pick up the photographer, rights, and
    // contact info automatically.

    @Published var embedIPTCInExports: Bool = false

    /// Photographer / creator name. Maps to `dc:creator` in the XMP packet.
    @Published var iptcCreatorName: String = ""

    /// Copyright line, e.g. "© 2026 Jane Doe". Maps to `dc:rights`.
    @Published var iptcCopyrightNotice: String = ""

    /// Email address. Maps to `Iptc4xmpCore:CiEmailWork`.
    @Published var iptcContactEmail: String = ""

    /// Phone number. Maps to `Iptc4xmpCore:CiTelWork`.
    @Published var iptcContactPhone: String = ""

    /// Website URL. Maps to `Iptc4xmpCore:CiUrlWork`.
    @Published var iptcContactWebsite: String = ""

    /// Free-text usage terms, e.g. "Licensed for editorial use only."
    /// Maps to `xmpRights:UsageTerms`.
    @Published var iptcRightsUsageTerms: String = ""

    private enum Keys {
        static let sourceList  = "lastSourceDirectories"
        static let looseFiles  = "lastLooseFiles"
        static let source      = "lastSourceDirectory" // for migration
        static let destination = "lastDestinationDirectory"
        static let filter      = "lastFilterRule"
        static let isInspectorOpen = "isInspectorOpen"
        static let showAdvancedEXIF = "showAdvancedEXIF"
        static let activeTagPackID = "activeTagPackID"
        static let speedCullingEnabled = "speedCullingEnabled"
        static let liveFolderWatchingEnabled = "liveFolderWatchingEnabled"
        static let autoAdvanceHapticEnabled = "autoAdvanceHapticEnabled"
        static let autoAdvanceSoundEnabled = "autoAdvanceSoundEnabled"
        static let autoAdvanceToggleHotkey = "autoAdvanceToggleHotkey"

        // Appearance & Haptics
        static let appIconStyle = "appIconStyle"
        static let customAccent = "customAccent"
        static let glassTranslucency = "glassTranslucency"
        static let highContrastEnabled = "highContrastEnabled"
        static let hapticProfileFlag = "hapticProfileFlag"
        static let hapticProfileReject = "hapticProfileReject"
        static let hapticProfileRating = "hapticProfileRating"

        // Auto tagging
        static let autoTaggingEnabled = "autoTaggingEnabled"
        static let autoTaggingRules = "autoTaggingRules"
        static let hasCompletedOnboarding = "hasCompletedOnboarding"
        static let tagManagerHotkey = "tagManagerHotkey"
        static let ruleEditorHotkey = "ruleEditorHotkey"
        static let openSourceHotkey = "openSourceHotkey"
        static let aiVisionHotkey = "aiVisionHotkey"
        static let photomatorHotkey = "photomatorHotkey"
        static let duckDevelopHotkey = "duckDevelopHotkey"

        // IPTC / copyright
        static let embedIPTCInExports     = "embedIPTCInExports"
        static let iptcCreatorName        = "iptcCreatorName"
        static let iptcCopyrightNotice    = "iptcCopyrightNotice"
        static let iptcContactEmail       = "iptcContactEmail"
        static let iptcContactPhone       = "iptcContactPhone"
        static let iptcContactWebsite     = "iptcContactWebsite"
        static let iptcRightsUsageTerms   = "iptcRightsUsageTerms"
    }

    // MARK: - Persistence

    /// Debounced save. During initialization multiple properties fire
    /// `didSet` in quick succession; without debouncing, every property
    /// change would trigger a full UserDefaults flush.
    private var saveTask: Task<Void, Never>?
    private var isSuppressingSave = false

    func save() {
        guard !isSuppressingSave else { return }
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000) // 150ms debounce
            guard !Task.isCancelled, let self else { return }
            self.performSave()
        }
    }

    /// Escape hatch for callers (e.g. user picks a folder) that need to
    /// flush immediately, bypassing the debounce window.
    func saveImmediately() {
        saveTask?.cancel()
        performSave()
    }

    private func performSave() {
        defaults.set(lastSourceDirectoryIDs, forKey: Keys.sourceList)
        defaults.set(lastLooseFilePaths, forKey: Keys.looseFiles)
        defaults.set(lastDestinationDirectoryID, forKey: Keys.destination)
        defaults.set(lastFilterRule.rawValue, forKey: Keys.filter)
        defaults.set(isInspectorOpen, forKey: Keys.isInspectorOpen)
        defaults.set(showAdvancedEXIF, forKey: Keys.showAdvancedEXIF)
        defaults.set(activeTagPackID, forKey: Keys.activeTagPackID)
        defaults.set(speedCullingEnabled, forKey: Keys.speedCullingEnabled)
        defaults.set(liveFolderWatchingEnabled, forKey: Keys.liveFolderWatchingEnabled)
        defaults.set(autoAdvanceHapticEnabled, forKey: Keys.autoAdvanceHapticEnabled)
        defaults.set(autoAdvanceSoundEnabled, forKey: Keys.autoAdvanceSoundEnabled)
        defaults.set(autoAdvanceToggleHotkey, forKey: Keys.autoAdvanceToggleHotkey)

        // Appearance & Haptics
        defaults.set(appIconStyle.rawValue, forKey: Keys.appIconStyle)
        defaults.set(customAccent.rawValue, forKey: Keys.customAccent)
        defaults.set(glassTranslucency.rawValue, forKey: Keys.glassTranslucency)
        defaults.set(highContrastEnabled, forKey: Keys.highContrastEnabled)
        defaults.set(hapticProfileFlag.rawValue, forKey: Keys.hapticProfileFlag)
        defaults.set(hapticProfileReject.rawValue, forKey: Keys.hapticProfileReject)
        defaults.set(hapticProfileRating.rawValue, forKey: Keys.hapticProfileRating)

        // Auto tagging
        defaults.set(autoTaggingEnabled, forKey: Keys.autoTaggingEnabled)
        defaults.set(hasCompletedOnboarding, forKey: Keys.hasCompletedOnboarding)
        defaults.set(tagManagerHotkey, forKey: Keys.tagManagerHotkey)
        defaults.set(ruleEditorHotkey, forKey: Keys.ruleEditorHotkey)
        defaults.set(openSourceHotkey, forKey: Keys.openSourceHotkey)
        defaults.set(aiVisionHotkey, forKey: Keys.aiVisionHotkey)
        defaults.set(photomatorHotkey, forKey: Keys.photomatorHotkey)
        defaults.set(duckDevelopHotkey, forKey: Keys.duckDevelopHotkey)

        defaults.set(embedIPTCInExports, forKey: Keys.embedIPTCInExports)
        defaults.set(iptcCreatorName, forKey: Keys.iptcCreatorName)
        defaults.set(iptcCopyrightNotice, forKey: Keys.iptcCopyrightNotice)
        defaults.set(iptcContactEmail, forKey: Keys.iptcContactEmail)
        defaults.set(iptcContactPhone, forKey: Keys.iptcContactPhone)
        defaults.set(iptcContactWebsite, forKey: Keys.iptcContactWebsite)
        defaults.set(iptcRightsUsageTerms, forKey: Keys.iptcRightsUsageTerms)
    }

    private func load() {
        lastSourceDirectoryIDs = defaults.stringArray(forKey: Keys.sourceList) ?? []
        // Migration:
        if lastSourceDirectoryIDs.isEmpty, let oldSource = defaults.string(forKey: Keys.source) {
            lastSourceDirectoryIDs = [oldSource]
        }

        lastLooseFilePaths = defaults.stringArray(forKey: Keys.looseFiles) ?? []

        lastDestinationDirectoryID = defaults.string(forKey: Keys.destination)

        if let raw = defaults.string(forKey: Keys.filter),
           let rule = PhotoFilterRule(rawValue: raw) {
            lastFilterRule = rule
        }

        if defaults.object(forKey: Keys.isInspectorOpen) != nil {
            isInspectorOpen = defaults.bool(forKey: Keys.isInspectorOpen)
        } else {
            isInspectorOpen = true
        }
        showAdvancedEXIF = defaults.bool(forKey: Keys.showAdvancedEXIF)
        speedCullingEnabled = defaults.bool(forKey: Keys.speedCullingEnabled)
        if defaults.object(forKey: Keys.liveFolderWatchingEnabled) != nil {
            liveFolderWatchingEnabled = defaults.bool(forKey: Keys.liveFolderWatchingEnabled)
        } else {
            liveFolderWatchingEnabled = true
        }
        autoAdvanceHapticEnabled = defaults.bool(forKey: Keys.autoAdvanceHapticEnabled)
        autoAdvanceSoundEnabled = defaults.bool(forKey: Keys.autoAdvanceSoundEnabled)
        autoAdvanceToggleHotkey = defaults.string(forKey: Keys.autoAdvanceToggleHotkey)
        activeTagPackID = defaults.string(forKey: Keys.activeTagPackID) ?? TagPack.defaultPackID

        if let rawIcon = defaults.string(forKey: Keys.appIconStyle), let style = AppIconStyle(rawValue: rawIcon) {
            appIconStyle = style
        }
        if let rawAccent = defaults.string(forKey: Keys.customAccent), let acc = CustomAccentColor(rawValue: rawAccent) {
            customAccent = acc
        }
        if let rawGlass = defaults.string(forKey: Keys.glassTranslucency), let mode = GlassTranslucencyMode(rawValue: rawGlass) {
            glassTranslucency = mode
        }
        highContrastEnabled = defaults.bool(forKey: Keys.highContrastEnabled)
        if let rawFlag = defaults.string(forKey: Keys.hapticProfileFlag), let profile = HapticProfile(rawValue: rawFlag) {
            hapticProfileFlag = profile
        }
        if let rawReject = defaults.string(forKey: Keys.hapticProfileReject), let profile = HapticProfile(rawValue: rawReject) {
            hapticProfileReject = profile
        }
        if let rawRating = defaults.string(forKey: Keys.hapticProfileRating), let profile = HapticProfile(rawValue: rawRating) {
            hapticProfileRating = profile
        }

        // Auto tagging
        if defaults.object(forKey: Keys.autoTaggingEnabled) != nil {
            autoTaggingEnabled = defaults.bool(forKey: Keys.autoTaggingEnabled)
        }
        hasCompletedOnboarding = defaults.bool(forKey: Keys.hasCompletedOnboarding)

        tagManagerHotkey = defaults.string(forKey: Keys.tagManagerHotkey) ?? "cmd+t"
        ruleEditorHotkey = defaults.string(forKey: Keys.ruleEditorHotkey) ?? "cmd+r"
        openSourceHotkey = defaults.string(forKey: Keys.openSourceHotkey) ?? "cmd+o"
        if defaults.object(forKey: Keys.aiVisionHotkey) != nil {
            aiVisionHotkey = defaults.string(forKey: Keys.aiVisionHotkey)
        }
        photomatorHotkey = defaults.string(forKey: Keys.photomatorHotkey) ?? "e"
        duckDevelopHotkey = defaults.string(forKey: Keys.duckDevelopHotkey) ?? "d"

        embedIPTCInExports = defaults.bool(forKey: Keys.embedIPTCInExports)
        iptcCreatorName = defaults.string(forKey: Keys.iptcCreatorName) ?? ""
        iptcCopyrightNotice = defaults.string(forKey: Keys.iptcCopyrightNotice) ?? ""
        iptcContactEmail = defaults.string(forKey: Keys.iptcContactEmail) ?? ""
        iptcContactPhone = defaults.string(forKey: Keys.iptcContactPhone) ?? ""
        iptcContactWebsite = defaults.string(forKey: Keys.iptcContactWebsite) ?? ""
        iptcRightsUsageTerms = defaults.string(forKey: Keys.iptcRightsUsageTerms) ?? ""
    }

    func clear() {
        defaults.removeObject(forKey: Keys.sourceList)
        defaults.removeObject(forKey: Keys.looseFiles)
        defaults.removeObject(forKey: Keys.source)
        defaults.removeObject(forKey: Keys.destination)
        defaults.removeObject(forKey: Keys.filter)
        defaults.removeObject(forKey: Keys.isInspectorOpen)
        defaults.removeObject(forKey: Keys.showAdvancedEXIF)
        defaults.removeObject(forKey: Keys.activeTagPackID)
        defaults.removeObject(forKey: Keys.speedCullingEnabled)
        defaults.removeObject(forKey: Keys.liveFolderWatchingEnabled)
        defaults.removeObject(forKey: Keys.autoAdvanceHapticEnabled)
        defaults.removeObject(forKey: Keys.autoAdvanceSoundEnabled)
        defaults.removeObject(forKey: Keys.autoAdvanceToggleHotkey)

        // Auto tagging
        defaults.removeObject(forKey: Keys.autoTaggingEnabled)
        defaults.removeObject(forKey: Keys.hasCompletedOnboarding)
        defaults.removeObject(forKey: Keys.tagManagerHotkey)
        defaults.removeObject(forKey: Keys.ruleEditorHotkey)
        defaults.removeObject(forKey: Keys.openSourceHotkey)
        defaults.removeObject(forKey: Keys.aiVisionHotkey)
        defaults.removeObject(forKey: Keys.photomatorHotkey)
        defaults.removeObject(forKey: Keys.duckDevelopHotkey)

        defaults.removeObject(forKey: Keys.embedIPTCInExports)
        defaults.removeObject(forKey: Keys.iptcCreatorName)
        defaults.removeObject(forKey: Keys.iptcCopyrightNotice)
        defaults.removeObject(forKey: Keys.iptcContactEmail)
        defaults.removeObject(forKey: Keys.iptcContactPhone)
        defaults.removeObject(forKey: Keys.iptcContactWebsite)
        defaults.removeObject(forKey: Keys.iptcRightsUsageTerms)
        defaults.removeObject(forKey: Keys.appIconStyle)
        defaults.removeObject(forKey: Keys.customAccent)
        defaults.removeObject(forKey: Keys.glassTranslucency)
        defaults.removeObject(forKey: Keys.highContrastEnabled)
        defaults.removeObject(forKey: Keys.hapticProfileFlag)
        defaults.removeObject(forKey: Keys.hapticProfileReject)
        defaults.removeObject(forKey: Keys.hapticProfileRating)

        saveTask?.cancel()
        isSuppressingSave = true
        defer { isSuppressingSave = false }

        lastSourceDirectoryIDs = []
        lastLooseFilePaths = []
        lastDestinationDirectoryID = nil
        lastFilterRule = .allPhotos
        isInspectorOpen = false
        showAdvancedEXIF = false
        speedCullingEnabled = false
        liveFolderWatchingEnabled = true
        autoAdvanceHapticEnabled = false
        autoAdvanceSoundEnabled = false
        autoAdvanceToggleHotkey = nil
        activeTagPackID = TagPack.defaultPackID
        appIconStyle = .system
        customAccent = .system
        glassTranslucency = .standard
        highContrastEnabled = false
        hapticProfileFlag = .heavyPulse
        hapticProfileReject = .doubleClick
        hapticProfileRating = .lightTick

        // Auto tagging
        autoTaggingEnabled = true
        hasCompletedOnboarding = false
        tagManagerHotkey = "cmd+t"
        ruleEditorHotkey = "cmd+r"
        openSourceHotkey = "cmd+o"
        aiVisionHotkey = "cmd+shift+a"
        photomatorHotkey = "e"
        duckDevelopHotkey = "d"

        embedIPTCInExports = false
        iptcCreatorName = ""
        iptcCopyrightNotice = ""
        iptcContactEmail = ""
        iptcContactPhone = ""
        iptcContactWebsite = ""
        iptcRightsUsageTerms = ""
    }
}