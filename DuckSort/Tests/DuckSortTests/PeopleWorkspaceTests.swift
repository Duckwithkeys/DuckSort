import Testing
import Foundation
@testable import DuckSort

@MainActor
struct PeopleWorkspaceTests {
    private func library(at root: URL) throws -> PhotoLibraryViewModel {
        let store = TagStore(storeURL: root.appendingPathComponent("tags.json"))
        let library = PhotoLibraryViewModel(tagStore: store,
            packLibrary: TagPackLibrary(storeURL: root.appendingPathComponent("packs.json")))
        library.photoSets = try ["first", "second", "third"].map { name in
            let file = root.appendingPathComponent(name + ".jpg")
            try ImageFixture.writeJPEG(to: file, cameraModel: "Test", lensModel: "Lens", iso: 100)
            return PhotoSet(baseName: name, mediaFiles: [file], editPath: nil)
        }
        for photo in library.photoSets { library.setPhotoMetadata(for: photo.id, metadata: MetadataSnapshot()) }
        return library
    }

    @Test func onlyExplicitPhotosReceiveTheirOwnKeywords() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try library(at: root)
        let photos = library.photoSets
        let ids = photos.map(\.id)
        let xmp = XMPTaggingService()
        let existing = library.tagStore.ensureTag(named: "Sport")
        library.tagStore.setTags([existing.id], for: ids[1])
        try xmp.applyTagNames(["Sport"], to: photos[1])
        library.photoSets[0].isSelected = true
        let names: [UUID: Set<String>] = [ids[0]: ["Unselected"], ids[1]: ["Alex", "Sam"], ids[2]: ["Sam"]]
        let empty = await library.applyPeopleKeywords(names, selected: [])
        #expect(empty.changed.isEmpty)
        #expect(!library.canUndo)
        let selection = Set(ids.dropFirst())
        let result = await library.applyPeopleKeywords(names, selected: selection)
        #expect(result.changed == selection)
        #expect(result.failures.isEmpty)
        #expect(library.photoSets.map(\.isSelected) == [true, false, false])
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("first.xmp").path))
        #expect(!library.tagStore.tags.contains { $0.name == "Unselected" })
        #expect(xmp.readSidecarData(from: photos[1]).tags == ["Sport", "Alex", "Sam"])
        #expect(xmp.readSidecarData(from: photos[2]).tags == ["Sam"])
        let repeatResult = await library.applyPeopleKeywords(names, selected: selection)
        #expect(repeatResult.changed.isEmpty)
        library.undo()
        await library.waitForPendingEdits()
        #expect(!library.canUndo)
        #expect(xmp.readSidecarData(from: photos[1]).tags == ["Sport"])
        #expect(xmp.readSidecarData(from: photos[2]).tags.isEmpty)
        library.redo()
        await library.waitForPendingEdits()
        #expect(xmp.readSidecarData(from: photos[2]).tags == ["Sam"])
        await library.tagStore.waitForSave()
    }

    @Test func staleAndConflictingInputsCannotOverwriteMetadata() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try library(at: root)
        let photos = library.photoSets
        let stale = UUID()
        let xmp = XMPTaggingService()
        try xmp.applyTagNames(["External"], to: photos[0])
        library.photoSets[1].sidecarConflicts = photos[1].mediaFiles
        let ids = [photos[0].id, photos[1].id, stale]
        let names = Dictionary(uniqueKeysWithValues: ids.map { ($0, Set(["Alex"])) })
        let result = await library.applyPeopleKeywords(names, selected: Set(ids))
        #expect(result.changed.isEmpty)
        #expect(result.failures.count == 3)
        #expect(!library.canUndo)
        #expect(xmp.readSidecarData(from: photos[0]).tags == ["External"])
        #expect(library.tagStore.assignedTagIDs(for: photos[0].id).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("second.xmp").path))
        await library.tagStore.waitForSave()
    }
}
