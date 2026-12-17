//
//  AppUpdateService.swift
//  DuckSort
//
//  Native zero-dependency update checker backed by GitHub Releases.
//  Checks https://api.github.com/repos/Duckwithkeys/DuckSort/releases/latest,
//  compares semantic versions, and downloads/opens the latest DuckSort.dmg.
//

import AppKit
import Foundation

struct AppVersion: Comparable, Equatable, Sendable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int

    var description: String { "\(major).\(minor).\(patch)" }

    init?(_ raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        // Strip optional pre-release or build metadata (-beta.1, +123)
        let core = trimmed.split(whereSeparator: { $0 == "-" || $0 == "+" }).first.map(String.init) ?? trimmed
        let parts = core.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty, parts.count <= 3,
              parts.count == core.split(separator: ".").count else { return nil }
        self.major = parts[0]
        self.minor = parts.count > 1 ? parts[1] : 0
        self.patch = parts.count > 2 ? parts[2] : 0
    }

    static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

struct GitHubRelease: Decodable, Equatable, Sendable {
    struct Asset: Decodable, Equatable, Sendable {
        let name: String
        let browserDownloadURL: URL
        let size: Int64

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case size
        }
    }

    let tagName: String
    let name: String
    let body: String
    let htmlURL: URL
    let publishedAt: String?
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case assets
    }

    var dmgAsset: Asset? {
        assets.first { $0.name.lowercased().hasSuffix(".dmg") }
    }
}

@MainActor
final class AppUpdateService: ObservableObject {
    static let shared = AppUpdateService()

    static let latestReleaseEndpoint = URL(string: "https://api.github.com/repos/Duckwithkeys/DuckSort/releases/latest")!
    static let releasesPageURL = URL(string: "https://github.com/Duckwithkeys/DuckSort/releases")!
    static let autoCheckKey = "autoCheckForUpdates"

    enum State: Equatable {
        case idle
        case checking
        case upToDate(checkedAt: Date)
        case available(release: GitHubRelease, latestVersion: String)
        case downloading(release: GitHubRelease)
        case installing(release: GitHubRelease)
        case downloaded(release: GitHubRelease, dmgURL: URL)
        case failed(message: String)
    }

