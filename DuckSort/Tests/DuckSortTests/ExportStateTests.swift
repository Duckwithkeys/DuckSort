import Foundation
import Testing
@testable import DuckSort

@MainActor
struct ExportStateTests {
    @Test(arguments: [false, true], [false, true])
    func transferExportsCurrentEdits(routed: Bool, move: Bool) async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("Export")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let source = root.appendingPathComponent("Duck.jpg")
        try ImageFixture.writeJPEG(to: source, cameraModel: "Camera", lensModel: "Lens", iso: 100)
        let model = PhotoLibraryViewModel(tagStore: TagStore(storeURL: root.appendingPathComponent("tags.json")))
        var photo = PhotoSet(baseName: "Duck", mediaFiles: [source], editPath: nil)
        photo.isSelected = true
        model.photoSets = [photo]
        model.setPhotoMetadata(for: photo.id, metadata: MetadataSnapshot(
            cameraModel: "Camera", rating: 2, pick: -1, caption: "Old"
        ))
        model.setRating(5, for: photo.id)
        model.setPick(1, for: photo.id)
        model.setCaption("Mallard", for: photo.id)
        if move {
            model.setRating(nil, for: photo.id)
            model.setPick(nil, for: photo.id)
            model.setCaption(nil, for: photo.id)
        }

        if routed {
            let rule = ExportPathRule(components: [.camera, .ratingStars, .flagStatus])
            model.prepareRoutedPlan(move ? .moveOriginals : .copyOriginals, photos: model.selectedPhotoSets, to: destination, rule: rule)
            let plan = try #require(model.pendingRoutedPlan)
            model.executeRoutedPlan(plan)
        } else {
            model.transferSelectedPhotoSets(operation: move ? .move : .copy, to: destination)
        }
        await model.waitForTransfer()
        await model.waitForPendingEdits()
        await model.tagStore.waitForSave()
        #expect(model.errorMessage == nil)
        #expect(FileManager.default.fileExists(atPath: source.path) == !move)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("Duck.xmp").path) == !move)
        let path = move ? "Camera/0_stars/Unflagged/Duck.jpg" : "Camera/5_stars/Flagged/Duck.jpg"
        let file = destination.appendingPathComponent(routed ? path : "Duck.jpg")
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(FileManager.default.fileExists(atPath: file.deletingPathExtension().appendingPathExtension("xmp").path))
        let copy = PhotoSet(baseName: "Duck", mediaFiles: [file], editPath: nil)
        let sidecar = XMPTaggingService().readSidecarData(from: copy)
        #expect(sidecar.rating == (move ? nil : 5))
        #expect(sidecar.pick == (move ? nil : 1))
        #expect(sidecar.description == (move ? nil : "Mallard"))
    }

    @Test
    func currentMetadataOverridesCachedValuesIncludingClears() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = PhotoLibraryViewModel(tagStore: TagStore(storeURL: root.appendingPathComponent("tags.json")))
        let photo = PhotoSet(id: UUID(), baseName: "Duck", mediaFiles: [], editPath: nil)
        model.photoSets = [photo]
        model.setPhotoMetadata(for: photo.id, metadata: MetadataSnapshot(
            cameraModel: "Camera", rating: 2, pick: -1, caption: "Old"
        ))
        let snapshot = model.metadata(for: photo)
        #expect(snapshot.cameraModel == "Camera")
        #expect(snapshot.rating == nil)
        #expect(snapshot.pick == nil)
        #expect(snapshot.caption == nil)
        await model.tagStore.waitForSave()
    }
}
