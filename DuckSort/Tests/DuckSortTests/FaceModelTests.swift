import Foundation
import ImageIO
import Testing
@testable import DuckSort

struct FaceModelTests {
    @Test func mergePreservesReviewedFacesButAllowsOverlappingNeighbors() throws {
        let vector = try FaceEmbedding(selection: .init(), values: [1, 0])
        func face(_ x: CGFloat, _ width: CGFloat, eyes: CGFloat? = nil) -> ReviewFace {
            let marks = eyes.map { start in [CGPoint(x: start, y: 20), CGPoint(x: start + 10, y: 20),
                                              CGPoint(x: start + 5, y: 25)] }
            return ReviewFace(box: CGRect(x: x, y: 10, width: width, height: width),
                              aspect: 1, embedding: vector, landmarks: marks)
        }
        let old = face(10, 30)
        let neighbor = face(32, 30)
        let merged = ReviewFace.merging([face(12, 28), face(19, 14), neighbor], into: [old])
        #expect(merged.map(\.id) == [old.id, neighbor.id])
        let a = face(10, 30, eyes: 15)
        let b = face(21, 30, eyes: 29)
        #expect(ReviewFace.merging([b, face(13, 29, eyes: 16)], into: [a]).map(\.id) == [a.id, b.id])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"] != nil))
    func visionUsesOrientedSourceAndSelectedRecognizer() throws {
        let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"]))
        let models = root.appendingPathComponent("PeopleModels")
        for selection in [FaceModelSelection(), FaceModelSelection(recognizer: .auraFace)] {
            let pipeline = try FacePipeline(selection: selection, directory: models)
            let portrait = root.appendingPathComponent("astronaut.png")
            let detected = try pipeline.visionFaces(at: portrait)
            let face = try #require(detected.first)
            let embedding = try #require(face.embedding)
            #expect(embedding.selection == selection)
            let original = try #require(pipeline.reviewFaces(at: portrait).first)
            #expect(original.box.contains(CGPoint(x: face.box.midX, y: face.box.midY)))
            #expect(try pipeline.visionFaces(at: root.appendingPathComponent("blank.png")).isEmpty)
        }
    }

    @Test func separateModelSpaces() throws {
        let choices = FaceModelSelection.all
        #expect(choices.count == 9)
        #expect(Set(choices.map(\.indexKey)).count == choices.count)
        let saved = try JSONEncoder().encode(choices)
        #expect(try JSONDecoder().decode([FaceModelSelection].self, from: saved) == choices)
        let a = try FaceEmbedding(selection: choices[0], values: [1, 0])
        let b = try FaceEmbedding(selection: choices[0], values: [3, 4])
        #expect(abs(try a.similarity(to: b) - 0.6) < 0.0001)
        for choice in choices.dropFirst() {
            let other = try FaceEmbedding(selection: choice, values: [1, 0])
            #expect(throws: FaceModelError.incompatible) { try a.similarity(to: other) }
        }
        #expect(throws: FaceModelError.invalidOutput) {
            try FaceEmbedding(selection: choices[0], values: [0, 0])
        }
    }

    @Test func missingModelsFailClosed() throws {
        let empty = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: empty) }
        #expect(FaceModelSelection.all.allSatisfy { !$0.isInstalled(in: empty) })
        #expect(throws: FaceModelError.unavailable) {
            try FacePipeline(selection: .init(), directory: empty)
        }
    }

    @Test func tileCoverage() {
        for side in [640, 1280] {
            #expect(FaceTiles.origins(length: side, side: side) == [0])
            for length in [side + 1, 2048, 4160, 6240] {
                let starts = FaceTiles.origins(length: length, side: side)
                #expect(starts.first == 0)
                #expect(starts.last == length - side)
                for (a, b) in zip(starts, starts.dropFirst()) {
                    #expect(b > a && b - a <= side * 3 / 4)
                }
            }
        }
    }

    @Test func alignment() throws {
        let points = FaceAlignment.template.map { CGPoint(x: 300 - $0.y * 2, y: $0.x * 2 + 20) }
        let transform = try FaceAlignment.transform(for: points)
        for (source, target) in zip(points, FaceAlignment.template) {
            let result = source.applying(transform)
            #expect(abs(result.x - target.x) < 0.001)
            #expect(abs(result.y - target.y) < 0.001)
        }
        #expect(throws: FaceModelError.invalidOutput) {
            try FaceAlignment.transform(for: Array(repeating: .zero, count: 5))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"] != nil))
    func facesAcrossTileBoundaries() throws {
        let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"]))
        let directory = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let photo = root.appendingPathComponent("astronaut.png")
        let source = try #require(CGImageSourceCreateWithURL(photo as CFURL, nil))
        let original = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let canvas = try #require(CGContext(data: nil, width: 3200, height: 2240, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        // One face lies in four overlapping windows. The other is in the last
        // row and column. Both need the original coordinates for alignment.
        canvas.draw(original, in: CGRect(x: 900, y: 720, width: 512, height: 512))
        canvas.draw(original, in: CGRect(x: 2688, y: 0, width: 512, height: 512))
        let url = directory.appendingPathComponent("group.png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(canvas.makeImage()), nil)
        try #require(CGImageDestinationFinalize(destination))

        let pipeline = try FacePipeline(selection: .init(), directory: root.appendingPathComponent("PeopleModels"))
        let reference = try pipeline.embedding(at: photo)
        let faces = try pipeline.embeddings(at: url)
        #expect(faces.count == 2)
        for face in faces {
            let similarity = try face.similarity(to: reference)
            #expect(similarity > 0.9)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"] != nil))
    func nativeInference() throws {
        let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"]))
        let directory = root.appendingPathComponent("PeopleModels")
        for selection in FaceModelSelection.all {
            if selection.recognizer == .auraFace && !FileManager.default.fileExists(
                atPath: root.appendingPathComponent("auraface.onnx").path
            ) { continue }
            let pipeline = try FacePipeline(selection: selection, directory: directory)
            let photo = root.appendingPathComponent("astronaut.png")
            let first = try pipeline.embedding(at: photo)
            #expect(first.selection == selection)
            #expect(first.values.count == (selection.recognizer == .auraFace ? 512 : 128))
            let referenceName = selection.recognizer == .auraFace ? "auraface" : "sface"
            let data = try Data(contentsOf: root.appendingPathComponent(referenceName + "-reference.json"))
            let reference = try FaceEmbedding(selection: selection, values: JSONDecoder().decode([Float].self, from: data))
            let cosine = try first.similarity(to: reference)
            #expect(cosine > 0.95, "Reference agreement for \(selection.indexKey)")
            #expect(try pipeline.compare([photo, photo]) > 0.999)
            #expect(throws: FaceModelError.photoCount) { try pipeline.compare([photo]) }
            #expect(throws: FaceModelError.noFace) {
                try pipeline.embedding(at: root.appendingPathComponent("blank.png"))
            }
            #expect(throws: FaceModelError.multipleFaces) {
                try pipeline.embedding(at: root.appendingPathComponent("pair.png"))
            }
            let people = try pipeline.embeddings(at: root.appendingPathComponent("pair.png"))
            #expect(people.count == 2)
            #expect(try pipeline.embeddings(at: root.appendingPathComponent("blank.png")).isEmpty)
        }
    }
}
