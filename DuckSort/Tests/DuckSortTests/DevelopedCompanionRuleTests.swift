import Foundation
import Testing
@testable import DuckSort

@Suite("Developed Companion Folder Rules")
struct DevelopedCompanionRuleTests {
    @Test("Multi-level rule appends suffix to top subfolder under base destination")
    func multiLevelRuleCompanionFolder() {
        let base = URL(fileURLWithPath: "/Volumes/2TB/Soccer 2026", isDirectory: true)
        let orig = base
            .appendingPathComponent("Game One (2026-09-12)", isDirectory: true)
            .appendingPathComponent("Cash", isDirectory: true)
        let edited = ExportPathRouter.developedCompanionFolder(
            for: orig,
            relativeTo: base,
            suffix: " Edited"
        )
        #expect(edited.path == "/Volumes/2TB/Soccer 2026/Game One (2026-09-12) Edited/Cash")
    }

    @Test("Single-level rule creates sibling Edited folder beside base destination")
    func singleLevelRuleCompanionFolder() {
        let base = URL(fileURLWithPath: "/Volumes/2TB/Soccer 2026/Game One (2026-09-12)", isDirectory: true)
        let orig = base.appendingPathComponent("Oliver", isDirectory: true)
        let edited = ExportPathRouter.developedCompanionFolder(
            for: orig,
            relativeTo: base,
            suffix: " Edited"
        )
        #expect(edited.path == "/Volumes/2TB/Soccer 2026/Game One (2026-09-12) Edited/Oliver")
    }

    @Test("Legacy ExportPathRule JSON decodes with safe companion defaults")
    func legacyRuleCodableBackwardCompatibility() throws {
        let legacyJSON = """
        {"id":"11111111-1111-1111-1111-111111111111","name":"People","components":[]}
        """
        let decoded = try JSONDecoder().decode(ExportPathRule.self, from: Data(legacyJSON.utf8))
        #expect(decoded.name == "People")
        #expect(decoded.exportDevelopedCompanion == false)
        #expect(decoded.developedFolderSuffix == " Edited")
        #expect(decoded.developedFormat == "jpg")
        #expect(decoded.developedQuality == 92)
        #expect(decoded.embedXMPInDeveloped == true)
    }

    @Test("HEIC companion format produces .heic filenames and round-trips through JSON")
    func heicCompanionFormatFilenameAndCodable() throws {
        let filename = ExportPathRouter.developedFilename(
            baseName: "DSCF0142",
            fileSuffix: "_edited",
            format: "heic"
        )
        #expect(filename == "DSCF0142_edited.heic")

        let rule = ExportPathRule(
            name: "HEIC Export",
            components: [],
            exportDevelopedCompanion: true,
            developedFormat: "heic",
            developedQuality: 88
        )
        let encoded = try JSONEncoder().encode(rule)
        let decoded = try JSONDecoder().decode(ExportPathRule.self, from: encoded)
        #expect(decoded.developedFormat == "heic")
        #expect(decoded.developedQuality == 88)
    }
}
