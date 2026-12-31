//
//  ContentView.swift
//  DuckSort
//

import SwiftUI
import AppKit

struct ContentView: View {
    @StateObject private var viewModel = ContentView.makeLibrary()

    private static func makeLibrary() -> PhotoLibraryViewModel {
        #if DEBUG
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        if let path = ProcessInfo.processInfo.environment["DUCKSORT_PREVIEW_LIBRARY"]
            ?? (arguments["DUCKSORT_PREVIEW_LIBRARY"] as? String) {
            let root = URL(fileURLWithPath: path, isDirectory: true)
            return PhotoLibraryViewModel(
                tagStore: TagStore(storeURL: root.appendingPathComponent("tags.json")),
                packLibrary: TagPackLibrary(storeURL: root.appendingPathComponent("tag-packs.json")))
        }
        #endif
        return PhotoLibraryViewModel()
    }
    @ObservedObject private var preferences = UserPreferences.shared
    @AppStorage("gridThumbnailWidth") private var gridItemWidth: Double = 180
    @State private var showOnboarding: Bool = false
    @State private var showFilterPopover: Bool = false
    @State private var showTagsPopover: Bool = false
    @State private var showInsights: Bool = false
    @State private var insightsReport: InsightReport? = nil
    @State private var showConfirmedTags = false
    @State private var hoverToolbarRating: Int? = nil
    @State private var hoverEdit: Bool = false
    @State private var hoverFlag: Bool = false
    @State private var isWindowFullScreen: Bool = false



