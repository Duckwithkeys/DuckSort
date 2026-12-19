import Testing
import Foundation
import AppKit
@testable import DuckSort

@MainActor
struct PeopleWorkspaceTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_BEFORE_VISION"] != nil))
    func combinedScanRetainsPriorReview() throws {
        let env = ProcessInfo.processInfo.environment
        let before = URL(fileURLWithPath: try #require(env["DUCKSORT_BEFORE_VISION"]))
        let after = URL(fileURLWithPath: try #require(env["DUCKSORT_REVIEW_RECORDS"]))
        let files = try FileManager.default.contentsOfDirectory(at: before, includingPropertiesForKeys: nil)
        let decoder = PropertyListDecoder()
        var photos = 0, original = 0, added = 0, gained = 0, confirmed = 0, ignored = 0
        for file in files where file.pathExtension == "plist" {
            let old = try decoder.decode(PhotoReview.self, from: Data(contentsOf: file))
            let current = try decoder.decode(PhotoReview.self, from: Data(contentsOf: after.appendingPathComponent(file.lastPathComponent)))
            try #require(current.completed == [.vision, .yuNet])
            try #require(current.faces.count >= old.faces.count)
            for (a, b) in zip(old.faces, current.faces) {
                try #require(a.id == b.id && a.box == b.box && a.embedding.values == b.embedding.values)
            }
            let decisionsMatch = old.confirmed == current.confirmed && old.ignored == current.ignored
            try #require(decisionsMatch)
            let new = Array(current.faces.dropFirst(old.faces.count))
            let unique = ReviewFace.merging(new, into: old.faces)
            try #require(unique.count == current.faces.count)
            photos += 1
            original += old.faces.count
            added += new.count
            if old.faces.isEmpty && !new.isEmpty { gained += 1 }
            confirmed += current.confirmed.count
            ignored += current.ignored.count
        }
        try #require(photos > 0)
        print("Combined photos=\(photos) original=\(original) added=\(added) gained=\(gained) confirmed=\(confirmed) ignored=\(ignored)")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"] != nil))
    func eachDetectorResumesOnceAndPreservesExistingDecisions() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixtures = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"]))
        let models = fixtures.appendingPathComponent("PeopleModels")
        let url = fixtures.appendingPathComponent("pair.png")
        let photo = PhotoSet(baseName: "pair", mediaFiles: [url], editPath: nil)
        let pipeline = try FacePipeline(selection: .init(), directory: models)
        let scanner = PeopleScanner()
        let (file, _) = try await scanner.lookup(url, in: root, selection: .init(), directory: models)
        let old = try pipeline.reviewFaces(at: url)
        try #require(old.count == 2)
        try PhotoReview(faces: old, confirmed: [old[0].id: "Alex"], ignored: [old[1].id]).write(to: file)
        let review = PeopleReview(store: root)
        await review.scan([photo], selection: .init(), directory: models, paused: true)
        #expect(review.completedPasses[photo.id] == [.yuNet])
        #expect(review.noFacesMessage(for: photo.id, paused: true) == "Face analysis paused.")
        await review.scan([photo], selection: .init(), directory: models)
        #expect(review.completedPasses[photo.id] == [.vision, .yuNet])
        #expect(review.faces[photo.id]?.map(\.id) == old.map(\.id))
        #expect(review.confirmed == [old[0].id: "Alex"])
        #expect(review.ignored == [old[1].id])

        let first = try #require(pipeline.visionFaces(at: url).compactMap(\.face).first)
        try PhotoReview(faces: [first], completed: [.vision]).write(to: file)
        await review.scan([photo], selection: .init(), directory: models, paused: true)
        review.confirm("Sam", for: first)
        let next = PeopleReview(store: root)
        await next.scan([photo], selection: .init(), directory: models)
        let ids = try #require(next.faces[photo.id]?.map(\.id))
        #expect(ids.count == 2 && ids.first == first.id)
        #expect(next.confirmed == [first.id: "Sam"])
        #expect(next.completedPasses[photo.id] == [.vision, .yuNet])
        let bytes = try Data(contentsOf: file)
        await next.scan([photo], selection: .init(), directory: models)
        #expect(next.faces[photo.id]?.map(\.id) == ids)
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func faceTransferRequiresACompleteZstandardFrame() throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("examples.json.zst")
        let row = FaceExamples.Example(id: UUID(), name: "Alex", values: [1] + Array(repeating: 0, count: 127))
        let pack = FaceExamples(format: 1, model: FaceModelSelection().indexKey, examples: [row])
        try pack.write(to: url)
        let bytes = try Data(contentsOf: url)
        #expect(bytes.prefix(4) == Data([0x28, 0xb5, 0x2f, 0xfd]))
        #expect(try FaceExamples.read(url).examples == [row])
        for invalid in [Data(), Data(bytes.dropLast()), try JSONEncoder().encode(pack), bytes + bytes] {
            try invalid.write(to: url)
            #expect(throws: FaceExamples.Problem.invalid) { try FaceExamples.read(url) }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"] != nil))
    func portableExamplesRecognizeNewPhotosWithoutTransferringReviews() async throws {
        let fixtures = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"]))
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let models = fixtures.appendingPathComponent("PeopleModels")
        let portrait = PhotoSet(baseName: "private", mediaFiles: [fixtures.appendingPathComponent("astronaut.png")], editPath: nil)
        let pair = PhotoSet(baseName: "other", mediaFiles: [fixtures.appendingPathComponent("pair.png")], editPath: nil)
        let source = PeopleReview(store: root.appendingPathComponent("source"))
        await source.scan([portrait, pair], selection: .init(), directory: models)
        let face = try #require(source.faces[portrait.id]?.first)
        source.confirm("Alex", for: face)
        source.ignore(try #require(source.faces[pair.id]?.first))
        let pack = try #require(source.exportExamples())
        #expect(pack.counts == ["Alex": 1])
        let file = root.appendingPathComponent("people.json.zst")
        try pack.write(to: file)
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(permissions[.posixPermissions] as? Int == 0o600)
        let data = try FaceExampleCompression.read(file)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == ["format", "model", "examples"])
        let rows = try #require(json["examples"] as? [[String: Any]])
        #expect(rows.count == 1)
        #expect(Set(try #require(rows.first).keys) == ["id", "name", "values"])
        let imported = try FaceExamples.read(file)
        let destination = root.appendingPathComponent("destination")
        let recipient = PeopleReview(store: destination)
        await recipient.scan([pair], selection: .init(), directory: models)
        #expect(recipient.names(for: pair.id).isEmpty)
        #expect(try recipient.importExamples(imported) == 1)
        #expect(try recipient.importExamples(imported) == 0)
        let conflict = FaceExamples(format: 1, model: pack.model, examples: [
            .init(id: UUID(), name: "New", values: face.embedding.values),
            .init(id: face.id, name: "Different", values: face.embedding.values)
        ])
        #expect(throws: FaceExamples.Problem.conflict) { try recipient.importExamples(conflict) }
        #expect(recipient.names(for: pair.id) == ["Alex"])
        #expect(recipient.confirmed.isEmpty && recipient.ignored.isEmpty)
        #expect(recipient.exportExamples() == nil)
        let reopened = PeopleReview(store: destination)
        await reopened.scan([pair], selection: .init(), directory: models, paused: true)
        #expect(reopened.names(for: pair.id) == ["Alex"])
        reopened.setContext(.groupOnly, active: [])
        #expect(reopened.names(for: pair.id).isEmpty)
        await reopened.scan([], selection: .init(recognizer: .auraFace), directory: models)
        #expect(throws: FaceExamples.Problem.incompatible) { try reopened.importExamples(imported) }
        var bad = json
        bad["examples"] = [["id": UUID().uuidString, "name": "Alex", "values": [1.0]]]
        try FaceExampleCompression.compress(JSONSerialization.data(withJSONObject: bad)).write(to: file)
        #expect(throws: FaceExamples.Problem.invalid) { try FaceExamples.read(file) }
        bad = json
        bad["examples"] = rows + rows
        try FaceExampleCompression.compress(JSONSerialization.data(withJSONObject: bad)).write(to: file)
        #expect(throws: FaceExamples.Problem.invalid) { try FaceExamples.read(file) }
        bad = json
        bad["format"] = 2
        try FaceExampleCompression.compress(JSONSerialization.data(withJSONObject: bad)).write(to: file)
        #expect(throws: FaceExamples.Problem.invalid) { try FaceExamples.read(file) }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"] != nil))
    func confirmedTagsExcludePredictionsAndRecheckDecisionsBeforeWriting() async throws {
        let fixtures = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"]))
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try library(at: root)
        let photos = model.photoSets
        for photo in photos {
            try Data(contentsOf: fixtures.appendingPathComponent("astronaut.png")).write(to: try #require(photo.preferredPreviewURL))
        }
        let review = model.peopleReview
        await review.scan(photos, selection: .init(), directory: fixtures.appendingPathComponent("PeopleModels"))
        let first = try #require(review.faces[photos[0].id]?.first)
        let second = try #require(review.faces[photos[1].id]?.first)
        review.confirm("Alex", for: first)
        review.confirm("Sam", for: second)
        #expect(!model.proposedPeople(for: photos[2].id).isEmpty)
        let plan = model.confirmedTagPlan()
        #expect(plan == [photos[0].id: ["Alex"], photos[1].id: ["Sam"]])
        var preview = ConfirmedTagPreview(names: plan)
        preview.person = "Alex"
        #expect(preview.plan == [photos[0].id: ["Alex"]])
        review.confirm("Pat", for: second)
        let result = await model.applyConfirmedTags(plan, selected: Set(photos.map(\.id)))
        #expect(result.changed == [photos[0].id])
        #expect(result.failures[photos[1].id] != nil)
        #expect(model.confirmedTagPlan() == [photos[1].id: ["Pat"]])
        let xmp = XMPTaggingService()
        #expect(xmp.readSidecarData(from: photos[0]).tags == ["Alex"])
        #expect(xmp.readSidecarData(from: photos[1]).tags.isEmpty)
        #expect(xmp.readSidecarData(from: photos[2]).tags.isEmpty)
        model.undo()
        await model.waitForPendingEdits()
        #expect(xmp.readSidecarData(from: photos[0]).tags.isEmpty)
        #expect(review.confirmed[first.id] == "Alex")
        await model.tagStore.waitForSave()
    }

    @Test func confirmedExamplesConnectDifferentViewsWithoutChaining() throws {
        func face(_ values: [Float]) throws -> ReviewFace {
            ReviewFace(box: .zero, aspect: 1, embedding: try FaceEmbedding(selection: .init(), values: values))
        }
        let seed = try face([1, 0]), second = try face([0.99, 0.01])
        let left = try face([0.7, 0.71]), right = try face([0.7, -0.71])
        let weaker = try face([0.5, 0.866]), unrelated = try face([0, 1])
        let photos = [[left, weaker], [right], [unrelated]]
        let examples = [seed.id: FaceReference(name: "Seth", embedding: seed.embedding),
                        second.id: FaceReference(name: "Seth", embedding: second.embedding)]
        let matches = FaceClusters.named(photos, references: examples, roster: PeopleGroups(), occupied: [])
        #expect(matches["Seth"] == [left.id, right.id])
        #expect(FaceClusters.named(photos, references: [:], roster: PeopleGroups(), occupied: []).isEmpty)
        var roster = PeopleGroups()
        roster.rejected = [right.id: [left.id], left.id: [right.id]]
        #expect(FaceClusters.named(photos, references: examples, roster: roster, occupied: []).isEmpty)
        roster.rejected = nil
        #expect(FaceClusters.named(photos, references: examples, roster: roster, occupied: [["Seth"]]).isEmpty)
        roster.scope = .groupOnly
        #expect(FaceClusters.named(photos, references: examples, roster: roster, occupied: []).isEmpty)
        roster.active = ["Soccer"]
        roster.members = ["Soccer": [seed.id]]
        #expect(FaceClusters.named(photos, references: examples, roster: roster, occupied: [])["Seth"] == [left.id, right.id])
        #expect(FaceClusters.named([[weaker], [right]], references: examples, roster: roster, occupied: []).isEmpty)
        roster.members["Soccer"]?.insert(second.id)
        #expect(FaceClusters.named([[weaker], [right]], references: examples, roster: roster, occupied: [])["Seth"] == [weaker.id, right.id])
    }

    @Test func closeUpWheelUpdatesZoomWithinSliderLimits() throws {
        let view = FaceZoomView()
        var zoom = 2.4
        view.zoom = .init(get: { zoom }, set: { zoom = $0 })
        func scroll(_ delta: Int32, unit: CGScrollEventUnit = .line) throws {
            let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: unit,
                                             wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0))
            view.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
        }
        try scroll(1)
        #expect(zoom > 2.4 && zoom < 4)
        try scroll(100)
        #expect(zoom == 4)
        try scroll(-1, unit: .pixel)
        #expect(zoom < 4 && zoom > 3.9)
        try scroll(-100)
        #expect(zoom == 1)
    }

    @Test func scanTimingUsesRecentWorkAndWaitsForEnoughSamples() {
        var timing = FaceScanTiming()
        #expect(timing.status(remaining: 40) == nil)
        for _ in 0..<4 { timing.record(.seconds(8)) }
        #expect(timing.status(remaining: 36) == nil)
        timing.record(.seconds(8))
        #expect(timing.photosPerMinute == 7.5)
        #expect(timing.status(remaining: 1000) == "\(7.5.formatted()) photos/min · About 2 hr 14 min left")
        #expect(timing.status(remaining: 450) == "\(7.5.formatted()) photos/min · About 1 hr left")
        for _ in 0..<30 { timing.record(.milliseconds(1250)) }
        #expect(timing.photosPerMinute == 48)
        #expect(timing.status(remaining: 1392) == "48 photos/min · About 29 min left")
        #expect(timing.status(remaining: 1) == "48 photos/min · Under 1 min left")
        #expect(timing.status(remaining: 0) == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"] != nil))
    func batchReviewRestoresUnnamedPeopleAndUndoesNaming() async throws {
        let fixtures = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"]))
        let models = fixtures.appendingPathComponent("PeopleModels")
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let photos = try (1...3).map { i in
            let url = root.appendingPathComponent("\(i).png")
            try FileManager.default.copyItem(at: fixtures.appendingPathComponent("astronaut.png"), to: url)
            return PhotoSet(baseName: "\(i)", mediaFiles: [url], editPath: nil)
        }
        let review = PeopleReview(store: root)
        await review.scan(photos, selection: .init(), directory: models)
        let ids = try photos.map { try #require(review.faces[$0.id]?.first?.id) }
        let selected = Set(ids.prefix(2))
        let order = photos.map(\.id)
        review.confirm("Seth", for: try #require(review.faces[photos[0].id]?.first))
        let named = await review.faceSets(in: order)
        #expect(named.map(\.suggestedName) == ["Seth"])
        #expect(named.first?.ids == Array(ids.dropFirst()))
        #expect(review.confirmed == [ids[0]: "Seth"])
        review.confirm("", for: try #require(review.faces[photos[0].id]?.first))
        let suggestions = await review.faceSets(in: order)
        #expect(suggestions.map(\.ids) == [ids])
        #expect(suggestions.first?.person == nil)
        #expect(review.linkFaces(selected, name: "Sam") != nil)
        review.undoLink()
        #expect(review.linkedFaces.isEmpty && review.confirmed.isEmpty)
        let all = try #require(review.linkFaces(Set(ids), name: ""))
        #expect(review.linkFaces(selected, name: "", person: all) == all)
        #expect(review.linkedFaces[all] == selected)
        review.undoLink()
        #expect(review.linkedFaces[all] == Set(ids))
        review.undoLink()
        review.separateFaces(selected, person: nil)
        #expect(await review.faceSets(in: Array(order.prefix(2))).isEmpty)
        review.undoLink()
        #expect(await review.faceSets(in: Array(order.prefix(2))).count == 1)
        let person = try #require(review.linkFaces(selected, name: ""))
        #expect(review.confirmed.isEmpty)
        let next = PeopleReview(store: root)
        await next.scan(photos, selection: .init(), directory: models, paused: true)
        #expect(next.linkedFaces[person] == selected)
        let saved = await next.faceSets(in: order)
        #expect(saved.map(\.person) == [person])
        #expect(saved.first?.ids == Array(ids.prefix(2)))
        next.separateFaces(selected, person: person)
        #expect(next.linkedFaces.isEmpty)
        #expect(await next.faceSets(in: Array(order.prefix(2))).isEmpty)
        next.undoLink()
        #expect(next.linkedFaces[person] == selected)
        #expect(await next.faceSets(in: Array(order.suffix(2))).isEmpty)
        #expect(next.linkFaces(Set(ids), name: "Sam") == nil)
        #expect(next.linkFaces(selected, name: " Sam ", person: person) == person)
        #expect(next.confirmed == [ids[0]: "Sam", ids[1]: "Sam"])
        #expect(await next.faceSets(in: order).isEmpty)
        next.undoLink()
        #expect(next.confirmed.isEmpty)
        #expect(next.linkedFaces[person] == selected)
        let reopened = PeopleReview(store: root)
        await reopened.scan(photos, selection: .init(), directory: models, paused: true)
        #expect(reopened.confirmed.isEmpty)
        reopened.separateFaces(selected, person: person)
        let corrected = PeopleReview(store: root)
        await corrected.scan(photos, selection: .init(), directory: models, paused: true)
        let regrouped = await corrected.faceSets(in: order)
        #expect(!regrouped.contains { selected.isSubset(of: $0.ids) })
        #expect(regrouped.count == 1)
        reopened.undoLink()
        reopened.ignore(try #require(reopened.faces[photos[0].id]?.first))
        #expect(reopened.linkedFaces[person]?.contains(ids[0]) != true)
        #expect(reopened.linkFaces(Set(ids), name: "") == nil)
    }

    @Test func clustersRequireAgreementAcrossDifferentPhotos() throws {
        func face(_ values: [Float]) throws -> ReviewFace {
            ReviewFace(box: .zero, aspect: 1, embedding: try FaceEmbedding(selection: .init(), values: values))
        }
        let a = try face([1, 0]), b = try face([0.8, 0.6]), c = try face([0.28, 0.96])
        let other = try face([1, 0])
        let d = try face([-1, 0]), e = try face([-1, 0]), f = try face([-1, 0])
        let groups = FaceClusters.suggest([[a, other, d], [b, e], [c, f]])
        #expect(groups == [[d.id, e.id, f.id], [a.id, b.id]])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"] != nil))
    func previewClusterCoverage() throws {
        struct Record: Decodable {
            let faces: [ReviewFace]
            let confirmed: [UUID: String]
            let ignored: Set<UUID>
        }
        let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"]))
        let directory = ProcessInfo.processInfo.environment["DUCKSORT_REVIEW_RECORDS"].map {
            URL(fileURLWithPath: $0)
        } ?? root.appendingPathComponent("PeopleSoccer/People")
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let records = try files.sorted { $0.path < $1.path }.filter { $0.pathExtension == "plist" }.map { file in
            try PropertyListDecoder().decode(Record.self, from: Data(contentsOf: file))
        }
        let photos = records.map { record in
            record.faces.filter { record.confirmed[$0.id] == nil && !record.ignored.contains($0.id) }
        }
        let labels = records.reduce(into: [UUID: String]()) { $0.merge($1.confirmed) { a, _ in a } }
        let rosterURL = directory.appendingPathComponent("groups.json")
        let roster = FileManager.default.fileExists(atPath: rosterURL.path)
            ? try JSONDecoder().decode(PeopleGroups.self, from: Data(contentsOf: rosterURL)) : PeopleGroups()
        let linked = Set((roster.people ?? [:]).values.joined())
        var examples: [UUID: FaceReference] = [:]
        for face in records.flatMap(\.faces) {
            if let name = labels[face.id] {
                examples[face.id] = FaceReference(name: name, embedding: face.embedding)
            }
        }
        let candidates = photos.map { $0.filter { !linked.contains($0.id) } }
        let named = FaceClusters.named(candidates, references: examples, roster: roster,
                                       occupied: records.map { Set($0.confirmed.values) })
        let suggestions = named.values.flatMap { $0 }
        #expect(Set(suggestions).isDisjoint(with: labels.keys))
        #expect(Set(suggestions).count == suggestions.count)
        print("Suggested \(suggestions.count) faces in \(named.count) named sets, largest \(named.values.map(\.count).max() ?? 0) from \(examples.count) confirmed examples")
        if let model = examples.values.first?.embedding.selection, examples.count >= 10 {
            let rows = examples.map { FaceExamples.Example(id: $0.key, name: $0.value.name, values: $0.value.embedding.values) }
            let data = try JSONEncoder().encode(FaceExamples(format: 1, model: model.indexKey, examples: rows))
            let compressed = try FaceExampleCompression.compress(data)
            #expect(compressed.count < data.count)
            print("Face transfer for \(rows.count) examples: \(data.count) JSON bytes, \(compressed.count) Zstandard bytes")
        }
        if ProcessInfo.processInfo.environment["DUCKSORT_REVIEW_RECORDS"] != nil { return }
        for cutoff: Float in [0.6, 0.5, 0.45, 0.4, 0.35] {
            let sets = FaceClusters.suggest(records.map { $0.faces }, cutoff: cutoff)
            let known = sets.map { group in group.compactMap { labels[$0] } }.filter { $0.count > 1 }
            let mixed = known.filter { Set($0).count > 1 }
            print("Suggested at \(cutoff): \(FaceClusters.suggest(photos, cutoff: cutoff).flatMap { $0 }.count) faces, \(mixed.count) mixed names in \(known.count) checkable sets")
        }
        let groups = FaceClusters.suggest(photos)
        let ids = groups.flatMap { $0 }
        #expect(Set(ids).count == ids.count)
        for group in groups {
            #expect(photos.filter { photo in photo.contains { group.contains($0.id) } }.count == group.count)
        }
        print("Suggested \(groups.count) sets covering \(ids.count) of \(photos.flatMap { $0 }.count) unresolved faces")
        if !photos.isEmpty {
            let replay = (0..<3000).map { i in
                photos[i % photos.count].map { ReviewFace(box: $0.box, aspect: $0.aspect, embedding: $0.embedding) }
            }
            let start = ContinuousClock.now
            let result = FaceClusters.suggest(replay)
            print("Suggested \(result.count) sets in \(start.duration(to: .now)) for 3000 replayed photos")
            let members = result.flatMap { $0 }
            #expect(Set(members).count == members.count)
        }
    }

    @Test func groupPreferenceUsesCloseMatchesWithoutBoostingWeakScores() {
        let mode = PeopleScope.prefer
        #expect(mode.prefersMember(member: 0.71, outsider: 0.73))
        #expect(!mode.prefersMember(member: 0.62, outsider: 0.85))
        #expect(!mode.prefersMember(member: 0.59, outsider: 0.61))
        #expect(!PeopleScope.global.prefersMember(member: 0.71, outsider: 0.73))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"] != nil))
    func groupsWorkAcrossShootsWithoutSharingPhotoTags() async throws {
        let fixtures = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"]))
        let models = fixtures.appendingPathComponent("PeopleModels")
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("People")
        let portrait = PhotoSet(baseName: "portrait", mediaFiles: [fixtures.appendingPathComponent("astronaut.png")], editPath: nil)
        let game = PhotoSet(baseName: "game", mediaFiles: [fixtures.appendingPathComponent("pair.png")], editPath: nil)
        let first = PeopleReview(store: store)
        await first.scan([portrait], selection: .init(), directory: models)
        let face = try #require(first.faces[portrait.id]?.first)
        first.confirm("Sam", for: face)
        first.addGroup(" Soccer ")
        first.addGroup("soccer")
        first.addGroup("Wedding")
        #expect(first.groups.count == 2)
        first.setMembers([face.id], in: "Soccer", included: true)
        first.setContext(.groupOnly, active: ["Wedding"])
        #expect(first.names(for: portrait.id) == ["Sam"])

        let next = PeopleReview(store: store)
        await next.scan([game], selection: .init(), directory: models)
        let other = try #require(next.faces[game.id]?.first)
        #expect(next.scope == .groupOnly && next.activeGroups == ["Wedding"])
        #expect(next.suggestion(for: other) == nil)
        next.setContext(.groupOnly, active: [])
        #expect(next.names(for: game.id).isEmpty)
        next.setContext(.groupOnly, active: ["Wedding", "Soccer"])
        #expect(next.names(for: game.id) == ["Sam"])
        next.setContext(.prefer, active: ["Wedding"])
        #expect(next.names(for: game.id) == ["Sam"])
        next.setContext(.global, active: [])
        #expect(next.names(for: game.id) == ["Sam"])
        next.setMembers([face.id], in: "Soccer", included: false)
        next.setContext(.groupOnly, active: ["Soccer"])
        #expect(next.names(for: game.id).isEmpty)
        await next.scan([portrait], selection: .init(), directory: models)
        next.confirm("", for: face)
        next.setContext(.global, active: [])
        await next.scan([game], selection: .init(), directory: models)
        #expect(next.names(for: game.id).isEmpty)
        #expect(next.confirmed.isEmpty)
        let fresh = PeopleReview(store: store)
        await fresh.scan([portrait], selection: .init(), directory: models, paused: true)
        #expect(fresh.groups["Soccer"]?.isEmpty == true)
        #expect(fresh.scope == .global)
        fresh.confirm("Sam", for: face)
        let records = try FileManager.default.contentsOfDirectory(at: store, includingPropertiesForKeys: nil)
        for file in records where file.pathExtension == "plist" {
            let data = try Data(contentsOf: file)
            if data.range(of: Data(face.id.uuidString.utf8)) != nil {
                try Data("invalid review".utf8).write(to: file)
            }
        }
        await fresh.scan([game], selection: .init(), directory: models)
        #expect(fresh.message == "Couldn’t read 1 saved photos from other folders.")
        #expect(fresh.faces[game.id]?.count == 2)
    }

    @Test func faceZoomPreservesContextAndClampsToSource() throws {
        let size = CGSize(width: 4000, height: 2000)
        let box = CGRect(x: 0.45, y: 0.4, width: 0.1, height: 0.2)
        #expect(FacePipeline.cropRect(box, in: size, padding: 2) == CGRect(x: 1600, y: 600, width: 800, height: 800))
        let edge = CGRect(x: 0.95, y: 0, width: 0.05, height: 0.1)
        #expect(FacePipeline.cropRect(edge, in: size, padding: 2) == CGRect(x: 3600, y: 0, width: 400, height: 400))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"] != nil))
    func unreadableReviewIsPreserved() async throws {
        let fixtures = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"]))
        let models = fixtures.appendingPathComponent("PeopleModels")
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("People")
        let photo = PhotoSet(baseName: "blank", mediaFiles: [fixtures.appendingPathComponent("blank.png")], editPath: nil)
        let review = PeopleReview(store: store)
        await review.scan([photo], selection: .init(), directory: models)
        let attributes = try FileManager.default.attributesOfItem(atPath: store.path)
        #expect(attributes[.posixPermissions] as? Int == 0o700)
        let files = try FileManager.default.contentsOfDirectory(at: store, includingPropertiesForKeys: nil)
        let file = try #require(files.first)
        let invalid = Data("invalid review".utf8)
        try invalid.write(to: file)
        await review.scan([photo], selection: .init(), directory: models)
        #expect(review.failures[photo.id]?.hasPrefix("Couldn’t restore face analysis.") == true)
        #expect(review.remainingPhotos(total: 2) == 1)
        #expect(review.scanStatus(total: 2) == nil)
        #expect(review.faces[photo.id] == nil)
        #expect(try Data(contentsOf: file) == invalid)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"] != nil))
    func localReviewSurvivesRelaunchAndInvalidatesChangedInputs() async throws {
        let fixtures = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"]))
        let models = fixtures.appendingPathComponent("PeopleModels")
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("People")
        let image = root.appendingPathComponent("game.png")
        try FileManager.default.copyItem(at: fixtures.appendingPathComponent("pair.png"), to: image)
        let photo = PhotoSet(baseName: "game", mediaFiles: [image], editPath: nil)
        let review = PeopleReview(store: store)
        await review.scan([photo], selection: .init(), directory: models)
        let found = try #require(review.faces[photo.id])
        try #require(found.count == 2)
        review.confirm("Alex", for: found[0])
        review.ignore(found[1])

        let next = PeopleReview(store: store)
        let reopened = PhotoSet(baseName: "game", mediaFiles: [image], editPath: nil)
        await next.scan([reopened], selection: .init(), directory: models, paused: true)
        let restored = try #require(next.faces[reopened.id])
        #expect(next.remainingPhotos(total: 3) == 2)
        #expect(next.scanStatus(total: 3) == nil)
        try #require(restored.map(\.id) == found.map(\.id))
        #expect(restored[0].box == found[0].box)
        #expect(restored[0].embedding.values == found[0].embedding.values)
        #expect(next.confirmed == [found[0].id: "Alex"])
        #expect(next.ignored == [found[1].id])
        next.confirm("", for: restored[1])
        #expect(next.suggestion(for: restored[1])?.name == "Alex")
        next.confirm("", for: restored[0])
        let cleared = PeopleReview(store: store)
        await cleared.scan([photo], selection: .init(), directory: models)
        #expect(cleared.confirmed.isEmpty && cleared.ignored.isEmpty)
        cleared.confirm("Sam", for: found[0])
        await cleared.scan([photo], selection: .init(detector: .yuNet), directory: models)
        #expect(cleared.confirmed.isEmpty)
        await cleared.scan([photo], selection: .init(), directory: models)
        #expect(cleared.confirmed[found[0].id] == "Sam")
        try Data(contentsOf: fixtures.appendingPathComponent("blank.png")).write(to: image)
        await cleared.scan([photo], selection: .init(), directory: models, paused: true)
        #expect(cleared.faces[photo.id] == nil)
        await cleared.scan([photo], selection: .init(), directory: models)
        #expect(cleared.faces[photo.id]?.isEmpty == true)
        #expect(cleared.confirmed.isEmpty)
        await next.scan([photo], selection: .init(), directory: models, paused: true)
        #expect(next.faces[photo.id]?.isEmpty == true)
        #expect(!FileManager.default.fileExists(atPath: image.deletingPathExtension().appendingPathExtension("xmp").path))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"] != nil))
    func scanAndReviewAreIndependentOfApplication() async throws {
        let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"]))
        let directory = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let photos = try ["astronaut", "pair", "blank"].map { name in
            let url = directory.appendingPathComponent(name + ".png")
            try FileManager.default.copyItem(at: root.appendingPathComponent(name + ".png"), to: url)
            return PhotoSet(baseName: name, mediaFiles: [url], editPath: nil)
        }
        let review = PeopleReview()
        #expect(review.emptySuggestionMessage(for: photos[0].id) == "Waiting for face analysis.")
        #expect(review.emptySuggestionMessage(for: photos[0].id, paused: true) == "Face analysis paused.")
        await review.scan(photos, selection: .init(), directory: root.appendingPathComponent("PeopleModels"))
        #expect(review.emptySuggestionMessage(for: photos[2].id) == "No faces detected.")
        #expect(review.emptySuggestionMessage(for: photos[0].id) == "Confirm a face in People to start getting suggestions.")
        #expect(review.faces[photos[1].id]?.count == 2)
        #expect(review.faces[photos[2].id]?.isEmpty == true)
        let face = try #require(review.faces[photos[0].id]?.first)
        let original = try FacePipeline.orientedImage(at: try #require(photos[0].preferredPreviewURL))
        let tile = try await FaceCropLoader.shared.crop(face.box, at: try #require(photos[0].preferredPreviewURL))
        #expect(tile.width == 224 && tile.height == 224)
        let crop = try #require(FacePipeline.closeUp(face.box, in: original, padding: 1.5))
        #expect(crop.width < original.width && crop.width == crop.height)
        #expect(CGRect(x: 0, y: 0, width: 1, height: 1).contains(face.box))
        review.confirm("Alex", for: face)
        #expect(review.emptySuggestionMessage(for: photos[0].id) == "All suggested names are already tagged.")
        for detected in review.faces[photos[1].id] ?? [] { review.ignore(detected) }
        #expect(review.emptySuggestionMessage(for: photos[1].id) == "No matching names found.")
        for detected in review.faces[photos[1].id] ?? [] { review.confirm("", for: detected) }
        let other = try #require(review.faces[photos[1].id]?.first)
        #expect(review.suggestion(for: other)?.name == "Alex")
        #expect(review.names(for: photos[0].id) == ["Alex"])
        #expect(review.names(for: photos[1].id) == ["Alex"])
        #expect(review.confirmed[other.id] == nil)
        review.ignore(other)
        #expect(review.suggestion(for: other) == nil)
        review.confirm("Sam", for: other)
        #expect(review.names(for: photos[1].id).contains("Sam"))
        let tags = TagStore(storeURL: directory.appendingPathComponent("tags.json"))
        #expect(review.people(in: photos, tags: tags)["Sam"] == [photos[1].id])
        await tags.waitForSave()
        review.confirm("", for: other)
        #expect(!review.names(for: photos[1].id).contains("Sam"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).allSatisfy { !$0.hasSuffix(".xmp") })
    }

    @Test func peopleListUsesPeopleTagsAndOpensSpecificPhoto() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try library(at: root)
        let photos = model.photoSets
        let people = model.tagStore.addCategory(name: "People")
        let alex = model.tagStore.addTag(name: "Alex", categoryID: people.id)
        let group = model.tagStore.addTag(name: "Team", categoryID: people.id)
        let sport = model.tagStore.ensureTag(named: "Soccer")
        model.tagStore.setTags([alex.id, sport.id, group.id], for: photos[1].id)
        let review = model.peopleReview
        #expect(review.people(in: photos, tags: model.tagStore) == ["Alex": [photos[1].id]])
        review.person = "Alex"
        review.inspect(photos[2].id)
        #expect(review.focused == photos[2].id)
        #expect(review.person == nil)
        #expect(model.focusedPhotoIndex == 0)
        await model.tagStore.waitForSave()
    }

    private func library(at root: URL) throws -> PhotoLibraryViewModel {
        let store = TagStore(storeURL: root.appendingPathComponent("tags.json"))
        let library = PhotoLibraryViewModel(tagStore: store,
            packLibrary: TagPackLibrary(storeURL: root.appendingPathComponent("packs.json")))
        library.photoSets = try ["first", "second", "third"].map { name in
            let file = root.appendingPathComponent(name + ".jpg")
            try ImageFixture.writeJPEG(to: file, cameraModel: "Test", lensModel: "Lens", iso: 100)
            return PhotoSet(baseName: name, mediaFiles: [file], editPath: nil)
        }
        for photo in library.photoSets { library.setPhotoMetadata(for: photo.id, metadata: MetadataSnapshot()) }
        return library
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"] != nil))
    func peopleApplyProtectsThePhotoUntilUndoIsRegistered() async throws {
        let fixtures = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"]))
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try library(at: root)
        let photo = model.photoSets[0]
        try Data(contentsOf: fixtures.appendingPathComponent("astronaut.png")).write(to: try #require(photo.preferredPreviewURL))
        let review = model.peopleReview
        await review.scan([photo], selection: .init(), directory: fixtures.appendingPathComponent("PeopleModels"))
        review.confirm("Alex", for: try #require(review.faces[photo.id]?.first))
        let sport = model.tagStore.ensureTag(named: "Sport")
        model.applyTag(sport, to: photo.id)
        model.applyPeople(to: photo.id)
        #expect(!model.canUndo)
        model.undo()
        model.clearTags(for: photo.id)
        #expect(model.tagStore.assignedTagIDs(for: photo.id) == [sport.id])
        await model.peopleApplyTask?.value
        await model.waitForPendingEdits()
        let xmp = XMPTaggingService()
        #expect(xmp.readSidecarData(from: photo).tags == ["Sport", "Alex"])
        #expect(model.canUndo)
        model.undo()
        await model.waitForPendingEdits()
        #expect(xmp.readSidecarData(from: photo).tags == ["Sport"])
        model.clearTags(for: photo.id)
        await model.waitForPendingEdits()
        #expect(xmp.readSidecarData(from: photo).tags.isEmpty)
        await model.tagStore.waitForSave()
    }

    @Test func confirmedPreviewKeepsSkippedPhotosAcrossPeopleFilters() {
        let first = UUID(), second = UUID(), both = UUID()
        var preview = ConfirmedTagPreview(names: [first: ["Alex"], second: ["Sam"], both: ["Alex", "Sam"]])
        #expect(preview.people == ["Alex", "Sam"])
        #expect(preview.selected == [first, second, both])
        preview.excluded.insert(both)
        preview.person = "Sam"
        #expect(preview.plan == [second: ["Sam"], both: ["Sam"]])
        #expect(preview.selected == [second])
        preview.person = "Alex"
        #expect(preview.selected == [first])
        preview.person = nil
        #expect(preview.selected == [first, second])
    }

    @Test func onlyExplicitPhotosReceiveTheirOwnKeywords() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try library(at: root)
        let photos = library.photoSets
        let ids = photos.map(\.id)
        let xmp = XMPTaggingService()
        let existing = library.tagStore.ensureTag(named: "Sport")
        library.tagStore.setTags([existing.id], for: ids[1])
        try xmp.applyTagNames(["Sport"], to: photos[1])
        library.photoSets[0].isSelected = true
        let names: [UUID: Set<String>] = [ids[0]: ["Unselected"], ids[1]: ["Alex", "Sam"], ids[2]: ["Sam"]]
        let empty = await library.applyPeopleKeywords(names, selected: [])
        #expect(empty.changed.isEmpty)
        #expect(!library.canUndo)
        let selection = Set(ids.dropFirst())
        let result = await library.applyPeopleKeywords(names, selected: selection)
        #expect(result.changed == selection)
        #expect(result.failures.isEmpty)
        #expect(library.photoSets.map(\.isSelected) == [true, false, false])
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("first.xmp").path))
        #expect(!library.tagStore.tags.contains { $0.name == "Unselected" })
        #expect(xmp.readSidecarData(from: photos[1]).tags == ["Sport", "Alex", "Sam"])
        #expect(xmp.readSidecarData(from: photos[2]).tags == ["Sam"])
        let repeatResult = await library.applyPeopleKeywords(names, selected: selection)
        #expect(repeatResult.changed.isEmpty)
        library.undo()
        await library.waitForPendingEdits()
        #expect(!library.canUndo)
        #expect(xmp.readSidecarData(from: photos[1]).tags == ["Sport"])
        #expect(xmp.readSidecarData(from: photos[2]).tags.isEmpty)
        library.redo()
        await library.waitForPendingEdits()
        #expect(xmp.readSidecarData(from: photos[2]).tags == ["Sam"])
        await library.tagStore.waitForSave()
    }

    @Test func staleAndConflictingInputsCannotOverwriteMetadata() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try library(at: root)
        let photos = library.photoSets
        let stale = UUID()
        let xmp = XMPTaggingService()
        try xmp.applyTagNames(["External"], to: photos[0])
        library.photoSets[1].sidecarConflicts = photos[1].mediaFiles
        let ids = [photos[0].id, photos[1].id, stale]
        let names = Dictionary(uniqueKeysWithValues: ids.map { ($0, Set(["Alex"])) })
        let result = await library.applyPeopleKeywords(names, selected: Set(ids))
        #expect(result.changed.isEmpty)
        #expect(result.failures.count == 3)
        #expect(!library.canUndo)
        #expect(xmp.readSidecarData(from: photos[0]).tags == ["External"])
        #expect(library.tagStore.assignedTagIDs(for: photos[0].id).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("second.xmp").path))
        await library.tagStore.waitForSave()
    }
}
