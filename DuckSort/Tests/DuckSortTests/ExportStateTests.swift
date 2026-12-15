import Foundation
import Testing
@testable import DuckSort

@MainActor
struct ExportStateTests {
    @Test
    func mixedSelectionEditsAndCopiesOnlyUnambiguousPhotos() async throws {
        let src = try TempDir.make()
        let dst = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: src); try? FileManager.default.removeItem(at: dst) }
        let files = ["Duck.jpg", "Egret.jpg"].map { src.appendingPathComponent($0) }
        for file in files {
            try ImageFixture.writeJPEG(to: file, cameraModel: "Camera", lensModel: "Lens", iso: 100)
        }
        for name in ["Duck.xmp", "Duck.jpg.xmp"] {
            try #"<rdf:Description xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"/>"#.write(to: src.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let model = PhotoLibraryViewModel(tagStore: TagStore(storeURL: src.appendingPathComponent("tags.json")))
        model.photoSets = await FileScanner().scanFiles(files).photoSets
        let ids = model.photoSets.map(\.id)
        model.replaceSelection(with: ids)
        model.setRating(4, forIDs: ids)
        await model.waitForPendingEdits()
        #expect(model.photoSets.filter { $0.rating == 4 }.map(\.baseName) == ["Egret"])
        model.transferSelectedPhotoSets(operation: .copy, to: dst)
        await model.waitForTransfer()
        #expect(model.errorMessage == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dst.path).sorted() == ["Egret.jpg", "Egret.xmp"])
        await model.tagStore.waitForSave()
    }

    @Test
    func conflictWarningAndEditLockLastUntilRescan() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Duck.jpg")
        try ImageFixture.writeJPEG(to: source, cameraModel: "Camera", lensModel: "Lens", iso: 100)
        let shared = root.appendingPathComponent("Duck.xmp")
        let specific = root.appendingPathComponent("Duck.jpg.xmp")
        let packet = #"<rdf:Description xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="3"/>"#
        for url in [shared, specific] {
            try packet.write(to: url, atomically: true, encoding: .utf8)
        }
        let model = PhotoLibraryViewModel(tagStore: TagStore(storeURL: root.appendingPathComponent("tags.json")))
        model.scanSourceDirectories([root])
        while model.isScanning { try await Task.sleep(for: .milliseconds(10)) }
        let photo = try #require(model.photoSets.first)
        #expect(model.sidecarWarning.map(\.lastPathComponent) == ["Duck.jpg"])
        model.sidecarWarning = []
        model.setRating(5, for: photo.id)
        model.setPick(1, for: photo.id)
        model.setCaption("Blocked", for: photo.id)
        model.clearCullingEdits(forIDs: [photo.id])
        await model.waitForPendingEdits()
        #expect(model.caption(for: photo) == nil)
        #expect(model.sidecarWarning.isEmpty)
        #expect(try String(contentsOf: shared, encoding: .utf8) == packet)
        #expect(try String(contentsOf: specific, encoding: .utf8) == packet)

        try FileManager.default.removeItem(at: shared)
        model.scanSourceDirectories([root])
        while model.isScanning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.sidecarWarning.isEmpty)
        let resolved = try #require(model.photoSets.first)
        model.setRating(5, for: resolved.id)
        await model.waitForPendingEdits()
        #expect(XMPTaggingService().readSidecarData(from: resolved).rating == 5)
        await model.tagStore.waitForSave()
    }

    @Test(arguments: [true, false])
    func conflictBlocksDirectWritesAndTransfers(routed: Bool) async throws {
        let src = try TempDir.make()
        let dst = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: src); try? FileManager.default.removeItem(at: dst) }
        let media = src.appendingPathComponent("IMG.jpg")
        try Data([1]).write(to: media)
        let photo = PhotoSet(baseName: "IMG", mediaFiles: [media], editPath: nil)
        for name in ["IMG.xmp", "IMG.jpg.xmp"] {
            try #"<rdf:Description xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"/>"#.write(to: src.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let service = XMPTaggingService()
        #expect(throws: SidecarError.self) { try service.applyTagNames(["Duck"], to: photo) }
        #expect(throws: SidecarError.self) { try service.clear(for: photo) }
        #expect(throws: SidecarError.self) { try service.updateCaption("Duck", for: photo) }
        #expect(throws: SidecarError.self) { try service.updatePermanentTags(rating: 4, pick: 1, for: photo) }
        await #expect(throws: SidecarError.self) {
            if routed {
                let item = RoutedPhoto(photoSet: photo, metadata: MetadataSnapshot(), tags: [])
                let plan = RoutedPlan(operation: .moveOriginals, baseDestination: dst, rule: [], photos: [item])
                _ = try await RoutedTransferService().execute(plan, categoryNameProvider: { _ in nil })
            } else {
                let plan = TransferPlan(operation: .move, destinationDirectory: dst, photoSets: [photo],
                                        tagNames: [:], metadata: [:])
                _ = try await FileTransferService().execute(plan)
            }
        }
        #expect(FileManager.default.fileExists(atPath: media.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dst.path).isEmpty)
    }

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