    var body: some View {
        ErrorBoundaryView(errorMessage: nil) {
            MainLayout(viewModel: viewModel)
                .disabled(viewModel.isApplyingPeople && !viewModel.isLargeImageViewerOpen)
        }
        .tint(preferences.customAccent.color)
        .background(WindowConfigurator(
            onAttach: { window in
                FloatingWindowManager.shared.registerMainWindow(window, for: viewModel)
            },
            onFullScreenChange: { fullScreen in
                if isWindowFullScreen != fullScreen {
                    isWindowFullScreen = fullScreen
                }
            }
        ))
        .background(PeopleAnalysis(library: viewModel))
        .focusedSceneObject(viewModel)
        .frame(minWidth: 920, minHeight: 640)
        .navigationTitle("")
        .toolbar { mainToolbar }
        .overlay {
            if viewModel.isLargeImageViewerOpen {
                LargeImageViewer(
                    viewModel: viewModel,
                    isOverlayActive: showOnboarding,
                    isFullScreen: isWindowFullScreen
                )
                    .transition(.opacity)
            }
        }

        .overlay {
            if showOnboarding {
                OnboardingFlow(viewModel: viewModel) {
                    showOnboarding = false
                }
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
                .zIndex(100)
            }
        }
        .environmentObject(viewModel)
        .animation(.spring(response: 0.25, dampingFraction: 1.0), value: showOnboarding)
        .animation(.smooth, value: viewModel.isLargeImageViewerOpen)
        .sheet(item: $viewModel.pendingRoutedPlan) { plan in
                PreFlightVisualizerView(
                    plan: plan,
                    viewModel: viewModel,
                    onConfirm: { confirmedPlan in
                        viewModel.pendingRoutedPlan = nil
                        viewModel.executeRoutedPlan(confirmedPlan)
                    },
                    onCancel: {
                        viewModel.pendingRoutedPlan = nil
                    }
                )
                .frame(minWidth: 800, minHeight: 500)
            }
            .sheet(isPresented: $showConfirmedTags) {
                ConfirmedTags(library: viewModel)
                    .tint(preferences.customAccent.color)
            }
            .sheet(isPresented: $showInsights) {
                if let report = insightsReport {
                    InsightsView(
                        report: report,
                        onDismiss: { showInsights = false }
                    )
                    .frame(width: 900, height: 680)
                }
            }
            .onChange(of: showInsights) { _, isPresented in
                if isPresented {
                    if insightsReport == nil {
                        insightsReport = viewModel.computeInsights()
                    }
                } else {
                    insightsReport = nil
                }
            }
            .onAppear {
                FloatingWindowManager.shared.activeViewModel = viewModel
                viewModel.registerKeyboardMonitor { [weak model = viewModel] event in
                    guard let model else { return false }
                    return PhotoKeyboardShortcuts(viewModel: model, autoAdvance: model.speedCullingEnabled)
                        .handleGlobalKeyPress(event)
                }
                // Show the first-launch wizard unless the user has already
                // completed it (or dismissed it) in a previous session.
                if !UserPreferences.shared.hasCompletedOnboarding {
                    showOnboarding = true
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .ducksortShowOnboarding)) { _ in
                showOnboarding = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .ducksortShowConfirmedTags)) { note in
                guard (note.object as? PhotoLibraryViewModel) === viewModel,
                      !viewModel.isApplyingPeople,
                      !viewModel.isScanning,
                      !viewModel.isTransferring else { return }
                showConfirmedTags = true
            }
    }

    @ToolbarContentBuilder
    private var mainToolbar: some ToolbarContent {
        if viewModel.isLargeImageViewerOpen {
            ToolbarItem(placement: .navigation) {
                Button {
                    viewModel.closeLargeImageViewer()
                } label: {
                    Label("Close Viewer", systemImage: "rectangle.grid.3x3")
                }
                .help("Close viewer (Esc)")
            }

            if let photo = viewModel.currentFocusedPhotoSet {
                let mediaOptions = viewModel.viewerMediaOptions(for: photo)
                ToolbarItem(placement: .navigation) {
                    Text(photo.baseName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.Color.textPrimary)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.leading, 6)
                        .padding(.trailing, 14)
                }

                let formatKey = mediaOptions.map(\.label).joined(separator: "-")
                ToolbarItem(placement: .navigation) {
                    Group {
                        if mediaOptions.count > 1 {
                            Picker("Source Format", selection: $viewModel.viewerPreferredFormat) {
                                ForEach(mediaOptions, id: \.label) { opt in
                                    Text(opt.label).tag(opt.isRaw ? "RAW" : "COMPANION")
                                }
                            }
                            .pickerStyle(.segmented)
                            .fixedSize()
                            .help("Switch between RAW and companion preview")
                        } else if let only = mediaOptions.first {
                            Text(only.label)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(only.isRaw ? Color.blue : Color.green)
                                .fixedSize()
                                .padding(.leading, 6)
                                .padding(.trailing, 10)
                        }
                    }
                    .id(formatKey)
                }
            }

            if isWindowFullScreen {
                ToolbarSpacer(.flexible, placement: .primaryAction)

                ToolbarItem(placement: .primaryAction) {
                    let ddShortcut = (viewModel.duckDevelopHotkey ?? "").trimmingCharacters(in: .whitespaces).uppercased()
                    Button {
                        viewModel.openSelectedInDuckDevelop()
                    } label: {
                        Label("Open in DuckDevelop", systemImage: "camera.aperture")
                    }
                    .help(ddShortcut.isEmpty ? "Open in DuckDevelop" : "Open in DuckDevelop (\(ddShortcut))")
                }

                ToolbarItem(placement: .primaryAction) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            viewModel.isInspectorOpen.toggle()
                        }
                    } label: {
                        Label(
                            viewModel.isInspectorOpen ? "Hide Inspector" : "Show Inspector",
                            systemImage: "sidebar.right"
                        )
                        .foregroundStyle(viewModel.isInspectorOpen ? Theme.Color.accent : Theme.Color.textPrimary)
                    }
                    .help(viewModel.isInspectorOpen ? "Hide Inspector (I)" : "Show Inspector (I)")
                }
            }
        } else {
            ToolbarItem(placement: .navigation) {
                Button {
                    viewModel.isSidebarHidden.toggle()
                } label: {
                    Label("Toggle Sidebar", systemImage: "sidebar.leading")
                }
                .help("Show or hide the sidebar")
            }

            ToolbarSpacer(.flexible, placement: .primaryAction)

            ToolbarItem(placement: .primaryAction) {
                Button {
                    viewModel.addSourceDirectory()
                } label: {
                    Label {
                        Text("Add Source")
                    } icon: {
                        Image(systemName: "plus.rectangle.on.folder")
                            .foregroundStyle(Theme.Color.textSecondary)
                    }
                }
                .help("Add a source folder (⇧⌘O)")
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    showFilterPopover.toggle()
                } label: {
                    Label {
                        Text("Filters")
                    } icon: {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                            .foregroundStyle(viewModel.activeFilterCount > 0 && viewModel.isFilterPopoverEnabled ? Theme.Color.accent : Theme.Color.textSecondary)
                    }
                }
                .help("Filter Options")
                .popover(isPresented: $showFilterPopover, arrowEdge: .bottom) {
                    FilterPopoverContent(viewModel: viewModel)
                }
            }

            ToolbarItem(placement: .primaryAction) {
                Menu {
                    ForEach(PhotoLibraryViewModel.SortOption.allCases) { option in
                        Button {
                            withAnimation(Theme.Motion.snappy) {
                                viewModel.sortOption = option
                            }
                        } label: {
                            if viewModel.sortOption == option {
                                Label(option.rawValue, systemImage: "checkmark")
                            } else {
                                Text(option.rawValue)
                            }
                        }
                    }
                } label: {
                    Label {
                        Text(viewModel.sortOption.rawValue)
                    } icon: {
                        Image(systemName: "arrow.up.arrow.down")
                            .foregroundStyle(Theme.Color.textSecondary)
                    }
                }
                .menuIndicator(.hidden)
                .help("Sort photos: \(viewModel.sortOption.rawValue)")
            }

            ToolbarItem(placement: .primaryAction) {
                ToolbarExportRuleMenu(
                    ruleStore: viewModel.ruleStore,
                    tagStore: viewModel.tagStore,
                    onConfigure: {
                        FloatingWindowManager.shared.showSettings(viewModel: viewModel, initialTab: .rules)
                    }
                )
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    viewModel.chooseDestinationDirectory()
                } label: {
                    Label {
                        if let dest = viewModel.destinationDirectory {
                            Text(dest.lastPathComponent)
                        } else {
                            Text("Destination...")
                        }
                    } icon: {
                        Image(systemName: "square.and.arrow.down")
                            .foregroundStyle(viewModel.destinationDirectory != nil ? Theme.Color.success : Theme.Color.textSecondary)
                    }
                }
                .help("Choose destination folder (⇧⌘D)")
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    viewModel.performRoutedOperation(.copyOriginals)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .disabled(!viewModel.canTransfer)
                .help("Copy originals to destination using selected rule")
                Button {
                    viewModel.performRoutedOperation(.moveOriginals)
                } label: {
                    Label("Move", systemImage: "folder")
                }
                .disabled(!viewModel.canTransfer)
                .help("Move originals to destination using selected rule")

                Menu {
                    Button {
                        viewModel.openSelectedInDuckDevelop()
                    } label: {
                        Label("Develop Selected Photos", systemImage: "slider.horizontal.3")
                    }
                    Button {
                        viewModel.openFlaggedInDuckDevelop()
                    } label: {
                        Label("Develop All Flagged Photos", systemImage: "flag.fill")
                    }
                    Divider()
                    Menu("Export Flagged via DuckDevelop") {
                        Button("JPEG (92%)") { viewModel.exportFlaggedViaDuckDevelop(format: "JPEG") }
                        Button("HEIF (.heic, 92%)") { viewModel.exportFlaggedViaDuckDevelop(format: "HEIF (.heic)") }
                        Button("TIFF (16-bit)") { viewModel.exportFlaggedViaDuckDevelop(format: "TIFF (16-bit)") }
                        Button("JPEG XL") { viewModel.exportFlaggedViaDuckDevelop(format: "JPEG XL") }
                    }
                } label: {
                    Label("DuckDevelop", systemImage: "camera.aperture")
                } primaryAction: {
                    viewModel.openSelectedInDuckDevelop()
                }
                .help("Open selected/focused photo in DuckDevelop, or use the menu for flagged photos & batch export")
            }

            trailingToolbarItems
        }
    }

    @ToolbarContentBuilder
    private var trailingToolbarItems: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            PeopleToolbarMenu(
                viewModel: viewModel,
                review: viewModel.peopleReview,
                showConfirmedTags: $showConfirmedTags
            )

            Button {
                insightsReport = viewModel.computeInsights()
                showInsights = true
            } label: {
                Label("Insights", systemImage: "chart.bar.xaxis")
                    .foregroundStyle(Theme.Color.textSecondary)
            }
            .help("Camera & Lens Performance Insights")
        }

        ToolbarItemGroup(placement: .primaryAction) {
            HStack(spacing: Theme.Space.s6) {
                Button {
                    gridItemWidth = max(120, gridItemWidth - 20)
                } label: {
                    Image(systemName: "photo")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.Color.textSecondary)
                }
                .buttonStyle(.plain)
                .help("Smaller Thumbnails")

                Slider(value: $gridItemWidth, in: 120...360)
                    .frame(width: 96)
                    .controlSize(.small)
                    .help("Thumbnail Size")

                Button {
                    gridItemWidth = min(360, gridItemWidth + 20)
                } label: {
                    Image(systemName: "photo")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.Color.textSecondary)
                }
                .buttonStyle(.plain)
                .help("Larger Thumbnails")
            }
            .padding(.horizontal, Theme.Space.s4)
        }

        ToolbarItem(placement: .primaryAction) {
            HStack(spacing: Theme.Space.s6) {
                Image(systemName: "photo.stack")
                    .foregroundStyle(Theme.Color.textSecondary)

                let total = viewModel.filteredPhotoSets.count
                let selected = viewModel.selectedCount

                Text("\(total)")
                    .font(Theme.Font.callout)
                    .foregroundStyle(Theme.Color.textSecondary)

                if selected > 0 {
                    Text("•")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textSecondary)

                    HStack(spacing: 3) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Theme.Color.success)
                        Text("\(selected)")
                            .font(Theme.Font.callout)
                            .foregroundStyle(Theme.Color.textPrimary)
                    }
                }
            }
            .fixedSize(horizontal: true, vertical: true)
            .padding(.trailing, 16)
            .help("Library status (\(viewModel.filterRule.rawValue))")
        }
    }
}

