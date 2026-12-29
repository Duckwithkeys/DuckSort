import Foundation
import Testing
@testable import DuckSort

@Suite("Developed Companion Folder Rules & Export Service")
struct DevelopedCompanionRuleTests {
    @Test("Multi-level rule appends suffix to top subfolder inside base destination")
    func multiLevelRuleCompanionFolder() {
        let base = URL(fileURLWithPath: "/Volumes/2TB/Soccer 2026", isDirectory: true)
        let orig = base
            .appendingPathComponent("Game One (2026-09-12)", isDirectory: true)
            .appendingPathComponent("Cash", isDirectory: true)
        let edited = ExportPathRouter.developedCompanionFolder(
            for: orig,
            relativeTo: base,
            suffix: " Edited Sorted"
        )
        #expect(edited.path == "/Volumes/2TB/Soccer 2026/Game One (2026-09-12) Edited Sorted/Cash")
    }

    @Test("Single-level rule keeps Edited folder inside base destination")
    func singleLevelRuleStaysInsideBaseDestination() {
        let base = URL(fileURLWithPath: "/Volumes/2TB/Soccer 2026/Game One (2026-09-12)", isDirectory: true)
        let orig = base.appendingPathComponent("Oliver", isDirectory: true)
        let edited = ExportPathRouter.developedCompanionFolder(
            for: orig,
            relativeTo: base,
            suffix: " Edited Sorted"
        )
        #expect(edited.path == "/Volumes/2TB/Soccer 2026/Game One (2026-09-12)/Edited Sorted/Oliver")
        #expect(RoutedTransferService.isContained(edited.path, under: base.path))
    }

    @Test("Flat developed folder deduplicates inner levels and stays inside base destination")
    func flatDevelopedFolderRouting() {
        let base = URL(fileURLWithPath: "/Volumes/2TB/Soccer 2026", isDirectory: true)
        let orig = base
            .appendingPathComponent("Game One", isDirectory: true)
            .appendingPathComponent("Cash", isDirectory: true)
        let flat = ExportPathRouter.developedFlatFolder(
            for: orig,
            relativeTo: base,
            suffix: " Edited"
        )
        #expect(flat.path == "/Volumes/2TB/Soccer 2026/Game One Edited")

        let singleBase = URL(fileURLWithPath: "/Volumes/2TB/Soccer 2026/Game One", isDirectory: true)
        let singleOrig = singleBase.appendingPathComponent("Cash", isDirectory: true)
        let singleFlat = ExportPathRouter.developedFlatFolder(
            for: singleOrig,
            relativeTo: singleBase,
            suffix: " Edited"
        )
        #expect(singleFlat.path == "/Volumes/2TB/Soccer 2026/Game One/Edited")
        #expect(RoutedTransferService.isContained(singleFlat.path, under: singleBase.path))
    }

    @Test("Custom developed base subfolder nests outputs safely inside base destination")
    func customBaseSubfolderSanitization() {
        let base = URL(fileURLWithPath: "/Volumes/2TB/Soccer 2026", isDirectory: true)
        let orig = base
            .appendingPathComponent("Game One", isDirectory: true)
            .appendingPathComponent("Cash", isDirectory: true)

        let sorted = ExportPathRouter.developedCompanionFolder(
            for: orig,
            relativeTo: base,
            suffix: " Edited Sorted",
            baseSubfolder: "../Deliverables/Web"
        )
        #expect(sorted.path == "/Volumes/2TB/Soccer 2026/Deliverables/Web/Game One Edited Sorted/Cash")
        #expect(RoutedTransferService.isContained(sorted.path, under: base.path))

        let flat = ExportPathRouter.developedFlatFolder(
            for: orig,
            relativeTo: base,
            suffix: " Edited",
            baseSubfolder: "Deliverables"
        )
        #expect(flat.path == "/Volumes/2TB/Soccer 2026/Deliverables/Game One Edited")
        #expect(RoutedTransferService.isContained(flat.path, under: base.path))
    }

