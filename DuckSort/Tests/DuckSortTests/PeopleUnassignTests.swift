import Testing
import Foundation
@testable import DuckSort

@MainActor
struct PeopleUnassignTests {
    @Test
    func unassignRemovesEmbeddingsRejectsPersonAndUndoesCleanly() throws {
        let storeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuckSortPeopleUnassign-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: storeDir) }

        let review = PeopleReview(store: storeDir)
        let photo1 = PhotoSet(baseName: "P1", mediaFiles: [], editPath: nil)
        let photo2 = PhotoSet(baseName: "P2", mediaFiles: [], editPath: nil)

        var vec = [Float](repeating: 0, count: 512)
        vec[0] = 1.0
        let face1 = ReviewFace(box: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), aspect: 1,
                               embedding: try FaceEmbedding(selection: .init(), values: vec))
        let face2 = ReviewFace(box: CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2), aspect: 1,
                               embedding: try FaceEmbedding(selection: .init(), values: vec))

        review.seedFacesForTesting([photo1.id: [face1], photo2.id: [face2]])
        review.confirm("Alex", for: face1)
        review.confirm("Alex", for: face2)

        #expect(review.confirmed[face1.id] == "Alex")
        #expect(review.confirmed[face2.id] == "Alex")
        #expect(review.confirmedFaces(for: "Alex", in: [photo1, photo2]).count == 2)

        // Unassign face2 from Alex (removes from confirmed & embeddings, does not touch XMP)
        let record = try #require(review.unassignFaces([face2.id], from: "Alex"))
        #expect(review.confirmed[face2.id] == nil)
        #expect(review.confirmed[face1.id] == "Alex")
        #expect(review.confirmedFaces(for: "Alex", in: [photo1, photo2]).map(\.face.id) == [face1.id])
        // Pairwise rejection prevents Alex from immediately being re-suggested for face2
        #expect(review.suggestion(for: face2)?.name != "Alex")

        // Undo restores confirmed face + embedding cleanly
        review.undoUnassign(record)
        #expect(review.confirmed[face2.id] == "Alex")
        #expect(review.confirmedFaces(for: "Alex", in: [photo1, photo2]).count == 2)
    }
}
