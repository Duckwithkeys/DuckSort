import Foundation
import Testing
@testable import DuckSort

struct StampedCopyTests {
    private let runtime = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".build/StampRuntime")

    private func photo(in directory: URL, name: String) throws -> RoutedPhoto {
        let image = directory.appendingPathComponent(name + ".jpg")
        try ImageFixture.writeJPEG(to: image, cameraModel: "X-T5", lensModel: "XF35mm", iso: 400)
        var metadata = MetadataSnapshot()
        metadata.rating = 4
        metadata.pick = 1
        metadata.caption = "Café & tea"
        return RoutedPhoto(photoSet: PhotoSet(baseName: name, mediaFiles: [image], editPath: nil),
                           metadata: metadata, tags: [CustomTag(name: "Travel", categoryID: UUID())])
    }

    @Test
    func stampingRequiresCopyAndExplicitOptIn() {
        let dst = FileManager.default.temporaryDirectory
        #expect(!RoutedPlan(operation: .copyOriginals, baseDestination: dst, rule: [], photos: []).embedMetadata)
        #expect(!RoutedPlan(operation: .moveOriginals, baseDestination: dst, rule: [], photos: [],
                            embedMetadata: true).embedMetadata)
    }

    @Test
    func stampedBatchKeepsSourcesAndSidecars() async throws {
        let src = try TempDir.make()
        let dst = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: src); try? FileManager.default.removeItem(at: dst) }
        let photos = try (1...7).map { try photo(in: src, name: "Café \($0)") }
        let original = try Data(contentsOf: photos[0].photoSet.mediaFiles[0])
        let plan = RoutedPlan(operation: .copyOriginals, baseDestination: dst, rule: [], photos: photos,
                              embedMetadata: true)
        let result = try await RoutedTransferService(stampingRoot: runtime).execute(plan, categoryNameProvider: { _ in nil })
        #expect(result.fileCount == photos.count)
        #expect(result.sidecarFailures == 0)
        for item in photos {
            let source = item.photoSet.mediaFiles[0]
            let target = dst.appendingPathComponent(source.lastPathComponent)
            let data = try Data(contentsOf: target)
            #expect(data.range(of: Data("Café &amp; tea".utf8)) != nil)
            #expect(data.range(of: Data("Travel".utf8)) != nil)
            #expect(MetadataReader().metadata(for: target).rating == 4)
            #expect(FileManager.default.fileExists(atPath: target.deletingPathExtension().appendingPathExtension("xmp").path))
        }
        #expect(try Data(contentsOf: photos[0].photoSet.mediaFiles[0]) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dst.path).count == 14)
    }

    @Test
    func stampsBothSiblingsAndRenamesAnIdenticalDestination() async throws {
        let src = try TempDir.make()
        let dst = try TempDir.make()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: src); try? fm.removeItem(at: dst) }
        let first = try photo(in: src, name: "Pair").photoSet.mediaFiles[0]
        let second = src.appendingPathComponent("Pair.jpeg")
        try fm.copyItem(at: first, to: second)
        for file in [first, second] { try fm.copyItem(at: file, to: dst.appendingPathComponent(file.lastPathComponent)) }
        let sidecar = src.appendingPathComponent("Pair.xmp")
        let xml = """
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="3"
           xmlns:other="urn:other" other:Keep="private" />
        </rdf:RDF>
        """
        try Data(xml.utf8).write(to: sidecar)
        let set = PhotoSet(baseName: "Pair", mediaFiles: [first, second], editPath: nil)
        let item = RoutedPhoto(photoSet: set, metadata: MetadataSnapshot(), tags: [])
        let plan = RoutedPlan(operation: .copyOriginals, baseDestination: dst, rule: [], photos: [item],
                              embedMetadata: true)
        let result = try await RoutedTransferService(stampingRoot: runtime).execute(plan, categoryNameProvider: { _ in nil })
        #expect(result.filesLeftInPlace == 0)
        #expect(try fm.contentsOfDirectory(atPath: dst.path).count == 5)
        for file in [first, second] {
            let target = dst.appendingPathComponent("Pair-1." + file.pathExtension)
            #expect(MetadataReader().metadata(for: target).rating == 3)
            #expect(try Data(contentsOf: target).range(of: Data("urn:other".utf8)) == nil)
            #expect(try Data(contentsOf: file) == Data(contentsOf: dst.appendingPathComponent(file.lastPathComponent)))
        }
        #expect(try String(contentsOf: dst.appendingPathComponent("Pair-1.xmp"), encoding: .utf8) == xml)
        #expect(try String(contentsOf: sidecar, encoding: .utf8) == xml)
    }

    @Test(arguments: ["invalid", "newline", "missing", "badSidecar"])
    func failuresLeaveNoPartialFiles(kind: String) async throws {
        let src = try TempDir.make()
        let dst = try TempDir.make()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: src); try? fm.removeItem(at: dst) }
        let item = try photo(in: src, name: kind == "newline" ? "line\nbreak" : "photo")
        let image = item.photoSet.mediaFiles[0]
        if kind == "invalid" { try Data("invalid JPEG".utf8).write(to: image) }
        if kind == "badSidecar" { try Data("bad".utf8).write(to: src.appendingPathComponent("photo.xmp")) }
        let original = try Data(contentsOf: image)
        let plan = RoutedPlan(operation: .copyOriginals, baseDestination: dst, rule: [], photos: [item],
                              embedMetadata: true)
        let service = RoutedTransferService(stampingRoot: kind == "missing" ? src : runtime)
        do {
            _ = try await service.execute(plan, categoryNameProvider: { _ in nil })
            Issue.record("Unexpected success for \(kind)")
        } catch let error as StampingError {
            #expect(error.file == image)
            switch kind {
            case "invalid": #expect(error.reason.contains("status=1"))
            case "newline": #expect(error.reason.contains("line break"))
            case "missing": #expect(error.reason.contains("missing"))
            default: Issue.record("Unexpected error: \(error)")
            }
        } catch SidecarError.notXMP {
            #expect(kind == "badSidecar")
        }
        #expect(try fm.contentsOfDirectory(atPath: dst.path).isEmpty)
        #expect(try Data(contentsOf: image) == original)
    }

    @Test
    func emptyAndAbsentPropertiesAreDistinct() throws {
        let xml = """
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description xmlns:dc="http://purl.org/dc/elements/1.1/"
            xmlns:xmpDM="http://ns.adobe.com/xmp/1.0/DynamicMedia/" xmpDM:pick="-1">
            <dc:subject><rdf:Bag/></dc:subject>
          </rdf:Description>
        </rdf:RDF>
        """
        let packet = try #require(XMPDocument(xml))
        #expect(MetadataStamper.fields(in: packet) == ["-XMP:Subject=", "-XMP:Pick"])
    }

    @Test
    func emptyBagClearsKeywordsWhileMissingRatingIsPreserved() async throws {
        let folder = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("first")
        let second = folder.appendingPathComponent("second")
        for dst in [first, second] {
            try FileManager.default.createDirectory(at: dst, withIntermediateDirectories: false)
        }
        let service = RoutedTransferService(stampingRoot: runtime)
        let item = try photo(in: folder, name: "Photo")
        let initial = RoutedPlan(operation: .copyOriginals, baseDestination: first, rule: [],
                                 photos: [item], embedMetadata: true)
        _ = try await service.execute(initial, categoryNameProvider: { _ in nil })
        let xml = """
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description xmlns:dc="http://purl.org/dc/elements/1.1/"
            xmlns:xmpDM="http://ns.adobe.com/xmp/1.0/DynamicMedia/" xmpDM:pick="-1">
            <dc:subject><rdf:Bag/></dc:subject>
          </rdf:Description>
        </rdf:RDF>
        """
        try Data(xml.utf8).write(to: first.appendingPathComponent("Photo.xmp"))
        let source = first.appendingPathComponent("Photo.jpg")
        let set = PhotoSet(baseName: "Photo", mediaFiles: [source], editPath: nil)
        let update = RoutedPhoto(photoSet: set, metadata: MetadataSnapshot(), tags: [])
        let plan = RoutedPlan(operation: .copyOriginals, baseDestination: second, rule: [],
                              photos: [update], embedMetadata: true)
        _ = try await service.execute(plan, categoryNameProvider: { _ in nil })
        let target = second.appendingPathComponent("Photo.jpg")
        let metadata = MetadataReader().metadata(for: target)
        #expect(metadata.rating == 4)
        #expect(metadata.pick == -1)
        #expect(try Data(contentsOf: target).range(of: Data("Travel".utf8)) == nil)
        #expect(try Data(contentsOf: source).range(of: Data("Travel".utf8)) != nil)
    }

    @Test
    func unfamiliarValuesNeverBecomeDeleteRequests() throws {
        let xml = """
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description xmlns:dc="http://purl.org/dc/elements/1.1/"
            xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="3.5">
            <dc:subject rdf:resource="urn:tag:one"/>
          </rdf:Description>
        </rdf:RDF>
        """
        let fields = MetadataStamper.fields(in: try #require(XMPDocument(xml)))
        #expect(!fields.contains("-XMP:Rating="))
        #expect(!fields.contains("-XMP:Subject="))
    }

    // Supply a flat directory of local images with distinct stems and correct
    // extensions. The external reader checks the actual Swift transfer output.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_STAMP_CORPUS"] != nil))
    func stampCorpus() async throws {
        let env = ProcessInfo.processInfo.environment
        let src = URL(fileURLWithPath: try #require(env["DUCKSORT_STAMP_CORPUS"]))
        let dst = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: dst) }
        let files = try FileManager.default.contentsOfDirectory(at: src, includingPropertiesForKeys: nil,
                                                                 options: .skipsHiddenFiles)
            .filter { $0.pathExtension.lowercased() != "xmp" }
        try #require(!files.isEmpty)
        let photos = files.map { file in
            var metadata = MetadataSnapshot()
            metadata.rating = 4
            metadata.pick = 1
            metadata.caption = "Stamp test"
            let set = PhotoSet(baseName: file.deletingPathExtension().lastPathComponent,
                               mediaFiles: [file], editPath: nil)
            return RoutedPhoto(photoSet: set, metadata: metadata, tags: [CustomTag(name: "Travel", categoryID: UUID())])
        }
        let plan = RoutedPlan(operation: .copyOriginals, baseDestination: dst, rule: [], photos: photos,
                              embedMetadata: true)
        let root = env["DUCKSORT_STAMP_CONTENTS"].map { URL(fileURLWithPath: $0) }
        let service = RoutedTransferService(stampingRoot: root)
        let summary = try await service.execute(plan, categoryNameProvider: { _ in nil })
        #expect(summary.fileCount == photos.count)
        #expect(summary.sidecarFailures == 0)
        for warning in summary.stampWarnings {
            #expect(warning.hasPrefix("Warning: [minor] Fixed incorrect URI for xmlns:MicrosoftPhoto - "))
        }
        for source in files {
            let target = dst.appendingPathComponent(source.lastPathComponent)
            let reader = Process()
            reader.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            reader.arguments = ["exiftool", "-config", "", "-T", "-ImageDataHash", "-XMP:Rating",
                                "-XMP:Pick", "-XMP:Subject", "-XMP:Description", "-Warning", "-Error",
                                source.path, target.path]
            let pipe = Pipe()
            reader.standardOutput = pipe
            reader.standardError = pipe
            try reader.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            reader.waitUntilExit()
            try #require(reader.terminationStatus == 0)
            let rows = String(decoding: data, as: UTF8.self).split(separator: "\n")
                .map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
            try #require(rows.count == 2 && rows.allSatisfy { $0.count == 7 })
            #expect(rows[0][0] != "-")
            #expect(rows[1] == [rows[0][0], "4", "1", "Travel", "Stamp test", rows[0][5], "-"])
        }
    }

    @Test
    func stampedCopyWithPhotoEditStampsMediaAndCopiesEditUntouched() async throws {
        let src = try TempDir.make()
        let dst = try TempDir.make()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: src); try? fm.removeItem(at: dst) }

        let jpg = src.appendingPathComponent("DSCF4544.jpg")
        try ImageFixture.writeJPEG(to: jpg, cameraModel: "X-H2S", lensModel: "17-40mm", iso: 2500)
        let originalJPG = try Data(contentsOf: jpg)
        let edit = src.appendingPathComponent("DSCF4544.photo-edit")
        let editBytes = Data("photomator-edit-payload".utf8)
        try editBytes.write(to: edit)
        let xmp = src.appendingPathComponent("DSCF4544.xmp")
        let sourceXML = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
          <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/">
              <xmp:Rating>0</xmp:Rating>
            </rdf:Description>
          </rdf:RDF>
        </x:xmpmeta>
        """
        try Data(sourceXML.utf8).write(to: xmp)

        var metadata = MetadataSnapshot()
        metadata.rating = 5
        metadata.pick = 1
        let set = PhotoSet(baseName: "DSCF4544", mediaFiles: [jpg], editPath: edit)
        let item = RoutedPhoto(photoSet: set, metadata: metadata, tags: [CustomTag(name: "Portrait", categoryID: UUID())])
        let plan = RoutedPlan(operation: .copyOriginals, baseDestination: dst, rule: [], photos: [item], embedMetadata: true)

        let summary = try await RoutedTransferService(stampingRoot: runtime).execute(plan, categoryNameProvider: { _ in nil })
        #expect(summary.sidecarFailures == 0)
        #expect(summary.fileCount == 2)

        let copiedJPG = dst.appendingPathComponent("DSCF4544.jpg")
        let copiedEdit = dst.appendingPathComponent("DSCF4544.photo-edit")
        let copiedXMP = dst.appendingPathComponent("DSCF4544.xmp")
        #expect(MetadataReader().metadata(for: copiedJPG).rating == 5)
        #expect(try Data(contentsOf: copiedEdit) == editBytes)
        #expect(try String(contentsOf: copiedXMP, encoding: .utf8).contains("<xmp:Rating>5</xmp:Rating>"))
        // Source files remain untouched.
        #expect(try Data(contentsOf: jpg) == originalJPG)
        #expect(try Data(contentsOf: edit) == editBytes)
        #expect(try String(contentsOf: xmp, encoding: .utf8) == sourceXML)
    }
}
