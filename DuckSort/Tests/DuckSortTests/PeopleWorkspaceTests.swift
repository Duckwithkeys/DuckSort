import Testing
import Foundation
@testable import DuckSort

@MainActor
struct PeopleWorkspaceTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"] != nil))
    func scanAndReviewAreIndependentOfApplication() async throws {
        let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"]))
        let directory = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let photos = try ["astronaut", "pair", "blank"].map { name in
            let url = directory.appendingPathComponent(name + ".png")
            try FileManager.default.copyItem(at: root.appendingPathComponent(name + ".png"), to: url)
            return PhotoSet(baseName: name, mediaFiles: [url], editPath: nil)
        }
        let review = PeopleReview()
        #expect(review.emptySuggestionMessage(for: photos[0].id) == "Waiting for face analysis.")
        #expect(review.emptySuggestionMessage(for: photos[0].id, paused: true) == "Face analysis paused.")
        await review.scan(photos, selection: .init(), directory: root.appendingPathComponent("PeopleModels"))
        #expect(review.emptySuggestionMessage(for: photos[2].id) == "No faces detected.")
        #expect(review.emptySuggestionMessage(for: photos[0].id) == "Confirm a face in People to start getting suggestions.")
        #expect(review.faces[photos[1].id]?.count == 2)
        #expect(review.faces[photos[2].id]?.isEmpty == true)
        let face = try #require(review.faces[photos[0].id]?.first)
        #expect(CGRect(x: 0, y: 0, width: 1, height: 1).contains(face.box))
        review.confirm("Alex", for: face)
        #expect(review.emptySuggestionMessage(for: photos[0].id) == "All suggested names are already tagged.")
        for detected in review.faces[photos[1].id] ?? [] { review.ignore(detected) }
        #expect(review.emptySuggestionMessage(for: photos[1].id) == "No matching names found.")
        for detected in review.faces[photos[1].id] ?? [] { review.confirm("", for: detected) }
        let other = try #require(review.faces[photos[1].id]?.first)
        #expect(review.suggestion(for: other)?.name == "Alex")
        #expect(review.names(for: photos[0].id) == ["Alex"])
        #expect(review.names(for: photos[1].id) == ["Alex"])
        #expect(review.confirmed[other.id] == nil)
        review.ignore(other)
        #expect(review.suggestion(for: other) == nil)
        review.confirm("Sam", for: other)
        #expect(review.names(for: photos[1].id).contains("Sam"))
        let tags = TagStore(storeURL: directory.appendingPathComponent("tags.json"))
        #expect(review.people(in: photos, tags: tags)["Sam"] == [photos[1].id])
        await tags.waitForSave()
        review.confirm("", for: other)
        #expect(!review.names(for: photos[1].id).contains("Sam"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).allSatisfy { !$0.hasSuffix(".xmp") })
    }

    @Test func peopleListUsesPeopleTagsAndOpensSpecificPhoto() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try library(at: root)
        let photos = model.photoSets
        let people = model.tagStore.addCategory(name: "People")
        let alex = model.tagStore.addTag(name: "Alex", categoryID: people.id)
        let group = model.tagStore.addTag(name: "Team", categoryID: people.id)
        let sport = model.tagStore.ensureTag(named: "Soccer")
        model.tagStore.setTags([alex.id, sport.id, group.id], for: photos[1].id)
        let review = model.peopleReview
        #expect(review.people(in: photos, tags: model.tagStore) == ["Alex": [photos[1].id]])
        review.person = "Alex"
        review.inspect(photos[2].id)
        #expect(review.focused == photos[2].id)
        #expect(review.person == nil)
        #expect(model.focusedPhotoIndex == 0)
        await model.tagStore.waitForSave()
    }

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