@MainActor
struct PhotoKeyboardShortcuts {
    let viewModel: PhotoLibraryViewModel
    let autoAdvance: Bool

    private func isEditingText(_ firstResponder: NSResponder?) -> Bool {
        if let textView = firstResponder as? NSTextView {
            return textView.isEditable
        }
        if let textField = firstResponder as? NSTextField {
            return textField.isEditable
        }
        return false
    }

    // MARK: - Global Key Handling

    private func shortcut(for event: NSEvent) -> KeyboardShortcutInfo? {
        guard let key = event.charactersIgnoringModifiers?.lowercased(), key.count == 1 else { return nil }
        let flags = event.modifierFlags
        return KeyboardShortcutInfo(
            key: key,
            shift: flags.contains(.shift),
            control: flags.contains(.control),
            option: flags.contains(.option),
            command: flags.contains(.command)
        )
    }

    func handleGlobalKeyPress(_ event: NSEvent) -> Bool {
        guard let keyWindow = NSApp.keyWindow else { return false }
        // Ignore key events when a floating panel, secondary window (Settings / Console),
        // or modal sheet (Pre-Flight / Insights / Onboarding) is active.
        if keyWindow.identifier == FloatingWindowManager.peopleWindowID
            || keyWindow.isFloatingPanel
            || keyWindow.sheetParent != nil
            || keyWindow.attachedSheet != nil
            || keyWindow != NSApp.mainWindow {
            return false
        }
        return handle(event, firstResponder: keyWindow.firstResponder,
                      toggleShortcut: UserPreferences.shared.autoAdvanceToggleHotkey,
                      editorShortcut: UserPreferences.shared.photomatorHotkey,
                      duckDevelopShortcut: UserPreferences.shared.duckDevelopHotkey)
    }

