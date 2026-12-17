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
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.5.0"
    }

    var currentBuildString: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? ""
    }

    var availableUpdateVersion: String? {
        switch state {
        case .available(_, let version): return version
        case .downloading(let release), .downloaded(let release, _): return release.tagName
        default: return nil
        }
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
