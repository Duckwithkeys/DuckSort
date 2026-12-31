import Foundation
import Combine
import CryptoKit
import Accelerate
import libzstd

enum FacePass: String, Codable, Sendable {
    case vision = "Vision"
    case yuNet = "YuNet"
}

struct FaceScanTiming {
    private var samples: [Duration] = []

    mutating func record(_ duration: Duration) {
        guard duration > .zero else { return }
        samples.append(duration)
        if samples.count > 30 { samples.removeFirst() }
    }

    var photosPerMinute: Double? {
        guard samples.count >= 5 else { return nil }
        return .seconds(60) / (samples.reduce(Duration.zero, +) / samples.count)
    }

    func status(remaining: Int) -> String? {
        guard remaining > 0, let rate = photosPerMinute else { return nil }
        let minutes = Double(remaining) / rate
        let rounded = Int(ceil(minutes))
        let estimate: String
        if minutes < 1 {
            estimate = "Under 1 min left"
        } else if rounded < 60 {
            estimate = "About \(rounded) min left"
        } else {
            let extra = rounded % 60
            let remainder = extra == 0 ? "" : " \(extra) min"
            estimate = "About \(rounded / 60) hr\(remainder) left"
        }
        let speed = rate.formatted(.number.precision(.fractionLength(0...(rate < 10 ? 1 : 0))))
        return "\(speed) photos/min · \(estimate)"
    }
}

enum FaceClusters {
    @concurrent static func proposals(_ photos: [[ReviewFace]], references: [UUID: FaceReference],
                                     roster: PeopleGroups, occupied: [Set<String>]) async -> [PeopleReview.FaceSet] {
        let matches = named(photos, references: references, roster: roster, occupied: occupied)
        let proposed = Set(matches.values.joined())
        let rest = photos.map { $0.filter { !proposed.contains($0.id) } }
        let namedSets = matches.sorted {
            $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count
        }.map { PeopleReview.FaceSet(person: nil, ids: $0.value, suggestedName: $0.key) }
        return namedSets + suggest(rest, rejected: roster.rejected ?? [:]).map {
            PeopleReview.FaceSet(person: nil, ids: $0)
        }
    }

    static func named(_ photos: [[ReviewFace]], references: [UUID: FaceReference],
                      roster: PeopleGroups, occupied: [Set<String>]) -> [String: [UUID]] {
        let members = Set(roster.active.flatMap { roster.members[$0] ?? [] })
        let eligible = references.filter { roster.scope != .groupOnly || members.contains($0.key) }
        guard !eligible.isEmpty else { return [:] }

        struct ReferenceBucketKey: Hashable {
            let selection: FaceModelSelection
            let dim: Int
        }
        struct ReferenceBucket {
            let count: Int
            let dim: Int
            var matrix: [Float] = []
            var names: [String] = []
            var isMember: [Bool] = []
        }

        // Use a reference-type builder so `matrix.append(contentsOf:)` always
        // mutates a uniquely-referenced buffer (zero O(N²) CoW cloning!).
        final class BucketBuilder {
            var matrix: [Float] = []
            var names: [String] = []
            var isMember: [Bool] = []
            var count: Int = 0
            init(capacity: Int, dim: Int) {
                matrix.reserveCapacity(capacity * dim)
                names.reserveCapacity(capacity)
                isMember.reserveCapacity(capacity)
            }
        }

        // Pack confirmed references once per (model, dim) into contiguous row-major
        // matrices so every candidate face evaluates all references in one AMX/SIMD
        // `cblas_sgemv` call instead of `O(faces * references)` scalar `vDSP.dot` calls.
        var rawBuckets: [ReferenceBucketKey: BucketBuilder] = [:]
        for (id, ref) in eligible {
            let dim = ref.embedding.values.count
            guard dim > 0 else { continue }
            let key = ReferenceBucketKey(selection: ref.embedding.selection, dim: dim)
            let builder: BucketBuilder
            if let existing = rawBuckets[key] {
                builder = existing
            } else {
                builder = BucketBuilder(capacity: eligible.count, dim: dim)
                rawBuckets[key] = builder
            }
            builder.matrix.append(contentsOf: ref.embedding.values)
            builder.names.append(ref.name)
            builder.isMember.append(members.contains(id))
            builder.count += 1
        }
        let buckets: [ReferenceBucketKey: ReferenceBucket] = rawBuckets.mapValues { b in
            ReferenceBucket(
                count: b.count,
                dim: b.count > 0 ? b.matrix.count / b.count : 0,
                matrix: b.matrix,
                names: b.names,
                isMember: b.isMember
            )
        }

        var rawScores: [Float] = []
        var groups: [String: [UUID]] = [:]
        var groupSets: [String: Set<UUID>] = [:]
        for (index, photo) in photos.enumerated() {
            if Task.isCancelled { return [:] }
            var best: [String: (id: UUID, score: Float)] = [:]
            for face in photo {
                let dim = face.embedding.values.count
                let key = ReferenceBucketKey(selection: face.embedding.selection, dim: dim)
                guard let bucket = buckets[key], bucket.count > 0 else { continue }

                if rawScores.count < bucket.count {
                    rawScores = [Float](repeating: 0, count: max(bucket.count * 2, 64))
                }
                face.embedding.values.withUnsafeBufferPointer { xBuf in
                    bucket.matrix.withUnsafeBufferPointer { mBuf in
                        rawScores.withUnsafeMutableBufferPointer { sBuf in
                            cblas_sgemv(
                                CblasRowMajor,
                                CblasNoTrans,
                                Int32(bucket.count),
                                Int32(bucket.dim),
                                1.0,
                                mBuf.baseAddress,
                                Int32(bucket.dim),
                                xBuf.baseAddress,
                                1,
                                0.0,
                                sBuf.baseAddress,
                                1
                            )
                        }
                    }
                }

                var scores: [String: Float] = [:]
                var preferred: [String: Float] = [:]
                var votes: [String: Int] = [:]
                let rejected = roster.rejected?[face.id] ?? []
                for r in 0..<bucket.count {
                    let score = rawScores[r]
                    guard score >= 0.45 else { continue }
                    let name = bucket.names[r]
                    votes[name, default: 0] += 1
                    scores[name] = max(scores[name] ?? 0, score)
                    if bucket.isMember[r] {
                        preferred[name] = max(preferred[name] ?? 0, score)
                    }
                }
                // Only direct matches to confirmed faces vote. A proposed match cannot recruit more faces.
                guard let strongest = scores.values.max() else { continue }
                let options = preferred.filter { roster.scope.prefersMember(member: $0.value, outsider: strongest) }
                let ranking = options.isEmpty ? scores : options
                guard let match = ranking.max(by: { $0.value < $1.value }),
                      ranking.values.filter({ $0 == match.value }).count == 1,
                      match.value >= 0.60 || votes[match.key, default: 0] >= 2,
                      !roster.rejects(match.key, for: face.id, references: references),
                      !occupied.indices.contains(index) || !occupied[index].contains(match.key),
                      rejected.isEmpty || rejected.isDisjoint(with: groupSets[match.key] ?? []),
                      match.value > (best[match.key]?.score ?? 0) else { continue }
                best[match.key] = (face.id, match.value)
            }
            for (name, candidate) in best {
                groups[name, default: []].append(candidate.id)
                groupSets[name, default: []].insert(candidate.id)
            }
        }
        return groups.filter { $0.value.count >= 2 }
    }

