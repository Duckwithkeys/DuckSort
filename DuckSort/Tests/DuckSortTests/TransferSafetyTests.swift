import Foundation
import Testing
@testable import DuckSort

struct TransferSafetyTests {
    @Test(arguments: [true, false])
    func keepsFamiliesTogetherAndPreservesDestinationSidecars(routed: Bool) async throws {
        let root = try TempDir.make()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let dest = root.appendingPathComponent("out")
        try fm.createDirectory(at: dest, withIntermediateDirectories: false)
        let original = dest.appendingPathComponent("photo.xmp")
        try Data("other metadata".utf8).write(to: original)
        try Data().write(to: dest.appendingPathComponent("photo-1.photo-edit"))

        let sets = try ["first", "second"].map { name in
            let folder = root.appendingPathComponent(name)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            let files = try ["jpg", "cr3", "photo-edit"].map { ext in
                let file = folder.appendingPathComponent("photo.\(ext)")
                try Data(name.utf8).write(to: file)
                return file
            }
            return PhotoSet(baseName: "photo", mediaFiles: Array(files.prefix(2)), editPath: files[2])
        }
        if routed {
            let photos = sets.map { RoutedPhoto(photoSet: $0, metadata: MetadataSnapshot(), tags: []) }
            let plan = RoutedPlan(operation: .copyOriginals, baseDestination: dest, rule: [], photos: photos)
            let summary = try await RoutedTransferService().execute(plan, categoryNameProvider: { _ in nil })
            #expect(summary.sidecarFailures == 0)
            #expect(summary.fileCount == 6)
        } else {
            let plan = TransferPlan(operation: .copy, destinationDirectory: dest, photoSets: sets)
            let summary = try await FileTransferService().execute(plan)
            #expect(summary.sidecarFailures == 0)
            #expect(summary.fileCount == 6)
        }
        #expect(try String(contentsOf: original, encoding: .utf8) == "other metadata")
        #expect(try Data(contentsOf: dest.appendingPathComponent("photo-1.photo-edit")).isEmpty)
        for (index, name) in [(2, "first"), (3, "second")] {
            for ext in ["jpg", "cr3", "photo-edit"] {
                let file = dest.appendingPathComponent("photo-\(index).\(ext)")
                #expect(try Data(contentsOf: file) == Data(name.utf8))
            }
            let sidecar = dest.appendingPathComponent("photo-\(index).xmp")
            #expect(try String(contentsOf: sidecar, encoding: .utf8).contains("rdf:Description"))
        }
    }

    @Test
    func failedMediaRemovalPreservesSourceMetadata() async throws {
        let fm = FileManager.default
        let root = try TempDir.make()
        let source = root.appendingPathComponent("source")
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: source.path)
            try? fm.removeItem(at: root)
        }
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        let file = source.appendingPathComponent("image.jpg")
        try Data([1]).write(to: file)
        let set = PhotoSet(baseName: "image", mediaFiles: [file], editPath: nil)
        try XMPTaggingService().applyTagNames(["Family"], to: set)
        let sidecar = source.appendingPathComponent("image.xmp")
        let original = try Data(contentsOf: sidecar)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: source.path)
        let photo = RoutedPhoto(photoSet: set, metadata: MetadataSnapshot(), tags: [])
        let plan = RoutedPlan(operation: .moveOriginals, baseDestination: root, rule: [], photos: [photo])
        let summary = try await RoutedTransferService().execute(plan, categoryNameProvider: { _ in nil })
        #expect(summary.filesLeftInPlace == 1)
        #expect(summary.cleanupFailures == [file.standardizedFileURL])
        #expect(try Data(contentsOf: file) == Data([1]))
        #expect(try Data(contentsOf: sidecar) == original)
        #expect(try Data(contentsOf: root.appendingPathComponent("image.jpg")) == Data([1]))
    }

    @Test
    func cannotVerifyIdenticalBytesWhenDestinationUnreadable() throws {
        let root = try TempDir.make()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let out = root.appendingPathComponent("out")
        try fm.createDirectory(at: out, withIntermediateDirectories: false)
        let file = root.appendingPathComponent("image.jpg")
        let dest = out.appendingPathComponent("image.jpg")
        try Data([1]).write(to: file)
        try Data([2]).write(to: dest)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: dest.path)
        let photo = PhotoSet(baseName: "image", mediaFiles: [file], editPath: nil)
        var resolver = CollisionResolver()
        #expect(throws: CocoaError.self) { try resolver.plan(photo, in: out) }
    }

    @Test
    @MainActor
    func failedMoveShowsPartialCompletionAfterRescan() async throws {
        let root = try TempDir.make()
        let fm = FileManager.default
        let source = root.appendingPathComponent("source")
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: source.path)
            try? fm.removeItem(at: root)
        }
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        let file = source.appendingPathComponent("image.jpg")
        try ImageFixture.writeJPEG(to: file, cameraModel: "Camera", lensModel: "Lens", iso: 100)
        let set = PhotoSet(baseName: "image", mediaFiles: [file], editPath: nil)
        let model = PhotoLibraryViewModel(tagStore: TagStore(storeURL: root.appendingPathComponent("tags.json")))
        let photo = RoutedPhoto(photoSet: set, metadata: MetadataSnapshot(), tags: [])
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: source.path)
        model.executeRoutedPlan(RoutedPlan(operation: .moveOriginals, baseDestination: root, rule: [], photos: [photo]))
        await model.waitForTransfer()
        await model.tagStore.waitForSave()
        let message = try #require(model.errorMessage)
        #expect(message.contains("image.jpg"))
        #expect(message.contains("could not remove"))
    }
}