    func handle(_ event: NSEvent, firstResponder: NSResponder?,
                toggleShortcut: String? = nil, editorShortcut: String? = nil,
                duckDevelopShortcut: String? = nil) -> Bool {
        if viewModel.isApplyingPeople {
            // Allow read-only arrow navigation in Viewer mode while the previous
            // photo's People XMP write finishes in the background so rapid tag +
            // arrow-key culling never stalls or drops keypresses.
            if viewModel.isLargeImageViewerOpen && !isEditingText(firstResponder) {
                switch event.keyCode {
                case 123, 126:
                    viewModel.navigateFocusedPhoto(delta: -1)
                    return true
                case 124, 125:
                    viewModel.navigateFocusedPhoto(delta: 1)
                    return true
                default:
                    break
                }
            }
            return false
        }
        guard !isEditingText(firstResponder) else { return false }

        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.charactersIgnoringModifiers?.lowercased() == "z",
           flags == .command || flags == [.command, .shift] {
            if flags.contains(.shift) {
                viewModel.redo()
            } else {
                viewModel.undo()
            }
            return true
        }

        if event.charactersIgnoringModifiers?.lowercased() == "a", flags == .command {
            viewModel.selectVisiblePhotoSets()
            return true
        }

        if let pressed = shortcut(for: event) {
            if let toggleShortcut, !toggleShortcut.isEmpty, pressed == KeyboardShortcutInfo.parse(toggleShortcut) {
                UserPreferences.shared.speedCullingEnabled.toggle()
                viewModel.triggerHapticFeedback()
                viewModel.setStatusMessage("Speed Culling (Auto-Advance): \(UserPreferences.shared.speedCullingEnabled ? "Enabled" : "Disabled")")
                return true
            }
            if let duckDevelopShortcut, !duckDevelopShortcut.isEmpty, pressed == KeyboardShortcutInfo.parse(duckDevelopShortcut) {
                viewModel.openSelectedInDuckDevelop()
                return true
            }
            if let packID = viewModel.packLibrary.packID(for: pressed) {
                viewModel.switchTagPack(id: packID)
                return true
            }
        }

        return viewModel.isLargeImageViewerOpen
            ? handleViewerKeyPress(event)
            : handleGridKeyPress(event)
    }

