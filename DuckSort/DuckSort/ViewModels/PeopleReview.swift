import Foundation
import Combine

@MainActor
final class PeopleReview: ObservableObject {
    @Published private(set) var faces: [UUID: [ReviewFace]] = [:]
    @Published private(set) var failures: [UUID: String] = [:]
    @Published private(set) var confirmed: [UUID: String] = [:]
    @Published var person: String?
    @Published private(set) var ignored: Set<UUID> = []
    @Published var focused: UUID?
    @Published var message: String?
    @Published private(set) var running = false
    private var references: [UUID: FaceEmbedding] = [:]
    private var generation = UUID()
    private var model: FaceModelSelection?
    private var folder: URL?

    func inspect(_ id: UUID) {
        person = nil
        focused = id
    }

    func people(in photos: [PhotoSet], tags: TagStore) -> [String: Set<UUID>] {
        var groups: [String: Set<UUID>] = [:]
        let categories = Set(tags.categories.filter { $0.name.lowercased() == "people" }.map(\.id))
        for photo in photos {
            for tag in tags.assignedTags(for: photo.id)
            where categories.contains(tag.categoryID) && tag.name.lowercased() != "team" {
                groups[tag.name, default: []].insert(photo.id)
            }
            for face in faces[photo.id] ?? [] {
                if let name = confirmed[face.id] { groups[name, default: []].insert(photo.id) }
            }
        }
        return groups
    }

    func names(for photoID: UUID) -> Set<String> {
        Set((faces[photoID] ?? []).compactMap { face in
            if let name = confirmed[face.id] { return name }
            // A conservative suggestion filter for the preview, not a calibrated probability.
            guard let match = suggestion(for: face), match.score >= 0.6 else { return nil }
            return match.name
        })
    }

    func emptySuggestionMessage(for id: UUID, paused: Bool = false) -> String {
        if let failure = failures[id] ?? message { return failure }
        guard let detected = faces[id] else {
            return paused ? "Face analysis paused." : "Waiting for face analysis."
        }
        if detected.isEmpty { return "No faces detected." }
        if confirmed.isEmpty { return "Confirm a face in People to start getting suggestions." }
        if !names(for: id).isEmpty { return "All suggested names are already tagged." }
        return "No matching names found."
    }

    func ignore(_ face: ReviewFace) {
        confirm("", for: face)
        ignored.insert(face.id)
    }

    func confirm(_ name: String, for face: ReviewFace) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        ignored.remove(face.id)
        confirmed[face.id] = trimmed.isEmpty ? nil : trimmed
        references[face.id] = trimmed.isEmpty ? nil : face.embedding
    }

    func suggestion(for face: ReviewFace) -> (name: String, score: Float)? {
        guard confirmed[face.id] == nil, !ignored.contains(face.id) else { return nil }
        var best: (name: String, score: Float)?
        for (id, embedding) in references {
            guard let name = confirmed[id], let score = try? embedding.similarity(to: face.embedding),
                  score > (best?.score ?? 0) else { continue }
            best = (name, score)
        }
        return best
    }

    func scan(_ photos: [PhotoSet], selection: FaceModelSelection, directory: URL) async {
        let token = UUID()
        generation = token
        let ids = Set(photos.map(\.id))
        if model != selection || folder != directory {
            faces.removeAll()
            person = nil
            model = selection
            folder = directory
        }
        faces = faces.filter { ids.contains($0.key) }
        let valid = Set(faces.values.flatMap { $0.map(\.id) })
        confirmed = confirmed.filter { valid.contains($0.key) }
        references = references.filter { valid.contains($0.key) }
        ignored.formIntersection(valid)
        if !ids.contains(focused ?? UUID()) { focused = photos.first?.id }
        failures.removeAll()
        message = nil
        running = true
        defer { if token == generation { running = false } }
        guard !photos.isEmpty else { return }
        do {
            let worker = PeopleScanner()
            try await worker.load(selection, directory: directory)
            for photo in photos where faces[photo.id] == nil {
                guard !Task.isCancelled, token == generation else { return }
                do {
                    let result = try await worker.analyze(photo.preferredPreviewURL)
                    guard !Task.isCancelled, token == generation else { return }
                    faces[photo.id] = result
                } catch {
                    guard !Task.isCancelled, token == generation else { return }
                    failures[photo.id] = error.localizedDescription
                }
            }
        } catch {
            if token == generation { message = error.localizedDescription }
        }
    }
}

private actor PeopleScanner {
    private var pipeline: FacePipeline?

    func load(_ selection: FaceModelSelection, directory: URL) throws {
        pipeline = try FacePipeline(selection: selection, directory: directory)
    }

    func analyze(_ url: URL?) throws -> [ReviewFace] {
        guard let pipeline, let url else { throw FaceModelError.unreadable }
        return try autoreleasepool { try pipeline.reviewFaces(at: url) }
    }
}
