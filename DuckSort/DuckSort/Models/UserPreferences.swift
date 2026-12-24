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

    private init() {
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
        UserDefaults.standard.set(lastSourceDirectoryIDs, forKey: Keys.sourceList)
        UserDefaults.standard.set(lastLooseFilePaths, forKey: Keys.looseFiles)
        UserDefaults.standard.set(lastDestinationDirectoryID, forKey: Keys.destination)
        UserDefaults.standard.set(lastFilterRule.rawValue, forKey: Keys.filter)
        UserDefaults.standard.set(isInspectorOpen, forKey: Keys.isInspectorOpen)
        UserDefaults.standard.set(showAdvancedEXIF, forKey: Keys.showAdvancedEXIF)
        UserDefaults.standard.set(activeTagPackID, forKey: Keys.activeTagPackID)
        UserDefaults.standard.set(speedCullingEnabled, forKey: Keys.speedCullingEnabled)
        UserDefaults.standard.set(liveFolderWatchingEnabled, forKey: Keys.liveFolderWatchingEnabled)
        UserDefaults.standard.set(autoAdvanceHapticEnabled, forKey: Keys.autoAdvanceHapticEnabled)
        UserDefaults.standard.set(autoAdvanceSoundEnabled, forKey: Keys.autoAdvanceSoundEnabled)
        UserDefaults.standard.set(autoAdvanceToggleHotkey, forKey: Keys.autoAdvanceToggleHotkey)

        // Appearance & Haptics
        UserDefaults.standard.set(appIconStyle.rawValue, forKey: Keys.appIconStyle)
        UserDefaults.standard.set(customAccent.rawValue, forKey: Keys.customAccent)
        UserDefaults.standard.set(glassTranslucency.rawValue, forKey: Keys.glassTranslucency)
        UserDefaults.standard.set(highContrastEnabled, forKey: Keys.highContrastEnabled)
        UserDefaults.standard.set(hapticProfileFlag.rawValue, forKey: Keys.hapticProfileFlag)
        UserDefaults.standard.set(hapticProfileReject.rawValue, forKey: Keys.hapticProfileReject)
        UserDefaults.standard.set(hapticProfileRating.rawValue, forKey: Keys.hapticProfileRating)

        // Auto tagging
        UserDefaults.standard.set(autoTaggingEnabled, forKey: Keys.autoTaggingEnabled)
        UserDefaults.standard.set(hasCompletedOnboarding, forKey: Keys.hasCompletedOnboarding)
        UserDefaults.standard.set(tagManagerHotkey, forKey: Keys.tagManagerHotkey)
        UserDefaults.standard.set(ruleEditorHotkey, forKey: Keys.ruleEditorHotkey)
        UserDefaults.standard.set(openSourceHotkey, forKey: Keys.openSourceHotkey)
        UserDefaults.standard.set(aiVisionHotkey, forKey: Keys.aiVisionHotkey)
        UserDefaults.standard.set(photomatorHotkey, forKey: Keys.photomatorHotkey)
        UserDefaults.standard.set(duckDevelopHotkey, forKey: Keys.duckDevelopHotkey)

        UserDefaults.standard.set(embedIPTCInExports, forKey: Keys.embedIPTCInExports)
        UserDefaults.standard.set(iptcCreatorName, forKey: Keys.iptcCreatorName)
        UserDefaults.standard.set(iptcCopyrightNotice, forKey: Keys.iptcCopyrightNotice)
        UserDefaults.standard.set(iptcContactEmail, forKey: Keys.iptcContactEmail)
        UserDefaults.standard.set(iptcContactPhone, forKey: Keys.iptcContactPhone)
        UserDefaults.standard.set(iptcContactWebsite, forKey: Keys.iptcContactWebsite)
        UserDefaults.standard.set(iptcRightsUsageTerms, forKey: Keys.iptcRightsUsageTerms)
    }

    private func load() {
        lastSourceDirectoryIDs = UserDefaults.standard.stringArray(forKey: Keys.sourceList) ?? []
        // Migration:
        if lastSourceDirectoryIDs.isEmpty, let oldSource = UserDefaults.standard.string(forKey: Keys.source) {
            lastSourceDirectoryIDs = [oldSource]
        }

        lastLooseFilePaths = UserDefaults.standard.stringArray(forKey: Keys.looseFiles) ?? []

        lastDestinationDirectoryID = UserDefaults.standard.string(forKey: Keys.destination)

        if let raw = UserDefaults.standard.string(forKey: Keys.filter),
           let rule = PhotoFilterRule(rawValue: raw) {
            lastFilterRule = rule
        }

        if UserDefaults.standard.object(forKey: Keys.isInspectorOpen) != nil {
            isInspectorOpen = UserDefaults.standard.bool(forKey: Keys.isInspectorOpen)
        } else {
            isInspectorOpen = true
        }
        showAdvancedEXIF = UserDefaults.standard.bool(forKey: Keys.showAdvancedEXIF)
        speedCullingEnabled = UserDefaults.standard.bool(forKey: Keys.speedCullingEnabled)
        if UserDefaults.standard.object(forKey: Keys.liveFolderWatchingEnabled) != nil {
            liveFolderWatchingEnabled = UserDefaults.standard.bool(forKey: Keys.liveFolderWatchingEnabled)
        } else {
            liveFolderWatchingEnabled = true
        }
        autoAdvanceHapticEnabled = UserDefaults.standard.bool(forKey: Keys.autoAdvanceHapticEnabled)
        autoAdvanceSoundEnabled = UserDefaults.standard.bool(forKey: Keys.autoAdvanceSoundEnabled)
        autoAdvanceToggleHotkey = UserDefaults.standard.string(forKey: Keys.autoAdvanceToggleHotkey)
        activeTagPackID = UserDefaults.standard.string(forKey: Keys.activeTagPackID) ?? TagPack.defaultPackID

        if let rawIcon = UserDefaults.standard.string(forKey: Keys.appIconStyle), let style = AppIconStyle(rawValue: rawIcon) {
            appIconStyle = style
        }
        if let rawAccent = UserDefaults.standard.string(forKey: Keys.customAccent), let acc = CustomAccentColor(rawValue: rawAccent) {
            customAccent = acc
        }
        if let rawGlass = UserDefaults.standard.string(forKey: Keys.glassTranslucency), let mode = GlassTranslucencyMode(rawValue: rawGlass) {
            glassTranslucency = mode
        }
        highContrastEnabled = UserDefaults.standard.bool(forKey: Keys.highContrastEnabled)
        if let rawFlag = UserDefaults.standard.string(forKey: Keys.hapticProfileFlag), let profile = HapticProfile(rawValue: rawFlag) {
            hapticProfileFlag = profile
        }
        if let rawReject = UserDefaults.standard.string(forKey: Keys.hapticProfileReject), let profile = HapticProfile(rawValue: rawReject) {
            hapticProfileReject = profile
        }
        if let rawRating = UserDefaults.standard.string(forKey: Keys.hapticProfileRating), let profile = HapticProfile(rawValue: rawRating) {
            hapticProfileRating = profile
        }

        // Auto tagging
        if UserDefaults.standard.object(forKey: Keys.autoTaggingEnabled) != nil {
            autoTaggingEnabled = UserDefaults.standard.bool(forKey: Keys.autoTaggingEnabled)
        }
        hasCompletedOnboarding = UserDefaults.standard.bool(forKey: Keys.hasCompletedOnboarding)

        tagManagerHotkey = UserDefaults.standard.string(forKey: Keys.tagManagerHotkey) ?? "cmd+t"
        ruleEditorHotkey = UserDefaults.standard.string(forKey: Keys.ruleEditorHotkey) ?? "cmd+r"
        openSourceHotkey = UserDefaults.standard.string(forKey: Keys.openSourceHotkey) ?? "cmd+o"
        if UserDefaults.standard.object(forKey: Keys.aiVisionHotkey) != nil {
            aiVisionHotkey = UserDefaults.standard.string(forKey: Keys.aiVisionHotkey)
        }
        photomatorHotkey = UserDefaults.standard.string(forKey: Keys.photomatorHotkey) ?? "e"
        duckDevelopHotkey = UserDefaults.standard.string(forKey: Keys.duckDevelopHotkey) ?? "d"

        embedIPTCInExports = UserDefaults.standard.bool(forKey: Keys.embedIPTCInExports)
        iptcCreatorName = UserDefaults.standard.string(forKey: Keys.iptcCreatorName) ?? ""
        iptcCopyrightNotice = UserDefaults.standard.string(forKey: Keys.iptcCopyrightNotice) ?? ""
        iptcContactEmail = UserDefaults.standard.string(forKey: Keys.iptcContactEmail) ?? ""
        iptcContactPhone = UserDefaults.standard.string(forKey: Keys.iptcContactPhone) ?? ""
        iptcContactWebsite = UserDefaults.standard.string(forKey: Keys.iptcContactWebsite) ?? ""
        iptcRightsUsageTerms = UserDefaults.standard.string(forKey: Keys.iptcRightsUsageTerms) ?? ""
    }

    func clear() {
        UserDefaults.standard.removeObject(forKey: Keys.sourceList)
        UserDefaults.standard.removeObject(forKey: Keys.looseFiles)
        UserDefaults.standard.removeObject(forKey: Keys.source)
        UserDefaults.standard.removeObject(forKey: Keys.destination)
        UserDefaults.standard.removeObject(forKey: Keys.filter)
        UserDefaults.standard.removeObject(forKey: Keys.isInspectorOpen)
        UserDefaults.standard.removeObject(forKey: Keys.showAdvancedEXIF)
        UserDefaults.standard.removeObject(forKey: Keys.activeTagPackID)
        UserDefaults.standard.removeObject(forKey: Keys.speedCullingEnabled)
        UserDefaults.standard.removeObject(forKey: Keys.liveFolderWatchingEnabled)
        UserDefaults.standard.removeObject(forKey: Keys.autoAdvanceHapticEnabled)
        UserDefaults.standard.removeObject(forKey: Keys.autoAdvanceSoundEnabled)
        UserDefaults.standard.removeObject(forKey: Keys.autoAdvanceToggleHotkey)

        // Auto tagging
        UserDefaults.standard.removeObject(forKey: Keys.autoTaggingEnabled)
        UserDefaults.standard.removeObject(forKey: Keys.hasCompletedOnboarding)
        UserDefaults.standard.removeObject(forKey: Keys.tagManagerHotkey)
        UserDefaults.standard.removeObject(forKey: Keys.ruleEditorHotkey)
        UserDefaults.standard.removeObject(forKey: Keys.openSourceHotkey)
        UserDefaults.standard.removeObject(forKey: Keys.aiVisionHotkey)
        UserDefaults.standard.removeObject(forKey: Keys.photomatorHotkey)
        UserDefaults.standard.removeObject(forKey: Keys.duckDevelopHotkey)

        UserDefaults.standard.removeObject(forKey: Keys.embedIPTCInExports)
        UserDefaults.standard.removeObject(forKey: Keys.iptcCreatorName)
        UserDefaults.standard.removeObject(forKey: Keys.iptcCopyrightNotice)
        UserDefaults.standard.removeObject(forKey: Keys.iptcContactEmail)
        UserDefaults.standard.removeObject(forKey: Keys.iptcContactPhone)
        UserDefaults.standard.removeObject(forKey: Keys.iptcContactWebsite)
        UserDefaults.standard.removeObject(forKey: Keys.iptcRightsUsageTerms)
        UserDefaults.standard.removeObject(forKey: Keys.appIconStyle)
        UserDefaults.standard.removeObject(forKey: Keys.customAccent)
        UserDefaults.standard.removeObject(forKey: Keys.glassTranslucency)
        UserDefaults.standard.removeObject(forKey: Keys.highContrastEnabled)
        UserDefaults.standard.removeObject(forKey: Keys.hapticProfileFlag)
        UserDefaults.standard.removeObject(forKey: Keys.hapticProfileReject)
        UserDefaults.standard.removeObject(forKey: Keys.hapticProfileRating)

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