    private func handleViewerKeyPress(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 53: // Esc
            viewModel.closeLargeImageViewer()
            return true

        case 123, 126:
            viewModel.navigateFocusedPhoto(delta: -1)
            return true

        case 124, 125:
            viewModel.navigateFocusedPhoto(delta: 1)
            return true

        case 36, 49: // Return / Space
            viewModel.closeLargeImageViewer()
            return true

        case 33, 30: // [ / ]
            let direction = event.keyCode == 33 ? -1 : 1
            viewModel.cycleCurrentCategory(direction: direction)
            return true

        default:
            guard let chars = event.charactersIgnoringModifiers, chars.count == 1 else {
                return false
            }
            return handlePhotoKey(char: chars.first!, event: event)
        }
    }

    private func handleGridKeyPress(_ event: NSEvent) -> Bool {
        let count = viewModel.filteredPhotoSets.count
        guard count > 0 else { return false }

        let cols = max(1, viewModel.gridColumnCount)

        switch event.keyCode {
        case 123: // Left
            viewModel.focusedPhotoIndex = max(0, viewModel.focusedPhotoIndex - 1)
            return true
        case 124: // Right
            viewModel.focusedPhotoIndex = min(count - 1, viewModel.focusedPhotoIndex + 1)
            return true
        case 126: // Up
            viewModel.focusedPhotoIndex = max(0, viewModel.focusedPhotoIndex - cols)
            return true
        case 125: // Down
            viewModel.focusedPhotoIndex = min(count - 1, viewModel.focusedPhotoIndex + cols)
            return true

        case 53: // Esc
            if viewModel.selectedCount > 0 {
                viewModel.clearSelection()
                return true
            }
            return false

        case 51, 117: // Backspace / Forward Delete
            if viewModel.selectedCount > 0 {
                viewModel.clearSelection()
                return true
            }
            return false

        case 36, 49: // Return / Space
            viewModel.openLargeImageViewer()
            return true

        default:
            guard let chars = event.charactersIgnoringModifiers, chars.count == 1 else {
                return false
            }
            return handlePhotoKey(char: chars.first!, event: event)
        }
    }

    private func handlePhotoKey(char: Character, event: NSEvent) -> Bool {
        let viewer = viewModel.isLargeImageViewerOpen
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let tag = shortcut(for: event).flatMap { viewModel.tagStore.tag(for: $0) }

        if let tag {
            guard !viewModel.batchTargetPhotoSets.isEmpty else { return false }
            guard viewModel.batchTargetPhotoSets.contains(where: { $0.sidecarConflicts.isEmpty }) else { return true }
            viewModel.applyTagToSelection(tag)
        } else {
            guard modifiers.subtracting(.shift).isEmpty else { return false }
            switch char.lowercased() {
            case "p":
                guard let photo = viewModel.currentFocusedPhotoSet else { return false }
                if event.isARepeat { return true }
                if modifiers.contains(.shift) {
                    FloatingWindowManager.shared.showPeople(viewModel: viewModel, photoID: photo.id)
                } else {
                    viewModel.applyPeople(to: photo.id, advance: autoAdvance)
                }
                return true
            case "s":
                if let photo = viewModel.currentFocusedPhotoSet {
                    viewModel.toggleSelection(for: photo.id)
                }
                return true
            case "i":
                if viewer {
                    viewModel.isInspectorOpen.toggle()
                } else {
                    viewModel.openLargeImageViewer()
                }
                return true
            case "z":
                guard let photo = viewModel.currentFocusedPhotoSet else { return false }
                guard photo.sidecarConflicts.isEmpty else { return true }
                viewModel.setPick(1, for: photo.id)
                if viewer { viewModel.showCullingToast(icon: "flag.fill", text: "Picked", isPositive: true) }
            case "x":
                guard let photo = viewModel.currentFocusedPhotoSet else { return false }
                guard photo.sidecarConflicts.isEmpty else { return true }
                viewModel.rejectAndAdvance(for: photo.id)
                if viewer { viewModel.showCullingToast(icon: "flag.slash.fill", text: "Rejected", isWarning: true) }
                return true
            case "u":
                guard !viewModel.batchTargetPhotoSets.isEmpty else { return false }
                guard viewModel.batchTargetPhotoSets.contains(where: { $0.sidecarConflicts.isEmpty }) else { return true }
                viewModel.clearPickFlagOnSelection()
                if viewer { viewModel.showCullingToast(icon: "flag", text: "Unflagged") }
            default:
                guard let rating = Int(String(char)), (0...5).contains(rating) else { return false }
                let targets = viewModel.batchTargetPhotoSets
                guard !targets.isEmpty else { return false }
                let ids = targets.filter { $0.sidecarConflicts.isEmpty }.map(\.id)
                guard !ids.isEmpty else { return true }
                if rating == 0 {
                    viewModel.clearCullingEdits(forIDs: ids)
                    if viewer { viewModel.showCullingToast(icon: "arrow.uturn.backward.circle.fill", text: "Cleared") }
                } else {
                    viewModel.setRating(rating, forIDs: ids)
                    if viewer {
                        let stars = String(repeating: "★", count: rating)
                        viewModel.showCullingToast(icon: "star.fill", text: stars, isPositive: true)
                    }
                }
            }
        }

        if autoAdvance {
            viewModel.triggerHapticFeedback()
            viewModel.advanceToNext()
        }
        return true
    }
}

// MARK: - Keyboard Shortcuts Reference & Configuration Popover

