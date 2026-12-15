import Foundation
import Testing
@testable import DuckSort

/// Exercise real third-party packets that contain no existing culling fields.
/// DUCKSORT_XMP_CORPUS=/path/to/packets swift test --filter SidecarCorpusTests
/// The input directory is read-only. Set DUCKSORT_KEEP_XMP=1 to retain a
/// temporary directory of numbered edited copies for independent inspection.
struct SidecarCorpusTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_XMP_CORPUS"] != nil))
    func editAndClearCopies() throws {
        let environment = ProcessInfo.processInfo.environment
        let input = URL(fileURLWithPath: try #require(environment["DUCKSORT_XMP_CORPUS"]))
        let fm = FileManager.default
        let sources = try fm.contentsOfDirectory(at: input, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "xmp" }
            .sorted { $0.path < $1.path }
        try #require(!sources.isEmpty)
        let output = try TempDir.make()
        defer {
            if environment["DUCKSORT_KEEP_XMP"] == "1" {
                print("Edited copies: \(output.path)")
            } else {
                try? fm.removeItem(at: output)
            }
        }
        let service = XMPTaggingService()
        let tags: Set<String> = ["Duck & lake", "雪"]
        let caption = "Mallard <winter> & snow"
        for (index, source) in sources.enumerated() {
            let type = try fm.attributesOfItem(atPath: source.path)[.type] as? FileAttributeType
            try #require(type == .typeRegular)
            let original = try Data(contentsOf: source)
            let media = output.appendingPathComponent("\(index).jpg")
            let file = media.appendingPathExtension("xmp")
            try original.write(to: file, options: .withoutOverwriting)
            let photo = PhotoSet(baseName: String(index), mediaFiles: [media], editPath: nil)
            let initial = service.readSidecarData(from: photo)
            try #require(initial.rating == nil && initial.pick == nil && initial.tags.isEmpty && initial.description == nil)
            try service.updatePermanentTags(rating: 4, pick: 1, for: photo)
            try service.applyTagNames(tags, to: photo)
            try service.updateCaption(caption, for: photo)
            let edited = try Data(contentsOf: file)
            let result = service.readSidecarData(from: photo)
            try #require(result.rating == 4 && result.pick == 1)
            try #require(result.tags == tags && result.description == caption)
            try service.updatePermanentTags(rating: 4, pick: 1, for: photo)
            try service.applyTagNames(tags, to: photo)
            try service.updateCaption(caption, for: photo)
            let repeated = try Data(contentsOf: file)
            try #require(repeated == edited)
            try service.updatePermanentTags(rating: nil, pick: nil, for: photo)
            try service.clear(for: photo)
            try service.updateCaption(nil, for: photo)
            let cleared = try Data(contentsOf: file)
            // Edits can introduce namespace bindings. Remove only bindings
            // absent from the original before comparing every remaining byte.
            var restored = String(decoding: cleared, as: UTF8.self)
            for (prefix, uri) in [("dc", "http://purl.org/dc/elements/1.1/"),
                                  ("xmp", "http://ns.adobe.com/xap/1.0/"),
                                  ("xmpDM", "http://ns.adobe.com/xmp/1.0/DynamicMedia/")] {
                let binding = " xmlns:\(prefix)=\"\(uri)\""
                if original.range(of: Data(binding.utf8)) == nil {
                    restored = restored.replacingOccurrences(of: binding, with: "")
                }
            }
            try #require(Data(restored.utf8) == original, "Packet \(index) changed outside the edited properties")
            if environment["DUCKSORT_KEEP_XMP"] == "1" {
                try edited.write(to: file, options: .atomic)
            }
        }
        print("Verified \(sources.count) packets")
    }
}
