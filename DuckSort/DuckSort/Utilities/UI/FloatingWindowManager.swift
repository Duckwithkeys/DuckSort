//
//  FloatingWindowManager.swift
//  PhotomatorSort
//
//  Central manager for lightweight, floating utility windows.
//

import SwiftUI
import AppKit
import Combine

final class FloatingPanel<Content: View>: NSPanel {
    init(title: String, content: Content, width: CGFloat, height: CGFloat, isResizable: Bool = true, hideTrafficLights: Bool = false) {
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        if isResizable {
            style.insert(.resizable)
        }

        super.init(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: style,
            backing: .buffered,
            defer: false
        )

        self.title = title
        self.level = .floating
        self.isFloatingPanel = false
        self.hidesOnDeactivate = false
        self.titlebarAppearsTransparent = false
        self.titleVisibility = .visible

        let hostingView = NSHostingView(rootView: content)
        self.contentView = hostingView

        self.center()

        if hideTrafficLights {
            self.standardWindowButton(.closeButton)?.isHidden = true
            self.standardWindowButton(.miniaturizeButton)?.isHidden = true
            self.standardWindowButton(.zoomButton)?.isHidden = true
        }
    }

    override var canBecomeKey: Bool {
        return true
    }
}

@MainActor
final class FloatingWindowManager: ObservableObject {
    static let shared = FloatingWindowManager()

    weak var activeViewModel: PhotoLibraryViewModel? {
        didSet {
            guard oldValue !== activeViewModel else { return }
            isReady = (activeViewModel != nil)
            observeActiveViewModelState()
        }
    }

    /// Drives `.disabled` state for menu commands that require an active library.
    @Published private(set) var isReady = false
    /// Drives `.disabled` state for menu commands that apply confirmed People tags.
    @Published private(set) var canApplyConfirmedTags = false

    private final class WeakWindowBox {
        weak var window: NSWindow?
        weak var viewModel: PhotoLibraryViewModel?

        init(window: NSWindow, viewModel: PhotoLibraryViewModel) {
            self.window = window
            self.viewModel = viewModel
        }
    }

    private final class WeakLibraryBox {
        weak var viewModel: PhotoLibraryViewModel?

        init(_ viewModel: PhotoLibraryViewModel) {
            self.viewModel = viewModel
        }
    }

    private var mainWindows: [ObjectIdentifier: WeakWindowBox] = [:]
    private var settingsController: NSWindowController?
    private var settingsNavigationModel: SettingsNavigationModel?
    private var settingsToolbarDelegate: SettingsToolbarDelegate?
    private var logConsoleController: NSWindowController?
    static let peopleWindowID = NSUserInterfaceItemIdentifier("DuckSort.People")
    static let similarFacesWindowID = NSUserInterfaceItemIdentifier("DuckSort.SimilarFaces")
    static let personFacesReviewWindowID = NSUserInterfaceItemIdentifier("DuckSort.PersonFacesReview")
    private var peopleWindows: [ObjectIdentifier: NSWindowController] = [:]
    private var peopleWindowOwners: [ObjectIdentifier: WeakLibraryBox] = [:]
    private var similarFacesWindows: [ObjectIdentifier: NSWindowController] = [:]
    private var similarFacesWindowOwners: [ObjectIdentifier: WeakLibraryBox] = [:]
    private var personFacesReviewWindows: [String: NSWindowController] = [:]
    private var personFacesReviewOwners: [String: WeakLibraryBox] = [:]
    private var activeViewModelStateCancellable: AnyCancellable?

