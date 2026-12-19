import Testing
import Foundation
@testable import DuckSort

@MainActor
struct PeopleWorkspaceTests {
    @Test func groupPreferenceUsesCloseMatchesWithoutBoostingWeakScores() {
        let mode = PeopleScope.prefer
        #expect(mode.prefersMember(member: 0.71, outsider: 0.73))
        #expect(!mode.prefersMember(member: 0.62, outsider: 0.85))
        #expect(!mode.prefersMember(member: 0.59, outsider: 0.61))
        #expect(!PeopleScope.global.prefersMember(member: 0.71, outsider: 0.73))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"] != nil))
    func groupsWorkAcrossShootsWithoutSharingPhotoTags() async throws {
        let fixtures = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"]))
        let models = fixtures.appendingPathComponent("PeopleModels")
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("People")
        let portrait = PhotoSet(baseName: "portrait", mediaFiles: [fixtures.appendingPathComponent("astronaut.png")], editPath: nil)
        let game = PhotoSet(baseName: "game", mediaFiles: [fixtures.appendingPathComponent("pair.png")], editPath: nil)
        let first = PeopleReview(store: store)
        await first.scan([portrait], selection: .init(), directory: models)
        let face = try #require(first.faces[portrait.id]?.first)
        first.confirm("Sam", for: face)
        first.addGroup(" Soccer ")
        first.addGroup("soccer")
        first.addGroup("Wedding")
        #expect(first.groups.count == 2)
        first.setMembers([face.id], in: "Soccer", included: true)
        first.setContext(.groupOnly, active: ["Wedding"])
        #expect(first.names(for: portrait.id) == ["Sam"])

        let next = PeopleReview(store: store)
        await next.scan([game], selection: .init(), directory: models)
        let other = try #require(next.faces[game.id]?.first)
        #expect(next.scope == .groupOnly && next.activeGroups == ["Wedding"])
        #expect(next.suggestion(for: other) == nil)
        next.setContext(.groupOnly, active: [])
        #expect(next.names(for: game.id).isEmpty)
        next.setContext(.groupOnly, active: ["Wedding", "Soccer"])
        #expect(next.names(for: game.id) == ["Sam"])
        next.setContext(.prefer, active: ["Wedding"])
        #expect(next.names(for: game.id) == ["Sam"])
        next.setContext(.global, active: [])
        #expect(next.names(for: game.id) == ["Sam"])
        next.setMembers([face.id], in: "Soccer", included: false)
        next.setContext(.groupOnly, active: ["Soccer"])
        #expect(next.names(for: game.id).isEmpty)
        await next.scan([portrait], selection: .init(), directory: models)
        next.confirm("", for: face)
        next.setContext(.global, active: [])
        await next.scan([game], selection: .init(), directory: models)
        #expect(next.names(for: game.id).isEmpty)
        #expect(next.confirmed.isEmpty)
        let fresh = PeopleReview(store: store)
        await fresh.scan([portrait], selection: .init(), directory: models, paused: true)
        #expect(fresh.groups["Soccer"]?.isEmpty == true)
        #expect(fresh.scope == .global)
        fresh.confirm("Sam", for: face)
        let records = try FileManager.default.contentsOfDirectory(at: store, includingPropertiesForKeys: nil)
        for file in records where file.pathExtension == "plist" {
            let data = try Data(contentsOf: file)
            if data.range(of: Data(face.id.uuidString.utf8)) != nil {
                try Data("invalid review".utf8).write(to: file)
            }
        }
        await fresh.scan([game], selection: .init(), directory: models)
        #expect(fresh.message == "Couldn’t read 1 saved photos from other folders.")
        #expect(fresh.faces[game.id]?.count == 2)
    }

    @Test func faceZoomPreservesContextAndClampsToSource() throws {
        let size = CGSize(width: 4000, height: 2000)
        let box = CGRect(x: 0.45, y: 0.4, width: 0.1, height: 0.2)
        #expect(FacePipeline.cropRect(box, in: size, padding: 2) == CGRect(x: 1600, y: 600, width: 800, height: 800))
        let edge = CGRect(x: 0.95, y: 0, width: 0.05, height: 0.1)
        #expect(FacePipeline.cropRect(edge, in: size, padding: 2) == CGRect(x: 3600, y: 0, width: 400, height: 400))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"] != nil))
    func unreadableReviewIsPreserved() async throws {
        let fixtures = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"]))
        let models = fixtures.appendingPathComponent("PeopleModels")
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("People")
        let photo = PhotoSet(baseName: "blank", mediaFiles: [fixtures.appendingPathComponent("blank.png")], editPath: nil)
        let review = PeopleReview(store: store)
        await review.scan([photo], selection: .init(), directory: models)
        let attributes = try FileManager.default.attributesOfItem(atPath: store.path)
        #expect(attributes[.posixPermissions] as? Int == 0o700)
        let files = try FileManager.default.contentsOfDirectory(at: store, includingPropertiesForKeys: nil)
        let file = try #require(files.first)
        let invalid = Data("invalid review".utf8)
        try invalid.write(to: file)
        await review.scan([photo], selection: .init(), directory: models)
        #expect(review.failures[photo.id]?.hasPrefix("Couldn’t restore face analysis.") == true)
        #expect(review.faces[photo.id] == nil)
        #expect(try Data(contentsOf: file) == invalid)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"] != nil))
    func localReviewSurvivesRelaunchAndInvalidatesChangedInputs() async throws {
        let fixtures = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"]))
        let models = fixtures.appendingPathComponent("PeopleModels")
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("People")
        let image = root.appendingPathComponent("game.png")
        try FileManager.default.copyItem(at: fixtures.appendingPathComponent("pair.png"), to: image)
        let photo = PhotoSet(baseName: "game", mediaFiles: [image], editPath: nil)
        let review = PeopleReview(store: store)
        await review.scan([photo], selection: .init(), directory: models)
        let found = try #require(review.faces[photo.id])
        try #require(found.count == 2)
        review.confirm("Alex", for: found[0])
        review.ignore(found[1])

        let next = PeopleReview(store: store)
        let reopened = PhotoSet(baseName: "game", mediaFiles: [image], editPath: nil)
        await next.scan([reopened], selection: .init(), directory: models, paused: true)
        let restored = try #require(next.faces[reopened.id])
        try #require(restored.map(\.id) == found.map(\.id))
        #expect(restored[0].box == found[0].box)
        #expect(restored[0].embedding.values == found[0].embedding.values)
        #expect(next.confirmed == [found[0].id: "Alex"])
        #expect(next.ignored == [found[1].id])
        next.confirm("", for: restored[1])
        #expect(next.suggestion(for: restored[1])?.name == "Alex")
        next.confirm("", for: restored[0])
        let cleared = PeopleReview(store: store)
        await cleared.scan([photo], selection: .init(), directory: models)
        #expect(cleared.confirmed.isEmpty && cleared.ignored.isEmpty)
        cleared.confirm("Sam", for: found[0])
        await cleared.scan([photo], selection: .init(detector: .yuNet), directory: models)
        #expect(cleared.confirmed.isEmpty)
        await cleared.scan([photo], selection: .init(), directory: models)
        #expect(cleared.confirmed[found[0].id] == "Sam")
        try Data(contentsOf: fixtures.appendingPathComponent("blank.png")).write(to: image)
        await cleared.scan([photo], selection: .init(), directory: models, paused: true)
        #expect(cleared.faces[photo.id] == nil)
        await cleared.scan([photo], selection: .init(), directory: models)
        #expect(cleared.faces[photo.id]?.isEmpty == true)
        #expect(cleared.confirmed.isEmpty)
        await next.scan([photo], selection: .init(), directory: models, paused: true)
        #expect(next.faces[photo.id]?.isEmpty == true)
        #expect(!FileManager.default.fileExists(atPath: image.deletingPathExtension().appendingPathExtension("xmp").path))
    }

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
        let original = try FacePipeline.orientedImage(at: try #require(photos[0].preferredPreviewURL))
        let crop = try #require(FacePipeline.closeUp(face.box, in: original, padding: 1.5))
        #expect(crop.width < original.width && crop.width == crop.height)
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
