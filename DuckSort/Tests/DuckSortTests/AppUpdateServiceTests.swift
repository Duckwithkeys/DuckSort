import Foundation
import Testing
@testable import DuckSort

struct AppUpdateServiceTests {
    @Test
    func appVersion_parsesAndComparesSemver() throws {
        let v142 = try #require(AppVersion("v1.4.2"))
        let v142NoPrefix = try #require(AppVersion("1.4.2"))
        let v1410 = try #require(AppVersion("v1.4.10"))
        let v150 = try #require(AppVersion("1.5"))
        let v200 = try #require(AppVersion("v2.0.0-beta.1"))

        #expect(v142 == v142NoPrefix)
        #expect(v142 < v1410)
        #expect(v1410 < v150)
        #expect(v150 < v200)
        #expect(v150.description == "1.5.0")
        #expect(AppVersion("") == nil)
        #expect(AppVersion("not-a-version") == nil)
    }

    @Test
    func githubRelease_decodesAndSelectsDMGAsset() throws {
        let json = """
        {
          "tag_name": "v1.5.0",
          "name": "DuckSort v1.5.0",
          "body": "Built-in update checker.",
          "html_url": "https://github.com/Duckwithkeys/DuckSort/releases/tag/v1.5.0",
          "published_at": "2026-12-16T21:30:00Z",
          "assets": [
            {
              "name": "checksums.txt",
              "browser_download_url": "https://github.com/Duckwithkeys/DuckSort/releases/download/v1.5.0/checksums.txt",
              "size": 128
            },
            {
              "name": "DuckSort.dmg",
              "browser_download_url": "https://github.com/Duckwithkeys/DuckSort/releases/download/v1.5.0/DuckSort.dmg",
              "size": 22020096
            }
          ]
        }
        """
        let release = try JSONDecoder().decode(GitHubRelease.self, from: Data(json.utf8))
        #expect(release.tagName == "v1.5.0")
        let dmg = try #require(release.dmgAsset)
        #expect(dmg.name == "DuckSort.dmg")
        #expect(dmg.size == 22020096)
    }

    @Test
    func canInstallInPlace_requiresWritableAppBundle() throws {
        let temp = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: temp) }

        let appBundle = temp.appendingPathComponent("DuckSort.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appBundle, withIntermediateDirectories: true)
        #expect(AppUpdateService.canInstallInPlace(bundleURL: appBundle))

        let nonApp = temp.appendingPathComponent("DuckSort")
        try Data().write(to: nonApp)
        #expect(!AppUpdateService.canInstallInPlace(bundleURL: nonApp))
    }
}
