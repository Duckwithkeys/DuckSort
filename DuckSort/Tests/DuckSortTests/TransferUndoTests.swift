import Testing
import Foundation
@testable import DuckSort

struct TransferUndoTests {
    @Test
    func undoRoutedMoveRestoresFilesSidecarsAndRemovesEmptyCreatedFolders() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuckSortUndoMove-\(UUID().uuidString)")
        let srcDir = root.appendingPathComponent("Source")
        let dstDir = root.appendingPathComponent("Dest")
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let media = srcDir.appendingPathComponent("IMG_100.jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: media)

        let photoSet = PhotoSet(baseName: "IMG_100", mediaFiles: [media], editPath: nil)
        let plan = RoutedPlan(
            operation: .moveOriginals,
            baseDestination: dstDir,
            rule: [.customText("Event"), .customText("Keepers")],
            photos: [RoutedPhoto(photoSet: photoSet, metadata: MetadataSnapshot(), tags: [])]
        )

        let routed = RoutedTransferService()
        let summary = try await routed.execute(plan, categoryNameProvider: { _ in nil })
        let undoRecord = try #require(summary.undoRecord)

        let movedMedia = dstDir.appendingPathComponent("Event/Keepers/IMG_100.jpg")
        #expect(FileManager.default.fileExists(atPath: movedMedia.path))
        #expect(!FileManager.default.fileExists(atPath: media.path))

        // Undo the move
        let undoService = TransferUndoService()
        let undoSummary = await undoService.undo(undoRecord)
        #expect(undoSummary.restoredCount == 1)
        #expect(!undoSummary.hadIssues)
        #expect(undoSummary.removedDirectories == 2) // Keepers + Event
        #expect(FileManager.default.fileExists(atPath: media.path))
        #expect(!FileManager.default.fileExists(atPath: movedMedia.path))
        #expect(FileManager.default.fileExists(atPath: dstDir.path))
    }

    @Test
    func copyOperationDoesNotProduceUndoRecord() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuckSortCopyNoUndo-\(UUID().uuidString)")
        let srcDir = root.appendingPathComponent("Source")
        let dstDir = root.appendingPathComponent("Dest")
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let media = srcDir.appendingPathComponent("IMG_200.jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: media)
        let photoSet = PhotoSet(baseName: "IMG_200", mediaFiles: [media], editPath: nil)

        let transfer = FileTransferService()
        let summary = try await transfer.execute(TransferPlan(
            operation: .copy,
            destinationDirectory: dstDir,
            photoSets: [photoSet]
        ))
        #expect(summary.undoRecord == nil)
    }

    @Test
    func undoSkipsConflictsAndPreservesNonEmptyFolders() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuckSortUndoConflict-\(UUID().uuidString)")
        let srcDir = root.appendingPathComponent("Source")
        let dstDir = root.appendingPathComponent("Dest")
        let createdSub = dstDir.appendingPathComponent("Sub")
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: createdSub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let orig = srcDir.appendingPathComponent("IMG_300.jpg")
        let moved = createdSub.appendingPathComponent("IMG_300.jpg")
        let userFile = createdSub.appendingPathComponent("KeepMe.txt")

        // Simulate a newer file created at the original path after the move
        try Data("new-content".utf8).write(to: orig)
        try Data("old-content".utf8).write(to: moved)
        try Data("do-not-delete".utf8).write(to: userFile)

        let record = TransferUndoRecord(
            operationDescription: "Move",
            destinationRoot: dstDir,
            movedFiles: [MovedFileEntry(originalURL: orig, destinationURL: moved)],
            createdDirectories: [createdSub]
        )

        let summary = await TransferUndoService().undo(record)
        #expect(summary.restoredCount == 0)
        #expect(summary.skippedConflicts.count == 1)
        #expect(summary.removedDirectories == 0)
        // Original newer file must remain untouched, and non-empty Sub folder must remain
        #expect(try Data(contentsOf: orig) == Data("new-content".utf8))
        #expect(FileManager.default.fileExists(atPath: userFile.path))
    }
}
