import Foundation
import Testing
@testable import DuckSort

@MainActor
struct MetadataBatchingTests {
    @Test
    func batchSizeStaysWithinTuningRange() {
        #expect((100...250).contains(PhotoLibraryViewModel.metadataBatchSize))
    }

    @Test(arguments: [0, 1, 50, 149, 150, 151, 300, 301, 5_000])
    func batchesCoverEveryIndexExactlyOnce(count: Int) throws {
        let ranges = PhotoLibraryViewModel.metadataBatchRanges(count: count)
        let size = PhotoLibraryViewModel.metadataBatchSize
        #expect(ranges.flatMap { $0 } == Array(0..<count))
        #expect(ranges.count == (count + size - 1) / size)
        #expect(ranges.dropLast().allSatisfy { $0.count == size })
        if count > 0 {
            let last = try #require(ranges.last)
            #expect((1...size).contains(last.count))
        }
    }

    @Test
    func emptyBatchSubmitsNoWork() async {
        let result = await PhotoLibraryViewModel.loadBatchMetadataAndTags(
            [], metadataReader: MetadataReader(), xmpTagging: XMPTaggingService()
        )
        #expect(result.photos.isEmpty)
        #expect(result.peakInFlight == 0)
    }

    @Test
    func missingMediaStillProducesOneResultPerPhoto() async throws {
        let directory = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let photos = (0..<10).map { index in
            PhotoSet(baseName: "\(index)", mediaFiles: [directory.appendingPathComponent("\(index).jpg")], editPath: nil)
        }
        let result = await PhotoLibraryViewModel.loadBatchMetadataAndTags(
            photos, metadataReader: MetadataReader(), xmpTagging: XMPTaggingService()
        )
        #expect(result.photos.count == photos.count)
        #expect(Set(result.photos.map(\.id)) == Set(photos.map(\.id)))
        #expect(result.photos.allSatisfy { $0.metadata.cameraModel == nil && $0.sidecarTags.isEmpty })
    }

    @Test(arguments: [true, false])
    func boundsOutstandingReadsAndAssociatesMetadataByID(decodingThumbnails: Bool) async throws {
        let directory = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let xmp = XMPTaggingService()
        let photos = try (0..<50).map { index in
            let name = "photo-\(index)"
            let file = directory.appendingPathComponent("\(name).jpg")
            try ImageFixture.writeJPEG(to: file, cameraModel: name, lensModel: "Lens", iso: 400)
            let photo = PhotoSet(baseName: name, mediaFiles: [file], editPath: nil)
            try xmp.updatePermanentTags(rating: 4, pick: 1, for: photo, tagNames: [name])
            try xmp.updateCaption(name, for: photo)
            return photo
        }

        let result = await PhotoLibraryViewModel.loadBatchMetadataAndTags(
            photos, metadataReader: MetadataReader(), xmpTagging: xmp,
            decodingThumbnails: decodingThumbnails
        )
        if decodingThumbnails {
            #expect(result.peakInFlight == 3)
        } else {
            #expect((4...10).contains(result.peakInFlight))
        }
        #expect(result.photos.count == photos.count)
        let byID = Dictionary(grouping: result.photos, by: \.id)
        for photo in photos {
            let info = try #require(byID[photo.id]?.first)
            #expect(info.metadata.cameraModel == photo.baseName)
            #expect(info.metadata.iso == 400)
            #expect(info.sidecarTags == [photo.baseName])
            #expect(info.sidecarRating == 4)
            #expect(info.sidecarPick == 1)
            #expect(info.sidecarDescription == photo.baseName)
        }
    }
}
