import Foundation
import Testing
@testable import DuckSort

struct SidecarReadFailureTests {
    @Test
    func exclusiveExportPreservesDestinationSidecar() throws {
        let directory = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let media = directory.appendingPathComponent("IMG.jpg")
        let sidecar = directory.appendingPathComponent("IMG.xmp")
        let original = Data("Existing metadata".utf8)
        try original.write(to: sidecar)
        let payload = SidecarPayload(tagNames: ["Duck"], capture: MetadataSnapshot(), iptc: IPTCMetadata())
        #expect(throws: CocoaError.self) {
            try XMPTaggingService().writeExportSidecar(payload, besideDestinationFile: media, exclusive: true)
        }
        #expect(try Data(contentsOf: sidecar) == original)
    }

    @Test
    func exportPropagatesSourceDecodingErrorBeforeWriting() throws {
        let directory = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let media = directory.appendingPathComponent("copy.jpg")
        let source = directory.appendingPathComponent("IMG.xmp")
        let original = Data([0xC3, 0x28])
        try original.write(to: source)
        let payload = SidecarPayload(tagNames: ["Duck"], capture: MetadataSnapshot(), iptc: IPTCMetadata())
        #expect(throws: CocoaError.self) {
            try XMPTaggingService().writeExportSidecar(
                payload, besideDestinationFile: media, mergingSourceSidecar: source
            )
        }
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("copy.xmp").path))
        #expect(try Data(contentsOf: source) == original)
    }

    @Test
    func editsPropagateDecodingErrorsWithoutReplacingSidecar() throws {
        let directory = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let media = directory.appendingPathComponent("IMG.jpg")
        let photo = PhotoSet(baseName: "IMG", mediaFiles: [media], editPath: nil)
        let sidecar = directory.appendingPathComponent("IMG.xmp")
        let original = Data([0xC3, 0x28])
        try original.write(to: sidecar)

        let service = XMPTaggingService()
        #expect(throws: CocoaError.self) { try service.clear(for: photo) }
        #expect(throws: CocoaError.self) { try service.updateCaption("Bird", for: photo) }
        #expect(throws: CocoaError.self) { try service.updatePermanentTags(rating: 3, pick: nil, for: photo) }
        #expect(throws: CocoaError.self) { try service.applyTagNames(["Duck"], to: photo) }
        #expect(try Data(contentsOf: sidecar) == original)
    }

    @Test(arguments: [Data([0xC3, 0x28]), Data("notes".utf8), Data("<x:xmpmeta/>".utf8)], [false, true])
    func moveRetainsUnusableSourceSidecar(_ original: Data, routed: Bool) async throws {
        let src = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: src) }
        let dst = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: dst) }
        let media = src.appendingPathComponent("IMG.jpg")
        try ImageFixture.writeJPEG(to: media, cameraModel: "X-T5", lensModel: "XF35mm", iso: 400)
        let photo = PhotoSet(baseName: "IMG", mediaFiles: [media], editPath: nil)
        let sidecar = src.appendingPathComponent("IMG.xmp")
        try original.write(to: sidecar)
        if routed {
            let item = RoutedPhoto(photoSet: photo, metadata: MetadataSnapshot(), tags: [])
            let plan = RoutedPlan(operation: .moveOriginals, baseDestination: dst, rule: [], photos: [item])
            let summary = try await RoutedTransferService().execute(plan, categoryNameProvider: { _ in nil })
            #expect(summary.sidecarFailures == 1)
        } else {
            let plan = TransferPlan(
                operation: .move, destinationDirectory: dst, photoSets: [photo],
                metadata: [photo.id: MetadataSnapshot()]
            )
            let summary = try await FileTransferService().execute(plan)
            #expect(summary.sidecarFailures == 1)
        }
        #expect(FileManager.default.fileExists(atPath: dst.appendingPathComponent("IMG.jpg").path))
        #expect(!FileManager.default.fileExists(atPath: dst.appendingPathComponent("IMG.xmp").path))
        #expect(try Data(contentsOf: sidecar) == original)
    }
}
