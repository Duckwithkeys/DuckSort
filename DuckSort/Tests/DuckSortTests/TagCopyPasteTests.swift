import Testing
import Foundation
@testable import DuckSort

@MainActor
struct TagCopyPasteTests {
    @Test
    func copyAndPasteTagsAcrossMultiplePhotosWithSingleUndo() {
        let vm = PhotoLibraryViewModel.makeForTesting()
        let p1 = PhotoSet(baseName: "IMG_001", mediaFiles: [], editPath: nil)
        let p2 = PhotoSet(baseName: "IMG_002", mediaFiles: [], editPath: nil)
        let p3 = PhotoSet(baseName: "IMG_003", mediaFiles: [], editPath: nil)
        vm.photoSets = [p1, p2, p3]
        vm.updateDerivedState()

        let category = vm.tagStore.addCategory(name: "TestCat")
        let tagA = vm.tagStore.addTag(name: "Portrait", categoryID: category.id)
        let tagB = vm.tagStore.addTag(name: "Outdoor", categoryID: category.id)

        vm.applyTag(tagA, toPhotoSets: [p1])
        vm.applyTag(tagB, toPhotoSets: [p1])

        // Copy from p1
        let copied = vm.copyTags(from: p1)
        #expect(copied == 2)
        #expect(Set(vm.copiedTagIDs) == [tagA.id, tagB.id])

        // Pre-apply tagA to p2 to verify union & diff behavior
        vm.applyTag(tagA, toPhotoSets: [p2])

        // Paste onto p2 and p3
        let changed = vm.pasteTags(to: [p2, p3])
        #expect(changed == 2)
        #expect(vm.tagStore.assignedTagIDs(for: p2.id) == [tagA.id, tagB.id])
        #expect(vm.tagStore.assignedTagIDs(for: p3.id) == [tagA.id, tagB.id])

        // Pasting again when all tags are already present should be a no-op
        let changedAgain = vm.pasteTags(to: [p2, p3])
        #expect(changedAgain == 0)

        // Single undo reverts both p2 and p3 to their exact pre-paste states
        vm.undo()
        #expect(vm.tagStore.assignedTagIDs(for: p2.id) == [tagA.id])
        #expect(vm.tagStore.assignedTagIDs(for: p3.id).isEmpty)
    }
}