    static func suggest(_ photos: [[ReviewFace]], cutoff: Float = 0.45,
                        rejected: [UUID: Set<UUID>] = [:]) -> [[UUID]] {
        struct BucketKey: Hashable {
            let selection: FaceModelSelection
            let dim: Int
        }
        // Group by (model selection, embedding dimension) so each bucket has a
        // uniform contiguous matrix for vectorized `cblas_sgemv` pruning.
        var bucketOrder: [BucketKey] = []
        var bucketPhotos: [BucketKey: [[ReviewFace]]] = [:]
        for photo in photos {
            if Task.isCancelled { return [] }
            var perKey: [BucketKey: [ReviewFace]] = [:]
            for face in photo {
                let key = BucketKey(selection: face.embedding.selection, dim: face.embedding.values.count)
                perKey[key, default: []].append(face)
            }
            for (key, group) in perKey {
                if bucketPhotos[key] == nil {
                    bucketOrder.append(key)
                    bucketPhotos[key] = []
                }
                bucketPhotos[key]?.append(group)
            }
        }

        var allSets: [[ReviewFace]] = []
        let eps: Float = 1e-4

        for key in bucketOrder {
            let dim = key.dim
            guard dim > 0, let groupedPhotos = bucketPhotos[key] else { continue }
            var sets: [[ReviewFace]] = []
            var sums: [Float] = []
            var means: [Float] = []
            var scores: [Float] = []
            var memberCounts: [Int] = []

            for photo in groupedPhotos {
                if Task.isCancelled { return [] }
                var used = Set<Int>()
                for face in photo {
                    let excluded = rejected[face.id]
                    var best: Int?
                    var minimum = cutoff
                    let clusterCount = sets.count

                    if clusterCount > 0 {
                        if scores.count < clusterCount {
                            scores = [Float](repeating: 0, count: max(clusterCount * 2, 64))
                        }
                        // Exact linearity lower-bound prune via AMX/SIMD matrix-vector multiply:
                        // for unnormalized mean μ_i, dot(x, μ_i) >= min_{m in S_i} dot(x, m).
                        face.embedding.values.withUnsafeBufferPointer { xBuf in
                            means.withUnsafeBufferPointer { mBuf in
                                scores.withUnsafeMutableBufferPointer { sBuf in
                                    cblas_sgemv(
                                        CblasRowMajor,
                                        CblasNoTrans,
                                        Int32(clusterCount),
                                        Int32(dim),
                                        1.0,
                                        mBuf.baseAddress,
                                        Int32(dim),
                                        xBuf.baseAddress,
                                        1,
                                        0.0,
                                        sBuf.baseAddress,
                                        1
                                    )
                                }
                            }
                        }

                        // Require every example to agree so a single lookalike can't bridge two people.
                        candidates: for i in 0..<clusterCount where !used.contains(i) {
                            if scores[i] < minimum - eps { continue }
                            var weakest: Float = 1
                            for member in sets[i] {
                                if excluded?.contains(member.id) == true { continue candidates }
                                weakest = min(weakest, vDSP.dot(face.embedding.values, member.embedding.values))
                                if weakest < minimum { continue candidates }
                            }
                            if best == nil || weakest > minimum {
                                best = i
                                minimum = weakest
                            }
                        }
                    }

                    let index = best ?? clusterCount
                    if best == nil {
                        sets.append([face])
                        memberCounts.append(1)
                        sums.append(contentsOf: face.embedding.values)
                        means.append(contentsOf: face.embedding.values)
                    } else {
                        sets[index].append(face)
                        let newCount = memberCounts[index] + 1
                        memberCounts[index] = newCount
                        let offset = index * dim
                        var invCount = Float(1.0) / Float(newCount)
                        face.embedding.values.withUnsafeBufferPointer { xBuf in
                            sums.withUnsafeMutableBufferPointer { sumBuf in
                                means.withUnsafeMutableBufferPointer { meanBuf in
                                    let sPtr = sumBuf.baseAddress! + offset
                                    let mPtr = meanBuf.baseAddress! + offset
                                    vDSP_vadd(sPtr, 1, xBuf.baseAddress!, 1, sPtr, 1, vDSP_Length(dim))
                                    vDSP_vsmul(sPtr, 1, &invCount, mPtr, 1, vDSP_Length(dim))
                                }
                            }
                        }
                    }
                    used.insert(index)
                }
            }
            allSets.append(contentsOf: sets.filter { $0.count > 1 })
        }

        return allSets.sorted { $0.count > $1.count }.map { $0.map(\.id) }
    }
}

enum PeopleScope: String, Codable, CaseIterable {
    case groupOnly = "Group Only"
    case prefer = "Prefer Groups"
    case global = "Global"

    func prefersMember(member: Float, outsider: Float) -> Bool {
        // Break close calls without increasing the reported similarity or crossing the suggestion threshold.
        self == .prefer && member >= 0.60 && outsider - member <= 0.03
    }
}

struct PeopleGroups: Codable, Sendable, Equatable {
    var people: [UUID: Set<UUID>]?
    var rejected: [UUID: Set<UUID>]?
    var members: [String: Set<UUID>] = [:]
    var active: Set<String> = []
    var scope = PeopleScope.global

    // A different example of the same person must not undo a pair rejection.
    func rejects(_ name: String, for face: UUID, references: [UUID: FaceReference]) -> Bool {
        rejected?[face]?.contains { references[$0]?.name == name } ?? false
    }
}

struct FaceReference: Sendable {
    let name: String
    let embedding: FaceEmbedding
}

enum FaceExampleCompression {
    // Bound allocations before trusting the content size in an imported frame.
    private static let limit = 512 * 1024 * 1024

    static func compress(_ json: Data) throws -> Data {
        guard json.count <= limit else { throw FaceExamples.Problem.tooLarge }
        var bytes = Data(count: ZSTD_compressBound(json.count))
        let size = bytes.withUnsafeMutableBytes { output in
            json.withUnsafeBytes { input in
                ZSTD_compress(output.baseAddress, output.count, input.baseAddress, input.count, 3)
            }
        }
        guard ZSTD_isError(size) == 0 else { throw FaceExamples.Problem.invalid }
        bytes.count = size
        return bytes
    }

    static func read(_ url: URL) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let maxBytes = ZSTD_compressBound(limit)
        guard let bytes = try file.read(upToCount: maxBytes + 1), !bytes.isEmpty else {
            throw FaceExamples.Problem.invalid
        }
        guard bytes.count <= maxBytes else { throw FaceExamples.Problem.tooLarge }
        return try bytes.withUnsafeBytes { input in
            guard ZSTD_findFrameCompressedSize(input.baseAddress, input.count) == input.count,
                  let size = Int(exactly: ZSTD_getFrameContentSize(input.baseAddress, input.count)),
                  size > 0 else { throw FaceExamples.Problem.invalid }
            guard size <= limit else { throw FaceExamples.Problem.tooLarge }
            var json = Data(count: size)
            let written = json.withUnsafeMutableBytes { output in
                ZSTD_decompress(output.baseAddress, output.count, input.baseAddress, input.count)
            }
            guard written == size else { throw FaceExamples.Problem.invalid }
            return json
        }
    }
}

struct FaceExamples: Codable, Sendable {
    struct Example: Codable, Sendable, Equatable {
        let id: UUID
        let name: String
        let values: [Float]
    }

    enum Problem: LocalizedError, Equatable {
        case incompatible, invalid, conflict, unavailable, tooLarge

        var errorDescription: String? {
            switch self {
            case .tooLarge: "Face example files are limited to 512 MiB of uncompressed data."
            case .incompatible: "Choose the same detector and recognizer as the exported file."
            case .invalid: "This file contains invalid face examples or an unsupported format."
            case .conflict: "A face already has a different name or embedding. Nothing was imported."
            case .unavailable: "Open a library and select face models before importing."
            }
        }
    }

    let format: Int
    let model: String
    let examples: [Example]
    var counts: [String: Int] { Dictionary(grouping: examples, by: \.name).mapValues(\.count) }

    static func read(_ url: URL) throws -> Self {
        let pack = try JSONDecoder().decode(Self.self, from: FaceExampleCompression.read(url))
        guard pack.format == 1, let selection = FaceModelSelection.all.first(where: { $0.indexKey == pack.model }),
              !pack.examples.isEmpty, Set(pack.examples.map(\.id)).count == pack.examples.count else { throw Problem.invalid }
        let dimension = selection.recognizer == .auraFace ? 512 : 128
        for example in pack.examples {
            guard !example.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  example.values.count == dimension,
                  abs(vDSP.dot(example.values, example.values) - 1) < 0.001 else { throw Problem.invalid }
        }
        return pack
    }

    func write(to url: URL) throws {
        try FaceExampleCompression.compress(JSONEncoder().encode(self)).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func references(for selection: FaceModelSelection) throws -> [UUID: FaceReference] {
        guard model == selection.indexKey else { throw Problem.incompatible }
        var result: [UUID: FaceReference] = [:]
        for example in examples {
            let embedding = try FaceEmbedding(selection: selection, values: example.values)
            result[example.id] = FaceReference(name: example.name, embedding: embedding)
        }
        return result
    }
}

private func peopleKey(_ parts: String...) -> String {
    let data = Data(parts.joined(separator: "\0").utf8)
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

enum PeoplePhotoFilter: Hashable, Sendable {
    case allWithFaces
    case noneConfirmed
    case hasUnconfirmed
    case person(String)
}

@MainActor
final class PeopleReview: ObservableObject {
    @Published private(set) var faces: [UUID: [ReviewFace]] = [:] {
        didSet { facesRevision &+= 1 }
    }
    private(set) var facesRevision: UInt64 = 0
    /// O(1) reverse map from `ReviewFace.id` to owning `PhotoSet.id`.
    private var faceToPhotoID: [UUID: UUID] = [:]
    /// Pending face updates buffered during background scan to coalesce UI publishes.
    private var pendingScanFaces: [UUID: [ReviewFace]] = [:]
    private var lastSavedRoster: PeopleGroups?
    nonisolated static let ioQueue = DispatchQueue(label: "com.ducksort.peoplereview.io", qos: .utility)

    nonisolated static func flushPendingWrites() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            ioQueue.async {
                continuation.resume()
            }
        }
    }

    nonisolated static func drainPendingWritesSync() {
        ioQueue.sync {}
    }

    func waitForPendingSaves() async {
        await Self.flushPendingWrites()
    }