    @Test("Legacy ExportPathRule JSON decodes with safe companion defaults")
    func legacyRuleCodableBackwardCompatibility() throws {
        let legacyJSON = """
        {"id":"11111111-1111-1111-1111-111111111111","name":"People","components":[]}
        """
        let decoded = try JSONDecoder().decode(ExportPathRule.self, from: Data(legacyJSON.utf8))
        #expect(decoded.name == "People")
        #expect(decoded.exportDevelopedCompanion == false)
        #expect(decoded.exportDevelopedSorted == true)
        #expect(decoded.exportDevelopedFlat == false)
        #expect(decoded.developedFolderSuffix == " Edited")
        #expect(decoded.developedFlatFolderSuffix == " Edited")
        #expect(decoded.developedBaseSubfolder == "")
        #expect(decoded.developedFormat == "jpg")
        #expect(decoded.developedQuality == 92)
        #expect(decoded.embedXMPInDeveloped == true)
    }

    @Test("HEIC companion format and flat/subfolder options round-trip through JSON")
    func companionFormatAndOptionsCodable() throws {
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
            exportDevelopedSorted: true,
            exportDevelopedFlat: true,
            developedFolderSuffix: " Edited Sorted",
            developedFlatFolderSuffix: " Edited",
            developedBaseSubfolder: "Deliverables",
            developedFormat: "heic",
            developedQuality: 88
        )
        let encoded = try JSONEncoder().encode(rule)
        let decoded = try JSONDecoder().decode(ExportPathRule.self, from: encoded)
        #expect(decoded.exportDevelopedSorted == true)
        #expect(decoded.exportDevelopedFlat == true)
        #expect(decoded.developedFolderSuffix == " Edited Sorted")
        #expect(decoded.developedFlatFolderSuffix == " Edited")
        #expect(decoded.developedBaseSubfolder == "Deliverables")
        #expect(decoded.developedFormat == "heic")
        #expect(decoded.developedQuality == 88)
    }

    @Test("DuckDevelopExportService renders each photo once, deduplicates flat output, and never overwrites existing files")
    func exportServiceRenderOnceAndDeduplicate() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }

        let src = root.appendingPathComponent("Source", isDirectory: true)
        let dest = root.appendingPathComponent("Soccer 2026", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        let rawURL = src.appendingPathComponent("IMG_0001.jpg")
        try ImageFixture.writeJPEG(to: rawURL, cameraModel: "X-T5", lensModel: "50mm", iso: 400)

        let peopleCatID = UUID()
        let alex = CustomTag(name: "Alex", categoryID: peopleCatID)
        let cash = CustomTag(name: "Cash", categoryID: peopleCatID)
        let photoSet = PhotoSet(baseName: "IMG_0001", mediaFiles: [rawURL], editPath: nil)

        // Pre-seed an existing file in the flat folder to verify collision-safe naming (no overwrite).
        let existingFlatDir = dest.appendingPathComponent("Game One Edited", isDirectory: true)
        try FileManager.default.createDirectory(at: existingFlatDir, withIntermediateDirectories: true)
        let existingFlatFile = existingFlatDir.appendingPathComponent("IMG_0001.jpg")
        let sentinel = Data("DO_NOT_OVERWRITE".utf8)
        try sentinel.write(to: existingFlatFile)

        let plan = RoutedPlan(
            operation: .copyOriginals,
            baseDestination: dest,
            rule: [.customText("Game One"), .tagCategory(peopleCatID)],
            photos: [RoutedPhoto(photoSet: photoSet, metadata: MetadataSnapshot(), tags: [alex, cash])],
            exportDevelopedCompanion: true,
            exportDevelopedSorted: true,
            exportDevelopedFlat: true,
            developedFolderSuffix: " Edited Sorted",
            developedFlatFolderSuffix: " Edited",
            developedBaseSubfolder: "",
            developedFileSuffix: "",
            developedPlaceNextToOriginals: false,
            developedFormat: "jpg",
            developedQuality: 92,
            embedXMPInDeveloped: false
        )

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var _jobs = 0
            func record(_ n: Int) { lock.lock(); _jobs += n; lock.unlock() }
            var jobs: Int { lock.lock(); defer { lock.unlock() }; return _jobs }
        }
        let counter = Counter()

        let service = DuckDevelopExportService { _, manifestURL in
            let data = try! Data(contentsOf: manifestURL)
            let manifest = try! JSONDecoder().decode(DuckDevelopExportService.Manifest.self, from: data)
            counter.record(manifest.jobs.count)
            for job in manifest.jobs {
                let out = URL(fileURLWithPath: job.outputPath)
                try! Data("RENDERED_JPG".utf8).write(to: out)
            }
            return DuckDevelopExportService.RenderResult(exitCode: 0, stderr: "", launchError: nil)
        }

        let result = await service.export(
            plan: plan,
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            iptc: IPTCMetadata(),
            categoryNameProvider: { $0 == peopleCatID ? "People" : nil }
        )

        // Rendered ONCE even though photo belongs to 2 people + 1 flat folder!
        #expect(counter.jobs == 1)
        #expect(result.sortedCount == 2)
        #expect(result.flatCount == 1)
        #expect(result.failedFiles.isEmpty)
        #expect(result.launchError == nil)

        // Sorted per-person folders each received a copy
        #expect(FileManager.default.fileExists(atPath: dest.appendingPathComponent("Game One Edited Sorted/Alex/IMG_0001.jpg").path))
        #expect(FileManager.default.fileExists(atPath: dest.appendingPathComponent("Game One Edited Sorted/Cash/IMG_0001.jpg").path))

        // Flat folder preserved the pre-existing file and wrote a collision-safe _1 copy
        #expect(try Data(contentsOf: existingFlatFile) == sentinel)
        #expect(FileManager.default.fileExists(atPath: existingFlatDir.appendingPathComponent("IMG_0001_1.jpg").path))
    }

    @Test("DuckDevelopExportService reports missing rendered outputs instead of silently succeeding")
    func exportServiceReportsMissingOutputs() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }

        let src = root.appendingPathComponent("Source", isDirectory: true)
        let dest = root.appendingPathComponent("Dest", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        let rawURL = src.appendingPathComponent("IMG_0002.jpg")
        try ImageFixture.writeJPEG(to: rawURL, cameraModel: "X-T5", lensModel: "50mm", iso: 400)
        let photoSet = PhotoSet(baseName: "IMG_0002", mediaFiles: [rawURL], editPath: nil)

        let plan = RoutedPlan(
            operation: .copyOriginals,
            baseDestination: dest,
            rule: [.customText("Game One")],
            photos: [RoutedPhoto(photoSet: photoSet, metadata: MetadataSnapshot(), tags: [])],
            exportDevelopedCompanion: true,
            exportDevelopedSorted: false,
            exportDevelopedFlat: true,
            embedXMPInDeveloped: false
        )

        let service = DuckDevelopExportService { _, _ in
            // Simulate DuckDevelop failing to produce output file
            DuckDevelopExportService.RenderResult(exitCode: 1, stderr: "render failed", launchError: nil)
        }

        let result = await service.export(
            plan: plan,
            executableURL: URL(fileURLWithPath: "/usr/bin/false"),
            iptc: IPTCMetadata(),
            categoryNameProvider: { _ in nil }
        )

        #expect(result.flatCount == 0)
        #expect(result.sortedCount == 0)
        #expect(result.exitCode == 1)
        #expect(result.failedFiles.count == 1)
    }

    @Test("Disabling sortOriginals keeps one flat original family while still routing developed copies per person")
    func flatOriginalsNoDuplicateRawsWithSortedDeveloped() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }

        let src = root.appendingPathComponent("Source", isDirectory: true)
        let dest = root.appendingPathComponent("Soccer 2026", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        let rawURL = src.appendingPathComponent("IMG_0099.RAF")
        let recipeURL = src.appendingPathComponent("IMG_0099.duckdevelop")
        try Data("RAW_BYTES".utf8).write(to: rawURL)
        try Data("{\"exposure\":0.5}".utf8).write(to: recipeURL)

        let peopleCatID = UUID()
        let alex = CustomTag(name: "Alex", categoryID: peopleCatID)
        let cash = CustomTag(name: "Cash", categoryID: peopleCatID)
        let photoSet = PhotoSet(
            baseName: "IMG_0099",
            mediaFiles: [rawURL],
            editPath: recipeURL
        )

        let plan = RoutedPlan(
            operation: .moveOriginals,
            baseDestination: dest,
            rule: [.customText("Game One"), .tagCategory(peopleCatID)],
            photos: [RoutedPhoto(photoSet: photoSet, metadata: MetadataSnapshot(), tags: [alex, cash])],
            sortOriginals: false,
            originalsFlatFolderSuffix: " RAWs",
            exportDevelopedCompanion: true,
            exportDevelopedSorted: true,
            exportDevelopedFlat: true,
            developedFolderSuffix: " Edited Sorted",
            developedFlatFolderSuffix: " Edited",
            developedFormat: "jpg",
            embedXMPInDeveloped: false
        )

        // Phase 1: Move originals flat (1 copy of RAW + .duckdevelop + .xmp, zero duplicates!)
        let transfer = RoutedTransferService()
        let summary = try await transfer.execute(plan, categoryNameProvider: { $0 == peopleCatID ? "People" : nil })
        #expect(summary.fileCount == 2) // 1 RAW + 1 .duckdevelop (not duplicated per person!)
        #expect(FileManager.default.fileExists(atPath: dest.appendingPathComponent("Game One RAWs/IMG_0099.RAF").path))
        #expect(FileManager.default.fileExists(atPath: dest.appendingPathComponent("Game One RAWs/IMG_0099.duckdevelop").path))
        #expect(!FileManager.default.fileExists(atPath: dest.appendingPathComponent("Game One/Alex/IMG_0099.RAF").path))

        // Phase 2: DuckDevelop finds the moved RAW + recipe in "Game One RAWs/" and outputs sorted + flat JPEGs
        let devService = DuckDevelopExportService { _, manifestURL in
            let data = try! Data(contentsOf: manifestURL)
            let manifest = try! JSONDecoder().decode(DuckDevelopExportService.Manifest.self, from: data)
            #expect(manifest.jobs.count == 1)
            #expect(manifest.jobs[0].sourcePath.hasSuffix("Game One RAWs/IMG_0099.RAF"))
            #expect(manifest.jobs[0].recipePath?.hasSuffix("Game One RAWs/IMG_0099.duckdevelop") == true)
            try! Data("JPG_BYTES".utf8).write(to: URL(fileURLWithPath: manifest.jobs[0].outputPath))
            return DuckDevelopExportService.RenderResult(exitCode: 0, stderr: "", launchError: nil)
        }

        let devResult = await devService.export(
            plan: plan,
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            iptc: IPTCMetadata(),
            categoryNameProvider: { $0 == peopleCatID ? "People" : nil }
        )

        #expect(devResult.sortedCount == 2)
        #expect(devResult.flatCount == 1)
        #expect(devResult.failedFiles.isEmpty)
        #expect(FileManager.default.fileExists(atPath: dest.appendingPathComponent("Game One Edited Sorted/Alex/IMG_0099.jpg").path))
        #expect(FileManager.default.fileExists(atPath: dest.appendingPathComponent("Game One Edited Sorted/Cash/IMG_0099.jpg").path))
        #expect(FileManager.default.fileExists(atPath: dest.appendingPathComponent("Game One Edited/IMG_0099.jpg").path))
    }

    @Test("Folder suffixes automatically insert a single space without double-spacing or breaking explicit separators")
    func folderSuffixAutoSpacing() {
        #expect(ExportPathRouter.appendFolderSuffix("Test export", suffix: "RAW's") == "Test export RAW's")
        #expect(ExportPathRouter.appendFolderSuffix("Test export", suffix: " Edited") == "Test export Edited")
        #expect(ExportPathRouter.appendFolderSuffix("Test export", suffix: "Edited Sorted") == "Test export Edited Sorted")
        #expect(ExportPathRouter.appendFolderSuffix("Test export", suffix: "_RAWs") == "Test export_RAWs")
        #expect(ExportPathRouter.appendFolderSuffix("Test export", suffix: "-Edited") == "Test export-Edited")
        #expect(ExportPathRouter.appendFolderSuffix("Test export", suffix: "   ") == "Test export")
    }

    @Test("Flat originals combined with next-to-originals places developed copy beside flat original")
    func flatOriginalsWithNextToOriginalsPlacement() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }

        let src = root.appendingPathComponent("Source", isDirectory: true)
        let dest = root.appendingPathComponent("Soccer 2026", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        let rawURL = src.appendingPathComponent("IMG_0100.RAF")
        try Data("RAW".utf8).write(to: rawURL)

        let peopleCatID = UUID()
        let alex = CustomTag(name: "Alex", categoryID: peopleCatID)
        let cash = CustomTag(name: "Cash", categoryID: peopleCatID)
        let photoSet = PhotoSet(baseName: "IMG_0100", mediaFiles: [rawURL], editPath: nil)

        let plan = RoutedPlan(
            operation: .copyOriginals,
            baseDestination: dest,
            rule: [.customText("Game One"), .tagCategory(peopleCatID)],
            photos: [RoutedPhoto(photoSet: photoSet, metadata: MetadataSnapshot(), tags: [alex, cash])],
            sortOriginals: false,
            originalsFlatFolderSuffix: "RAWs",
            exportDevelopedCompanion: true,
            exportDevelopedSorted: true,
            exportDevelopedFlat: false,
            developedPlaceNextToOriginals: true,
            developedFormat: "jpg",
            embedXMPInDeveloped: false
        )

        let service = DuckDevelopExportService { _, manifestURL in
            let data = try! Data(contentsOf: manifestURL)
            let manifest = try! JSONDecoder().decode(DuckDevelopExportService.Manifest.self, from: data)
            try! Data("JPG".utf8).write(to: URL(fileURLWithPath: manifest.jobs[0].outputPath))
            return DuckDevelopExportService.RenderResult(exitCode: 0, stderr: "", launchError: nil)
        }

        let result = await service.export(
            plan: plan,
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            iptc: IPTCMetadata(),
            categoryNameProvider: { $0 == peopleCatID ? "People" : nil }
        )

        #expect(result.sortedCount == 1)
        #expect(result.failedFiles.isEmpty)
        #expect(FileManager.default.fileExists(atPath: dest.appendingPathComponent("Game One RAWs/IMG_0100.jpg").path))
        #expect(!FileManager.default.fileExists(atPath: dest.appendingPathComponent("Game One/Alex/IMG_0100.jpg").path))
    }

    @Test("DuckDevelopExportService stops cleanly and marks wasCancelled when task is cancelled")
    func exportServiceHonorsCancellation() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }

        let src = root.appendingPathComponent("Source", isDirectory: true)
        let dest = root.appendingPathComponent("Dest", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        let rawURL = src.appendingPathComponent("IMG_0101.jpg")
        try ImageFixture.writeJPEG(to: rawURL, cameraModel: "X-T5", lensModel: "50mm", iso: 400)
        let photoSet = PhotoSet(baseName: "IMG_0101", mediaFiles: [rawURL], editPath: nil)

        let plan = RoutedPlan(
            operation: .copyOriginals,
            baseDestination: dest,
            rule: [.customText("Game One")],
            photos: [RoutedPhoto(photoSet: photoSet, metadata: MetadataSnapshot(), tags: [])],
            exportDevelopedCompanion: true,
            exportDevelopedSorted: false,
            exportDevelopedFlat: true,
            embedXMPInDeveloped: false
        )

        let service = DuckDevelopExportService { _, _ in
            // Should not even be called when task is already cancelled before render
            Issue.record("Render runner should not execute after cancellation")
            return DuckDevelopExportService.RenderResult(exitCode: 0, stderr: "", launchError: nil)
        }

        let task = Task {
            await service.export(
                plan: plan,
                executableURL: URL(fileURLWithPath: "/usr/bin/true"),
                iptc: IPTCMetadata(),
                categoryNameProvider: { _ in nil }
            )
        }
        task.cancel()
        let result = await task.value
        #expect(result.wasCancelled == true)
        #expect(result.totalExported == 0)
    }
}
