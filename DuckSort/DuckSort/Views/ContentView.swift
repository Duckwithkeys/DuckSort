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
    @State private var showConfirmedTags = false
    @State private var hoverToolbarRating: Int? = nil
    @State private var hoverEdit: Bool = false
    @State private var hoverFlag: Bool = false



    var body: some View {
        ErrorBoundaryView(errorMessage: nil) {
            MainLayout(viewModel: viewModel)
                .disabled(viewModel.isApplyingPeople)
        }
        .tint(preferences.customAccent.color)
        .background(WindowConfigurator { window in
            FloatingWindowManager.shared.registerMainWindow(window, for: viewModel)
        })
        .background(PeopleAnalysis(library: viewModel))
        .focusedSceneObject(viewModel)
        .frame(minWidth: 920, minHeight: 640)
        .navigationTitle("")
        .toolbar { mainToolbar }
        .overlay {
            if viewModel.isLargeImageViewerOpen {
                LargeImageViewer(viewModel: viewModel)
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
                InsightsView(
                    report: viewModel.computeInsights(),
                    onDismiss: { showInsights = false }
                )
                .frame(width: 900, height: 680)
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

    private var activeViewerZoomState: SynchronizedZoomState {
        let count = viewModel.selectedPhotoSets.count
        return (count >= 2 && count <= 4) ? viewModel.sharedZoomState : viewModel.singleZoomState
    }

    @ToolbarContentBuilder
    private var mainToolbar: some ToolbarContent {
        if viewModel.isLargeImageViewerOpen {
            let activePhoto = viewModel.currentFocusedPhotoSet
            let hasDevelopEdit = !viewModel.activeEditRecipe.isIdentity

            ToolbarItem(placement: .navigation) {
                Button {
                    viewModel.closeLargeImageViewer()
                } label: {
                    Label("Grid", systemImage: "rectangle.grid.3x3")
                }
                .help("Back to grid (Esc)")
            }

            if let photo = activePhoto {
                ToolbarItem(placement: .navigation) {
                    HStack(spacing: 8) {
                        Text(photo.baseName)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(minWidth: 50, maxWidth: 160, alignment: .leading)

                        ViewerToolbarSourceBadge(viewModel: viewModel, photo: photo)
                            .fixedSize()
                    }
                    .padding(.horizontal, 4)
                }
            }

            ToolbarItem(placement: .principal) {
                ViewerToolbarZoomControl(zoomState: activeViewerZoomState)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    if !viewModel.isInspectorOpen || viewModel.viewerInspectorTab != .adjust {
                        viewModel.openDevelopForFocusedPhoto()
                    }
                    viewModel.autoEnhanceFocusedPhoto()
                } label: {
                    if viewModel.isAutoEnhancing {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 16, height: 16)
                    } else {
                        Label("ML Auto Enhance", systemImage: "wand.and.stars")
                    }
                }
                .disabled(viewModel.isAutoEnhancing || activePhoto == nil)
                .help("Auto-enhance all adjustments with ML")

                if hasDevelopEdit || (activePhoto?.hasDuckEdit == true) {
                    Button {
                        viewModel.revertFocusedPhotoToOriginal()
                    } label: {
                        Label("Revert", systemImage: "arrow.uturn.backward")
                    }
                    .help("Revert to Original — remove all edits and .duckedit sidecar")
                }

                if hasDevelopEdit {
                    Button {
                        viewModel.isComparingOriginal.toggle()
                    } label: {
                        Label {
                            Text("Compare")
                        } icon: {
                            Image(systemName: "rectangle.split.2x1")
                                .foregroundStyle(viewModel.isComparingOriginal ? Theme.Color.warning : .primary)
                        }
                    }
                    .help("Before / After Split Compare (\\)")
                }

                if viewModel.viewerInspectorTab == .adjust {
                    Button {
                        viewModel.showClippingOverlay.toggle()
                    } label: {
                        Label {
                            Text("Clipping")
                        } icon: {
                            Image(systemName: viewModel.showClippingOverlay ? "sun.max.trianglebadge.exclamationmark.fill" : "sun.max.trianglebadge.exclamationmark")
                                .foregroundStyle(viewModel.showClippingOverlay ? Color.red : .primary)
                        }
                    }
                    .help("Toggle Highlight (Red) & Shadow (Blue) Clipping Warnings (J)")
                }

                Menu {
                    Section("Export Edited File") {
                        ForEach(ExportImageFormat.allCases) { fmt in
                            Button {
                                viewModel.exportFocusedPhoto(format: fmt, quality: 0.92)
                            } label: {
                                Label("Export as \(fmt.displayName)…", systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .menuIndicator(.hidden)
                .help("Export edited photo (JPEG, HEIC, HEIF, PNG, TIFF)")

                Button {
                    viewModel.openFocusedPhotoInPhotomator()
                } label: {
                    Label("Photomator", systemImage: "arrow.up.forward.app")
                }
                .help("Open in Photomator (E)")
            }

            ToolbarItem(placement: .primaryAction) {
                Picker("Inspector Mode", selection: Binding(
                    get: { viewModel.viewerInspectorTab },
                    set: { newTab in
                        if newTab == .adjust {
                            viewModel.openDevelopForFocusedPhoto()
                        } else {
                            viewModel.viewerInspectorTab = newTab
                            if !viewModel.isInspectorOpen {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    viewModel.isInspectorOpen = true
                                }
                            }
                        }
                    }
                )) {
                    ForEach(PhotoLibraryViewModel.ViewerInspectorTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 118)
                .help("Switch between Info and Adjust inspector")
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        viewModel.isInspectorOpen.toggle()
                    }
                } label: {
                    Label("Inspector", systemImage: "sidebar.right")
                }
                .help(viewModel.isInspectorOpen ? "Hide Inspector (I)" : "Show Inspector (I)")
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
                Menu {
                    ForEach(viewModel.ruleStore.rules) { rule in
                        Button {
                            viewModel.ruleStore.selectRule(id: rule.id)
                        } label: {
                            if viewModel.ruleStore.selectedRuleID == rule.id {
                                Label(rule.name, systemImage: "checkmark")
                            } else {
                                Text(rule.name)
                            }
                        }
                    }
                } label: {
                    Label {
                        Text(viewModel.ruleStore.selectedRule?.name ?? "No Rule")
                    } icon: {
                        Image(systemName: "folder.badge.gearshape")
                            .foregroundStyle(Theme.Color.textSecondary)
                    }
                }
                .help("Select Export Routing Rule")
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
            }

            trailingToolbarItems
        }
    }

    @ToolbarContentBuilder
    private var trailingToolbarItems: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                viewModel.openDevelopForFocusedPhoto()
            } label: {
                Label("Adjust", systemImage: "slider.horizontal.3")
                    .foregroundStyle(Theme.Color.textSecondary)
            }
            .disabled(viewModel.filteredPhotoSets.isEmpty)
            .help("Edit selected photo in Develop")

            PeopleToolbarMenu(
                viewModel: viewModel,
                review: viewModel.peopleReview,
                showConfirmedTags: $showConfirmedTags
            )

            Button {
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
                      editorShortcut: UserPreferences.shared.photomatorHotkey)
    }

    func handle(_ event: NSEvent, firstResponder: NSResponder?,
                toggleShortcut: String? = nil, editorShortcut: String? = nil) -> Bool {
        guard !viewModel.isApplyingPeople else { return false }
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
            if let toggleShortcut, pressed == KeyboardShortcutInfo.parse(toggleShortcut) {
                UserPreferences.shared.speedCullingEnabled.toggle()
                viewModel.triggerHapticFeedback()
                viewModel.setStatusMessage("Speed Culling (Auto-Advance): \(UserPreferences.shared.speedCullingEnabled ? "Enabled" : "Disabled")")
                return true
            }
            if let editorShortcut, pressed == KeyboardShortcutInfo.parse(editorShortcut) {
                viewModel.openFocusedPhotoInPhotomator()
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
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command), let chars = event.charactersIgnoringModifiers {
            let zoomState: SynchronizedZoomState = (viewModel.selectedPhotoSets.count >= 2 && viewModel.selectedPhotoSets.count <= 4)
                ? viewModel.sharedZoomState
                : viewModel.singleZoomState
            switch chars {
            case "+", "=":
                zoomState.zoomIn()
                return true
            case "-", "_":
                zoomState.zoomOut()
                return true
            case "0":
                zoomState.zoomToFit()
                return true
            case "1":
                zoomState.setZoom(2.0)
                return true
            default:
                break
            }
        }

        let isCropping = viewModel.isInspectorOpen
            && viewModel.viewerInspectorTab == .adjust
            && viewModel.developToolMode == .crop

        switch event.keyCode {
        case 53: // Esc
            if isCropping {
                viewModel.developToolMode = .adjust
                return true
            }
            viewModel.closeLargeImageViewer()
            return true

        case 123, 126:
            viewModel.navigateFocusedPhoto(delta: -1)
            return true

        case 124, 125:
            viewModel.navigateFocusedPhoto(delta: 1)
            return true

        case 36, 76: // Return / Numpad Enter
            if isCropping {
                viewModel.developToolMode = .adjust
                return true
            }
            viewModel.closeLargeImageViewer()
            return true

        case 49: // Space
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
            case "j":
                guard viewer, viewModel.viewerInspectorTab == .adjust else { return false }
                viewModel.showClippingOverlay.toggle()
                return true
            case "\\":
                guard viewer, !viewModel.activeEditRecipe.isIdentity else { return false }
                viewModel.isComparingOriginal.toggle()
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
                SidebarView(viewModel: viewModel)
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

// MARK: - Window Configurator
struct WindowConfigurator: NSViewRepresentable {
    var onAttach: ((NSWindow) -> Void)? = nil

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            configure(view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            configure(nsView.window)
        }
    }

    private func configure(_ window: NSWindow?) {
        guard let window else { return }
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.styleMask.insert(.fullSizeContentView)
        window.backgroundColor = NSColor(Theme.Color.background)
        onAttach?(window)
    }
}

// MARK: - Zoom Toolbar Helpers
struct ZoomToolbarGroup: View {
    @ObservedObject var viewModel: PhotoLibraryViewModel
    
    var body: some View {
        let zoomState = (viewModel.selectedPhotoSets.count >= 2 && viewModel.selectedPhotoSets.count <= 4) ? viewModel.sharedZoomState : viewModel.singleZoomState
        ZoomToolbarGroupInner(zoomState: zoomState)
    }
}

struct ZoomToolbarGroupInner: View {
    @ObservedObject var zoomState: SynchronizedZoomState
    @State private var isZoomOutHovered = false
    @State private var isZoomInHovered = false
    @State private var isResetZoomHovered = false
    
    var body: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                    zoomState.zoomOut()
                }
            } label: {
                Image(systemName: "minus.magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(isZoomOutHovered ? Theme.Color.accent : Theme.Color.textPrimary)
                    .frame(width: 22, height: 22)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { isZoomOutHovered = $0 }
            .help("Zoom Out")
            
            Text(String(format: "%.0f%%", zoomState.effectiveZoom * 100))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.Color.textPrimary)
                .frame(width: 44, alignment: .center)
            
            Button {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                    zoomState.zoomIn()
                }
            } label: {
                Image(systemName: "plus.magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(isZoomInHovered ? Theme.Color.accent : Theme.Color.textPrimary)
                    .frame(width: 22, height: 22)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { isZoomInHovered = $0 }
            .help("Zoom In")
            
            Button {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                    zoomState.reset()
                }
            } label: {
                Image(systemName: "arrow.2.squarepath")
                    .font(.system(size: 11))
                    .foregroundStyle(isResetZoomHovered ? Theme.Color.accent : Theme.Color.textPrimary)
                    .frame(width: 22, height: 22)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { isResetZoomHovered = $0 }
            .help("Reset Zoom")
        }
    }
}

private struct ViewerToolbarSourceBadge: View {
    @ObservedObject var viewModel: PhotoLibraryViewModel
    let photo: PhotoSet

    private func sourceColor(for kind: ActiveViewerSourceKind) -> Color {
        switch kind {
        case .raw:   return .blue
        case .jpeg:  return .green
        case .heif:  return .purple
        case .png:   return .teal
        case .tiff:  return .orange
        case .other: return .gray
        }
    }

    var body: some View {
        let activeKind = viewModel.activeViewerSourceKind
        let hasDevelopEdit = !viewModel.activeEditRecipe.isIdentity

        if photo.hasRAWAndJPEG {
            HStack(spacing: 2) {
                sourceTogglePill(
                    label: "RAW",
                    color: .blue,
                    isActive: activeKind == .raw,
                    isInteractive: !hasDevelopEdit && !viewModel.isComparingOriginal
                ) {
                    viewModel.preferRAWPreviewInViewer = true
                }
                sourceTogglePill(
                    label: "JPEG",
                    color: .green,
                    isActive: activeKind == .jpeg,
                    isInteractive: !hasDevelopEdit && !viewModel.isComparingOriginal
                ) {
                    viewModel.preferRAWPreviewInViewer = false
                }
            }
            .padding(2)
            .background(Color.white.opacity(0.06), in: Capsule())
            .fixedSize()
            .help(hasDevelopEdit
                  ? "Developing non-destructively from RAW master (Blue). Toggle Compare to inspect original JPEG."
                  : "Active preview source — Blue = RAW, Green = JPEG. Click to switch.")
        } else {
            let col = sourceColor(for: activeKind)
            HStack(spacing: 4) {
                Circle()
                    .fill(col)
                    .frame(width: 6, height: 6)
                Text(activeKind.rawValue)
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(col.opacity(0.28), in: Capsule())
            .fixedSize()
            .help("Viewing \(activeKind.rawValue) (\(viewModel.activeViewerSourceFilename))")
        }
    }

    private func sourceTogglePill(
        label: String,
        color: Color,
        isActive: Bool,
        isInteractive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            if isInteractive { action() }
        } label: {
            HStack(spacing: 3) {
                if isActive {
                    Circle()
                        .fill(color)
                        .frame(width: 5.5, height: 5.5)
                        .shadow(color: color.opacity(0.9), radius: 2)
                }
                Text(label)
                    .font(.system(size: 10, weight: isActive ? .bold : .medium, design: .rounded))
                    .foregroundStyle(isActive ? .white : Theme.Color.textSecondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(isActive ? color.opacity(0.35) : Color.clear, in: Capsule())
            .contentShape(Capsule())
            .fixedSize()
        }
        .buttonStyle(.plain)
    }
}

private struct ViewerToolbarZoomControl: View {
    @ObservedObject var zoomState: SynchronizedZoomState

    private var zoomLabel: String {
        let z = zoomState.effectiveZoom
        if abs(z - 1.0) < 0.02 { return "Fit" }
        return "\(Int((z * 100.0).rounded()))%"
    }

    var body: some View {
        HStack(spacing: 4) {
            Button {
                zoomState.zoomOut()
            } label: {
                Image(systemName: "minus.magnifyingglass")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.Color.textSecondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Zoom Out (⌘−)")

            Slider(
                value: Binding(
                    get: { SynchronizedZoomState.zoomToSlider(zoomState.effectiveZoom) },
                    set: { zoomState.setZoom(SynchronizedZoomState.sliderToZoom($0)) }
                ),
                in: -1.0...5.0
            )
            .controlSize(.mini)
            .frame(width: 84)
            .help("Pixel-level Zoom (\(Int((zoomState.effectiveZoom * 100).rounded()))%)")

            Button {
                zoomState.zoomIn()
            } label: {
                Image(systemName: "plus.magnifyingglass")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.Color.textSecondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Zoom In (⌘+)")

            Button {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                    zoomState.toggleFitOrZoom()
                }
            } label: {
                Text(zoomLabel)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(abs(zoomState.effectiveZoom - 1.0) < 0.02 ? Theme.Color.textSecondary : .white)
                    .fixedSize()
                    .frame(minWidth: 40)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        abs(zoomState.effectiveZoom - 1.0) < 0.02 ? Color.white.opacity(0.08) : Color.accentColor.opacity(0.38),
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
            .help("Toggle Fit / 200% Zoom (⌘0 for Fit, ⌘1 for 200%)")
        }
        .padding(.horizontal, 6)
    }
}
