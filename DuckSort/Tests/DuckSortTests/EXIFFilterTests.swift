import Testing
import Foundation
@testable import DuckSort

@MainActor
struct EXIFFilterTests {
    @Test
    func filterByCameraLensAndFocalLength() {
        let vm = PhotoLibraryViewModel.makeForTesting()
        let p1 = PhotoSet(baseName: "IMG_001", mediaFiles: [], editPath: nil)
        let p2 = PhotoSet(baseName: "IMG_002", mediaFiles: [], editPath: nil)
        let p3 = PhotoSet(baseName: "IMG_003", mediaFiles: [], editPath: nil)
        let p4 = PhotoSet(baseName: "IMG_004", mediaFiles: [], editPath: nil)

        vm.photoSets = [p1, p2, p3, p4]
        vm.setPhotoMetadata(for: p1.id, metadata: MetadataSnapshot(
            cameraModel: "FUJIFILM X-T5 ",
            lensModel: "XF23mmF1.4 R LM WR",
            focalLength: 23.0
        ))
        vm.setPhotoMetadata(for: p2.id, metadata: MetadataSnapshot(
            cameraModel: "FUJIFILM X-T5",
            lensModel: "XF56mmF1.2 R WR",
            focalLength: 56.0
        ))
        vm.setPhotoMetadata(for: p3.id, metadata: MetadataSnapshot(
            cameraModel: "Sony ILCE-7M4",
            lensModel: "FE 70-200mm F2.8 GM OSS II",
            focalLength: 135.0
        ))
        // p4 intentionally has no EXIF camera/lens/focal length
        vm.setPhotoMetadata(for: p4.id, metadata: MetadataSnapshot())

        // Facet normalization & deduplication
        #expect(vm.availableCameraModels == ["FUJIFILM X-T5", "Sony ILCE-7M4"])
        #expect(vm.availableLensModels == ["FE 70-200mm F2.8 GM OSS II", "XF23mmF1.4 R LM WR", "XF56mmF1.2 R WR"])
        #expect(vm.availableFocalLengths == [23, 56, 135])

        // Filter by camera body
        vm.filterCameraActive = true
        vm.filterCameraModel = "FUJIFILM X-T5"
        vm.updateDerivedState()
        #expect(Set(vm.filteredPhotoSets.map(\.baseName)) == ["IMG_001", "IMG_002"])
        #expect(vm.activeFilterCount == 1)

        // Combine camera + lens
        vm.filterLensActive = true
        vm.filterLensModel = "XF56mmF1.2 R WR"
        vm.updateDerivedState()
        #expect(vm.filteredPhotoSets.map(\.baseName) == ["IMG_002"])
        #expect(vm.activeFilterCount == 2)

        // Reset popover clears all EXIF filters
        vm.resetFilterPopover()
        vm.updateDerivedState()
        #expect(vm.filteredPhotoSets.count == 4)
        #expect(vm.activeFilterCount == 0)

        // Focal length buckets & exact match
        vm.filterFocalLengthActive = true
        vm.filterFocalLength = .wide
        vm.updateDerivedState()
        #expect(vm.filteredPhotoSets.map(\.baseName) == ["IMG_001"])

        vm.filterFocalLength = .standard
        vm.updateDerivedState()
        #expect(vm.filteredPhotoSets.map(\.baseName) == ["IMG_002"])

        vm.filterFocalLength = .telephoto
        vm.updateDerivedState()
        #expect(vm.filteredPhotoSets.map(\.baseName) == ["IMG_003"])

        vm.filterFocalLength = .exact(56)
        vm.updateDerivedState()
        #expect(vm.filteredPhotoSets.map(\.baseName) == ["IMG_002"])
    }
}