    @Published private(set) var state: State = .idle
    @Published var autoCheckEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoCheckEnabled, forKey: Self.autoCheckKey)
        }
    }

    private var hasCheckedOnLaunch = false

    private init() {
        if UserDefaults.standard.object(forKey: Self.autoCheckKey) == nil {
            self.autoCheckEnabled = true
        } else {
            self.autoCheckEnabled = UserDefaults.standard.bool(forKey: Self.autoCheckKey)
        }
    }

    var currentVersionString: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.5.3"
    }

    var currentBuildString: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? ""
    }

    var availableUpdateVersion: String? {
        switch state {
        case .available(_, let version): return version
        case .downloading(let release), .installing(let release), .downloaded(let release, _): return release.tagName
        default: return nil
        }
    }

    /// True when DuckSort is running from a writable `.app` bundle (e.g. `/Applications/DuckSort.app`)
    /// so we can replace it in place and relaunch automatically without manual DMG dragging.
    var canInstallInPlace: Bool {
        Self.canInstallInPlace(bundleURL: Bundle.main.bundleURL)
    }

    nonisolated static func canInstallInPlace(bundleURL: URL) -> Bool {
        guard bundleURL.pathExtension.lowercased() == "app" else { return false }
        let fm = FileManager.default
        let parent = bundleURL.deletingLastPathComponent()
        return fm.isWritableFile(atPath: parent.path) && fm.isWritableFile(atPath: bundleURL.path)
    }

    func checkOnLaunchIfEnabled() {
        guard autoCheckEnabled, !hasCheckedOnLaunch else { return }
        // Never hit the network during unit tests or automated UI launch checks.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ||
           ProcessInfo.processInfo.environment["LLVM_PROFILE_FILE"] != nil {
            return
        }
        hasCheckedOnLaunch = true
        Task {
            await checkForUpdates(userInitiated: false)
        }
    }

    func checkForUpdates(userInitiated: Bool = true) async {
        if case .checking = state { return }
        if case .downloading = state { return }
        if case .installing = state { return }

        if userInitiated {
            state = .checking
        }

        var request = URLRequest(url: Self.latestReleaseEndpoint)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("DuckSort/\(currentVersionString)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }
            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            let current = AppVersion(currentVersionString)
            let latest = AppVersion(release.tagName)

            if let current, let latest, latest > current {
                state = .available(release: release, latestVersion: "v\(latest.description)")
                AppLogger.ui.info("Update available: v\(latest.description) (current: v\(current.description))")
            } else {
                state = .upToDate(checkedAt: Date())
                if userInitiated {
                    AppLogger.ui.info("DuckSort v\(currentVersionString) is up to date.")
                }
            }
        } catch {
            AppLogger.ui.warning("Update check failed: \(error.localizedDescription)")
            if userInitiated {
                state = .failed(message: "Could not check GitHub for updates. Check your internet connection and try again.")
            }
        }
    }

    /// Downloads the release DMG, extracts & verifies the new `DuckSort.app`, swaps it
    /// in place over the running bundle, and relaunches automatically (like Sparkle / Antigravity).
    /// Falls back to opening the DMG in Finder if not running from a writable `.app` bundle.
    func installAndRelaunch(for release: GitHubRelease) async {
        guard canInstallInPlace else {
            await downloadAndOpenDMG(for: release)
            return
        }
        guard let asset = release.dmgAsset else {
            NSWorkspace.shared.open(release.htmlURL)
            return
        }

        state = .downloading(release: release)
        AppLogger.ui.info("Downloading update \(release.tagName) for automatic install…")

        let targetAppURL = Bundle.main.bundleURL
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuckSortUpdate-\(UUID().uuidString)", isDirectory: true)
        let dmgPath = workDir.appendingPathComponent("DuckSort.dmg")
        let mountDir = workDir.appendingPathComponent("mount", isDirectory: true)
        let stagedAppURL = workDir.appendingPathComponent("DuckSort.app", isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
            var request = URLRequest(url: asset.browserDownloadURL)
            request.setValue("DuckSort/\(currentVersionString)", forHTTPHeaderField: "User-Agent")
            let (tempURL, response) = try await URLSession.shared.download(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }
            try FileManager.default.moveItem(at: tempURL, to: dmgPath)

            state = .installing(release: release)
            AppLogger.ui.info("Extracting and verifying \(release.tagName)…")

            // Mount, extract, and verify off the main actor so UI stays smooth.
            try await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                try fm.createDirectory(at: mountDir, withIntermediateDirectories: true)

                try Self.runTool("/usr/bin/hdiutil", arguments: [
                    "attach", dmgPath.path, "-nobrowse", "-readonly", "-quiet", "-mountpoint", mountDir.path
                ])
                defer {
                    _ = try? Self.runTool("/usr/bin/hdiutil", arguments: ["detach", mountDir.path, "-quiet", "-force"])
                }

                let mountedApp = mountDir.appendingPathComponent("DuckSort.app")
                guard fm.fileExists(atPath: mountedApp.path) else {
                    throw CocoaError(.fileNoSuchFile)
                }
                try Self.runTool("/usr/bin/ditto", arguments: [mountedApp.path, stagedAppURL.path])
                _ = try? Self.runTool("/usr/bin/xattr", arguments: ["-cr", stagedAppURL.path])
                try Self.runTool("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", stagedAppURL.path])
            }.value

            // Launch a detached helper that waits for this PID to exit, swaps the bundle, and relaunches.
            let pid = ProcessInfo.processInfo.processIdentifier
            let script = """
            PID="$1"
            STAGED="$2"
            TARGET="$3"
            WORKDIR="$4"
            BACKUP="${TARGET}.previous.$$"

            while kill -0 "$PID" 2>/dev/null; do
                sleep 0.2
            done

            if mv "$TARGET" "$BACKUP"; then
                if mv "$STAGED" "$TARGET"; then
                    rm -rf "$BACKUP" "$WORKDIR"
                    open -n "$TARGET"
                    exit 0
                else
                    mv "$BACKUP" "$TARGET"
                fi
            fi
            rm -rf "$WORKDIR"
            exit 1
            """

            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: "/bin/sh")
            helper.arguments = ["-c", script, "ducksort-updater", "\(pid)", stagedAppURL.path, targetAppURL.path, workDir.path]
            helper.standardOutput = FileHandle.nullDevice
            helper.standardError = FileHandle.nullDevice
            try helper.run()

            AppLogger.ui.info("Relaunching into DuckSort \(release.tagName)…")
            NSApp.terminate(nil)
        } catch {
            try? FileManager.default.removeItem(at: workDir)
            AppLogger.ui.error("Automatic update install failed: \(error.localizedDescription)")
            state = .failed(message: "Could not install \(release.tagName) automatically. Use Download DMG or GitHub Releases instead.")
        }
    }

    nonisolated private static func runTool(_ path: String, arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "AppUpdateService", code: Int(process.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: "\(URL(fileURLWithPath: path).lastPathComponent) exited with status \(process.terminationStatus)"
            ])
        }
    }

    func downloadAndOpenDMG(for release: GitHubRelease) async {
        guard let asset = release.dmgAsset else {
            NSWorkspace.shared.open(release.htmlURL)
            return
        }

        state = .downloading(release: release)
        AppLogger.ui.info("Downloading update \(release.tagName) from \(asset.browserDownloadURL.absoluteString)")

        do {
            var request = URLRequest(url: asset.browserDownloadURL)
            request.setValue("DuckSort/\(currentVersionString)", forHTTPHeaderField: "User-Agent")
            let (tempURL, response) = try await URLSession.shared.download(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }

            let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let safeTag = release.tagName.replacingOccurrences(of: "/", with: "-")
            let destURL = downloads.appendingPathComponent("DuckSort-\(safeTag).dmg")
            let fm = FileManager.default
            if fm.fileExists(atPath: destURL.path) {
                try fm.removeItem(at: destURL)
            }
            try fm.moveItem(at: tempURL, to: destURL)

            state = .downloaded(release: release, dmgURL: destURL)
            AppLogger.ui.info("Downloaded \(destURL.lastPathComponent) — opening DMG.")
            NSWorkspace.shared.open(destURL)
        } catch {
            AppLogger.ui.error("Update download failed: \(error.localizedDescription)")
            state = .failed(message: "Could not download \(asset.name). You can download it manually from GitHub Releases.")
        }
    }

    func openReleasesPage() {
        NSWorkspace.shared.open(Self.releasesPageURL)
    }
}