struct ShortcutsPopoverView: View {
    @ObservedObject var viewModel: PhotoLibraryViewModel
    var onClose: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Space.s14) {
                VStack(alignment: .leading, spacing: Theme.Space.s8) {
                    sectionHeader("APP ACTIONS")

                    HStack {
                        Text("Add Source Folder")
                        Spacer()
                        ShortcutRecorderView(hotkey: $viewModel.openSourceHotkey)
                    }
                    HStack {
                        Text("Open Tag Manager")
                        Spacer()
                        ShortcutRecorderView(hotkey: $viewModel.tagManagerHotkey)
                    }
                    HStack {
                        Text("Open Routing Rules")
                        Spacer()
                        ShortcutRecorderView(hotkey: $viewModel.ruleEditorHotkey)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: Theme.Space.s6) {
                    sectionHeader("CULLING CONTROL")

                    shortcutRow(label: "Toggle Selection", shortcut: "S")
                    shortcutRow(label: "Clear Rating, Pick & Tags", shortcut: "0")
                    shortcutRow(label: "Close Large Viewer", shortcut: "Esc")
                    shortcutRow(label: "Navigate Photos", shortcut: "← / → / ↑ / ↓")
                    shortcutRow(label: "Next/Prev Category", shortcut: "[ / ]")
                    shortcutRow(label: "Select Visible (Grid)", shortcut: "⌘A")
                }

                if !viewModel.tagStore.tags.isEmpty {
                    Divider()

                    VStack(alignment: .leading, spacing: Theme.Space.s6) {
                        sectionHeader("TAG HOTKEYS")

                        ScrollView {
                            VStack(alignment: .leading, spacing: Theme.Space.s6) {
                                ForEach(viewModel.tagStore.tags) { tag in
                                    if let shortcut = tag.shortcutInfo {
                                        HStack {
                                            HStack(spacing: Theme.Space.s6) {
                                                Circle()
                                                    .fill(tag.color)
                                                    .frame(width: 6, height: 6)
                                                Text(tag.name)
                                                    .font(Theme.Font.subheadline)
                                            }
                                            Spacer()
                                            Text(shortcut.displayString)
                                                .font(Theme.Font.monoBody)
                                                .foregroundStyle(Theme.Color.textSecondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(Theme.Space.s20)

            Divider()
            HStack {
                Spacer()
                Button("Done", action: onClose)
                    .keyboardShortcut(.defaultAction)
                Button("", action: onClose)
                    .keyboardShortcut(.cancelAction)
                    .hidden()
            }
            .padding(Theme.Space.s12)
        }
        .frame(width: 340)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(Theme.Font.subheadline)
            .foregroundStyle(Theme.Color.textSecondary)
    }

    private func shortcutRow(label: String, shortcut: String) -> some View {
        HStack {
            Text(label)
                .font(Theme.Font.subheadline)
            Spacer()
            Text(shortcut)
                .font(Theme.Font.monoBody)
                .foregroundStyle(Theme.Color.textSecondary)
        }
    }
}

// MARK: - Main Layout

struct MainLayout: View {
    @ObservedObject var viewModel: PhotoLibraryViewModel
    @State private var isDropTargeted = false

    var body: some View {
        HStack(spacing: 0) {
            if !viewModel.isSidebarHidden {
                let viewerOpen = viewModel.isLargeImageViewerOpen
                EquatableView(content: SidebarFrozenHost(
                    viewModel: viewModel,
                    isViewerOpen: viewerOpen,
                    photoRevision: viewerOpen ? 0 : viewModel.photoLibraryRevision,
                    tagRevision: viewerOpen ? 0 : viewModel.tagRevision,
                    sourceCount: viewerOpen ? 0 : viewModel.sourceDirectories.count,
                    looseFileCount: viewerOpen ? 0 : viewModel.looseFiles.count,
                    failedSourceCount: viewerOpen ? 0 : viewModel.failedSources.count,
                    filterRule: viewerOpen ? .allPhotos : viewModel.filterRule,
                    selectedSubfolder: viewerOpen ? nil : viewModel.selectedSubfolderFilter,
                    selectedTags: viewerOpen ? [] : viewModel.selectedTagFilters,
                    focusedPhotoIndex: viewerOpen ? 0 : viewModel.focusedPhotoIndex
                ))
            }

            mainCenter
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) {
                    if let errorMsg = viewModel.errorMessage {
                        GridErrorBannerView(message: errorMsg, onDismiss: {
                            viewModel.errorMessage = nil
                        })
                    } else if !viewModel.sidecarWarning.isEmpty {
                        SidecarConflictBanner(files: viewModel.sidecarWarning) {
                            viewModel.sidecarWarning = []
                        }
                    }
                }
            .background(Theme.Color.background)
            .dropDestination(for: URL.self) { urls, _ in
                viewModel.importURLs(urls)
                return !urls.isEmpty
            } isTargeted: { targeted in
                isDropTargeted = targeted
            }
            .overlay {
                if isDropTargeted {
                    PulsingDropTargetOverlay()
                        .transition(.opacity)
                }
            }
            .animation(.spring(response: 0.25, dampingFraction: 1.0), value: isDropTargeted)
        }
    }

    /// Wrapped in a ScrollView (like the photo grid) so the window toolbar lays out
    /// identically whether or not a library is loaded.
    private func emptyState(isScanning: Bool) -> some View {
        GeometryReader { proxy in
            ScrollView {
                EmptyLibraryView(isScanning: isScanning) {
                    viewModel.importItems()
                }
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
    }

    @ViewBuilder
    private var mainCenter: some View {
        switch (viewModel.photoSets.isEmpty, viewModel.isScanning) {
        case (true, false):
            emptyState(isScanning: false)
        case (true, true):
            emptyState(isScanning: true)
        case (false, _):
            PhotoGridView(viewModel: viewModel)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Pulsing Drop Target Overlay

struct PulsingDropTargetOverlay: View {
    @State private var pulseScale = 1.0
    @State private var phase = 0.0

    var body: some View {
        RoundedRectangle(cornerRadius: Theme.Radius.l)
            .strokeBorder(
                LinearGradient(
                    colors: [Theme.Color.accent, Theme.Color.success, Theme.Color.accent],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                style: StrokeStyle(lineWidth: 3.5, dash: [10, 5], dashPhase: phase)
            )
            .scaleEffect(pulseScale)
            .padding(Theme.Space.s8)
            .allowsHitTesting(false)
            .onAppear {
                withAnimation(.linear(duration: 1.5).repeatForever(autoreverses: false)) {
                    phase = 30.0
                }
                withAnimation(.spring(response: 0.25, dampingFraction: 1.0).repeatForever(autoreverses: true)) {
                    pulseScale = 0.98
                }
            }
    }
}

// MARK: - People Toolbar Menu
private struct PeopleToolbarMenu: View {
    @ObservedObject var viewModel: PhotoLibraryViewModel
    @ObservedObject var review: PeopleReview
    @Binding var showConfirmedTags: Bool

    var body: some View {
        let scanStatus = review.scanStatus(total: viewModel.photoSets.count)
        let pendingCount = viewModel.pendingConfirmedTagCount()
        Menu {
            if let scanStatus {
                Button("Scanning: \(scanStatus)") {}
                    .disabled(true)
                Divider()
            }
            Button("Review Faces") {
                FloatingWindowManager.shared.showPeople(viewModel: viewModel)
            }
            Button(pendingCount > 0 ? "Apply Confirmed Tags (\(pendingCount))…" : "Apply Confirmed Tags…") {
                showConfirmedTags = true
            }
            .disabled(viewModel.isApplyingPeople || viewModel.isScanning || viewModel.isTransferring)
        } label: {
            Label("People", systemImage: "person.2")
        } primaryAction: {
            FloatingWindowManager.shared.showPeople(viewModel: viewModel)
        }
        .help(scanStatus.map { "People — Scanning: \($0)" } ?? "Review faces or use the menu to apply confirmed tags")
    }
}

// MARK: - Sidebar Frozen Host

private struct SidebarFrozenHost: View, Equatable {
    let viewModel: PhotoLibraryViewModel
    let isViewerOpen: Bool
    let photoRevision: UInt64
    let tagRevision: UInt64
    let sourceCount: Int
    let looseFileCount: Int
    let failedSourceCount: Int
    let filterRule: PhotoFilterRule
    let selectedSubfolder: URL?
    let selectedTags: Set<UUID>
    let focusedPhotoIndex: Int

    nonisolated static func == (lhs: SidebarFrozenHost, rhs: SidebarFrozenHost) -> Bool {
        if lhs.isViewerOpen && rhs.isViewerOpen {
            return true
        }
        return lhs.isViewerOpen == rhs.isViewerOpen
            && lhs.photoRevision == rhs.photoRevision
            && lhs.tagRevision == rhs.tagRevision
            && lhs.sourceCount == rhs.sourceCount
            && lhs.looseFileCount == rhs.looseFileCount
            && lhs.failedSourceCount == rhs.failedSourceCount
            && lhs.filterRule == rhs.filterRule
            && lhs.selectedSubfolder == rhs.selectedSubfolder
            && lhs.selectedTags == rhs.selectedTags
            && lhs.focusedPhotoIndex == rhs.focusedPhotoIndex
    }

    var body: some View {
        SidebarView(viewModel: viewModel)
    }
}

// MARK: - Window Configurator
struct WindowConfigurator: NSViewRepresentable {
    var onAttach: ((NSWindow) -> Void)? = nil
    var onFullScreenChange: ((Bool) -> Void)? = nil

    @MainActor
    final class Coordinator {
        private weak var observedWindow: NSWindow?
        private weak var configuredWindow: NSWindow?
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
        var onFullScreenChange: ((Bool) -> Void)?

        func needsConfiguration(for window: NSWindow) -> Bool {
            configuredWindow !== window
        }

        func markConfigured(_ window: NSWindow) {
            configuredWindow = window
        }

        func observe(_ window: NSWindow) {
            guard observedWindow !== window else { return }
            teardown()
            observedWindow = window
            let initial = window.styleMask.contains(.fullScreen)
            onFullScreenChange?(initial)

            let nc = NotificationCenter.default
            observers.append(nc.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.onFullScreenChange?(true) }
            })
            observers.append(nc.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.onFullScreenChange?(true) }
            })
            observers.append(nc.addObserver(forName: NSWindow.willExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.onFullScreenChange?(false) }
            })
            observers.append(nc.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.onFullScreenChange?(false) }
            })
        }

        func teardown() {
            let nc = NotificationCenter.default
            for obs in observers { nc.removeObserver(obs) }
            observers.removeAll()
            observedWindow = nil
            configuredWindow = nil
        }

        deinit {
            let nc = NotificationCenter.default
            for obs in observers { nc.removeObserver(obs) }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.onFullScreenChange = onFullScreenChange
        DispatchQueue.main.async {
            configure(view.window, coordinator: context.coordinator)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onFullScreenChange = onFullScreenChange
        if let window = nsView.window, !context.coordinator.needsConfiguration(for: window) {
            return
        }
        DispatchQueue.main.async {
            configure(nsView.window, coordinator: context.coordinator)
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    private func configure(_ window: NSWindow?, coordinator: Coordinator) {
        guard let window, coordinator.needsConfiguration(for: window) else { return }
        coordinator.markConfigured(window)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.styleMask.insert(.fullSizeContentView)
        window.backgroundColor = NSColor(Theme.Color.background)
        coordinator.observe(window)
        onAttach?(window)
    }
}

private struct ToolbarExportRuleMenu: View {
    @ObservedObject var ruleStore: ExportRuleStore
    @ObservedObject var tagStore: TagStore
    let onConfigure: () -> Void

    private var activeRule: ExportPathRule? { ruleStore.selectedRule }

    var body: some View {
        Menu {
            Section("Active Export Rule") {
                ForEach(ruleStore.rules) { rule in
                    Button {
                        ruleStore.selectRule(id: rule.id)
                    } label: {
                        let label = menuTitle(for: rule)
                        if ruleStore.selectedRuleID == rule.id {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
            }
            Divider()
            Button(action: onConfigure) {
                Label("Configure Export Rules…", systemImage: "gearshape")
            }
        } label: {
            Label {
                Text(activeRule?.name ?? "No Rule")
                    .lineLimit(1)
                    .fixedSize()
            } icon: {
                Image(systemName: (activeRule?.hasDevelopedExports == true)
                      ? "folder.badge.plus"
                      : "folder.badge.gearshape")
                    .foregroundStyle((activeRule?.hasDevelopedExports == true)
                                     ? Theme.Color.accent
                                     : Theme.Color.textSecondary)
            }
            .labelStyle(.titleAndIcon)
        }
        .menuIndicator(.visible)
        .help(tooltipText)
    }

    private func developedSummary(for rule: ExportPathRule) -> String? {
        guard rule.hasDevelopedExports else { return nil }
        var parts: [String] = []
        if rule.exportDevelopedSorted {
            if rule.developedPlaceNextToOriginals {
                parts.append("next to originals")
            } else {
                let s = rule.developedFolderSuffix.trimmingCharacters(in: .whitespacesAndNewlines)
                parts.append(s.isEmpty ? "Edited" : s)
            }
        }
        if rule.exportDevelopedFlat {
            let f = rule.developedFlatFolderSuffix.trimmingCharacters(in: .whitespacesAndNewlines)
            parts.append("\(f.isEmpty ? "Edited" : f) (flat)")
        }
        return parts.isEmpty ? nil : "+ \(parts.joined(separator: " & "))"
    }

    private func menuTitle(for rule: ExportPathRule) -> String {
        let pathDesc = ExportPathRouter.describe(rule.components) { tagStore.categoryName(id: $0) }
        var details: [String] = []
        if !pathDesc.isEmpty { details.append(pathDesc) }
        if !rule.sortOriginals { details.append("(flat originals)") }
        if let dev = developedSummary(for: rule) { details.append(dev) }
        guard !details.isEmpty else { return rule.name }
        return "\(rule.name)  —  \(details.joined(separator: " "))"
    }

    private var tooltipText: String {
        guard let rule = activeRule else {
            return "Select or configure Export Routing Rule"
        }
        let pathDesc = ExportPathRouter.describe(rule.components) { tagStore.categoryName(id: $0) }
        var text = "Active Export Rule: \(rule.name)"
        if !pathDesc.isEmpty {
            text += " (\(pathDesc))"
        }
        if !rule.sortOriginals {
            text += " (flat originals)"
        }
        if let dev = developedSummary(for: rule) {
            text += " \(dev) via DuckDevelop"
        }
        return text
    }
}
