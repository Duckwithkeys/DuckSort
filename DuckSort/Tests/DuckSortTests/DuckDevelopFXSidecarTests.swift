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
}
