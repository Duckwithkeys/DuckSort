import Testing
import Foundation
@testable import DuckSort

struct DuckDevelopFXSidecarTests {
    @Test
    func scannerPairsDuckDevelopAndFXSidecarTogether() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuckSortFXTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let jpg = dir.appendingPathComponent("DSCF0142.jpg")
        let recipe = dir.appendingPathComponent("DSCF0142.duckdevelop")
        let fx = dir.appendingPathComponent("DSCF0142.duckdevelop-fx")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: jpg)
        try Data("{}".utf8).write(to: recipe)
        try Data("{\"version\":1}".utf8).write(to: fx)

        let scanner = FileScanner()
        let result = try await scanner.scanDirectory(dir)
        #expect(result.photoSets.count == 1)
        let set = try #require(result.photoSets.first)
        #expect(set.hasEdit)
        #expect(set.editPath?.lastPathComponent == "DSCF0142.duckdevelop")
        #expect(set.fxEditPath?.lastPathComponent == "DSCF0142.duckdevelop-fx")
        #expect(set.allFiles.count == 3)
    }

    @Test
    func fxSidecarOnlyStillMarksPhotoAsEditedAndMovesWithMedia() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuckSortFXMove-\(UUID().uuidString)")
        let src = root.appendingPathComponent("Src")
        let dst = root.appendingPathComponent("Dst")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let jpg = src.appendingPathComponent("IMG_500.jpg")
        let fx = src.appendingPathComponent("IMG_500.duckdevelop-fx")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: jpg)
        try Data("{\"version\":1,\"lutIntensity\":0.8}".utf8).write(to: fx)

        let scanned = try await FileScanner().scanDirectory(src)
        let set = try #require(scanned.photoSets.first)
        #expect(set.hasEdit)
        #expect(set.editPath == nil)
        #expect(set.fxEditPath != nil)

        let summary = try await FileTransferService().execute(TransferPlan(
            operation: .move,
            destinationDirectory: dst,
            photoSets: [set]
        ))
        #expect(FileManager.default.fileExists(atPath: dst.appendingPathComponent("IMG_500.jpg").path))
        #expect(FileManager.default.fileExists(atPath: dst.appendingPathComponent("IMG_500.duckdevelop-fx").path))

        let undoRecord = try #require(summary.undoRecord)
        let undoSummary = await TransferUndoService().undo(undoRecord)
        #expect(undoSummary.restoredCount >= 2)
        #expect(FileManager.default.fileExists(atPath: jpg.path))
        #expect(FileManager.default.fileExists(atPath: fx.path))
    }

    @Test
    func scanFilesPairsBothDuckDevelopAndFXSidecars() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuckSortFXScanFiles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let jpg = dir.appendingPathComponent("DSCF0999.jpg")
        let recipe = dir.appendingPathComponent("DSCF0999.duckdevelop")
        let fx = dir.appendingPathComponent("DSCF0999.duckdevelop-fx")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: jpg)
        try Data("{}".utf8).write(to: recipe)
        try Data("{\"version\":1}".utf8).write(to: fx)

        // Test both orderings to ensure neither sidecar overwrites the other
        for urls in [[jpg, recipe, fx], [fx, recipe, jpg]] {
            let result = await FileScanner().scanFiles(urls)
            #expect(result.photoSets.count == 1)
            let set = try #require(result.photoSets.first)
            #expect(set.editPath?.lastPathComponent == "DSCF0999.duckdevelop")
            #expect(set.fxEditPath?.lastPathComponent == "DSCF0999.duckdevelop-fx")
            #expect(set.allFiles.count == 3)
            #expect(result.scannedFileCount == 3)
        }
    }

    @Test
    func orphanFXSidecarsArePreservedByScanner() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuckSortFXOrphan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let orphanFX = dir.appendingPathComponent("ORPHAN_A.duckdevelop-fx")
        let orphanRecipe = dir.appendingPathComponent("ORPHAN_B.duckdevelop")
        let orphanBothFX = dir.appendingPathComponent("ORPHAN_B.duckdevelop-fx")
        try Data("{}".utf8).write(to: orphanFX)
        try Data("{}".utf8).write(to: orphanRecipe)
        try Data("{}".utf8).write(to: orphanBothFX)

        let result = try await FileScanner().scanDirectory(dir)
        #expect(result.photoSets.count == 2)
        let setA = try #require(result.photoSets.first(where: { $0.baseName == "ORPHAN_A" }))
        #expect(setA.editPath == nil)
        #expect(setA.fxEditPath?.lastPathComponent == "ORPHAN_A.duckdevelop-fx")
        let setB = try #require(result.photoSets.first(where: { $0.baseName == "ORPHAN_B" }))
        #expect(setB.editPath?.lastPathComponent == "ORPHAN_B.duckdevelop")
        #expect(setB.fxEditPath?.lastPathComponent == "ORPHAN_B.duckdevelop-fx")
        #expect(setB.allFiles.count == 2)
    }

    @Test @MainActor
    func sidecarLiveUpdateDoesNotClobberEditPathAndCountsBothSidecars() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuckSortFXLive-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let jpg = dir.appendingPathComponent("LIVE_01.jpg")
        let recipe = dir.appendingPathComponent("LIVE_01.duckdevelop")
        let fx = dir.appendingPathComponent("LIVE_01.duckdevelop-fx")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: jpg)
        try Data("{}".utf8).write(to: recipe)
        try Data("{}".utf8).write(to: fx)

        let vm = PhotoLibraryViewModel.makeForTesting()
        var initialSet = PhotoSet(baseName: "LIVE_01", mediaFiles: [jpg], editPath: recipe, fxEditPath: nil)
        initialSet.isSelected = true
        vm.photoSets = [initialSet]
        vm.updateDerivedState()
        #expect(vm.selectedFileCount == 2)

        // Adding .duckdevelop-fx must preserve editPath and bump file count to 3
        vm.applyDuckDevelopSidecarUpdate(sidecarURL: fx, removed: false)
        #expect(vm.photoSets[0].editPath?.lastPathComponent == "LIVE_01.duckdevelop")
        #expect(vm.photoSets[0].fxEditPath?.lastPathComponent == "LIVE_01.duckdevelop-fx")
        #expect(vm.selectedFileCount == 3)

        let grouping = FileGroupingResult(sourceDirectories: [dir], photoSets: vm.photoSets)
        #expect(grouping.totalFileCount == 3)

        // Removing .duckdevelop-fx must clear fxEditPath while keeping editPath
        vm.applyDuckDevelopSidecarUpdate(sidecarURL: fx, removed: true)
        #expect(vm.photoSets[0].editPath?.lastPathComponent == "LIVE_01.duckdevelop")
        #expect(vm.photoSets[0].fxEditPath == nil)
        #expect(vm.selectedFileCount == 2)
    }

    @Test
    func copyWithCollisionRenamesBothDuckDevelopAndFXSidecars() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuckSortFXCopyCollision-\(UUID().uuidString)")
        let src = root.appendingPathComponent("Src")
        let dst = root.appendingPathComponent("Dst")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let jpg = src.appendingPathComponent("COLL_01.jpg")
        let recipe = src.appendingPathComponent("COLL_01.duckdevelop")
        let fx = src.appendingPathComponent("COLL_01.duckdevelop-fx")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: jpg)
        try Data("{\"exp\":1}".utf8).write(to: recipe)
        try Data("{\"fx\":1}".utf8).write(to: fx)

        // Pre-populate collision in destination
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: dst.appendingPathComponent("COLL_01.jpg"))

        let scanned = try await FileScanner().scanDirectory(src)
        let set = try #require(scanned.photoSets.first)
        _ = try await FileTransferService().execute(TransferPlan(
            operation: .copy,
            destinationDirectory: dst,
            photoSets: [set]
        ))

        let dstNames = Set(try FileManager.default.contentsOfDirectory(atPath: dst.path))
        #expect(dstNames.contains("COLL_01.jpg"))
        #expect(dstNames.contains("COLL_01-1.jpg"))
        #expect(dstNames.contains("COLL_01-1.duckdevelop"))
        #expect(dstNames.contains("COLL_01-1.duckdevelop-fx"))
    }
}
