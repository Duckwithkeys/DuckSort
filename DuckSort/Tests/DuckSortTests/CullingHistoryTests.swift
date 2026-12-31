import Testing
import Foundation
@testable import DuckSort

@MainActor
struct CullingHistoryTests {

    private func createTestContext(in directory: URL) throws -> (PhotoLibraryViewModel, PhotoSet, PhotoSet) {
        let store = TagStore(storeURL: directory.appendingPathComponent("tags.json"))
        let viewModel = PhotoLibraryViewModel(tagStore: store)
        let first = directory.appendingPathComponent("IMG_0001.jpg")
        let second = directory.appendingPathComponent("IMG_0002.jpg")
        for url in [first, second] {
            try ImageFixture.writeJPEG(to: url, cameraModel: "Camera", lensModel: "Lens", iso: 100)
        }

        let photo1 = PhotoSet(
            id: UUID(),
            baseName: "IMG_0001",
            mediaFiles: [first],
            editPath: nil
        )
        let photo2 = PhotoSet(
            id: UUID(),
            baseName: "IMG_0002",
            mediaFiles: [second],
            editPath: nil
        )

        viewModel.photoSets = [photo1, photo2]
        return (viewModel, photo1, photo2)
    }

    @Test
    func undoRedo_ratingChange() async throws {
        let directory = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (viewModel, photo1, _) = try createTestContext(in: directory)

        // Initially nil rating
        #expect(viewModel.photoSets[0].rating == nil)
        #expect(!(viewModel.canUndo))
        #expect(!(viewModel.canRedo))

        // Set rating
        viewModel.setRating(5, for: photo1.id)
        #expect(viewModel.photoSets[0].rating == 5)
        #expect(viewModel.canUndo)
        #expect(!(viewModel.canRedo))

        // Undo
        viewModel.undo()
        #expect(viewModel.photoSets[0].rating == nil)
        #expect(!(viewModel.canUndo))
        #expect(viewModel.canRedo)

        // Redo
        viewModel.redo()
        #expect(viewModel.photoSets[0].rating == 5)
        #expect(viewModel.canUndo)
        #expect(!(viewModel.canRedo))
        await viewModel.waitForPendingEdits()
        await viewModel.tagStore.waitForSave()
        #expect(viewModel.errorMessage == nil)
        #expect(XMPTaggingService().readSidecarData(from: photo1).rating == 5)
    }

    @Test
    func undoRedo_pickFlagChange() async throws {
        let directory = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (viewModel, _, photo2) = try createTestContext(in: directory)

        // Initially nil pick
        #expect(viewModel.photoSets[1].pick == nil)

        // Set pick to reject (-1)
        viewModel.setPick(-1, for: photo2.id)
        #expect(viewModel.photoSets[1].pick == -1)

        // Undo
        viewModel.undo()
        #expect(viewModel.photoSets[1].pick == nil)

        // Redo
        viewModel.redo()
        #expect(viewModel.photoSets[1].pick == -1)
        await viewModel.waitForPendingEdits()
        await viewModel.tagStore.waitForSave()
        #expect(viewModel.errorMessage == nil)
        #expect(XMPTaggingService().readSidecarData(from: photo2).pick == -1)
    }

    @Test
    func undoRedo_tagChange() async throws {
        let directory = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (viewModel, photo1, _) = try createTestContext(in: directory)
        let tag = try #require(viewModel.tagStore.tags.first, "TagStore tags list is empty")
        
        #expect(viewModel.tagStore.assignedTagIDs(for: photo1.id).isEmpty)

        // Apply tag
        viewModel.applyTag(tag, to: photo1.id)
        #expect(viewModel.tagStore.assignedTagIDs(for: photo1.id).contains(tag.id))

        // Undo
        viewModel.undo()
        #expect(!(viewModel.tagStore.assignedTagIDs(for: photo1.id).contains(tag.id)))

        // Redo
        viewModel.redo()
        #expect(viewModel.tagStore.assignedTagIDs(for: photo1.id).contains(tag.id))
        await viewModel.waitForPendingEdits()
        await viewModel.tagStore.waitForSave()
        #expect(viewModel.errorMessage == nil)
        #expect(XMPTaggingService().readSidecarData(from: photo1).tags.contains(tag.name))
        let saved = TagStore(storeURL: directory.appendingPathComponent("tags.json"))
        #expect(saved.tag(id: tag.id) != nil)
        #expect(saved.assignedTagIDs(for: photo1.id).isEmpty)
    }

    @Test
    func historyStackDepthLimit() async throws {
        let directory = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (viewModel, photo1, _) = try createTestContext(in: directory)

        // Perform 200 rating changes
        for i in 1...200 {
            viewModel.setRating(i % 5 + 1, for: photo1.id)
        }

        // Verify undo stack limit works (it shouldn't exceed our cap of 150)
        var undoCount = 0
        while viewModel.canUndo {
            viewModel.undo()
            undoCount += 1
        }
        #expect(undoCount == 150)
        await viewModel.waitForPendingEdits()
        await viewModel.tagStore.waitForSave()
        #expect(viewModel.errorMessage == nil)
    }
}