    private init() {
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] {
            center.addObserver(
                self,
                selector: #selector(handleWindowDidBecomeActive(_:)),
                name: name,
                object: nil
            )
        }
        center.addObserver(
            self,
            selector: #selector(handleWindowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: nil
        )
    }

    func registerMainWindow(_ window: NSWindow, for viewModel: PhotoLibraryViewModel) {
        pruneMainWindows()
        mainWindows[ObjectIdentifier(viewModel)] = WeakWindowBox(window: window, viewModel: viewModel)
        if window.isKeyWindow || window.isMainWindow {
            activeViewModel = viewModel
        }
        updateCanApplyConfirmedTags()
    }

    func canApplyConfirmedTags(for viewModel: PhotoLibraryViewModel?) -> Bool {
        pruneMainWindows()
        guard let target = viewModel ?? activeViewModel,
              mainWindows[ObjectIdentifier(target)]?.window != nil else {
            return false
        }
        return !target.isApplyingPeople && !target.isScanning && !target.isTransferring
    }

    func requestConfirmedTags(for viewModel: PhotoLibraryViewModel? = nil) {
        pruneMainWindows()
        guard let target = viewModel ?? activeViewModel,
              let window = mainWindows[ObjectIdentifier(target)]?.window else {
            return
        }
        activeViewModel = target
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        NotificationCenter.default.post(name: .ducksortShowConfirmedTags, object: target)
    }

    @objc private func handleWindowDidBecomeActive(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let owner = library(for: window) else { return }
        activeViewModel = owner
    }

    @objc private func handleWindowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        let beforeCount = mainWindows.count
        mainWindows = mainWindows.filter {
            $0.value.window != nil && $0.value.viewModel != nil && $0.value.window !== window
        }
        if mainWindows.count != beforeCount {
            updateCanApplyConfirmedTags()
        }
    }

    private func library(for window: NSWindow) -> PhotoLibraryViewModel? {
        pruneMainWindows()
        if let owner = mainWindows.values.first(where: { $0.window === window })?.viewModel {
            return owner
        }
        for (key, controller) in peopleWindows where controller.window === window {
            return peopleWindowOwners[key]?.viewModel
        }
        for (key, controller) in similarFacesWindows where controller.window === window {
            return similarFacesWindowOwners[key]?.viewModel
        }
        return nil
    }

    private func pruneMainWindows() {
        mainWindows = mainWindows.filter { $0.value.window != nil && $0.value.viewModel != nil }
    }

    private func updateCanApplyConfirmedTags(busy: Bool? = nil, for target: PhotoLibraryViewModel? = nil) {
        pruneMainWindows()
        let resolved = target ?? activeViewModel
        let canApply: Bool
        if let resolved, mainWindows[ObjectIdentifier(resolved)]?.window != nil {
            let isBusy = busy ?? (resolved.isApplyingPeople || resolved.isScanning || resolved.isTransferring)
            canApply = !isBusy
        } else {
            canApply = false
        }
        if canApplyConfirmedTags != canApply {
            canApplyConfirmedTags = canApply
        }
    }

    private func observeActiveViewModelState() {
        activeViewModelStateCancellable = nil
        guard let vm = activeViewModel else {
            if canApplyConfirmedTags { canApplyConfirmedTags = false }
            return
        }
        activeViewModelStateCancellable = Publishers.CombineLatest3(
            vm.$isApplyingPeople,
            vm.$isScanning,
            vm.$isTransferring
        )
        .sink { [weak self, weak vm] applying, scanning, transferring in
            guard let self, let vm else { return }
            // Read emitted values because @Published fires during willSet.
            self.updateCanApplyConfirmedTags(busy: applying || scanning || transferring, for: vm)
        }
    }

    func showSettings(viewModel: PhotoLibraryViewModel, initialTab: SettingsTab = .rules) {
        if let controller = settingsController, let win = controller.window {
            settingsNavigationModel?.selectedTab = initialTab
            win.toolbar?.selectedItemIdentifier = initialTab.toolbarIdentifier
            win.title = initialTab.rawValue
            controller.showWindow(nil)
            NSApp.activate()
            return
        }

        let navModel = SettingsNavigationModel(selectedTab: initialTab)
        self.settingsNavigationModel = navModel

        let view = SettingsPaneView(
            viewModel: viewModel,
            initialTab: initialTab,
            navigationModel: navModel,
            onClose: { [weak self] in self?.settingsController?.close() }
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = initialTab.rawValue
        window.titlebarAppearsTransparent = false
        window.titleVisibility = .visible
        window.toolbarStyle = .preference
        window.isMovableByWindowBackground = false
        window.minSize = NSSize(width: 760, height: 520)
        window.backgroundColor = .windowBackgroundColor

        let toolbarDelegate = SettingsToolbarDelegate { [weak window, weak navModel] tab in
            navModel?.selectedTab = tab
            window?.title = tab.rawValue
        }
        self.settingsToolbarDelegate = toolbarDelegate

        let toolbar = NSToolbar(identifier: NSToolbar.Identifier("DuckSortSettingsToolbar"))
        toolbar.delegate = toolbarDelegate
        toolbar.allowsUserCustomization = false
        toolbar.displayMode = .iconAndLabel
        toolbar.selectedItemIdentifier = initialTab.toolbarIdentifier
        window.toolbar = toolbar

        let hosting = NSHostingView(rootView: AnyView(view))
        hosting.frame = NSRect(x: 0, y: 0, width: 860, height: 620)
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting
        window.center()

        let delegate = PanelDelegate { [weak self] in
            self?.settingsController = nil
            self?.settingsNavigationModel = nil
            self?.settingsToolbarDelegate = nil
        }
        window.delegate = delegate
        window.setAssociatedDelegate(delegate)

        let controller = NSWindowController(window: window)
        self.settingsController = controller
        controller.showWindow(nil)
        NSApp.activate()
    }

    func showPeople(viewModel: PhotoLibraryViewModel, photoID: UUID? = nil) {
        if let photoID { viewModel.peopleReview.inspect(photoID) }
        activeViewModel = viewModel
        let key = ObjectIdentifier(viewModel)
        if let existing = peopleWindows[key] {
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        let content = PeopleWorkspaceWindowRoot(library: viewModel)
        let window = NSWindow(contentViewController: NSHostingController(rootView: content))
        window.identifier = Self.peopleWindowID
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.titleVisibility = .visible
        window.title = "People"
        window.minSize = NSSize(width: 880, height: 580)
        window.setContentSize(NSSize(width: 1120, height: 740))
        window.backgroundColor = .windowBackgroundColor
        window.center()
        let delegate = PanelDelegate { [weak self] in
            self?.peopleWindows[key] = nil
            self?.peopleWindowOwners[key] = nil
        }
        window.delegate = delegate
        window.setAssociatedDelegate(delegate)
        let controller = NSWindowController(window: window)
        peopleWindows[key] = controller
        peopleWindowOwners[key] = WeakLibraryBox(viewModel)
        controller.showWindow(nil)
    }

    func showSimilarFaces(viewModel: PhotoLibraryViewModel) {
        activeViewModel = viewModel
        let key = ObjectIdentifier(viewModel)
        if let existing = similarFacesWindows[key] {
            if existing.window?.isMiniaturized == true {
                existing.window?.deminiaturize(nil)
            }
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let content = SimilarFacesWindowRoot(library: viewModel)
        let window = NSWindow(contentViewController: NSHostingController(rootView: content))
        window.identifier = Self.similarFacesWindowID
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.titleVisibility = .visible
        window.title = "Similar Faces"
        window.minSize = NSSize(width: 520, height: 380)
        window.setContentSize(NSSize(width: 860, height: 640))
        window.backgroundColor = .windowBackgroundColor
        window.center()
        let delegate = PanelDelegate { [weak self] in
            self?.similarFacesWindows[key] = nil
            self?.similarFacesWindowOwners[key] = nil
        }
        window.delegate = delegate
        window.setAssociatedDelegate(delegate)
        let controller = NSWindowController(window: window)
        similarFacesWindows[key] = controller
        similarFacesWindowOwners[key] = WeakLibraryBox(viewModel)
        controller.showWindow(nil)
        NSApp.activate()
    }

    func showPersonFacesReview(viewModel: PhotoLibraryViewModel, person: String) {
        activeViewModel = viewModel
        let key = "\(ObjectIdentifier(viewModel).hashValue)::\(person)"
        if let existing = personFacesReviewWindows[key] {
            if existing.window?.isMiniaturized == true {
                existing.window?.deminiaturize(nil)
            }
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let content = PersonFacesReviewWindowRoot(library: viewModel, person: person)
        let window = NSWindow(contentViewController: NSHostingController(rootView: content))
        window.identifier = Self.personFacesReviewWindowID
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.titleVisibility = .visible
        window.title = "Review Faces — \(person)"
        window.minSize = NSSize(width: 520, height: 380)
        window.setContentSize(NSSize(width: 920, height: 680))
        window.backgroundColor = .windowBackgroundColor
        window.center()
        let delegate = PanelDelegate { [weak self] in
            self?.personFacesReviewWindows[key] = nil
            self?.personFacesReviewOwners[key] = nil
        }
        window.delegate = delegate
        window.setAssociatedDelegate(delegate)
        let controller = NSWindowController(window: window)
        personFacesReviewWindows[key] = controller
        personFacesReviewOwners[key] = WeakLibraryBox(viewModel)
        controller.showWindow(nil)
        NSApp.activate()
    }

    func showLogConsole() {
        if let controller = logConsoleController {
            controller.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let view = LogConsoleView()

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Activity Console"
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 700, height: 400)
        window.center()

        let hosting = NSHostingView(rootView: view)
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting

        let delegate = PanelDelegate { [weak self] in
            self?.logConsoleController = nil
        }
        window.delegate = delegate
        window.setAssociatedDelegate(delegate)

        let controller = NSWindowController(window: window)
        self.logConsoleController = controller
        controller.showWindow(nil)
        NSApp.activate()
    }

    func closeAll() {
        for controller in Array(personFacesReviewWindows.values) { controller.close() }
        for controller in Array(similarFacesWindows.values) { controller.close() }
        for controller in Array(peopleWindows.values) { controller.close() }
        settingsController?.close()
        logConsoleController?.close()
    }
}

@MainActor
private final class SettingsToolbarDelegate: NSObject, NSToolbarDelegate {
    private let onSelectTab: (SettingsTab) -> Void

    init(onSelectTab: @escaping (SettingsTab) -> Void) {
        self.onSelectTab = onSelectTab
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarIdentifier)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarIdentifier)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarIdentifier)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let tab = SettingsTab.allCases.first(where: { $0.toolbarIdentifier == itemIdentifier }) else {
            return nil
        }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = tab.rawValue
        item.paletteLabel = tab.rawValue
        item.toolTip = tab.rawValue
        item.image = NSImage(systemSymbolName: tab.systemImage, accessibilityDescription: tab.rawValue)
        item.target = self
        item.action = #selector(handleToolbarItemSelected(_:))
        return item
    }

    @objc private func handleToolbarItemSelected(_ sender: NSToolbarItem) {
        guard let tab = SettingsTab.allCases.first(where: { $0.toolbarIdentifier == sender.itemIdentifier }) else {
            return
        }
        onSelectTab(tab)
    }
}

// MARK: - Delegate to retain delegate instance
nonisolated(unsafe) private var delegateKey: UInt8 = 0

extension NSWindow {
    func setAssociatedDelegate(_ delegate: NSWindowDelegate) {
        objc_setAssociatedObject(self, &delegateKey, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
}

private struct PeopleWorkspaceWindowRoot: View {
    let library: PhotoLibraryViewModel
    @ObservedObject private var preferences = UserPreferences.shared

    var body: some View {
        PeopleWorkspace(library: library, review: library.peopleReview)
            .tint(preferences.customAccent.color)
    }
}

private struct SimilarFacesWindowRoot: View {
    @ObservedObject var library: PhotoLibraryViewModel
    @ObservedObject private var preferences = UserPreferences.shared

    var body: some View {
        SimilarFaces(review: library.peopleReview, photos: library.photoSets)
            .tint(preferences.customAccent.color)
    }
}

extension Notification.Name {
    static let ducksortShowConfirmedTags = Notification.Name("ducksortShowConfirmedTags")
}

private final class PanelDelegate: NSObject, NSWindowDelegate {
    private let onClose: () -> Void
    
    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
    }
    
    func windowWillClose(_ notification: Notification) {
        onClose()
    }
}
