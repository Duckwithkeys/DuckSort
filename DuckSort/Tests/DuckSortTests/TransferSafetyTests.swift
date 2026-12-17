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

    @Test(arguments: [true, false], [false, true])
    func fullFamilyWithPhotoEditAndPhotomatorXMP(routed: Bool, move: Bool) async throws {
        let root = try TempDir.make()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let src = root.appendingPathComponent("src")
        let dst = root.appendingPathComponent("dst")
        try fm.createDirectory(at: src, withIntermediateDirectories: false)
        try fm.createDirectory(at: dst, withIntermediateDirectories: false)

        let jpg = src.appendingPathComponent("DSCF4544.jpg")
        try ImageFixture.writeJPEG(to: jpg, cameraModel: "X-H2S", lensModel: "17-40mm", iso: 2500)
        let raf = src.appendingPathComponent("DSCF4544.raf")
        let rafBytes = Data("fujifilm-raw-bytes".utf8)
        try rafBytes.write(to: raf)
        let edit = src.appendingPathComponent("DSCF4544.photo-edit")
        let editBytes = Data("photomator-edit-sidecar".utf8)
        try editBytes.write(to: edit)
        let xmp = src.appendingPathComponent("DSCF4544.xmp")
        let sourceXML = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="XMP Core 6.0.0">
          <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description rdf:about=""
              xmlns:xmp="http://ns.adobe.com/xap/1.0/"
              xmlns:xmpDM="http://ns.adobe.com/xmp/1.0/DynamicMedia/"
              xmlns:aux="http://ns.adobe.com/exif/1.0/aux/">
              <aux:Lens>17.0-40.0 mm f/1.8</aux:Lens>
              <xmp:Rating>0</xmp:Rating>
              <xmpDM:good>True</xmpDM:good>
            </rdf:Description>
          </rdf:RDF>
        </x:xmpmeta>
        """
        try Data(sourceXML.utf8).write(to: xmp)

        let set = PhotoSet(baseName: "DSCF4544", mediaFiles: [jpg, raf], editPath: edit)
        var metadata = MetadataSnapshot()
        metadata.rating = 5
        metadata.pick = 1

        if routed {
            let item = RoutedPhoto(photoSet: set, metadata: metadata, tags: [CustomTag(name: "Keep", categoryID: UUID())])
            let plan = RoutedPlan(
                operation: move ? .moveOriginals : .copyOriginals,
                baseDestination: dst,
                rule: [],
                photos: [item]
            )
            let summary = try await RoutedTransferService().execute(plan, categoryNameProvider: { _ in nil })
            #expect(summary.sidecarFailures == 0)
            #expect(summary.fileCount == 3)
        } else {
            let plan = TransferPlan(
                operation: move ? .move : .copy,
                destinationDirectory: dst,
                photoSets: [set],
                tagNames: [set.id: ["Keep"]],
                metadata: [set.id: metadata]
            )
            let summary = try await FileTransferService().execute(plan)
            #expect(summary.sidecarFailures == 0)
            #expect(summary.fileCount == 3)
        }

        #expect(fm.fileExists(atPath: dst.appendingPathComponent("DSCF4544.jpg").path))
        #expect(try Data(contentsOf: dst.appendingPathComponent("DSCF4544.raf")) == rafBytes)
        #expect(try Data(contentsOf: dst.appendingPathComponent("DSCF4544.photo-edit")) == editBytes)
        let exportedXMP = try String(contentsOf: dst.appendingPathComponent("DSCF4544.xmp"), encoding: .utf8)
        #expect(exportedXMP.contains("<xmp:Rating>5</xmp:Rating>"))
        #expect(exportedXMP.contains("<xmpDM:good>True</xmpDM:good>"))
        #expect(exportedXMP.contains("<aux:Lens>17.0-40.0 mm f/1.8</aux:Lens>"))
        #expect(exportedXMP.contains("<rdf:li>Keep</rdf:li>"))

        if move {
            #expect(!fm.fileExists(atPath: jpg.path))
            #expect(!fm.fileExists(atPath: raf.path))
            #expect(!fm.fileExists(atPath: edit.path))
            #expect(!fm.fileExists(atPath: xmp.path))
        } else {
            #expect(fm.fileExists(atPath: jpg.path))
            #expect(fm.fileExists(atPath: raf.path))
            #expect(fm.fileExists(atPath: edit.path))
            #expect(try String(contentsOf: xmp, encoding: .utf8) == sourceXML)
        }
    }

    @Test(arguments: [true, false], [false, true])
    func fullFamilyWithDuplicateXMPFieldsPreservesOriginalAndReportsReason(routed: Bool, move: Bool) async throws {
        let root = try TempDir.make()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let src = root.appendingPathComponent("src")
        let dst = root.appendingPathComponent("dst")
        try fm.createDirectory(at: src, withIntermediateDirectories: false)
        try fm.createDirectory(at: dst, withIntermediateDirectories: false)

        let jpg = src.appendingPathComponent("DSCF4544.jpg")
        try ImageFixture.writeJPEG(to: jpg, cameraModel: "X-H2S", lensModel: "17-40mm", iso: 2500)
        let raf = src.appendingPathComponent("DSCF4544.raf")
        try Data("raw".utf8).write(to: raf)
        let edit = src.appendingPathComponent("DSCF4544.photo-edit")
        try Data("edit".utf8).write(to: edit)
        let xmp = src.appendingPathComponent("DSCF4544.xmp")
        let duplicateXML = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
          <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="0">
              <xmp:Rating>0</xmp:Rating>
            </rdf:Description>
          </rdf:RDF>
        </x:xmpmeta>
        """
        try Data(duplicateXML.utf8).write(to: xmp)

        let set = PhotoSet(baseName: "DSCF4544", mediaFiles: [jpg, raf], editPath: edit)

        // Direct rating edit must refuse and report the duplicate field.
        do {
            try XMPTaggingService().updatePermanentTags(rating: 5, pick: 1, for: set)
            Issue.record("Expected SidecarError.unsupportedXMP to be thrown")
        } catch let error as SidecarError {
            #expect(error.localizedDescription.contains("contains duplicate xmp:Rating fields"))
        }
        #expect(try String(contentsOf: xmp, encoding: .utf8) == duplicateXML)

        var metadata = MetadataSnapshot()
        metadata.rating = 5
        let failureReason: String?
        if routed {
            let item = RoutedPhoto(photoSet: set, metadata: metadata, tags: [])
            let plan = RoutedPlan(
                operation: move ? .moveOriginals : .copyOriginals,
                baseDestination: dst,
                rule: [],
                photos: [item]
            )
            let summary = try await RoutedTransferService().execute(plan, categoryNameProvider: { _ in nil })
            #expect(summary.sidecarFailures == 1)
            failureReason = summary.firstSidecarFailureReason
        } else {
            let plan = TransferPlan(
                operation: move ? .move : .copy,
                destinationDirectory: dst,
                photoSets: [set],
                tagNames: [:],
                metadata: [set.id: metadata]
            )
            let summary = try await FileTransferService().execute(plan)
            #expect(summary.sidecarFailures == 1)
            failureReason = summary.firstSidecarFailureReason
        }

        let reason = try #require(failureReason)
        #expect(reason.contains("contains duplicate"))
        // Source XMP must remain untouched even on Move.
        #expect(try String(contentsOf: xmp, encoding: .utf8) == duplicateXML)
        #expect(fm.fileExists(atPath: dst.appendingPathComponent("DSCF4544.jpg").path))
        #expect(fm.fileExists(atPath: dst.appendingPathComponent("DSCF4544.raf").path))
        #expect(fm.fileExists(atPath: dst.appendingPathComponent("DSCF4544.photo-edit").path))
    }
}
