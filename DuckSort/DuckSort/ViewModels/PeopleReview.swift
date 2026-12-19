import Foundation
import Combine
import CryptoKit

enum PeopleScope: String, Codable, CaseIterable {
    case groupOnly = "Group Only"
    case prefer = "Prefer Groups"
    case global = "Global"

    func prefersMember(member: Float, outsider: Float) -> Bool {
        // Break close calls without increasing the reported similarity or crossing the suggestion threshold.
        self == .prefer && member >= 0.60 && outsider - member <= 0.03
    }
}

private struct PeopleGroups: Codable {
    var members: [String: Set<UUID>] = [:]
    var active: Set<String> = []
    var scope = PeopleScope.global
}

private struct FaceReference: Sendable {
    let name: String
    let embedding: FaceEmbedding
}

private func peopleKey(_ parts: String...) -> String {
    let data = Data(parts.joined(separator: "\0").utf8)
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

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
    @Published private var roster = PeopleGroups()
    @Published private var references: [UUID: FaceReference] = [:]
    private var index: [String: String] = [:]
    private var indexURL: URL?
    private var sources: [UUID: String] = [:]
    private var groupError: String?
    var groups: [String: Set<UUID>] { roster.members }
    var scope: PeopleScope { roster.scope }
    var activeGroups: Set<String> { roster.active }
    private var generation = UUID()
    private var model: FaceModelSelection?
    private var folder: URL?
    private let store: URL?
    private var records: [UUID: URL] = [:]

    init(store: URL? = nil) {
        self.store = store
        guard let file = store?.appendingPathComponent("groups.json"),
              FileManager.default.fileExists(atPath: file.path) else { return }
        do { roster = try JSONDecoder().decode(PeopleGroups.self, from: Data(contentsOf: file)) }
        catch {
            groupError = "Couldn’t load People groups. " + error.localizedDescription
            roster.scope = .groupOnly
        }
    }

    func addGroup(_ value: String) {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !groups.keys.contains(where: { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }) else { return }
        roster.members[name] = []
        saveGroups()
    }

    func setContext(_ scope: PeopleScope, active: Set<String>) {
        roster.scope = scope
        roster.active = active.intersection(groups.keys)
        saveGroups()
    }

    func setMembers(_ ids: Set<UUID>, in group: String, included: Bool) {
        guard groups[group] != nil else { return }
        if included { roster.members[group]?.formUnion(ids.intersection(references.keys)) }
        else { roster.members[group]?.subtract(ids) }
        saveGroups()
    }

    private func saveGroups() {
        guard let store, groupError == nil else { return }
        do {
            try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(roster).write(to: store.appendingPathComponent("groups.json"), options: .atomic)
        } catch { message = "Couldn’t save People groups. " + error.localizedDescription }
    }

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
        if !names(for: id).isEmpty { return "All suggested names are already tagged." }
        if scope == .groupOnly && activeGroups.isEmpty { return "Select a group in People to see matches." }
        if references.isEmpty { return "Confirm a face in People to start getting suggestions." }
        return "No matching names found."
    }

    func ignore(_ face: ReviewFace) {
        confirmed[face.id] = nil
        references[face.id] = nil
        ignored.insert(face.id)
        saveReview(of: face)
    }

    func confirm(_ name: String, for face: ReviewFace) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        ignored.remove(face.id)
        confirmed[face.id] = trimmed.isEmpty ? nil : trimmed
        references[face.id] = trimmed.isEmpty ? nil : FaceReference(name: trimmed, embedding: face.embedding)
        saveReview(of: face)
    }

    private func saveReview(of face: ReviewFace) {
        if confirmed[face.id] == nil && groups.values.contains(where: { $0.contains(face.id) }) {
            for group in groups.keys { roster.members[group]?.remove(face.id) }
            saveGroups()
        }
        guard let (id, detected) = faces.first(where: { $0.value.contains { $0.id == face.id } }),
              let file = records[id] else { return }
        let ids = Set(detected.map(\.id))
        let record = PhotoReview(faces: detected, confirmed: confirmed.filter { ids.contains($0.key) },
                                 ignored: ignored.intersection(ids))
        // Finish the small, per-photo edit before the window or app can close.
        do {
            try record.write(to: file)
            if let source = sources[id], let indexURL {
                index[source] = record.confirmed.isEmpty ? nil : file.lastPathComponent
                try JSONEncoder().encode(index).write(to: indexURL, options: .atomic)
            }
        }
        catch { message = "Couldn’t save face review. " + error.localizedDescription }
    }

    func suggestion(for face: ReviewFace) -> (name: String, score: Float)? {
        guard confirmed[face.id] == nil, !ignored.contains(face.id) else { return nil }
        var member: (name: String, score: Float)?
        var outsider: (name: String, score: Float)?
        for (id, reference) in references {
            let included = scope != .global && activeGroups.contains { roster.members[$0]?.contains(id) == true }
            if scope == .groupOnly && !included { continue }
            guard let score = try? reference.embedding.similarity(to: face.embedding), score > 0 else { continue }
            if included {
                if score > (member?.score ?? 0) { member = (reference.name, score) }
            } else if score > (outsider?.score ?? 0) {
                outsider = (reference.name, score)
            }
        }
        guard let member else { return outsider }
        guard let outsider else { return member }
        return member.score >= outsider.score || scope.prefersMember(member: member.score, outsider: outsider.score)
            ? member : outsider
    }

    func scan(_ photos: [PhotoSet], selection: FaceModelSelection, directory: URL, paused: Bool = false) async {
        let token = UUID()
        generation = token
        let ids = Set(photos.map(\.id))
        if model != selection || folder != directory {
            person = nil
            model = selection
            folder = directory
        }
        faces.removeAll()
        records.removeAll()
        sources.removeAll()
        index.removeAll()
        indexURL = nil
        confirmed.removeAll()
        references.removeAll()
        ignored.removeAll()
        if !ids.contains(focused ?? UUID()) { focused = photos.first?.id }
        failures.removeAll()
        message = groupError
        running = !paused
        defer { if token == generation { running = false } }
        guard !photos.isEmpty else { return }
        do {
            let worker = PeopleScanner()
            // Restore every available reference before doing expensive inference on new photos.
            if let store {
                let key = peopleKey(selection.indexKey, directory.standardizedFileURL.path)
                let catalog = store.appendingPathComponent("references-" + key + ".json")
                let previous = try await worker.readIndex(catalog)
                guard !Task.isCancelled, token == generation else { return }
                indexURL = catalog
                index = previous
                var current = Set<String>()
                for photo in photos {
                    guard let url = photo.preferredPreviewURL else { continue }
                    guard !Task.isCancelled, token == generation else { return }
                    let source = peopleKey(url.standardizedFileURL.path)
                    current.insert(source)
                    sources[photo.id] = source
                    let file: URL
                    let saved: PhotoReview?
                    do {
                        (file, saved) = try await worker.lookup(url, in: store, selection: selection, directory: directory)
                    } catch {
                        guard !Task.isCancelled, token == generation else { return }
                        failures[photo.id] = "Couldn’t restore face analysis. " + error.localizedDescription
                        continue
                    }
                    guard !Task.isCancelled, token == generation else { return }
                    records[photo.id] = file
                    index[source] = saved?.confirmed.isEmpty == false ? file.lastPathComponent : nil
                    guard let saved else { continue }
                    faces[photo.id] = saved.faces
                    for face in saved.faces {
                        if let name = saved.confirmed[face.id] {
                            confirmed[face.id] = name
                            references[face.id] = FaceReference(name: name, embedding: face.embedding)
                        } else if saved.ignored.contains(face.id) {
                            ignored.insert(face.id)
                        }
                    }
                }
                // Older libraries get indexed when opened. Only confirmed photos need to be read across shoots.
                if previous != index { try JSONEncoder().encode(index).write(to: catalog, options: .atomic) }
                let others = index.filter { !current.contains($0.key) }.map(\.value)
                let external = try await worker.references(others, in: store, selection: selection)
                guard !Task.isCancelled, token == generation else { return }
                references.merge(external.matches) { local, _ in local }
                if external.failures > 0 {
                    message = "Couldn’t read \(external.failures) saved photos from other folders."
                }
            }
            let remaining = photos.filter { faces[$0.id] == nil && failures[$0.id] == nil }
            guard !paused, !remaining.isEmpty else { return }
            try await worker.load(selection, directory: directory)
            for photo in remaining {
                guard !Task.isCancelled, token == generation else { return }
                do {
                    let result = try await worker.analyze(photo.preferredPreviewURL)
                    guard !Task.isCancelled, token == generation else { return }
                    if let file = records[photo.id] {
                        do { try await worker.save(result, to: file) }
                        catch { if token == generation { message = "Couldn’t save face analysis. " + error.localizedDescription } }
                        guard !Task.isCancelled, token == generation else { return }
                    }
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

private struct PhotoReview: Codable, Sendable {
    let faces: [ReviewFace]
    var confirmed: [UUID: String] = [:]
    var ignored: Set<UUID> = []

    func write(to file: URL) throws {
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(self).write(to: file, options: .atomic)
    }
}

private actor PeopleScanner {
    private var pipeline: FacePipeline?

    func readIndex(_ file: URL) throws -> [String: String] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))
    }

    func references(_ files: [String], in store: URL, selection: FaceModelSelection) throws
        -> (matches: [UUID: FaceReference], failures: Int) {
        var result: [UUID: FaceReference] = [:]
        var failures = 0
        for name in files {
            try Task.checkCancellation()
            guard name.hasSuffix(".plist"), !name.contains("/") else { continue }
            let file = store.appendingPathComponent(name)
            let saved: PhotoReview
            do { saved = try PropertyListDecoder().decode(PhotoReview.self, from: Data(contentsOf: file)) }
            catch { failures += 1; continue }
            for face in saved.faces where face.embedding.selection == selection {
                if let name = saved.confirmed[face.id] {
                    result[face.id] = FaceReference(name: name, embedding: face.embedding)
                }
            }
        }
        return (result, failures)
    }

    func lookup(_ image: URL, in store: URL, selection: FaceModelSelection, directory: URL) throws -> (URL, PhotoReview?) {
        // A retained URL may still cache resource values from before the image was replaced.
        let info = try FileManager.default.attributesOfItem(atPath: image.path)
        guard let date = info[.modificationDate] as? Date, let size = info[.size] as? NSNumber else {
            throw FaceModelError.unreadable
        }
        // PhotoSet IDs can change across imports. Sidecar edits must leave this key unchanged.
        let digest = peopleKey(image.standardizedFileURL.path, size.stringValue, String(date.timeIntervalSinceReferenceDate),
                               directory.standardizedFileURL.path, selection.indexKey)
        let file = store.appendingPathComponent(digest + ".plist")
        guard FileManager.default.fileExists(atPath: file.path) else { return (file, nil) }
        let saved = try PropertyListDecoder().decode(PhotoReview.self, from: Data(contentsOf: file))
        guard saved.faces.allSatisfy({ $0.embedding.selection == selection }) else { throw FaceModelError.incompatible }
        return (file, saved)
    }

    func save(_ faces: [ReviewFace], to file: URL) throws {
        try PhotoReview(faces: faces).write(to: file)
    }

    func load(_ selection: FaceModelSelection, directory: URL) throws {
        pipeline = try FacePipeline(selection: selection, directory: directory)
    }

    func analyze(_ url: URL?) throws -> [ReviewFace] {
        guard let pipeline, let url else { throw FaceModelError.unreadable }
        return try autoreleasepool { try pipeline.reviewFaces(at: url) }
    }
}