    struct WorkspaceSnapshot {
        let photosWithFaces: [PhotoSet]
        let groups: [String: Set<UUID>]
        let sortedNames: [String]
        let reviewablePhotos: [PhotoSet]
        let noneConfirmedCount: Int
        let hasUnconfirmedCount: Int
    }
    private var cachedWorkspaceSnapshot: (
        libraryRev: UInt64,
        photoCount: Int,
        facesRev: UInt64,
        confirmRev: UInt64,
        filter: PeoplePhotoFilter,
        snapshot: WorkspaceSnapshot
    )?

    func workspaceSnapshot(for photos: [PhotoSet], photoLibraryRevision: UInt64) -> WorkspaceSnapshot {
        if let cached = cachedWorkspaceSnapshot,
           cached.libraryRev == photoLibraryRevision,
           cached.photoCount == photos.count,
           cached.facesRev == facesRevision,
           cached.confirmRev == confirmationRevision,
           cached.filter == photoFilter {
            return cached.snapshot
        }
        var photosWithFaces: [PhotoSet] = []
        var groups: [String: Set<UUID>] = [:]
        var noneConfirmedCount = 0
        var hasUnconfirmedCount = 0
        for photo in photos {
            guard let detected = faces[photo.id], !detected.isEmpty else { continue }
            photosWithFaces.append(photo)
            for face in detected {
                if let name = confirmed[face.id] {
                    groups[name, default: []].insert(photo.id)
                }
            }
            switch photoProgress(for: photo.id) {
            case .unreviewed:
                noneConfirmedCount += 1
                hasUnconfirmedCount += 1
            case .partial:
                hasUnconfirmedCount += 1
            default:
                break
            }
        }
        let sortedNames = groups.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        let reviewablePhotos = reviewablePhotos(in: photosWithFaces, groups: groups)
        let snapshot = WorkspaceSnapshot(
            photosWithFaces: photosWithFaces,
            groups: groups,
            sortedNames: sortedNames,
            reviewablePhotos: reviewablePhotos,
            noneConfirmedCount: noneConfirmedCount,
            hasUnconfirmedCount: hasUnconfirmedCount
        )
        cachedWorkspaceSnapshot = (
            libraryRev: photoLibraryRevision,
            photoCount: photos.count,
            facesRev: facesRevision,
            confirmRev: confirmationRevision,
            filter: photoFilter,
            snapshot: snapshot
        )
        return snapshot
    }

    private func rebuildFaceToPhotoIndex() {
        faceToPhotoID.removeAll(keepingCapacity: true)
        for (photoID, detected) in faces {
            for face in detected {
                faceToPhotoID[face.id] = photoID
            }
        }
    }

    private func flushPendingScanFaces() {
        guard !pendingScanFaces.isEmpty else { return }
        let pending = pendingScanFaces
        pendingScanFaces.removeAll(keepingCapacity: true)
        var next = faces
        for (photoID, detected) in pending {
            next[photoID] = detected
            for face in detected {
                faceToPhotoID[face.id] = photoID
            }
        }
        faces = next
    }
    @Published private(set) var failures: [UUID: String] = [:]
    @Published private(set) var confirmed: [UUID: String] = [:] {
        didSet {
            confirmationRevision &+= 1
            suggestionCacheRevision &+= 1
            cachedConfirmedPersonNames = nil
        }
    }
    private(set) var confirmationRevision: UInt64 = 0
    private var suggestionCacheRevision: UInt64 = 0
    private var suggestionCache: (revision: UInt64, entries: [UUID: (name: String, score: Float)?]) = (0, [:])
    private struct BestMatchBucketKey: Hashable {
        let selection: FaceModelSelection
        let dim: Int
    }
    private struct BestMatchBucket {
        let count: Int
        let dim: Int
        let matrix: [Float]
        let names: [String]
        let isMember: [Bool]
    }
    private struct BestMatchMatrixCache {
        let revision: UInt64
        let buckets: [BestMatchBucketKey: BestMatchBucket]
    }
    private var bestMatchMatrixCache: BestMatchMatrixCache?
    private var bestMatchScratchScores: [Float] = []
    private var cachedConfirmedPersonNames: [String]?
    @Published var photoFilter: PeoplePhotoFilter = .allWithFaces
    var person: String? {
        get {
            if case .person(let name) = photoFilter { return name }
            return nil
        }
        set {
            photoFilter = newValue.map { .person($0) } ?? .allWithFaces
        }
    }
    @Published private(set) var ignored: Set<UUID> = [] {
        didSet { suggestionCacheRevision &+= 1 }
    }
    @Published var focused: UUID? {
        didSet {
            if focused != inspectedPhotoID {
                inspectedPhotoID = nil
            }
        }
    }
    private(set) var inspectedPhotoID: UUID?
    @Published var message: String?
    @Published private(set) var running = false
    @Published private(set) var pass: FacePass?
    private(set) var completedPasses: [UUID: Set<FacePass>] = [:]
    private var passRemaining = 0
    private var passTotal = 0
    private var timing = FaceScanTiming()

    enum PhotoFaceProgress: Equatable {
        case failed, waiting, noFaces
        case resolved(confirmed: Int, ignored: Int)
        case partial(confirmed: Int, total: Int)
        case unreviewed(total: Int)
    }

    func photoProgress(for id: UUID) -> PhotoFaceProgress {
        if failures[id] != nil { return .failed }
        guard let detected = faces[id] else { return .waiting }
        if detected.isEmpty { return .noFaces }
        var confirmedCount = 0
        var ignoredCount = 0
        for face in detected {
            if confirmed[face.id] != nil {
                confirmedCount += 1
            } else if ignored.contains(face.id) {
                ignoredCount += 1
            }
        }
        if confirmedCount + ignoredCount == detected.count {
            return .resolved(confirmed: confirmedCount, ignored: ignoredCount)
        }
        if confirmedCount > 0 {
            return .partial(confirmed: confirmedCount, total: detected.count)
        }
        return .unreviewed(total: detected.count)
    }

    static func passProgress(
        running: Bool,
        pass: FacePass?,
        passTotal: Int,
        passRemaining: Int,
        total: Int
    ) -> (completed: Int, total: Int)? {
        guard running, pass != nil else { return nil }
        let denominator = passTotal > 0 ? passTotal : total
        guard denominator > 0 else { return nil }
        return (completed: min(denominator, max(0, denominator - passRemaining)), total: denominator)
    }

    func passProgress(total: Int) -> (completed: Int, total: Int)? {
        Self.passProgress(
            running: running,
            pass: pass,
            passTotal: passTotal,
            passRemaining: passRemaining,
            total: total
        )
    }

