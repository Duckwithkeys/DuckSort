//
//  DuckDevelopLauncher.swift
//  DuckSort
//
//  Shared helper for discovering, launching, and handing off photos to
//  DuckDevelop, as well as revealing PhotoSets in Finder.
//

import AppKit
import Foundation

enum DuckDevelopLauncher {
    static let bundleIdentifier = "com.oliver.DuckDevelop"

    enum LaunchError: LocalizedError {
        case noPhotos
        case notInstalled
        case launchFailed(String)

        var errorDescription: String? {
            switch self {
            case .noPhotos:
                return "No photos to send to DuckDevelop."
            case .notInstalled:
                return "DuckDevelop was not found. Install DuckDevelop in Applications to use this action."
            case .launchFailed(let message):
                return "Failed to launch DuckDevelop: \(message)"
            }
        }
    }

    static func preferredDevelopURL(for photoSet: PhotoSet) -> URL? {
        photoSet.mediaFiles.first(where: {
            FileExtension.rawExtensions.contains($0.pathExtension.lowercased())
        }) ?? photoSet.preferredPreviewURL
    }

    static func runningApplication() -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first {
            $0.bundleIdentifier == bundleIdentifier ||
            $0.localizedName == "DuckDevelop" ||
            $0.executableURL?.lastPathComponent == "DuckDevelop"
        }
    }

    static func appBundleURL() -> URL? {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            return url
        }
        let standardPaths = [
            "/Applications/DuckDevelop.app",
            (NSHomeDirectory() as NSString).appendingPathComponent("Applications/DuckDevelop.app"),
        ]
        for path in standardPaths where FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    /// Returns a runnable binary path for CLI tasks (e.g. `--export-job`) or debug builds.
    static func executableURL() -> URL? {
        if let appURL = appBundleURL() {
            let binary = appURL.appendingPathComponent("Contents/MacOS/DuckDevelop")
            if FileManager.default.isExecutableFile(atPath: binary.path) {
                return binary
            }
        }
        #if DEBUG
        let debugCandidates = [
            "/Users/oliver/Documents/Projects/DuckDevelop/.build/out/Products/Release/DuckDevelop",
            "/Users/oliver/Documents/Projects/DuckDevelop/.build/arm64-apple-macosx/release/DuckDevelop",
            "/Users/oliver/Documents/Projects/DuckDevelop/.build/release/DuckDevelop",
            "/Users/oliver/Documents/Projects/DuckDevelop/.build/debug/DuckDevelop",
        ]
        for path in debugCandidates where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        #endif
        return nil
    }

    /// Opens a single PhotoSet in DuckDevelop from a context menu.
    /// Presents a brief alert if DuckDevelop is not installed or fails to launch.
    @MainActor
    static func open(photoSet: PhotoSet) {
        guard let url = preferredDevelopURL(for: photoSet) else { return }
        let result = send(action: "open", urls: [url])
        if case .failure(let error) = result {
            AppLogger.ui.error("DuckDevelop launch failed: \(error.localizedDescription)")
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Could Not Open DuckDevelop"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }

    /// Sends one or more photo URLs to DuckDevelop, launching it if needed.
    @discardableResult
    static func send(
        action: String,
        urls: [URL],
        format: String = "JPEG",
        quality: Int = 92,
        outDir: URL? = nil
    ) -> Result<String, LaunchError> {
        guard !urls.isEmpty else {
            return .failure(.noPhotos)
        }
        let paths = urls.map(\.path)

        if let running = runningApplication() {
            var payload: [String: Any] = [
                "action": action,
                "paths": paths,
                "format": format,
                "quality": quality,
            ]
            if let outDir { payload["outDir"] = outDir.path }
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("com.ducksort.duckdevelop.command"),
                object: nil,
                userInfo: payload,
                deliverImmediately: true
            )
            running.unhide()
            if let appURL = running.bundleURL, appURL.pathExtension == "app" {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            } else {
                running.activate()
            }
            let message = action == "export"
                ? "Sent \(urls.count) photo(s) to DuckDevelop for \(format) export"
                : "Opened \(urls.count) photo(s) in DuckDevelop"
            return .success(message)
        }

        let arguments: [String]
        if urls.count == 1 && action == "open" {
            arguments = ["--photo=\(paths[0])"]
        } else {
            let listURL = FileManager.default.temporaryDirectory.appendingPathComponent("duckdevelop_handoff.txt")
            do {
                try paths.joined(separator: "\n").write(to: listURL, atomically: true, encoding: .utf8)
            } catch {
                return .failure(.launchFailed(error.localizedDescription))
            }
            arguments = ["--photos-file=\(listURL.path)"]
        }

        if let appURL = appBundleURL() {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            config.arguments = arguments
            NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, error in
                if let error {
                    AppLogger.ui.error("NSWorkspace failed to open DuckDevelop: \(error.localizedDescription)")
                }
            }
        } else if let execURL = executableURL() {
            let proc = Process()
            proc.executableURL = execURL
            proc.arguments = arguments
            do {
                try proc.run()
            } catch {
                return .failure(.launchFailed(error.localizedDescription))
            }
        } else {
            return .failure(.notInstalled)
        }

        if action == "export", let outDir {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                DistributedNotificationCenter.default().postNotificationName(
                    Notification.Name("com.ducksort.duckdevelop.command"),
                    object: nil,
                    userInfo: [
                        "action": "export",
                        "paths": paths,
                        "format": format,
                        "quality": quality,
                        "outDir": outDir.path,
                    ],
                    deliverImmediately: true
                )
            }
        }
        return .success("Launched DuckDevelop with \(urls.count) photo(s)")
    }

    static func revealInFinder(_ photoSet: PhotoSet) {
        guard let url = photoSet.preferredPreviewURL ?? photoSet.allFiles.first else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
