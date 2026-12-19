import AppKit
import Testing
@testable import DuckSort

@MainActor
struct KeyboardWorkflowTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"] != nil), arguments: [false, true])
    func peopleShortcutTargetsFocusOnly(viewer: Bool) async throws {
        try await withLibrary(viewer: viewer, autoAdvance: true) { keys, photos in
            let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"]))
            let model = keys.viewModel
            let url = try #require(photos[0].preferredPreviewURL)
            let png = try Data(contentsOf: root.appendingPathComponent("astronaut.png"))
            let bitmap = try #require(NSBitmapImageRep(data: png))
            let jpeg = try #require(bitmap.representation(using: .jpeg, properties: [:]))
            try jpeg.write(to: url)
            model.setPhotoMetadata(for: photos[0].id, metadata: MetadataSnapshot())
            model.replaceSelection(with: [photos[1].id])
            model.focusedPhotoIndex = 0
            await model.peopleReview.scan([photos[0]], selection: .init(), directory: root.appendingPathComponent("PeopleModels"))
            let face = try #require(model.peopleReview.faces[photos[0].id]?.first)
            model.peopleReview.confirm("Alex", for: face)
            #expect(model.proposedPeople(for: photos[0].id) == ["Alex"])
            #expect(model.proposedPeople(for: photos[1].id).isEmpty)
            try keys.press("p", responder: NSTextView(), handled: false)
            #expect(!model.canUndo)
            try keys.press("p")
            await model.peopleApplyTask?.value
            #expect(model.currentFocusedPhotoSet?.id == photos[1].id)
            #expect(XMPTaggingService().readSidecarData(from: photos[0]).tags == ["Alex"])
            #expect(model.proposedPeople(for: photos[0].id).isEmpty)
            #expect(XMPTaggingService().readSidecarData(from: photos[1]).tags.isEmpty)
            try keys.press("p")
            #expect(model.currentFocusedPhotoSet?.id == photos[1].id)
            model.peopleReview.confirm("Sam", for: face)
            model.applyPeople(to: photos[0].id)
            await model.peopleApplyTask?.value
            #expect(model.currentFocusedPhotoSet?.id == photos[1].id)
            #expect(Set(XMPTaggingService().readSidecarData(from: photos[0]).tags) == ["Alex", "Sam"])
            #expect(XMPTaggingService().readSidecarData(from: photos[1]).tags.isEmpty)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"] != nil))
    func differentPeopleBlocksSuggestionsAndPeopleShortcut() async throws {
        try await withLibrary(viewer: true, autoAdvance: true) { keys, photos in
            let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"]))
            let models = root.appendingPathComponent("PeopleModels")
            let image = try Data(contentsOf: root.appendingPathComponent("astronaut.png"))
            let model = keys.viewModel
            let review = model.peopleReview
            for photo in photos {
                try image.write(to: try #require(photo.preferredPreviewURL))
                model.setPhotoMetadata(for: photo.id, metadata: MetadataSnapshot())
            }
            await review.scan(photos, selection: .init(), directory: models)
            let faces = try photos.map { try #require(review.faces[$0.id]?.first) }
            review.separateFaces([faces[0].id, faces[1].id], person: nil)
            review.confirm("Seth", for: faces[1])
            #expect(review.suggestion(for: faces[0]) == nil)
            review.confirm("Seth", for: faces[2])
            await review.scan(photos, selection: .init(), directory: models, paused: true)
            #expect(model.proposedPeople(for: photos[0].id).isEmpty)
            #expect(model.proposedPeople(for: photos[3].id) == ["Seth"])
            model.focusedPhotoIndex = try #require(model.filteredPhotoSets.firstIndex { $0.id == photos[0].id })
            try #require(model.currentFocusedPhotoSet?.id == photos[0].id)
            try keys.press("p")
            await model.peopleApplyTask?.value
            #expect(model.currentFocusedPhotoSet?.id == photos[0].id)
            let didRegisterUndo = model.canUndo
            #expect(!didRegisterUndo)
            #expect(XMPTaggingService().readSidecarData(from: photos[0]).tags.isEmpty)
            review.confirm("Sam", for: faces[0])
            #expect(model.proposedPeople(for: photos[0].id) == ["Sam"])
        }
    }

    private func withLibrary(
        viewer: Bool = false, autoAdvance: Bool = false,
        _ check: (PhotoKeyboardShortcuts, [PhotoSet]) async throws -> Void
    ) async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TagStore(storeURL: root.appendingPathComponent("tags.json"))
        let category = store.addCategory(name: "Wildlife")
        _ = store.addTag(name: "Heron", categoryID: category.id, hotkey: "opt+k")
        _ = store.addTag(name: "Egret", categoryID: category.id, hotkey: "shift+z")
        let packs = TagPackLibrary(storeURL: root.appendingPathComponent("packs.json"))
        let model = PhotoLibraryViewModel(tagStore: store, packLibrary: packs)
        model.photoSets = try (1...4).map { index in
            let url = root.appendingPathComponent("\(index).jpg")
            try ImageFixture.writeJPEG(to: url, cameraModel: "Camera", lensModel: "Lens", iso: 200)
            return PhotoSet(baseName: "\(index)", mediaFiles: [url], editPath: nil)
        }
        model.gridColumnCount = 2
        model.updateDerivedState()
        model.focusedPhotoIndex = 0
        if viewer { model.openLargeImageViewer() }
        let keys = PhotoKeyboardShortcuts(viewModel: model, autoAdvance: autoAdvance)
        do {
            try await check(keys, model.filteredPhotoSets)
        } catch {
            await model.waitForPendingEdits()
            await store.waitForSave()
            throw error
        }
        await model.waitForPendingEdits()
        await store.waitForSave()
        #expect(model.errorMessage == nil)
    }

    @Test(arguments: ["5", "0", "z", "x", "u"])
    func blockedShortcutKeepsFocusAndShowsNoSuccess(_ key: String) async throws {
        try await withLibrary(viewer: true, autoAdvance: true) { keys, photos in
            let model = keys.viewModel
            let index = try #require(model.photoSets.firstIndex { $0.id == photos[0].id })
            model.photoSets[index].sidecarConflicts = photos[0].mediaFiles
            model.updateDerivedState()
            try #require(model.currentFocusedPhotoSet?.sidecarConflicts == photos[0].mediaFiles)
            try keys.press(key)
            #expect(model.currentFocusedPhotoSet?.id == photos[0].id)
            #expect(model.cullingToast == nil)
            #expect(model.photoSets[index].rating == nil)
            #expect(model.photoSets[index].pick == nil)
        }
    }

    @Test(arguments: [false, true], 1...5)
    func ratingPersists(viewer: Bool, rating: Int) async throws {
        try await withLibrary(viewer: viewer) { keys, photos in
            try keys.press(String(rating))
            await keys.viewModel.waitForPendingEdits()
            #expect(keys.viewModel.currentFocusedPhotoSet?.id == photos[0].id)
            #expect(XMPTaggingService().readSidecarData(from: photos[0]).rating == rating)
            #expect(keys.viewModel.photoSets.filter { $0.rating == rating }.map(\.id) == [photos[0].id])
        }
    }

    @Test(arguments: [" ", "\r", "i"])
    func viewerPreservesFocus(open: String) async throws {
        try await withLibrary { keys, photos in
            let model = keys.viewModel
            try keys.press("left")
            #expect(model.focusedPhotoIndex == 0)
            try keys.press("down")
            #expect(model.currentFocusedPhotoSet?.id == photos[2].id)
            try keys.press(open)
            #expect(model.isLargeImageViewerOpen)
            #expect(model.currentFocusedPhotoSet?.id == photos[2].id)
            try keys.press("right")
            try keys.press("right")
            #expect(model.currentFocusedPhotoSet?.id == photos[3].id)
            try keys.press("up")
            #expect(model.currentFocusedPhotoSet?.id == photos[2].id)
            try keys.press("escape")
            #expect(!model.isLargeImageViewerOpen)
            #expect(model.currentFocusedPhotoSet?.id == photos[2].id)
            try keys.press("up")
            #expect(model.focusedPhotoIndex == 0)
        }
    }

    @Test(arguments: [false, true])
    func selectionAndFocusHaveDistinctTargets(viewer: Bool) async throws {
        try await withLibrary(viewer: viewer) { keys, photos in
            let model = keys.viewModel
            try keys.press("s")
            try keys.press("right")
            try keys.press("s")
            try keys.press("right")
            try keys.press("4")
            try keys.press("z")
            await model.waitForPendingEdits()
            let xmp = XMPTaggingService()
            #expect(photos.map { xmp.readSidecarData(from: $0).rating } == [4, 4, nil, nil])
            #expect(photos.map { xmp.readSidecarData(from: $0).pick } == [nil, nil, 1, nil])
            try keys.press("u")
            await model.waitForPendingEdits()
            #expect(photos.map { xmp.readSidecarData(from: $0).pick } == [0, 0, 1, nil])
            try keys.press("x")
            await model.waitForPendingEdits()
            #expect(xmp.readSidecarData(from: photos[2]).pick == -1)
            #expect(model.currentFocusedPhotoSet?.id == photos[3].id)
            #expect(model.filteredPhotoSets.map(\.id) == [photos[0].id, photos[1].id, photos[3].id])
        }
    }

    @Test(arguments: [false, true], ["5", "z", "u", "x", "k"])
    func speedCullingAdvancesOnce(viewer: Bool, key: String) async throws {
        try await withLibrary(viewer: viewer, autoAdvance: true) { keys, photos in
            try keys.press(key, key == "k" ? .option : [])
            #expect(keys.viewModel.currentFocusedPhotoSet?.id == photos[1].id)
        }
    }

    @Test(arguments: [false, true])
    func clearIsOneUndoableEdit(viewer: Bool) async throws {
        try await withLibrary(viewer: viewer) { keys, photos in
            let model = keys.viewModel
            let xmp = XMPTaggingService()
            try keys.press("k", .option)
            try keys.press("5")
            try keys.press("z")
            try keys.press("0")
            await model.waitForPendingEdits()
            let cleared = xmp.readSidecarData(from: photos[0])
            #expect(cleared.rating == nil && cleared.pick == 0 && cleared.tags.isEmpty)
            try keys.press("z", .command)
            await model.waitForPendingEdits()
            let restored = xmp.readSidecarData(from: photos[0])
            #expect(restored.rating == 5)
            #expect(restored.pick == 1)
            #expect(restored.tags == ["Heron"])
            try keys.press("z", [.command, .shift])
            await model.waitForPendingEdits()
            let redone = xmp.readSidecarData(from: photos[0])
            #expect(redone.rating == nil && redone.pick == 0 && redone.tags.isEmpty)
        }
    }

    @Test
    func selectionKeysAndModifiedShortcuts() async throws {
        try await withLibrary { keys, photos in
            let model = keys.viewModel
            try keys.press("a", .command)
            #expect(model.selectedCount == photos.count)
            try keys.press("delete")
            #expect(model.selectedCount == 0)
            try keys.press("s")
            try keys.press("escape")
            #expect(model.selectedCount == 0)
            try keys.press("5", .command, handled: false)
            try keys.press("k", [.command, .option], handled: false)
            #expect(!model.canUndo)
            try keys.press("k", .option)
            #expect(model.tagStore.assignedTags(for: photos[0].id).map(\.name) == ["Heron"])
            try keys.press("z", [.option, .command], handled: false)
            #expect(model.tagStore.assignedTags(for: photos[0].id).map(\.name) == ["Heron"])
        }
    }

    @Test(arguments: [false, true])
    func modifiedTagDoesNotTriggerPlainPick(viewer: Bool) async throws {
        try await withLibrary(viewer: viewer) { keys, photos in
            try keys.press("Z", .shift)
            await keys.viewModel.waitForPendingEdits()
            let stored = XMPTaggingService().readSidecarData(from: photos[0])
            #expect(stored.tags == ["Egret"])
            #expect(stored.pick == nil)
        }
    }

    @Test(arguments: [false, true])
    func textEditingKeepsKeyboardInput(viewer: Bool) async throws {
        try await withLibrary(viewer: viewer) { keys, _ in
            let editor = NSTextView()
            editor.isEditable = true
            for responder in [editor as NSResponder, NSSearchField()] {
                for key in ["z", "x", "u", "1", "0", "s", " ", "\r", "right", "escape"] {
                    try keys.press(key, responder: responder, handled: false)
                }
                try keys.press("a", .command, responder: responder, handled: false)
                try keys.press("z", .command, responder: responder, handled: false)
            }
            #expect(!keys.viewModel.canUndo)
            #expect(keys.viewModel.focusedPhotoIndex == 0)
            #expect(keys.viewModel.isLargeImageViewerOpen == viewer)
            #expect(keys.viewModel.selectedCount == 0)
        }
    }

    @Test(arguments: [" ", "\r"])
    func viewerCyclesCategoriesAndReturnsToGrid(close: String) async throws {
        try await withLibrary(viewer: true) { keys, photos in
            let model = keys.viewModel
            let categories = model.tagStore.categories
            try #require(categories.count >= 2)
            try keys.press("[")
            #expect(model.currentTagCategoryID == categories.last?.id)
            try keys.press("]")
            #expect(model.currentTagCategoryID == categories.first?.id)
            try keys.press(close)
            #expect(!model.isLargeImageViewerOpen)
            #expect(model.currentFocusedPhotoSet?.id == photos[0].id)
        }
    }

    @Test
    func selectAllExcludesHiddenRejectsAndAdvanceStopsAtEnd() async throws {
        try await withLibrary(autoAdvance: true) { keys, photos in
            let model = keys.viewModel
            try keys.press("x")
            try keys.press("a", .command)
            #expect(Set(model.selectedPhotoSets.map(\.id)) == Set(photos.dropFirst().map(\.id)))
            try keys.press("escape")
            model.focusedPhotoIndex = 2
            try keys.press("3")
            #expect(model.currentFocusedPhotoSet?.id == photos.last?.id)
            try keys.press("x")
            #expect(model.currentFocusedPhotoSet?.id == photos[2].id)
        }
    }

    @Test
    func equivalentAndReservedTagShortcutsCannotReplaceExistingActions() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TagStore(storeURL: root.appendingPathComponent("tags.json"))
        let category = store.addCategory(name: "Birds")
        let first = store.addTag(name: "Heron", categoryID: category.id, hotkey: "opt+k")
        let duplicate = store.addTag(name: "Egret", categoryID: category.id, hotkey: "Option+K")
        let reserved = store.addTag(name: "Goose", categoryID: category.id, hotkey: "z")
        #expect(duplicate.hotkey == nil)
        #expect(reserved.hotkey == nil)
        #expect(store.tag(for: .parse("option+k"))?.id == first.id)
        await store.waitForSave()
    }
}

@MainActor
private extension PhotoKeyboardShortcuts {
    func press(_ key: String, _ modifiers: NSEvent.ModifierFlags = [],
               responder: NSResponder? = nil, handled: Bool = true) throws {
        let codes: [String: UInt16] = [" ": 49, "\r": 36, "escape": 53, "delete": 51, "[": 33, "]": 30,
            "left": 123, "right": 124, "down": 125, "up": 126, "z": 6, "x": 7, "u": 32,
            "i": 34, "p": 35, "s": 1, "a": 0, "k": 40, "0": 29, "1": 18, "2": 19, "3": 20, "4": 21, "5": 23]
        let code = try #require(codes[key.lowercased()])
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
            characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
        #expect(handle(event, firstResponder: responder) == handled, "Key \(key) with \(modifiers)")
    }
}
