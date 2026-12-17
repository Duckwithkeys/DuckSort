import Testing
import Foundation
@testable import DuckSort

struct FileTransferSidecarTests {
    @Test(arguments: [false, true])
    func movePreservesSeparateSidecarsThroughRename(routed: Bool) async throws {
        let src = try TempDir.make()
        let dst = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: src); try? FileManager.default.removeItem(at: dst) }
        let media = ["IMG.jpg", "IMG.raf"].map { src.appendingPathComponent($0) }
        for file in media {
            try Data([1]).write(to: file)
            let packet = #"<rdf:Description xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:other="urn:other" other:Value="\#(file.pathExtension)"/>"#
            try packet.write(to: file.appendingPathExtension("xmp"), atomically: true, encoding: .utf8)
        }
        let occupied = dst.appendingPathComponent("IMG.jpg.xmp")
        try Data([2]).write(to: occupied)
        let photo = PhotoSet(baseName: "IMG", mediaFiles: media, editPath: nil)
        if routed {
            let item = RoutedPhoto(photoSet: photo, metadata: MetadataSnapshot(), tags: [])
            let plan = RoutedPlan(operation: .moveOriginals, baseDestination: dst, rule: [], photos: [item])
            let summary = try await RoutedTransferService().execute(plan, categoryNameProvider: { _ in nil })
            #expect(summary.sidecarFailures == 0)
        } else {
            let plan = TransferPlan(operation: .move, destinationDirectory: dst, photoSets: [photo],
                                    tagNames: [:], metadata: [:])
            let summary = try await FileTransferService().execute(plan)
            #expect(summary.sidecarFailures == 0)
        }
        #expect(try Data(contentsOf: occupied) == Data([2]))
        for file in media {
            #expect(!FileManager.default.fileExists(atPath: file.appendingPathExtension("xmp").path))
            let dest = dst.appendingPathComponent("IMG-1.\(file.pathExtension).xmp")
            let xml = try String(contentsOf: dest, encoding: .utf8)
            #expect(xml.contains(#"other:Value="\#(file.pathExtension)""#))
        }
    }

    @Test
    func copy_writesSidecarBesideDestinationMedia() async throws {
        let src = try TempDir.make()
        let dst = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: src); try? FileManager.default.removeItem(at: dst) }

        let media = src.appendingPathComponent("IMG_0001.jpg")
        try ImageFixture.writeJPEG(to: media, cameraModel: "X-T5", lensModel: "XF35mm", iso: 400)
        let set = PhotoSet(baseName: "IMG_0001", mediaFiles: [media], editPath: nil)

        // Pass pre-read metadata so the transfer service doesn't have to
        // re-stat the image. Mirrors what PhotoLibraryViewModel does when
        // building a real transfer plan.
        let metadata = MetadataReader().metadata(for: media)

        let plan = TransferPlan(
            operation: .copy,
            destinationDirectory: dst,
            photoSets: [set],
            tagNames: [set.id: ["Family"]],
            metadata: [set.id: metadata]
        )
        let summary = try await FileTransferService().execute(plan)

        #expect(summary.sidecarFailures == 0)
        let sidecar = dst.appendingPathComponent("IMG_0001.xmp")
        let xml = try String(contentsOf: sidecar, encoding: .utf8)
        #expect(xml.contains("<rdf:li>Family</rdf:li>"))
        #expect(xml.contains("tiff:Model=\"X-T5\""))
    }

    @Test
    func copy_rawJpegShareSidecar_capturesReadableJpegMetadata() async throws {
        let src = try TempDir.make(); let dst = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: src); try? FileManager.default.removeItem(at: dst) }

        // Readable JPEG with EXIF + an unreadable RAW sibling sharing the basename.
        let jpg = src.appendingPathComponent("IMG.jpg")
        try ImageFixture.writeJPEG(to: jpg, cameraModel: "X-T5", lensModel: "XF35mm", iso: 400)
        let raf = src.appendingPathComponent("IMG.raf")
        try Data("not a real raw".utf8).write(to: raf)
        let set = PhotoSet(baseName: "IMG", mediaFiles: [jpg, raf], editPath: nil)

        // Pass metadata read from the JPEG so the shared sidecar carries
        // its camera model (the RAF is unreadable on its own).
        let metadata = MetadataReader().metadata(for: jpg)

        let plan = TransferPlan(
            operation: .copy,
            destinationDirectory: dst,
            photoSets: [set],
            tagNames: [set.id: ["Family"]],
            metadata: [set.id: metadata]
        )
        let summary = try await FileTransferService().execute(plan)
        #expect(summary.sidecarFailures == 0)

        // The single shared sidecar must carry the JPEG-derived camera model,
        // not empty data from the unreadable RAF processed last.
        let xml = try String(contentsOf: dst.appendingPathComponent("IMG.xmp"), encoding: .utf8)
        #expect(xml.contains("tiff:Model=\"X-T5\""))
        #expect(xml.contains("<rdf:li>Family</rdf:li>"))
    }

    @Test
    func move_sameLocation_preservesSidecar() async throws {
        let dir = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: dir) }
        let media = dir.appendingPathComponent("IMG_0009.jpg")
        try ImageFixture.writeJPEG(to: media, cameraModel: "X-T5", lensModel: "XF35mm", iso: 400)
        let set = PhotoSet(baseName: "IMG_0009", mediaFiles: [media], editPath: nil)

        // destination == source directory => same-location move, file not relocated
        let plan = TransferPlan(
            operation: .move,
            destinationDirectory: dir,
            photoSets: [set],
            tagNames: [set.id: ["Family"]]
        )
        let summary = try await FileTransferService().execute(plan)
        #expect(summary.sidecarFailures == 0)
        let sidecar = dir.appendingPathComponent("IMG_0009.xmp")
        #expect(FileManager.default.fileExists(atPath: sidecar.path))
    }

    @Test
    func copy_preservesRatingAndCameraMetadata() async throws {
        let src = try TempDir.make()
        let dst = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: src); try? FileManager.default.removeItem(at: dst) }

        let media = src.appendingPathComponent("IMG_0002.jpg")
        try ImageFixture.writeJPEG(to: media, cameraModel: "X-T5", lensModel: "XF35mm", iso: 400)
        
        let sidecarURL = src.appendingPathComponent("IMG_0002.xmp")
        let initialXMP = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="XMP Core 6.0.0">
          <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description rdf:about=""
                xmlns:xmp="http://ns.adobe.com/xap/1.0/"
                xmp:Rating="3">
            </rdf:Description>
          </rdf:RDF>
        </x:xmpmeta>
        """
        try initialXMP.write(to: sidecarURL, atomically: true, encoding: .utf8)
        
        let set = PhotoSet(baseName: "IMG_0002", mediaFiles: [media], editPath: nil)

        // Pass pre-read JPEG metadata. The existing source sidecar's
        // rating (=3) is also baked into the destination because the
        // merge pipeline prefers the existing sidecar value when set.
        let metadata = MetadataReader().metadata(for: media)

        let plan = TransferPlan(
            operation: .copy,
            destinationDirectory: dst,
            photoSets: [set],
            tagNames: [set.id: ["Family"]],
            metadata: [set.id: metadata]
        )
        let summary = try await FileTransferService().execute(plan)

        #expect(summary.sidecarFailures == 0)
        let destSidecar = dst.appendingPathComponent("IMG_0002.xmp")
        #expect(FileManager.default.fileExists(atPath: destSidecar.path))
        
        let xml = try String(contentsOf: destSidecar, encoding: .utf8)
        #expect(xml.contains("xmp:Rating=\"3\""))
        #expect(xml.contains("<rdf:li>Family</rdf:li>"))
        #expect(xml.contains("tiff:Model=\"X-T5\""))
    }

    // Finding 4: a source sidecar that's a symlink (planted beside
    // attacker-controlled media) must not have its target's bytes read
    // into the export, and the failed write must be counted so the user
    // sees it rather than getting a silently empty/wrong sidecar.
    @Test
    func copy_symlinkedSourceSidecar_doesNotLeakBytesAndCountsSidecarFailure() async throws {
        let src = try TempDir.make(); let dst = try TempDir.make(); let outside = try TempDir.make()
        defer {
            try? FileManager.default.removeItem(at: src)
            try? FileManager.default.removeItem(at: dst)
            try? FileManager.default.removeItem(at: outside)
        }

        let media = src.appendingPathComponent("IMG_0099.jpg")
        try ImageFixture.writeJPEG(to: media, cameraModel: "X-T5", lensModel: "XF35mm", iso: 400)

        let secret = outside.appendingPathComponent("secret.txt")
        let secretContents = "SECRET-DO-NOT-LEAK-\(UUID().uuidString)"
        try secretContents.write(to: secret, atomically: true, encoding: .utf8)

        let sourceSidecar = src.appendingPathComponent("IMG_0099.xmp")
        try FileManager.default.createSymbolicLink(at: sourceSidecar, withDestinationURL: secret)

        let set = PhotoSet(baseName: "IMG_0099", mediaFiles: [media], editPath: nil)
        let metadata = MetadataReader().metadata(for: media)

        let plan = TransferPlan(
            operation: .copy,
            destinationDirectory: dst,
            photoSets: [set],
            tagNames: [set.id: ["Family"]],
            metadata: [set.id: metadata]
        )
        let summary = try await FileTransferService().execute(plan)

        #expect(summary.sidecarFailures >= 1)

        let destSidecar = dst.appendingPathComponent("IMG_0099.xmp")
        if let destContents = try? String(contentsOf: destSidecar, encoding: .utf8) {
            #expect(!destContents.contains(secretContents))
        }

        // The symlink and its target are untouched by the failed attempt.
        let type = try FileManager.default.attributesOfItem(atPath: sourceSidecar.path)[.type] as? FileAttributeType
        #expect(type == .typeSymbolicLink)
        #expect(try String(contentsOf: secret, encoding: .utf8) == secretContents)
    }
}
