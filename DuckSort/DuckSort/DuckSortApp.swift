//
//  PhotomatorSortApp.swift
//  PhotomatorSort
//

import SwiftUI
import AppKit

class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSSetUncaughtExceptionHandler { exception in
            AppLogger.ui.fault("CRASH: Uncaught exception: \(exception.name.rawValue) - \(exception.reason ?? "")\nStack trace: \(exception.callStackSymbols.joined(separator: "\n"))")
        }
        AppIconManager.shared.startObserving()
        AppUpdateService.shared.checkOnLaunchIfEnabled()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }
}

@main
struct DuckSortApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    
    // Observe shared state so menu commands reflect customizable hotkeys and
    // enable/disable as the active library appears.
    @ObservedObject private var windowManager = FloatingWindowManager.shared
    @ObservedObject private var preferences = UserPreferences.shared
    @ObservedObject private var updater = AppUpdateService.shared
    @FocusedObject private var library: PhotoLibraryViewModel?

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .commands {
            SidebarCommands()
            TextEditingCommands()

            CommandMenu("People") {
                Button("Open People") {
                    if let library { windowManager.showPeople(viewModel: library) }
                }.disabled(library == nil)
                Divider()
                Button("Apply People Tags") {
                    if let library, let photo = library.currentFocusedPhotoSet {
                        library.applyPeople(to: photo.id, advance: library.speedCullingEnabled)
                    }
                }.disabled(library?.currentFocusedPhotoSet == nil)
                Button("Review Faces in People") {
                    if let library, let photo = library.currentFocusedPhotoSet {
                        windowManager.showPeople(viewModel: library, photoID: photo.id)
                    }
                }.disabled(library?.currentFocusedPhotoSet == nil)
                Divider()
                Button("Apply Confirmed Tags…") {
                    windowManager.requestConfirmedTags(for: library)
                }
                .disabled(
                    library.map { !windowManager.canApplyConfirmedTags(for: $0) }
                        ?? !windowManager.canApplyConfirmedTags
                )
            }

            CommandMenu("Sort") {
                Picker("Sort Order", selection: Binding(
                    get: { FloatingWindowManager.shared.activeViewModel?.sortOption ?? .dateDescending },
                    set: { FloatingWindowManager.shared.activeViewModel?.sortOption = $0 }
                )) {
                    ForEach(PhotoLibraryViewModel.SortOption.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .disabled(!windowManager.isReady)
            }

            CommandGroup(after: .pasteboard) {
                Divider()
                Button("Copy Tags") {
                    FloatingWindowManager.shared.activeViewModel?.copyTags()
                }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(!windowManager.isReady)

                Button("Paste Tags") {
                    FloatingWindowManager.shared.activeViewModel?.pasteTags()
                }
                .keyboardShortcut("v", modifiers: [.command, .option])
                .disabled(!windowManager.isReady || (FloatingWindowManager.shared.activeViewModel?.copiedTagIDs.isEmpty ?? true))
            }

            CommandGroup(after: .sidebar) {
                Toggle("Show Advanced EXIF", isOn: Binding(
                    get: { preferences.showAdvancedEXIF },
                    set: { newValue in
                        preferences.showAdvancedEXIF = newValue
                        preferences.save()
                    }
                ))
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(!windowManager.isReady)
            }

            CommandGroup(after: .windowList) {
                Button("Activity Console…") {
                    FloatingWindowManager.shared.showLogConsole()
                }
                .keyboardShortcut("l", modifiers: [.command, .option])
                .disabled(!windowManager.isReady)
            }

            CommandGroup(after: .newItem) {
                Button("Add Source Folder...") {
                    FloatingWindowManager.shared.activeViewModel?.addSourceDirectory()
                }
                .optionalKeyboardShortcut(KeyboardShortcutInfo.parse(preferences.openSourceHotkey).keyboardShortcut)
                .disabled(!windowManager.isReady)

                Button("Import...") {
                    FloatingWindowManager.shared.activeViewModel?.importItems()
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(!windowManager.isReady)
            }

            // Tag-pack switching is intentionally menu-less. The user
            // sets an optional activation hotkey per pack through the
            // ellipsis (•••) menu in Settings → Tags. By default, packs
            // have no hotkey, so the menu bar stays uncluttered.
        }
        // Split into a second `.commands` modifier to stay under SwiftUI's
        // 10-child `@CommandsBuilder` limit on macOS 26 toolchains (GitHub CI).
        .commands {
            CommandGroup(after: .appInfo) {
                Button(updater.availableUpdateVersion.map { "Update Available (\($0))…" } ?? "Check for Updates…") {
                    if let vm = FloatingWindowManager.shared.activeViewModel {
                        FloatingWindowManager.shared.showSettings(viewModel: vm, initialTab: .updates)
                    }
                    Task {
                        await AppUpdateService.shared.checkForUpdates(userInitiated: true)
                    }
                }
            }

            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    if let vm = FloatingWindowManager.shared.activeViewModel {
                        FloatingWindowManager.shared.showSettings(viewModel: vm)
                    }
                }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(!windowManager.isReady)
            }

            // Custom Help menu so users can re-run the onboarding wizard
            // from the menu bar after the first launch.
            CommandGroup(replacing: .help) {
                Button("Show Welcome Guide…") {
                    NotificationCenter.default.post(
                        name: .ducksortShowOnboarding,
                        object: nil
                    )
                }
                .keyboardShortcut("/", modifiers: .command)
            }
        }
    }
}

extension Notification.Name {
    static let ducksortShowOnboarding = Notification.Name("ducksortShowOnboarding")
}