    func autocompleteNames(matching query: String, limit: Int = 5) -> [String] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return Self.matchingNames(confirmedPersonNames, query: query, limit: limit)
    }

    static func matchingNames(_ names: [String], query: String, limit: Int = 5) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        let matches = names.filter { $0.localizedCaseInsensitiveContains(trimmed) }
        let sorted = matches.sorted { lhs, rhs in
            let lhsPrefix = lhs.range(of: trimmed, options: [.anchored, .caseInsensitive]) != nil
            let rhsPrefix = rhs.range(of: trimmed, options: [.anchored, .caseInsensitive]) != nil
            if lhsPrefix != rhsPrefix { return lhsPrefix }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }
        return Array(sorted.prefix(limit))
    }

    func remainingPhotos(total: Int) -> Int {
        if pass != nil { return passRemaining }
        let doneCount = completedPasses.values.filter { $0.count == 2 }.count
        let failedCount = failures.keys.filter { completedPasses[$0]?.count != 2 }.count
        return max(0, total - doneCount - failedCount)
    }

    func scanStatus(total: Int) -> String? {
        guard running, let pass else { return nil }
        let remaining = remainingPhotos(total: total)
        let status = timing.status(remaining: remaining) ?? "\(remaining) left"
        return "\(pass.rawValue) · \(status)"
    }
    @Published private var roster = PeopleGroups() {
        didSet { suggestionCacheRevision &+= 1 }
    }
    @Published private var references: [UUID: FaceReference] = [:] {
        didSet { suggestionCacheRevision &+= 1 }
    }
    private var index: [String: String] = [:]
    private var indexURL: URL?
    private var sources: [UUID: String] = [:]
    private var groupError: String?

    func exportExamples() -> FaceExamples? {
        guard let model else { return nil }
        let rows = confirmed.compactMap { id, name -> FaceExamples.Example? in
            guard let ref = references[id] else { return nil }
            return .init(id: id, name: name, values: ref.embedding.values)
        }
        guard !rows.isEmpty else { return nil }
        return FaceExamples(format: 1, model: model.indexKey, examples: rows)
    }

    private func importedFile(in store: URL, model: FaceModelSelection) -> URL {
        store.appendingPathComponent("imported-\(model.indexKey).json.zst")
    }

    func importExamples(_ pack: FaceExamples) throws -> Int {
        guard let model, let store else { throw FaceExamples.Problem.unavailable }
        let incoming = try pack.references(for: model)
        let file = importedFile(in: store, model: model)
        let existing = FileManager.default.fileExists(atPath: file.path) ? try FaceExamples.read(file).examples : []
        var rows = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
        let local = Set(faces.values.joined().map(\.id))
        for example in pack.examples {
            if let previous = rows[example.id] {
                guard previous == example else { throw FaceExamples.Problem.conflict }
            } else if let ref = references[example.id] {
                guard ref.name == example.name, ref.embedding.values == example.values else { throw FaceExamples.Problem.conflict }
            } else {
                guard !local.contains(example.id) else { throw FaceExamples.Problem.conflict }
                rows[example.id] = example
            }
        }
        let added = rows.count - existing.count
        guard added > 0 else { return 0 }
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FaceExamples(format: 1, model: pack.model, examples: Array(rows.values)).write(to: file)
        references.merge(incoming) { local, _ in local }
        return added
    }

    var linkedFaces: [UUID: Set<UUID>] { roster.people ?? [:] }
    private struct LinkEdit {
        let person: UUID
        let previous: Set<UUID>?
        let named: [ReviewFace]
        var ignoredFaces: [ReviewFace] = []
        var rejected: [UUID: Set<UUID>]?
    }
    @Published private var edits: [LinkEdit] = []
    var canUndoLink: Bool { !edits.isEmpty }

    struct FaceSet: Identifiable {
        let person: UUID?
        let ids: [UUID]
        var suggestedName: String?
        var id: UUID { person ?? ids[0] }
    }

    func faceSets(in order: [UUID]) async -> [FaceSet] {
        let unresolved = order.map { photo in
            (faces[photo] ?? []).filter { confirmed[$0.id] == nil && !ignored.contains($0.id) }
        }
        let linked = Set(linkedFaces.values.joined())
        let available = unresolved.flatMap { $0.map(\.id) }
        var orderIndex: [UUID: Int] = [:]
        orderIndex.reserveCapacity(available.count)
        for (idx, id) in available.enumerated() {
            orderIndex[id] = idx
        }
        let saved = linkedFaces.compactMap { person, ids -> FaceSet? in
            guard ids.count > 1, ids.allSatisfy({ orderIndex[$0] != nil }) else { return nil }
            let ordered = ids.sorted { (orderIndex[$0] ?? Int.max) < (orderIndex[$1] ?? Int.max) }
            return FaceSet(person: person, ids: ordered)
        }.sorted { $0.ids.count > $1.ids.count }
        let occupied = order.map { photo in Set((faces[photo] ?? []).compactMap { confirmed[$0.id] }) }
        let candidates = unresolved.map { $0.filter { !linked.contains($0.id) } }
        let proposals = await FaceClusters.proposals(candidates, references: references, roster: roster, occupied: occupied)
        return proposals + saved
    }

    func linkFaces(_ ids: Set<UUID>, name: String, person: UUID? = nil) -> UUID? {
        flushPendingScanFaces()
        let key = person ?? UUID()
        let previous = linkedFaces[key]
        guard ids.count >= 2,
              ids.isDisjoint(with: ignored),
              ids.isDisjoint(with: confirmed.keys),
              person == nil || previous?.isSuperset(of: ids) == true,
              !linkedFaces.contains(where: { $0.key != key && !$0.value.isDisjoint(with: ids) })
        else { return nil }
        var selected: [ReviewFace] = []
        selected.reserveCapacity(ids.count)
        var seenPhotos = Set<UUID>()
        for id in ids {
            guard let photoID = faceToPhotoID[id],
                  seenPhotos.insert(photoID).inserted,
                  let face = faces[photoID]?.first(where: { $0.id == id }) else {
                return nil
            }
            selected.append(face)
        }
        guard selected.count == ids.count else { return nil }
        var people = linkedFaces
        people[key] = ids
        guard savePeople(people) else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let named = trimmed.isEmpty ? [] : selected
        edits.append(LinkEdit(person: key, previous: previous, named: named))
        if !named.isEmpty { setNames(trimmed, for: named) }
        return key
    }

    func separateFaces(_ ids: Set<UUID>, person: UUID?) {
        flushPendingScanFaces()
        guard ids.count == 2, let first = ids.first, let second = ids.first(where: { $0 != first }),
              ids.isDisjoint(with: confirmed.keys), ids.isDisjoint(with: ignored) else { return }
        if let person, linkedFaces[person] != ids { return }
        let old = roster.rejected ?? [:]
        var rejected = old
        rejected[first, default: []].insert(second)
        rejected[second, default: []].insert(first)
        roster.rejected = rejected
        var people = linkedFaces
        if let person { people[person] = nil }
        guard savePeople(people) else { roster.rejected = old; return }
        edits.append(LinkEdit(person: person ?? UUID(), previous: person == nil ? nil : ids,
                              named: [], rejected: old))
    }

    func undoLink() {
        flushPendingScanFaces()
        guard let last = edits.last else { return }
        var people = linkedFaces
        people[last.person] = last.previous
        let rejected = roster.rejected
        if let previous = last.rejected { roster.rejected = previous }
        guard savePeople(people) else { roster.rejected = rejected; return }
        edits.removeLast()
        if !last.named.isEmpty { setNames("", for: last.named) }
        if !last.ignoredFaces.isEmpty {
            var nextIgnored = ignored
            for face in last.ignoredFaces { nextIgnored.remove(face.id) }
            ignored = nextIgnored
            saveReviews(of: last.ignoredFaces)
        }
    }

    @discardableResult
    func ignoreFaces(_ ids: Set<UUID>, person: UUID? = nil) -> Bool {
        flushPendingScanFaces()
        guard !ids.isEmpty, ids.isDisjoint(with: confirmed.keys) else { return false }
        var selected: [ReviewFace] = []
        selected.reserveCapacity(ids.count)
        for id in ids {
            guard let photoID = faceToPhotoID[id],
                  let face = faces[photoID]?.first(where: { $0.id == id }) else { continue }
            selected.append(face)
        }
        guard !selected.isEmpty else { return false }
        let key = person ?? linkedFaces.first(where: { !$0.value.isDisjoint(with: ids) })?.key ?? UUID()
        let previous = linkedFaces[key]
        var people = linkedFaces
        if var remaining = people[key] {
            remaining.subtract(ids)
            people[key] = remaining.count >= 2 ? remaining : nil
        }
        guard savePeople(people) else { return false }
        var nextConfirmed = confirmed
        var nextReferences = references
        var nextIgnored = ignored
        for face in selected {
            nextConfirmed[face.id] = nil
            nextReferences[face.id] = nil
            nextIgnored.insert(face.id)
        }
        confirmed = nextConfirmed
        references = nextReferences
        ignored = nextIgnored
        edits.append(LinkEdit(person: key, previous: previous, named: [], ignoredFaces: selected))
        saveReviews(of: selected)
        return true
    }

    private func savePeople(_ people: [UUID: Set<UUID>]) -> Bool {
        let previous = roster.people
        roster.people = people
        if saveGroups() { return true }
        roster.people = previous
        return false
    }

    private func detach(_ face: ReviewFace) -> Bool {
        edits.removeAll()
        var people = linkedFaces
        guard let key = people.first(where: { $0.value.contains(face.id) })?.key else { return true }
        people[key]?.remove(face.id)
        if people[key]?.count == 1 { people[key] = nil }
        return savePeople(people)
    }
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
        Self.drainPendingWritesSync()
        guard let file = store?.appendingPathComponent("groups.json"),
              FileManager.default.fileExists(atPath: file.path) else {
            lastSavedRoster = roster
            return
        }
        do {
            roster = try JSONDecoder().decode(PeopleGroups.self, from: Data(contentsOf: file))
            lastSavedRoster = roster
        }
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

    @discardableResult private func saveGroups() -> Bool {
        guard let store else { return true }
        guard groupError == nil else { return false }
        if lastSavedRoster == roster { return true }
        let snapshot = roster
        lastSavedRoster = snapshot
        let file = store.appendingPathComponent("groups.json")
        Self.ioQueue.async { [weak self] in
            do {
                try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
            } catch {
                let text = "Couldn’t save People groups. " + error.localizedDescription
                Task { @MainActor [weak self] in
                    self?.message = text
                }
            }
        }
        return true
    }

    func inspect(_ id: UUID) {
        inspectedPhotoID = id
        photoFilter = .allWithFaces
        focused = id
    }

    func selectFilter(_ filter: PeoplePhotoFilter, in photos: [PhotoSet], groups: [String: Set<UUID>]) {
        inspectedPhotoID = nil
        photoFilter = filter
        let visible = reviewablePhotos(in: photos, groups: groups)
        if !visible.contains(where: { $0.id == focused }) {
            focused = visible.first?.id
        }
    }

    func hasDetectedFaces(for id: UUID) -> Bool {
        !(faces[id]?.isEmpty ?? true)
    }

    func matches(_ filter: PeoplePhotoFilter, photoID id: UUID, groups: [String: Set<UUID>]) -> Bool {
        guard hasDetectedFaces(for: id) else { return false }
        switch filter {
        case .allWithFaces:
            return true
        case .noneConfirmed:
            if case .unreviewed = photoProgress(for: id) { return true }
            return false
        case .hasUnconfirmed:
            switch photoProgress(for: id) {
            case .unreviewed, .partial:
                return true
            default:
                return false
            }
        case .person(let name):
            return groups[name]?.contains(id) == true
        }
    }

    private func autoFocusCandidate(in photos: [PhotoSet]) -> UUID? {
        switch photoFilter {
        case .allWithFaces, .noneConfirmed, .hasUnconfirmed:
            return photos.first { matches(photoFilter, photoID: $0.id, groups: [:]) }?.id
        case .person:
            return nil
        }
    }

    func reviewablePhotos(in photos: [PhotoSet], groups: [String: Set<UUID>]) -> [PhotoSet] {
        photos.filter { matches(photoFilter, photoID: $0.id, groups: groups) }
    }

    func people(in photos: [PhotoSet]) -> [String: Set<UUID>] {
        var groups: [String: Set<UUID>] = [:]
        for photo in photos {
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
        if detected.isEmpty { return noFacesMessage(for: id, paused: paused) }
        if !names(for: id).isEmpty { return "All suggested names are already tagged." }
        if scope == .groupOnly && activeGroups.isEmpty { return "Select a group in People to see matches." }
        if references.isEmpty { return "Confirm a face in People to start getting suggestions." }
        return "No matching names found."
    }

    func seedFacesForTesting(_ map: [UUID: [ReviewFace]]) {
        faces = map
        rebuildFaceToPhotoIndex()
        confirmationRevision &+= 1
    }

    func ignore(_ face: ReviewFace) {
        flushPendingScanFaces()
        guard detach(face) else { return }
        confirmed[face.id] = nil
        references[face.id] = nil
        ignored.insert(face.id)
        saveReview(of: face)
    }

    struct UnassignRecord: Identifiable, Sendable {
        let id = UUID()
        let person: String
        let faces: [ReviewFace]
        let markedIgnored: Bool
        let previousRejected: [UUID: Set<UUID>]?
    }

    /// Returns every confirmed `(photo, face)` pair currently assigned to `person`,
    /// preserving the order of `photos`.
    func confirmedFaces(for person: String, in photos: [PhotoSet]) -> [(photo: PhotoSet, face: ReviewFace)] {
        var result: [(photo: PhotoSet, face: ReviewFace)] = []
        for photo in photos {
            guard let detected = faces[photo.id] else { continue }
            for face in detected where confirmed[face.id] == person {
                result.append((photo, face))
            }
        }
        return result
    }

    /// Removes a single misclassified face from its assigned person's confirmed
    /// faces and embeddings (never touching XMP sidecars), recording pairwise
    /// rejections against remaining references of that person so it isn't
    /// immediately re-suggested to them.
    @discardableResult
    func unassign(_ face: ReviewFace, rejectingPerson: Bool = true) -> UnassignRecord? {
        guard let person = confirmed[face.id] else { return nil }
        return unassignFaces([face.id], from: person, ignoring: false, rejectingPerson: rejectingPerson)
    }

    /// Batched removal of one or more misclassified faces from `person`'s
    /// confirmed faces and embeddings (1 disk write, 0 XMP sidecar changes).
    @discardableResult
    func unassignFaces(
        _ ids: Set<UUID>,
        from person: String,
        ignoring: Bool = false,
        rejectingPerson: Bool = true
    ) -> UnassignRecord? {
        flushPendingScanFaces()
        guard !ids.isEmpty else { return nil }
        var targetFaces: [ReviewFace] = []
        targetFaces.reserveCapacity(ids.count)
        for id in ids where confirmed[id] == person {
            guard let photoID = faceToPhotoID[id],
                  let face = faces[photoID]?.first(where: { $0.id == id }) else { continue }
            targetFaces.append(face)
        }
        guard !targetFaces.isEmpty else { return nil }

        let targetIDs = Set(targetFaces.map(\.id))
        let previousRejected = roster.rejected

        var nextConfirmed = confirmed
        var nextReferences = references
        var nextIgnored = ignored
        for face in targetFaces {
            nextConfirmed[face.id] = nil
            nextReferences[face.id] = nil
            if ignoring {
                nextIgnored.insert(face.id)
            } else {
                nextIgnored.remove(face.id)
            }
        }

        if rejectingPerson {
            let remainingRefIDs = nextReferences.compactMap { id, ref in
                ref.name == person ? id : nil
            }
            if !remainingRefIDs.isEmpty {
                var rejected = roster.rejected ?? [:]
                for faceID in targetIDs {
                    rejected[faceID, default: []].formUnion(remainingRefIDs)
                }
                roster.rejected = rejected
                _ = saveGroups()
            }
        }

        confirmed = nextConfirmed
        references = nextReferences
        ignored = nextIgnored
        saveReviews(of: targetFaces)

        return UnassignRecord(
            person: person,
            faces: targetFaces,
            markedIgnored: ignoring,
            previousRejected: previousRejected
        )
    }

    /// Reverts a previous `unassign` / `unassignFaces` operation in a single
    /// batched persistence pass, restoring confirmed names and embeddings.
    func undoUnassign(_ record: UnassignRecord) {
        guard !record.faces.isEmpty else { return }
        var nextConfirmed = confirmed
        var nextReferences = references
        var nextIgnored = ignored

        for face in record.faces {
            nextConfirmed[face.id] = record.person
            nextReferences[face.id] = FaceReference(name: record.person, embedding: face.embedding)
            if record.markedIgnored {
                nextIgnored.remove(face.id)
            }
        }

        if roster.rejected != record.previousRejected {
            roster.rejected = record.previousRejected
            _ = saveGroups()
        }

        confirmed = nextConfirmed
        references = nextReferences
        ignored = nextIgnored
        saveReviews(of: record.faces)
    }

    func confirm(_ name: String, for face: ReviewFace) {
        flushPendingScanFaces()
        guard detach(face) else { return }
        setName(name, for: face)
    }

    var confirmedPersonNames: [String] {
        if let cached = cachedConfirmedPersonNames { return cached }
        let computed = Set(confirmed.values).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        cachedConfirmedPersonNames = computed
        return computed
    }

    func renameDestination(from oldName: String, to input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        // Allow a case-only correction to the source. An exact target always wins.
        guard !trimmed.isEmpty, trimmed.caseInsensitiveCompare(oldName) != .orderedSame else { return trimmed }
        let matches = Set(confirmed.values.filter { $0.caseInsensitiveCompare(trimmed) == .orderedSame })
        return matches.count == 1 ? matches.first ?? trimmed : trimmed
    }

    func confirmedFaceCount(for person: String, including other: String? = nil) -> (faces: Int, photos: Int) {
        var faceCount = 0
        var photoCount = 0
        for detected in faces.values {
            let matches = detected.reduce(into: 0) { count, face in
                if let name = confirmed[face.id], name == person || name == other { count += 1 }
            }
            if matches > 0 {
                faceCount += matches
                photoCount += 1
            }
        }
        return (faces: faceCount, photos: photoCount)
    }

    @discardableResult
    func renamePerson(from oldName: String, to newName: String) -> Int {
        flushPendingScanFaces()
        let trimmed = renameDestination(from: oldName, to: newName)
        guard !trimmed.isEmpty, trimmed != oldName else { return 0 }

        var renamedCount = 0
        var indexDirty = false
        var pendingWrites: [(file: URL, review: PhotoReview)] = []
        var nextConfirmed = confirmed
        var nextReferences = references

        for (photoID, detected) in faces {
            let matching = detected.filter { confirmed[$0.id] == oldName }
            guard !matching.isEmpty else { continue }

            if let file = records[photoID] {
                var updatedRecord = record(for: photoID, faces: detected)
                for face in matching {
                    updatedRecord.confirmed[face.id] = trimmed
                }
                pendingWrites.append((file: file, review: updatedRecord))
                if let source = sources[photoID], index[source] != file.lastPathComponent {
                    index[source] = file.lastPathComponent
                    indexDirty = true
                }
            }

            for face in matching {
                nextConfirmed[face.id] = trimmed
                nextReferences[face.id] = FaceReference(name: trimmed, embedding: face.embedding)
            }
            renamedCount += matching.count
        }

        if renamedCount > 0 {
            confirmed = nextConfirmed
            references = nextReferences
            edits.removeAll()
            if photoFilter == .person(oldName), confirmedFaceCount(for: oldName).faces == 0 {
                photoFilter = .person(trimmed)
            }
        }

        if !pendingWrites.isEmpty || (indexDirty && indexURL != nil) {
            let indexSnapshot = indexDirty ? index : nil
            let targetIndexURL = indexDirty ? indexURL : nil
            Self.ioQueue.async { [weak self] in
                var writeFailures = 0
                var lastError: Error?
                for item in pendingWrites {
                    do {
                        try item.review.write(to: item.file)
                    } catch {
                        writeFailures += 1
                        lastError = error
                        AppLogger.vision.error("Failed to persist person rename: \(error.localizedDescription)")
                    }
                }
                if let indexSnapshot, let targetIndexURL {
                    do {
                        try JSONEncoder().encode(indexSnapshot).write(to: targetIndexURL, options: .atomic)
                    } catch {
                        lastError = error
                        AppLogger.vision.error("Failed to update People index after rename: \(error.localizedDescription)")
                    }
                }
                if writeFailures > 0 || lastError != nil {
                    let message: String
                    if writeFailures > 0 {
                        let photoWord = writeFailures == 1 ? "photo" : "photos"
                        message = "Couldn’t update \(writeFailures) \(photoWord). " + (lastError?.localizedDescription ?? "")
                    } else {
                        message = "Couldn’t update People index. " + (lastError?.localizedDescription ?? "")
                    }
                    Task { @MainActor [weak self] in
                        self?.message = message
                    }
                }
            }
        }

        return renamedCount
    }

    private func setName(_ name: String, for face: ReviewFace) {
        setNames(name, for: [face])
    }

    private func setNames(_ name: String, for targetFaces: [ReviewFace]) {
        guard !targetFaces.isEmpty else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var nextIgnored = ignored
        var nextConfirmed = confirmed
        var nextReferences = references
        for face in targetFaces {
            nextIgnored.remove(face.id)
            nextConfirmed[face.id] = trimmed.isEmpty ? nil : trimmed
            nextReferences[face.id] = trimmed.isEmpty ? nil : FaceReference(name: trimmed, embedding: face.embedding)
        }
        ignored = nextIgnored
        confirmed = nextConfirmed
        references = nextReferences
        saveReviews(of: targetFaces)
    }

    func noFacesMessage(for id: UUID, paused: Bool) -> String {
        if completedPasses[id]?.count == 2 { return "No faces detected." }
        return paused ? "Face analysis paused." : "No faces found yet."
    }

    private func record(for id: UUID, faces detected: [ReviewFace]) -> PhotoReview {
        var record = PhotoReview(faces: detected, completed: completedPasses[id])
        for face in detected {
            record.confirmed[face.id] = confirmed[face.id]
            if ignored.contains(face.id) { record.ignored.insert(face.id) }
        }
        return record
    }

    private func saveReview(of face: ReviewFace) {
        saveReviews(of: [face])
    }

    private func saveReviews(of targetFaces: [ReviewFace]) {
        flushPendingScanFaces()
        guard !targetFaces.isEmpty else { return }
        let clearedIDs = Set(targetFaces.compactMap { confirmed[$0.id] == nil ? $0.id : nil })
        if !clearedIDs.isEmpty {
            var groupsDirty = false
            for group in groups.keys {
                if let members = roster.members[group], !members.isDisjoint(with: clearedIDs) {
                    roster.members[group]?.subtract(clearedIDs)
                    groupsDirty = true
                }
            }
            if groupsDirty { saveGroups() }
        }
        var affectedPhotoIDs = Set<UUID>()
        for face in targetFaces {
            if let photoID = faceToPhotoID[face.id] {
                affectedPhotoIDs.insert(photoID)
            }
        }
        guard !affectedPhotoIDs.isEmpty else { return }
        var indexDirty = false
        var pendingWrites: [(file: URL, review: PhotoReview)] = []
        pendingWrites.reserveCapacity(affectedPhotoIDs.count)
        for photoID in affectedPhotoIDs {
            guard let file = records[photoID], let detected = faces[photoID] else { continue }
            let updatedRecord = record(for: photoID, faces: detected)
            pendingWrites.append((file: file, review: updatedRecord))
            if let source = sources[photoID] {
                let expected = updatedRecord.confirmed.isEmpty ? nil : file.lastPathComponent
                if index[source] != expected {
                    index[source] = expected
                    indexDirty = true
                }
            }
        }
        guard !pendingWrites.isEmpty || (indexDirty && indexURL != nil) else { return }
        let indexSnapshot = indexDirty ? index : nil
        let targetIndexURL = indexDirty ? indexURL : nil
        Self.ioQueue.async { [weak self] in
            var lastError: Error?
            for item in pendingWrites {
                do {
                    try item.review.write(to: item.file)
                } catch {
                    lastError = error
                }
            }
            if let indexSnapshot, let targetIndexURL {
                do {
                    try JSONEncoder().encode(indexSnapshot).write(to: targetIndexURL, options: .atomic)
                } catch {
                    lastError = error
                }
            }
            if let lastError {
                let text = "Couldn’t save face review. " + lastError.localizedDescription
                Task { @MainActor [weak self] in
                    self?.message = text
                }
            }
        }
    }

    func suggestion(for face: ReviewFace) -> (name: String, score: Float)? {
        guard confirmed[face.id] == nil, !ignored.contains(face.id) else { return nil }
        if suggestionCache.revision != suggestionCacheRevision {
            suggestionCache = (suggestionCacheRevision, [:])
        }
        if let cached = suggestionCache.entries[face.id] {
            return cached
        }
        let computed: (name: String, score: Float)?
        if let match = bestMatch(for: face),
           !roster.rejects(match.name, for: face.id, references: references) {
            computed = match
        } else {
            computed = nil
        }
        suggestionCache.entries[face.id] = computed
        return computed
    }

    private func bestMatchBuckets() -> [BestMatchBucketKey: BestMatchBucket] {
        if let cache = bestMatchMatrixCache, cache.revision == suggestionCacheRevision {
            return cache.buckets
        }
        let activeMembers: Set<UUID> = (scope == .global || activeGroups.isEmpty)
            ? []
            : Set(activeGroups.flatMap { roster.members[$0] ?? [] })

        // Reference-type builder prevents Swift value-type CoW from cloning the
        // entire 43 MB matrix on every single iteration (which was O(N²) = 450 GB!).
        final class BucketBuilder {
            var matrix: [Float] = []
            var names: [String] = []
            var isMember: [Bool] = []
            var count: Int = 0
            init(capacity: Int, dim: Int) {
                matrix.reserveCapacity(capacity * dim)
                names.reserveCapacity(capacity)
                isMember.reserveCapacity(capacity)
            }
        }

        var raw: [BestMatchBucketKey: BucketBuilder] = [:]
        for (id, reference) in references {
            let included = scope != .global && activeMembers.contains(id)
            if scope == .groupOnly && !included { continue }
            let dim = reference.embedding.values.count
            guard dim > 0 else { continue }
            let key = BestMatchBucketKey(selection: reference.embedding.selection, dim: dim)
            let builder: BucketBuilder
            if let existing = raw[key] {
                builder = existing
            } else {
                builder = BucketBuilder(capacity: references.count, dim: dim)
                raw[key] = builder
            }
            builder.matrix.append(contentsOf: reference.embedding.values)
            builder.names.append(reference.name)
            builder.isMember.append(included)
            builder.count += 1
        }
        let buckets = raw.mapValues { b in
            BestMatchBucket(count: b.count, dim: b.count > 0 ? b.matrix.count / b.count : 0, matrix: b.matrix, names: b.names, isMember: b.isMember)
        }
        bestMatchMatrixCache = BestMatchMatrixCache(revision: suggestionCacheRevision, buckets: buckets)
        return buckets
    }

    private func bestMatch(for face: ReviewFace) -> (name: String, score: Float)? {
        let dim = face.embedding.values.count
        guard dim > 0 else { return nil }
        let key = BestMatchBucketKey(selection: face.embedding.selection, dim: dim)
        guard let bucket = bestMatchBuckets()[key], bucket.count > 0 else { return nil }

        if bestMatchScratchScores.count < bucket.count {
            bestMatchScratchScores = [Float](repeating: 0, count: max(bucket.count, 64))
        }
        face.embedding.values.withUnsafeBufferPointer { xBuf in
            bucket.matrix.withUnsafeBufferPointer { mBuf in
                bestMatchScratchScores.withUnsafeMutableBufferPointer { sBuf in
                    cblas_sgemv(
                        CblasRowMajor,
                        CblasNoTrans,
                        Int32(bucket.count),
                        Int32(bucket.dim),
                        1.0,
                        mBuf.baseAddress,
                        Int32(bucket.dim),
                        xBuf.baseAddress,
                        1,
                        0.0,
                        sBuf.baseAddress,
                        1
                    )
                }
            }
        }

        var member: (name: String, score: Float)?
        var outsider: (name: String, score: Float)?
        for r in 0..<bucket.count {
            let score = bestMatchScratchScores[r]
            guard score > 0 else { continue }
            if bucket.isMember[r] {
                if score > (member?.score ?? 0) { member = (bucket.names[r], score) }
            } else if score > (outsider?.score ?? 0) {
                outsider = (bucket.names[r], score)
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
        pass = nil
        passRemaining = 0
        passTotal = 0
        completedPasses.removeAll()
        timing = FaceScanTiming()
        edits.removeAll()
        let ids = Set(photos.map(\.id))
        if model != selection || folder != directory {
            person = nil
            model = selection
            folder = directory
        }
        pendingScanFaces.removeAll()
        faces.removeAll()
        faceToPhotoID.removeAll()
        records.removeAll()
        sources.removeAll()
        index.removeAll()
        indexURL = nil
        confirmed.removeAll()
        references.removeAll()
        ignored.removeAll()
        if let inspected = inspectedPhotoID, !ids.contains(inspected) { inspectedPhotoID = nil }
        if let currentFocused = focused, !ids.contains(currentFocused) { focused = nil }
        failures.removeAll()
        message = groupError
        running = !paused
        defer {
            flushPendingScanFaces()
            if token == generation {
                pass = nil
                passRemaining = 0
                passTotal = 0
                running = false
            }
        }
        guard !photos.isEmpty else { return }
        AppLogger.vision.info("People scan started: \(photos.count) photos, paused=\(paused), model=\(selection.indexKey)")
        do {
            let worker = PeopleScanner()
            // Restore every available reference before doing expensive inference on new photos.
            if let store {
                let identity = try await worker.modelIdentity(selection, directory: directory)
                let key = peopleKey(selection.indexKey, identity)
                let catalog = store.appendingPathComponent("references-" + key + ".json")
                let legacyKey = peopleKey(selection.indexKey, directory.standardizedFileURL.path)
                let legacy = store.appendingPathComponent("references-" + legacyKey + ".json")
                try await worker.restoreLegacyFile(from: legacy, to: catalog, key: legacyKey, identity: identity)
                let previous = try await worker.readIndex(catalog)
                guard !Task.isCancelled, token == generation else { return }
                indexURL = catalog
                index = previous
                var current = Set<String>()
                var batchInput: [(id: UUID, url: URL)] = []
                for photo in photos {
                    guard let url = photo.preferredPreviewURL else { continue }
                    let source = peopleKey(url.standardizedFileURL.path)
                    current.insert(source)
                    sources[photo.id] = source
                    batchInput.append((id: photo.id, url: url))
                }
                let restored = try await worker.restoreAll(batchInput, in: store, selection: selection, directory: directory)
                guard !Task.isCancelled, token == generation else { return }
                AppLogger.vision.info("People scan restored \(restored.saved.count)/\(batchInput.count) photos (\(restored.failures.count) failures)")
                // Batch-apply restored dictionaries into local copies first so
                // `@Published` properties fire once instead of O(N * F) times.
                var nextFailures = failures
                for (id, failure) in restored.failures {
                    nextFailures[id] = failure
                    AppLogger.vision.warning("People restore failed for \(id): \(failure)")
                }
                var nextFaces = faces
                var nextConfirmed = confirmed
                var nextReferences = references
                var nextIgnored = ignored
                for (id, file) in restored.records {
                    records[id] = file
                    let saved = restored.saved[id]
                    if let source = sources[id] {
                        index[source] = saved?.confirmed.isEmpty == false ? file.lastPathComponent : nil
                    }
                    guard let saved else { continue }
                    completedPasses[id] = saved.completed ?? [.yuNet]
                    nextFaces[id] = saved.faces
                    for face in saved.faces {
                        if let name = saved.confirmed[face.id] {
                            nextConfirmed[face.id] = name
                            nextReferences[face.id] = FaceReference(name: name, embedding: face.embedding)
                        } else if saved.ignored.contains(face.id) {
                            nextIgnored.insert(face.id)
                        }
                    }
                }
                if !restored.failures.isEmpty { failures = nextFailures }
                faces = nextFaces
                rebuildFaceToPhotoIndex()
                confirmed = nextConfirmed
                references = nextReferences
                ignored = nextIgnored
                confirmationRevision &+= 1
                if let currentFocused = focused {
                    if currentFocused != inspectedPhotoID && !hasDetectedFaces(for: currentFocused) {
                        focused = autoFocusCandidate(in: photos)
                    }
                } else {
                    focused = autoFocusCandidate(in: photos)
                }
                // Older libraries get indexed when opened. Only confirmed photos need to be read across shoots.
                if previous != index {
                    try await worker.writeIndex(index, to: catalog)
                }
                let others = index.filter { !current.contains($0.key) }.map(\.value)
                let external = try await worker.references(others, in: store, selection: selection)
                guard !Task.isCancelled, token == generation else { return }
                references.merge(external.matches) { local, _ in local }
                let imported = importedFile(in: store, model: selection)
                if FileManager.default.fileExists(atPath: imported.path) {
                    do {
                        let matches = try await worker.readImportedReferences(from: imported, selection: selection)
                        let localKeys = Set(faceToPhotoID.keys)
                        let filtered = matches.filter { !localKeys.contains($0.key) }
                        references.merge(filtered) { local, _ in local }
                    } catch {
                        message = "Couldn’t load imported faces. " + error.localizedDescription
                        AppLogger.vision.warning("Failed to load imported faces: \(error.localizedDescription)")
                    }
                }
                if external.failures > 0 {
                    message = "Couldn’t read \(external.failures) saved photos from other folders."
                    AppLogger.vision.warning("Failed to read \(external.failures) saved photos from other folders.")
                }
            }
            let readable = photos.filter { failures[$0.id] == nil }
            guard !paused, readable.contains(where: { completedPasses[$0.id]?.count != 2 }) else { return }
            do {
                try await worker.load(selection, directory: directory)
            } catch {
                if !(error is CancellationError), !Task.isCancelled, token == generation {
                    message = error.localizedDescription
                    AppLogger.vision.error("People model load failed (\(selection.indexKey)): \(error.localizedDescription)")
                }
                return
            }
            guard !Task.isCancelled, token == generation else { return }
            for stage in [FacePass.vision, .yuNet] {
                guard !Task.isCancelled, token == generation else { return }
                let pending = readable.filter { completedPasses[$0.id]?.contains(stage) != true }
                guard !pending.isEmpty else { continue }
                timing = FaceScanTiming()
                passTotal = pending.count
                passRemaining = pending.count
                pass = stage
                var passFailures = 0
                var lastFlushTime = ContinuousClock.now
                AppLogger.vision.info("People pass \(stage.rawValue) started: \(pending.count) pending photos")
                for photo in pending {
                    guard !Task.isCancelled, token == generation else { return }
                    while ScrollStateObserver.shared.isScrolling || ThumbnailService.shared.activeDecodeCount > 0 {
                        guard !Task.isCancelled, token == generation else { return }
                        try? await Task.sleep(for: .milliseconds(80))
                    }
                    guard !Task.isCancelled, token == generation else { return }
                    do {
                        let start = SuspendingClock.now
                        let result = try await worker.analyze(photo.preferredPreviewURL, pass: stage)
                        guard !Task.isCancelled, token == generation else { return }
                        let existing = pendingScanFaces[photo.id] ?? faces[photo.id] ?? []
                        let merged = ReviewFace.merging(result, into: existing)
                        completedPasses[photo.id, default: []].insert(stage)
                        // Snapshot after inference and persist off `@MainActor`.
                        if let file = records[photo.id] {
                            let snapshot = record(for: photo.id, faces: merged)
                            do { try await worker.writeReview(snapshot, to: file) }
                            catch {
                                message = "Couldn’t save face analysis. " + error.localizedDescription
                                AppLogger.vision.error("Failed to save face analysis for \(photo.baseName): \(error.localizedDescription)")
                            }
                        }
                        timing.record(start.duration(to: .now))
                        passRemaining -= 1
                        pendingScanFaces[photo.id] = merged
                        let now = ContinuousClock.now
                        if pendingScanFaces.count >= 20 || (now - lastFlushTime) >= .milliseconds(250) {
                            flushPendingScanFaces()
                            lastFlushTime = now
                        }
                        if focused == nil, case .person = photoFilter {
                            // PeopleWorkspace focuses the first photo with a confirmed face for this person.
                        } else if focused == nil && !merged.isEmpty && matches(photoFilter, photoID: photo.id, groups: [:]) {
                            flushPendingScanFaces()
                            lastFlushTime = now
                            focused = photo.id
                        }
                    } catch {
                        guard !Task.isCancelled, token == generation else { return }
                        passRemaining -= 1
                        passFailures += 1
                        failures[photo.id] = "\(stage.rawValue) failed. " + error.localizedDescription
                        AppLogger.vision.error("People \(stage.rawValue) failed for \(photo.baseName): \(error.localizedDescription)")
                    }
                }
                flushPendingScanFaces()
                AppLogger.vision.info("People pass \(stage.rawValue) completed: \(pending.count - passFailures) succeeded, \(passFailures) failed")
            }
        } catch {
            if token == generation, !Task.isCancelled, !(error is CancellationError) {
                message = error.localizedDescription
                AppLogger.vision.error("People scan failed: \(error.localizedDescription)")
            }
        }
    }
}

struct PhotoReview: Codable, Sendable {
    let faces: [ReviewFace]
    var confirmed: [UUID: String] = [:]
    var ignored: Set<UUID> = []
    var completed: Set<FacePass>?

    func write(to file: URL) throws {
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(self).write(to: file, options: .atomic)
    }
}

actor PeopleScanner {
    struct BatchRestoreResult: Sendable {
        var records: [UUID: URL] = [:]
        var saved: [UUID: PhotoReview] = [:]
        var failures: [UUID: String] = [:]
    }

    // Vision waits synchronously for its own work. Keep those waits off Swift's cooperative pool.
    private static let queue = DispatchSerialQueue(label: "DuckSort.PeopleScanner", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { Self.queue.asUnownedSerialExecutor() }

    private var pipeline: FacePipeline?
    private struct IdentityCacheKey: Hashable {
        let directoryPath: String
        let selection: FaceModelSelection
        let filesSignature: String
    }
    private static let identityLock = NSLock()
    nonisolated(unsafe) private static var sharedIdentities: [IdentityCacheKey: String] = [:]

    nonisolated private static func fileSignature(of path: String) -> String {
        var info = stat()
        guard stat(path, &info) == 0 else { return "missing" }
        return "\(info.st_dev):\(info.st_ino):\(info.st_size):"
            + "\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec):"
            + "\(info.st_ctimespec.tv_sec).\(info.st_ctimespec.tv_nsec)"
    }

    nonisolated private static func bundleSignature(of modelURL: URL) -> String {
        let fm = FileManager.default
        let rootSig = fileSignature(of: modelURL.path)
        guard let enumerator = fm.enumerator(
            at: modelURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return rootSig
        }
        var parts: [String] = [rootSig]
        let baseLen = modelURL.path.count
        for case let item as URL in enumerator {
            let rel = String(item.path.dropFirst(baseLen))
            parts.append("\(rel)=\(fileSignature(of: item.path))")
        }
        parts.sort()
        return parts.joined(separator: "|")
    }

    func modelIdentity(_ selection: FaceModelSelection, directory: URL) throws -> String {
        let dirPath = directory.standardizedFileURL.path
        let activePath = directory.appendingPathComponent("active.json").path
        let files = PeopleModelStore.files(in: directory, selection: selection)
        let signatureParts = [
            "dir=\(Self.fileSignature(of: dirPath))",
            "active=\(Self.fileSignature(of: activePath))"
        ] + files.sorted { $0.key < $1.key }.map { name, file in
            "\(name)=\(Self.bundleSignature(of: file))"
        }
        let cacheKey = IdentityCacheKey(
            directoryPath: dirPath,
            selection: selection,
            filesSignature: signatureParts.joined(separator: ";")
        )
        if let cached = Self.identityLock.withLock({ Self.sharedIdentities[cacheKey] }) {
            return cached
        }
        let identity: String
        let managed = FileManager.default.fileExists(atPath: activePath)
        if managed || files.values.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) {
            let hashes = try files.sorted { $0.key < $1.key }.map { _, file in
                let hash = try PeopleModelStore.identity(file)
                if managed && file.deletingLastPathComponent().lastPathComponent != hash {
                    throw PeopleModelStore.Failure.invalid
                }
                return hash
            }
            identity = hashes.joined(separator: "-")
        } else {
            identity = dirPath
        }
        Self.identityLock.withLock {
            Self.sharedIdentities[cacheKey] = identity
        }
        return identity
    }

    func writeReview(_ review: PhotoReview, to file: URL) throws {
        try review.write(to: file)
    }

    func writeIndex(_ index: [String: String], to file: URL) throws {
        try JSONEncoder().encode(index).write(to: file, options: .atomic)
    }

    func readImportedReferences(from file: URL, selection: FaceModelSelection) throws -> [UUID: FaceReference] {
        let examples = try FaceExamples.read(file)
        return try examples.references(for: selection)
    }

    nonisolated static func restoreLegacyFileSync(from legacy: URL, to current: URL, key: String, identity: String) throws {
        let fm = FileManager.default
        guard legacy != current, !fm.fileExists(atPath: current.path), fm.fileExists(atPath: legacy.path) else { return }
        let binding = legacy.deletingLastPathComponent().appendingPathComponent("legacy-" + key + ".txt")
        if !fm.fileExists(atPath: binding.path) {
            try Data(identity.utf8).write(to: binding, options: .withoutOverwriting)
        }
        guard try Data(contentsOf: binding) == Data(identity.utf8) else { return }
        try fm.copyItem(at: legacy, to: current)
    }

    func restoreLegacyFile(from legacy: URL, to current: URL, key: String, identity: String) throws {
        try Self.restoreLegacyFileSync(from: legacy, to: current, key: key, identity: identity)
    }

    func restoreAll(
        _ photos: [(id: UUID, url: URL)],
        in store: URL,
        selection: FaceModelSelection,
        directory: URL
    ) async throws -> BatchRestoreResult {
        await PeopleReview.flushPendingWrites()
        guard !photos.isEmpty else { return BatchRestoreResult() }
        let identity = try modelIdentity(selection, directory: directory)
        let dirPath = directory.standardizedFileURL.path
        let legacyKey = peopleKey(selection.indexKey, dirPath)
        let maxConcurrency = min(8, max(2, ProcessInfo.processInfo.activeProcessorCount))

        return try await withThrowingTaskGroup(of: (UUID, Result<(URL, PhotoReview?), Error>).self) { group in
            var result = BatchRestoreResult()
            var nextIndex = 0
            var inFlight = 0

            func enqueueNext() {
                guard nextIndex < photos.count else { return }
                let photo = photos[nextIndex]
                nextIndex += 1
                inFlight += 1
                group.addTask {
                    do {
                        let pair = try Self.lookupWithIdentity(
                            photo.url,
                            in: store,
                            selection: selection,
                            directoryPath: dirPath,
                            identity: identity,
                            legacyKey: legacyKey
                        )
                        return (photo.id, .success(pair))
                    } catch {
                        return (photo.id, .failure(error))
                    }
                }
            }

            for _ in 0..<min(maxConcurrency, photos.count) {
                enqueueNext()
            }

            while inFlight > 0 {
                try Task.checkCancellation()
                guard let (id, outcome) = try await group.next() else { break }
                inFlight -= 1
                switch outcome {
                case .success(let (file, saved)):
                    result.records[id] = file
                    if let saved { result.saved[id] = saved }
                case .failure(let error):
                    result.failures[id] = "Couldn’t restore face analysis. " + error.localizedDescription
                }
                enqueueNext()
            }
            return result
        }
    }

    func readIndex(_ file: URL) async throws -> [String: String] {
        await PeopleReview.flushPendingWrites()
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

    nonisolated private static func lookupWithIdentity(
        _ image: URL,
        in store: URL,
        selection: FaceModelSelection,
        directoryPath: String,
        identity: String,
        legacyKey: String
    ) throws -> (URL, PhotoReview?) {
        // A retained URL may still cache resource values from before the image was replaced.
        let info = try FileManager.default.attributesOfItem(atPath: image.path)
        guard let date = info[.modificationDate] as? Date, let size = info[.size] as? NSNumber else {
            throw FaceModelError.unreadable
        }
        // PhotoSet IDs can change across imports. Sidecar edits must leave this key unchanged.
        func record(_ idValue: String) -> URL {
            let digest = peopleKey(image.standardizedFileURL.path, size.stringValue, String(date.timeIntervalSinceReferenceDate),
                                   idValue, selection.indexKey)
            return store.appendingPathComponent(digest + ".plist")
        }
        let file = record(identity)
        try restoreLegacyFileSync(from: record(directoryPath), to: file, key: legacyKey, identity: identity)
        guard FileManager.default.fileExists(atPath: file.path) else { return (file, nil) }
        let saved = try PropertyListDecoder().decode(PhotoReview.self, from: Data(contentsOf: file))
        guard saved.faces.allSatisfy({ $0.embedding.selection == selection }) else { throw FaceModelError.incompatible }
        return (file, saved)
    }

    func lookup(_ image: URL, in store: URL, selection: FaceModelSelection, directory: URL) throws -> (URL, PhotoReview?) {
        let identity = try modelIdentity(selection, directory: directory)
        let dirPath = directory.standardizedFileURL.path
        return try Self.lookupWithIdentity(
            image,
            in: store,
            selection: selection,
            directoryPath: dirPath,
            identity: identity,
            legacyKey: peopleKey(selection.indexKey, dirPath)
        )
    }

    func load(_ selection: FaceModelSelection, directory: URL) throws {
        pipeline = try FacePipeline(selection: selection, directory: directory)
    }

    func analyze(_ url: URL?, pass: FacePass) throws -> [ReviewFace] {
        guard let pipeline, let url else { throw FaceModelError.unreadable }
        return try autoreleasepool {
            switch pass {
            case .vision: try pipeline.visionFaces(at: url).compactMap(\.face)
            case .yuNet: try pipeline.reviewFaces(at: url)
            }
        }
    }
}
