import Testing
import Foundation
import AppKit
import Combine
import ImageIO
import UniformTypeIdentifiers
@testable import DuckSort

@Suite(.serialized)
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

    @Test func faceTransferKeepsDirectionWithTheSelectedFile() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("examples.json.zst")
        let row = FaceExamples.Example(id: UUID(), name: "Alex", values: [1] + Array(repeating: 0, count: 127))
        let pack = FaceExamples(format: 1, model: FaceModelSelection().indexKey, examples: [row])
        let export = FaceTransferRequest(exporting: pack)
        #expect(export.title == "Export Confirmed Faces")
        #expect(export.actionTitle == "Save As…")
        try export.pack.write(to: url)
        let original = try Data(contentsOf: url)
        let request = try FaceTransferRequest(importing: url)
        #expect(request.id != export.id)
        #expect(request.title == "Import Face Examples")
        #expect(request.actionTitle == "Import")
        let recipient = PeopleReview(store: root)
        await recipient.scan([], selection: .init(), directory: root, paused: true)
        #expect(try request.perform(in: recipient) == "Added 1 new example. Skipped 0 already present.")
        #expect(try Data(contentsOf: url) == original)
        let again = try FaceTransferRequest(importing: url)
        #expect(again.id != request.id)
        #expect(try again.perform(in: recipient) == "Added 0 new examples. Skipped 1 already present.")
        #expect(recipient.exportExamples() == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_FACE_EXAMPLES"] != nil))
    func importExistingFaceExportIntoFreshLibrary() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["DUCKSORT_FACE_EXAMPLES"])
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let request = try FaceTransferRequest(importing: URL(fileURLWithPath: path))
        let model = try #require(FaceModelSelection.all.first { $0.indexKey == request.pack.model })
        let count = request.pack.examples.count
        let url = root.appendingPathComponent("sample.jpg")
        try ImageFixture.writeJPEG(to: url, cameraModel: "Test", lensModel: "Lens", iso: 100)
        let photo = PhotoSet(baseName: "sample", mediaFiles: [url], editPath: nil)
        let store = root.appendingPathComponent("People")
        let recipient = PeopleReview(store: store)
        await recipient.scan([photo], selection: model, directory: root, paused: true)
        let receipt = try request.perform(in: recipient)
        #expect(receipt?.hasPrefix("Added \(count) new ") == true)
        let reopened = PeopleReview(store: store)
        await reopened.scan([photo], selection: model, directory: root, paused: true)
        let example = try #require(request.pack.examples.first)
        let query = ReviewFace(box: .zero, aspect: 1,
                               embedding: try FaceEmbedding(selection: model, values: example.values))
        let recognized = reopened.suggestion(for: query)?.name == example.name
        #expect(recognized)
        #expect(try reopened.importExamples(request.pack) == 0)
        #expect(reopened.confirmed.isEmpty)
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
        #expect(review.people(in: photos)["Sam"] == [photos[1].id])
        review.confirm("", for: other)
        #expect(!review.names(for: photos[1].id).contains("Sam"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).allSatisfy { !$0.hasSuffix(".xmp") })
    }

    @Test func peopleListIgnoresPhotoTagsAndOpensSpecificPhoto() async throws {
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
        #expect(review.people(in: photos).isEmpty)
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

    private func makeSolidImage(width: Int, height: Int, color: CGColor) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(color)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(ctx.makeImage())
    }

    private func writeImage(
        _ image: CGImage,
        to url: URL,
        type: UTType,
        properties: [CFString: Any] = [:]
    ) throws {
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
    }

    @Test func largeImageCacheInvalidatesWhenFileChanges() async throws {
        defer { LargeImageLoader.evictAll() }
        LargeImageLoader.evictAll()

        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("sample.png")

        let first = try makeSolidImage(width: 64, height: 48, color: CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        try writeImage(first, to: url, type: .png)
        let source1 = try #require(ThumbnailSource(url))

        let loaded1 = await LargeImageLoader.fetchImage(for: url)
        #expect(loaded1 != nil)
        let cached1 = try #require(LargeImageLoader.cachedCGImage(for: source1))
        #expect(cached1.width == 64 && cached1.height == 48)
        #expect(LargeImageLoader.cachedImage(for: url) != nil)

        let second = try makeSolidImage(width: 96, height: 64, color: CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        try writeImage(second, to: url, type: .png)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(2)],
            ofItemAtPath: url.path
        )
        let source2 = try #require(ThumbnailSource(url))
        #expect(source1 != source2)
        #expect(LargeImageLoader.cachedCGImage(for: source2) == nil)
        #expect(LargeImageLoader.cachedImage(for: url) == nil)

        let loaded2 = await LargeImageLoader.fetchImage(for: url)
        #expect(loaded2 != nil)
        let cached2 = try #require(LargeImageLoader.cachedCGImage(for: source2))
        #expect(cached2.width == 96 && cached2.height == 64)

        LargeImageLoader.evictAll()
        #expect(LargeImageLoader.cachedCGImage(for: source2) == nil)
        #expect(LargeImageLoader.cachedImage(for: url) == nil)
    }

    /// A memory-pressure eviction can land between publishing `image` and its pixels.
    @Test func largeImageLoaderKeepsPixelsWhenCacheIsEvictedMidLoad() async throws {
        defer { LargeImageLoader.evictAll() }
        LargeImageLoader.evictAll()

        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("evicted.png")
        let pixels = try makeSolidImage(width: 64, height: 48, color: CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        try writeImage(pixels, to: url, type: .png)

        let decoding = LargeImageLoader()
        let evictOnDecode = decoding.$image.sink { if $0 != nil { LargeImageLoader.evictAll() } }
        await decoding.load(url: url)
        evictOnDecode.cancel()
        #expect(decoding.image != nil)
        #expect(decoding.loadedCGImage?.width == 64)

        _ = await LargeImageLoader.fetchImage(for: url)
        let cached = LargeImageLoader()
        let evictOnHit = cached.$image.sink { if $0 != nil { LargeImageLoader.evictAll() } }
        await cached.load(url: url)
        evictOnHit.cancel()
        #expect(cached.image != nil)
        #expect(cached.loadedCGImage?.width == 64)
    }

    @Test func largeImageLoaderInvalidatesPeekOnDiskOverwriteAndDeletion() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("LoaderPeekInv-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("LIVE_0001.jpg")
        try writeJPEG(width: 400, height: 300, color: CGColor(red: 1, green: 0, blue: 0, alpha: 1), to: url)

        let loader = LargeImageLoader()
        await loader.load(url: url)
        let firstCG = try #require(loader.loadedCGImage)
        #expect(firstCG.width == 400 && firstCG.height == 300)
        #expect(ThumbnailSource.peek(for: url) != nil)

        // Overwrite on disk with different dimensions (different st_size / mtime) without notifying FolderWatcher
        try writeJPEG(width: 640, height: 480, color: CGColor(red: 1, green: 0, blue: 0, alpha: 1), to: url)
        await loader.load(url: url)
        let updatedCG = try #require(loader.loadedCGImage)
        #expect(updatedCG.width == 640 && updatedCG.height == 480)
        #expect(loader.loadError == nil)

        // Delete file on disk: peek must be invalidated and load must report failure cleanly
        try FileManager.default.removeItem(at: url)
        await loader.load(url: url)
        #expect(loader.image == nil)
        #expect(loader.loadedCGImage == nil)
        #expect(loader.loadError == "Failed to load image")
        #expect(ThumbnailSource.peek(for: url) == nil)
    }

    @Test func orientedImageHonorsExifOrientationOnJPEGAndHEIF() throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let raw = try makeSolidImage(width: 120, height: 80, color: CGColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1))
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: CGImagePropertyOrientation.right.rawValue
        ]

        for (filename, type) in [("portrait.jpg", UTType.jpeg), ("portrait.heic", UTType.heic)] {
            let url = root.appendingPathComponent(filename)
            try writeImage(raw, to: url, type: type, properties: properties)

            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let stored = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            #expect(stored[kCGImagePropertyPixelWidth] as? Int == 120)
            #expect(stored[kCGImagePropertyPixelHeight] as? Int == 80)
            #expect(stored[kCGImagePropertyOrientation] as? UInt32 == CGImagePropertyOrientation.right.rawValue)

            let oriented = try FacePipeline.orientedImage(at: url)
            #expect(oriented.width == 80)
            #expect(oriented.height == 120)
        }
    }

    @Test func orientedImageUsesFastRAWPreviewPath() throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }

        let image = try makeSolidImage(width: 1600, height: 1200, color: CGColor(red: 0.1, green: 0.8, blue: 0.3, alpha: 1))
        let jpegBuf = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(jpegBuf as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        var jpegData = jpegBuf as Data
        if jpegData.count < 4_200 {
            jpegData.append(Data(repeating: 0x00, count: 4_200 - jpegData.count))
        }

        var raf = Data(repeating: 0, count: 128)
        raf.replaceSubrange(0..<16, with: Data("FUJIFILMCCD-RAW ".utf8))
        var offsetBE = UInt32(128).bigEndian
        var lengthBE = UInt32(jpegData.count).bigEndian
        withUnsafeBytes(of: &offsetBE) { raf.replaceSubrange(0x54..<0x58, with: $0) }
        withUnsafeBytes(of: &lengthBE) { raf.replaceSubrange(0x58..<0x5C, with: $0) }
        raf.append(jpegData)

        let rafURL = root.appendingPathComponent("DSCF0001.RAF")
        try raf.write(to: rafURL)

        let oriented = try FacePipeline.orientedImage(at: rafURL)
        #expect(oriented.width == 1600)
        #expect(oriented.height == 1200)
    }

    private final class DecodeCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        var count: Int {
            lock.withLock { value }
        }

        func increment() {
            lock.withLock { value += 1 }
        }
    }

    private func writeJPEG(width: Int, height: Int, color: CGColor, to url: URL, modificationDate: Date? = nil) throws {
        let image = try makeSolidImage(width: width, height: height, color: color)
        try writeImage(image, to: url, type: .jpeg, properties: [kCGImageDestinationLossyCompressionQuality: 0.9])
        if let modificationDate {
            try FileManager.default.setAttributes([.modificationDate: modificationDate], ofItemAtPath: url.path)
        }
    }

    @Test func faceCropLoaderCachesCropsAndReusesSourceForSamePhoto() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("portrait.jpg")
        try writeJPEG(width: 600, height: 600, color: CGColor(red: 0.8, green: 0.3, blue: 0.2, alpha: 1), to: url)

        let counter = DecodeCounter()
        let loader = FaceCropLoader { target in
            counter.increment()
            return try FacePipeline.orientedImage(at: target)
        }
        let box1 = CGRect(x: 0.2, y: 0.2, width: 0.3, height: 0.3)
        let box2 = CGRect(x: 0.5, y: 0.5, width: 0.3, height: 0.3)

        let first = try await loader.crop(box1, at: url)
        #expect(first.width == 224 && first.height == 224)
        #expect(counter.count == 1)

        let repeated = try await loader.crop(box1, at: url)
        #expect(repeated.width == 224 && repeated.height == 224)
        #expect(counter.count == 1)

        let secondBox = try await loader.crop(box2, at: url)
        #expect(secondBox.width == 224 && secondBox.height == 224)
        #expect(counter.count == 1)

        // Evict `url` from the 2-entry source LRU and confirm it is not in LargeImageLoader.
        let other1 = root.appendingPathComponent("other1.jpg")
        let other2 = root.appendingPathComponent("other2.jpg")
        try writeJPEG(width: 300, height: 300, color: CGColor(red: 0, green: 1, blue: 0, alpha: 1), to: other1)
        try writeJPEG(width: 300, height: 300, color: CGColor(red: 0, green: 0, blue: 1, alpha: 1), to: other2)
        _ = try await loader.orientedSource(for: other1)
        _ = try await loader.orientedSource(for: other2)
        #expect(counter.count == 3)
        let source = try #require(ThumbnailSource(url))
        #expect(LargeImageLoader.cachedCGImage(for: source) == nil)

        // Repeat box1 to prove cropCache alone satisfies the hit after source LRU eviction.
        let cachedCrop = try await loader.crop(box1, at: url)
        #expect(cachedCrop.width == 224 && cachedCrop.height == 224)
        #expect(counter.count == 3)

        // An uncached box must re-decode, proving `url` really left recentSources.
        let box3 = CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.3)
        let thirdBox = try await loader.crop(box3, at: url)
        #expect(thirdBox.width == 224 && thirdBox.height == 224)
        #expect(counter.count == 4)

        // Evict all caches and confirm box1 must be decoded again.
        await loader.evictAll()
        let recachedCrop = try await loader.crop(box1, at: url)
        #expect(recachedCrop.width == 224 && recachedCrop.height == 224)
        #expect(counter.count == 5)
    }

    @Test func faceCropLoaderInvalidatesWhenFileReplacedAndEvictsAll() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("replaceable.jpg")
        try writeJPEG(width: 600, height: 600, color: CGColor(red: 0.2, green: 0.7, blue: 0.3, alpha: 1), to: url)
        let source1 = try #require(ThumbnailSource(url))

        let counter = DecodeCounter()
        let loader = FaceCropLoader { target in
            counter.increment()
            return try FacePipeline.orientedImage(at: target)
        }
        let box1 = CGRect(x: 0.2, y: 0.2, width: 0.3, height: 0.3)

        _ = try await loader.crop(box1, at: url)
        #expect(counter.count == 1)

        try writeJPEG(
            width: 480,
            height: 480,
            color: CGColor(red: 0.1, green: 0.2, blue: 0.9, alpha: 1),
            to: url,
            modificationDate: Date().addingTimeInterval(2)
        )
        let source2 = try #require(ThumbnailSource(url))
        #expect(source1 != source2)

        _ = try await loader.crop(box1, at: url)
        #expect(counter.count == 2)

        await loader.evictAll()
        _ = try await loader.crop(box1, at: url)
        #expect(counter.count == 3)
    }

    @Test func faceCropLoaderOrientedSourceCachesAndInvalidates() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("source.jpg")
        try writeJPEG(width: 600, height: 600, color: CGColor(red: 0.4, green: 0.4, blue: 0.8, alpha: 1), to: url)
        let source1 = try #require(ThumbnailSource(url))

        let counter = DecodeCounter()
        let loader = FaceCropLoader { target in
            counter.increment()
            return try FacePipeline.orientedImage(at: target)
        }

        let first = try await loader.orientedSource(for: url)
        #expect(first.width == 600 && first.height == 600)
        #expect(counter.count == 1)

        let second = try await loader.orientedSource(for: url)
        #expect(second.width == 600 && second.height == 600)
        #expect(counter.count == 1)

        try writeJPEG(
            width: 480,
            height: 360,
            color: CGColor(red: 0.9, green: 0.5, blue: 0.1, alpha: 1),
            to: url,
            modificationDate: Date().addingTimeInterval(2)
        )
        let source2 = try #require(ThumbnailSource(url))
        #expect(source1 != source2)

        let refreshed = try await loader.orientedSource(for: url)
        #expect(refreshed.width == 480 && refreshed.height == 360)
        #expect(counter.count == 2)
    }

    @Test func faceCropLoaderSourceLRUUsesMRUOrderAndCapsAtTwoEntries() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let url1 = root.appendingPathComponent("one.jpg")
        let url2 = root.appendingPathComponent("two.jpg")
        let url3 = root.appendingPathComponent("three.jpg")
        try writeJPEG(width: 300, height: 300, color: CGColor(red: 1, green: 0, blue: 0, alpha: 1), to: url1)
        try writeJPEG(width: 300, height: 300, color: CGColor(red: 0, green: 1, blue: 0, alpha: 1), to: url2)
        try writeJPEG(width: 300, height: 300, color: CGColor(red: 0, green: 0, blue: 1, alpha: 1), to: url3)

        let counter = DecodeCounter()
        let loader = FaceCropLoader { target in
            counter.increment()
            return try FacePipeline.orientedImage(at: target)
        }

        _ = try await loader.orientedSource(for: url1)
        #expect(counter.count == 1)
        _ = try await loader.orientedSource(for: url2)
        #expect(counter.count == 2)
        // Promote url1 to MRU so url2 is evicted when url3 is loaded.
        _ = try await loader.orientedSource(for: url1)
        #expect(counter.count == 2)
        _ = try await loader.orientedSource(for: url3)
        #expect(counter.count == 3)
        _ = try await loader.orientedSource(for: url1)
        #expect(counter.count == 3)
        _ = try await loader.orientedSource(for: url2)
        #expect(counter.count == 4)
    }

    @Test func faceCropLoaderReusesLargeImageCacheOnlyWhenCropIsLargeEnough() async throws {
        defer { LargeImageLoader.evictAll() }
        LargeImageLoader.evictAll()

        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("large.jpg")
        try writeJPEG(width: 600, height: 600, color: CGColor(red: 0.3, green: 0.6, blue: 0.5, alpha: 1), to: url)
        #expect(await LargeImageLoader.fetchImage(for: url) != nil)

        let counter = DecodeCounter()
        let loader = FaceCropLoader { target in
            counter.increment()
            return try FacePipeline.orientedImage(at: target)
        }
        let largeBox = CGRect(x: 0.25, y: 0.25, width: 0.4, height: 0.4)
        let smallBox = CGRect(x: 0.4, y: 0.4, width: 0.1, height: 0.1)

        let largeCrop = try await loader.crop(largeBox, at: url)
        #expect(largeCrop.width == 224 && largeCrop.height == 224)
        #expect(counter.count == 0)

        let smallCrop = try await loader.crop(smallBox, at: url)
        #expect(smallCrop.width == 224 && smallCrop.height == 224)
        #expect(counter.count == 1)

        // Drop LargeImageLoader and push `url` out of recentSources so only cropCache holds largeBox.
        LargeImageLoader.evictAll()
        let other1 = root.appendingPathComponent("other1.jpg")
        let other2 = root.appendingPathComponent("other2.jpg")
        try writeJPEG(width: 300, height: 300, color: CGColor(red: 1, green: 0, blue: 0, alpha: 1), to: other1)
        try writeJPEG(width: 300, height: 300, color: CGColor(red: 0, green: 0, blue: 1, alpha: 1), to: other2)
        _ = try await loader.orientedSource(for: other1)
        _ = try await loader.orientedSource(for: other2)
        #expect(counter.count == 3)

        let cachedLargeCrop = try await loader.crop(largeBox, at: url)
        #expect(cachedLargeCrop.width == 224 && cachedLargeCrop.height == 224)
        #expect(counter.count == 3)

        await loader.evictAll()
        _ = try await loader.crop(largeBox, at: url)
        #expect(counter.count == 4)
    }

    private func syntheticFace() throws -> ReviewFace {
        ReviewFace(
            box: CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2),
            aspect: 1,
            embedding: try FaceEmbedding(selection: .init(), values: [1] + Array(repeating: 0, count: 127))
        )
    }

    @Test func restoreAllHandlesMixedValidMissingAndCorruptRecords() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("People")
        let models = root.appendingPathComponent("Models")
        let selection = FaceModelSelection()

        let urlA = root.appendingPathComponent("a.jpg")
        let urlB = root.appendingPathComponent("b.jpg")
        let urlC = root.appendingPathComponent("c.jpg")
        let color = CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        try writeJPEG(width: 64, height: 64, color: color, to: urlA)
        try writeJPEG(width: 64, height: 64, color: color, to: urlB)
        try writeJPEG(width: 64, height: 64, color: color, to: urlC)

        let scanner = PeopleScanner()
        let (fileA, _) = try await scanner.lookup(urlA, in: store, selection: selection, directory: models)
        let (fileB, _) = try await scanner.lookup(urlB, in: store, selection: selection, directory: models)
        let (fileC, _) = try await scanner.lookup(urlC, in: store, selection: selection, directory: models)

        let faceA = try syntheticFace()
        try PhotoReview(faces: [faceA], confirmed: [faceA.id: "Alex"], completed: [.vision, .yuNet]).write(to: fileA)
        try Data("not a valid plist".utf8).write(to: fileB)

        let idA = UUID(), idB = UUID(), idC = UUID()
        let result = try await scanner.restoreAll(
            [(id: idA, url: urlA), (id: idB, url: urlB), (id: idC, url: urlC)],
            in: store,
            selection: selection,
            directory: models
        )

        #expect(result.saved[idA]?.faces.map(\.id) == [faceA.id])
        #expect(result.saved[idA]?.confirmed == [faceA.id: "Alex"])
        #expect(result.failures[idA] == nil)
        #expect(result.failures[idB]?.hasPrefix("Couldn’t restore face analysis.") == true)
        #expect(result.saved[idB] == nil)
        #expect(result.records[idB] == nil)
        #expect(result.saved[idC] == nil && result.failures[idC] == nil)
        #expect(result.records[idA] == fileA)
        #expect(result.records[idC] == fileC)
    }

    @Test func photoProgressCoversAllFaceStates() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("People")
        let models = root.appendingPathComponent("Models")
        let selection = FaceModelSelection()

        let failedURL = root.appendingPathComponent("failed.jpg")
        let emptyURL = root.appendingPathComponent("empty.jpg")
        let groupURL = root.appendingPathComponent("group.jpg")
        let color = CGColor(red: 0.6, green: 0.3, blue: 0.4, alpha: 1)
        try writeJPEG(width: 64, height: 64, color: color, to: failedURL)
        try writeJPEG(width: 64, height: 64, color: color, to: emptyURL)
        try writeJPEG(width: 64, height: 64, color: color, to: groupURL)

        let failedPhoto = PhotoSet(baseName: "failed", mediaFiles: [failedURL], editPath: nil)
        let emptyPhoto = PhotoSet(baseName: "empty", mediaFiles: [emptyURL], editPath: nil)
        let groupPhoto = PhotoSet(baseName: "group", mediaFiles: [groupURL], editPath: nil)

        let scanner = PeopleScanner()
        let (failedFile, _) = try await scanner.lookup(failedURL, in: store, selection: selection, directory: models)
        let (emptyFile, _) = try await scanner.lookup(emptyURL, in: store, selection: selection, directory: models)
        let (groupFile, _) = try await scanner.lookup(groupURL, in: store, selection: selection, directory: models)

        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        try Data("corrupt plist".utf8).write(to: failedFile)
        try PhotoReview(faces: [], completed: [.vision, .yuNet]).write(to: emptyFile)
        let face1 = try syntheticFace()
        let face2 = try syntheticFace()
        try PhotoReview(faces: [face1, face2], completed: [.vision, .yuNet]).write(to: groupFile)

        let review = PeopleReview(store: store)
        let waitingID = UUID()
        #expect(review.photoProgress(for: waitingID) == .waiting)

        await review.scan([failedPhoto, emptyPhoto, groupPhoto], selection: selection, directory: models, paused: true)
        #expect(review.photoProgress(for: waitingID) == .waiting)
        #expect(review.photoProgress(for: failedPhoto.id) == .failed)
        #expect(review.photoProgress(for: emptyPhoto.id) == .noFaces)
        #expect(review.photoProgress(for: groupPhoto.id) == .unreviewed(total: 2))

        review.confirm("Alex", for: face1)
        #expect(review.photoProgress(for: groupPhoto.id) == .partial(confirmed: 1, total: 2))

        review.ignore(face2)
        #expect(review.photoProgress(for: groupPhoto.id) == .resolved(confirmed: 1, ignored: 1))
    }

    @Test func passProgressReturnsNilWhenIdleAndTracksActivePass() {
        let review = PeopleReview()
        #expect(review.passProgress(total: 5) == nil)
        #expect(PeopleReview.passProgress(running: false, pass: .vision, passTotal: 5, passRemaining: 2, total: 5) == nil)
        #expect(PeopleReview.passProgress(running: true, pass: nil, passTotal: 5, passRemaining: 2, total: 5) == nil)

        let active = PeopleReview.passProgress(running: true, pass: .vision, passTotal: 4, passRemaining: 3, total: 10)
        #expect(active?.completed == 1 && active?.total == 4)

        let finished = PeopleReview.passProgress(running: true, pass: .yuNet, passTotal: 4, passRemaining: 0, total: 10)
        #expect(finished?.completed == 4 && finished?.total == 4)

        let fallback = PeopleReview.passProgress(running: true, pass: .vision, passTotal: 0, passRemaining: 2, total: 5)
        #expect(fallback?.completed == 3 && fallback?.total == 5)

        #expect(PeopleReview.passProgress(running: true, pass: .vision, passTotal: 0, passRemaining: 0, total: 0) == nil)

        let clampedLow = PeopleReview.passProgress(running: true, pass: .vision, passTotal: 4, passRemaining: 6, total: 4)
        #expect(clampedLow?.completed == 0 && clampedLow?.total == 4)

        let clampedHigh = PeopleReview.passProgress(running: true, pass: .vision, passTotal: 4, passRemaining: -1, total: 4)
        #expect(clampedHigh?.completed == 4 && clampedHigh?.total == 4)
    }

    @Test func autocompleteNamesUsesConfirmedSpellingAndIgnoresPhotoTags() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("People")
        let models = root.appendingPathComponent("Models")
        let selection = FaceModelSelection()
        let tags = TagStore(storeURL: root.appendingPathComponent("tags.json"))

        let peopleCategory = tags.addCategory(name: "People")
        _ = tags.addTag(name: "Alex", categoryID: peopleCategory.id)
        _ = tags.addTag(name: "Team", categoryID: peopleCategory.id)
        _ = tags.ensureTag(named: "Soccer")

        let url1 = root.appendingPathComponent("one.jpg")
        let url2 = root.appendingPathComponent("two.jpg")
        let color = CGColor(red: 0.3, green: 0.4, blue: 0.7, alpha: 1)
        try writeJPEG(width: 64, height: 64, color: color, to: url1)
        try writeJPEG(width: 64, height: 64, color: color, to: url2)
        let photo1 = PhotoSet(baseName: "one", mediaFiles: [url1], editPath: nil)
        let photo2 = PhotoSet(baseName: "two", mediaFiles: [url2], editPath: nil)

        let scanner = PeopleScanner()
        let (file1, _) = try await scanner.lookup(url1, in: store, selection: selection, directory: models)
        let (file2, _) = try await scanner.lookup(url2, in: store, selection: selection, directory: models)
        let face1 = try syntheticFace()
        let face2 = try syntheticFace()
        try PhotoReview(faces: [face1], confirmed: [face1.id: "alex"], completed: [.vision, .yuNet]).write(to: file1)
        try PhotoReview(faces: [face2], confirmed: [face2.id: "Alicia"], completed: [.vision, .yuNet]).write(to: file2)

        let review = PeopleReview(store: store)
        await review.scan([photo1, photo2], selection: selection, directory: models, paused: true)

        #expect(review.autocompleteNames(matching: "al") == ["alex", "Alicia"])
        #expect(review.autocompleteNames(matching: "   ").isEmpty)
        #expect(review.autocompleteNames(matching: "alex") == ["alex"])
        #expect(review.autocompleteNames(matching: "soc").isEmpty)
        #expect(review.autocompleteNames(matching: "te").isEmpty)

        _ = tags.addTag(name: "Callum", categoryID: peopleCategory.id)
        _ = tags.addTag(name: "Alan", categoryID: peopleCategory.id)
        _ = tags.addTag(name: "Albert", categoryID: peopleCategory.id)
        _ = tags.addTag(name: "Alice", categoryID: peopleCategory.id)
        #expect(review.autocompleteNames(matching: "al") == ["alex", "Alicia"])
        let names = ["Callum", "Alan", "Albert", "Alice", "alex", "Alicia"]
        #expect(PeopleReview.matchingNames(names, query: "al") == ["Alan", "Albert", "alex", "Alice", "Alicia"])
        #expect(PeopleReview.matchingNames(names, query: "al", limit: 6) == ["Alan", "Albert", "alex", "Alice", "Alicia", "Callum"])
        await tags.waitForSave()
    }

    @Test func canvasAspectPrefersActualImageDimensionsOverFallback() {
        #expect(PeopleCanvasGeometry.aspectRatio(imageSize: CGSize(width: 800, height: 1200), faceAspect: nil) == CGFloat(800.0 / 1200.0))
        #expect(PeopleCanvasGeometry.aspectRatio(imageSize: nil, faceAspect: 0.75) == 0.75)
        #expect(PeopleCanvasGeometry.aspectRatio(imageSize: nil, faceAspect: nil) == 1.5)
        #expect(
            PeopleCanvasGeometry.faceRect(
                for: CGRect(x: 0.25, y: 0.5, width: 0.2, height: 0.25),
                in: CGSize(width: 400, height: 200)
            ) == CGRect(x: 100, y: 100, width: 80, height: 50)
        )
    }

    @Test func canvasPreviewStateHandlesMissingAndStaleErrors() {
        let firstURL = URL(fileURLWithPath: "/tmp/first.jpg")
        let secondURL = URL(fileURLWithPath: "/tmp/second.jpg")

        #expect(
            PeopleCanvasPreviewState.resolve(
                previewURL: nil,
                hasHighResImage: false,
                hasLowResImage: false,
                loadError: nil,
                failedURL: nil
            ) == .unavailable("No preview image is available for this photo.")
        )
        #expect(
            PeopleCanvasPreviewState.resolve(
                previewURL: secondURL,
                hasHighResImage: false,
                hasLowResImage: false,
                loadError: "Failed to load image",
                failedURL: firstURL
            ) == .loading
        )
        #expect(
            PeopleCanvasPreviewState.resolve(
                previewURL: secondURL,
                hasHighResImage: false,
                hasLowResImage: false,
                loadError: "Failed to load image",
                failedURL: secondURL
            ) == .unavailable("Failed to load image")
        )
        #expect(
            PeopleCanvasPreviewState.resolve(
                previewURL: secondURL,
                hasHighResImage: false,
                hasLowResImage: true,
                loadError: "Failed to load image",
                failedURL: secondURL
            ) == .image(isHighResolution: false)
        )
        #expect(
            PeopleCanvasPreviewState.resolve(
                previewURL: secondURL,
                hasHighResImage: true,
                hasLowResImage: false,
                loadError: nil,
                failedURL: nil
            ) == .image(isHighResolution: true)
        )
    }

    @Test func floatingWindowManagerRoutesConfirmedTagsToOwningMainWindow() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let firstDir = root.appendingPathComponent("first")
        let secondDir = root.appendingPathComponent("second")
        try FileManager.default.createDirectory(at: firstDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondDir, withIntermediateDirectories: true)
        let firstLibrary = try library(at: firstDir)
        let secondLibrary = try library(at: secondDir)
        let firstWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let secondWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        firstWindow.isReleasedWhenClosed = false
        secondWindow.isReleasedWhenClosed = false

        let manager = FloatingWindowManager.shared
        let previousActive = manager.activeViewModel
        var receivedObjects: [AnyObject] = []
        let cancellable = NotificationCenter.default.publisher(for: .ducksortShowConfirmedTags)
            .sink { note in
                if let object = note.object as AnyObject? {
                    receivedObjects.append(object)
                }
            }
        defer {
            cancellable.cancel()
            manager.activeViewModel = previousActive
            firstWindow.close()
            secondWindow.close()
        }

        manager.registerMainWindow(firstWindow, for: firstLibrary)
        manager.registerMainWindow(secondWindow, for: secondLibrary)
        manager.activeViewModel = secondLibrary
        #expect(manager.canApplyConfirmedTags)

        manager.requestConfirmedTags()
        #expect(receivedObjects.count == 1)
        #expect(receivedObjects.last === secondLibrary)
        #expect(receivedObjects.last !== firstLibrary)

        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: firstWindow)
        #expect(manager.activeViewModel === firstLibrary)

        manager.requestConfirmedTags()
        #expect(receivedObjects.count == 2)
        #expect(receivedObjects.last === firstLibrary)

        NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: secondWindow)
        #expect(manager.activeViewModel === secondLibrary)

        manager.requestConfirmedTags(for: firstLibrary)
        #expect(receivedObjects.count == 3)
        #expect(receivedObjects.last === firstLibrary)
        #expect(manager.activeViewModel === firstLibrary)

        manager.activeViewModel = nil
        #expect(!manager.canApplyConfirmedTags)

        // Unregistered library disables Apply Confirmed Tags and suppresses posting.
        let thirdDir = root.appendingPathComponent("third")
        try FileManager.default.createDirectory(at: thirdDir, withIntermediateDirectories: true)
        let thirdLibrary = try library(at: thirdDir)
        manager.activeViewModel = thirdLibrary
        #expect(!manager.canApplyConfirmedTags)
        let countBeforeUnregistered = receivedObjects.count
        manager.requestConfirmedTags(for: thirdLibrary)
        #expect(receivedObjects.count == countBeforeUnregistered)

        // Focusing a registered People window belonging to firstLibrary routes to firstLibrary.
        manager.activeViewModel = secondLibrary
        let existingWindowIDs = Set(NSApp.windows.map(ObjectIdentifier.init))
        manager.showPeople(viewModel: firstLibrary)
        let peopleWindow = try #require(
            NSApp.windows.first {
                $0.identifier == FloatingWindowManager.peopleWindowID
                    && !existingWindowIDs.contains(ObjectIdentifier($0))
            }
        )
        defer { peopleWindow.close() }
        manager.activeViewModel = secondLibrary
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: peopleWindow)
        #expect(manager.activeViewModel === firstLibrary)
        manager.requestConfirmedTags()
        #expect(receivedObjects.count == countBeforeUnregistered + 1)
        #expect(receivedObjects.last === firstLibrary)

        // Real busy state transitions flip canApplyConfirmedTags false while active.
        #expect(manager.canApplyConfirmedTags)

        let destDir = root.appendingPathComponent("dest")
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        firstLibrary.photoSets[0].isSelected = true
        firstLibrary.transferSelectedPhotoSets(operation: .copy, to: destDir)
        #expect(firstLibrary.isTransferring)
        #expect(!manager.canApplyConfirmedTags)
        while firstLibrary.isTransferring {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(manager.canApplyConfirmedTags)

        let applyPhotoID = firstLibrary.photoSets[0].id
        let applyTask = Task {
            await firstLibrary.applyPeopleKeywords([applyPhotoID: ["Alex"]], selected: [applyPhotoID])
        }
        await Task.yield()
        #expect(firstLibrary.isApplyingPeople)
        #expect(!manager.canApplyConfirmedTags)
        _ = await applyTask.value
        await firstLibrary.waitForPendingEdits()
        #expect(manager.canApplyConfirmedTags)

        firstLibrary.scanSourceDirectories([firstDir])
        #expect(firstLibrary.isScanning)
        #expect(!manager.canApplyConfirmedTags)
        while firstLibrary.isScanning {
            try await Task.sleep(for: .milliseconds(10))
        }
        while firstLibrary.exifLoadProgress != nil || firstLibrary.photoMetadata.count < firstLibrary.photoSets.count {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(manager.canApplyConfirmedTags)

        // Closing the owning main window flips canApplyConfirmedTags false and suppresses posting.
        let countBeforeClose = receivedObjects.count
        firstWindow.close()
        #expect(!manager.canApplyConfirmedTags)
        manager.requestConfirmedTags(for: firstLibrary)
        #expect(receivedObjects.count == countBeforeClose)

        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: secondWindow)
        #expect(manager.activeViewModel === secondLibrary)
        #expect(manager.canApplyConfirmedTags)

        await firstLibrary.tagStore.waitForSave()
        await secondLibrary.tagStore.waitForSave()
        await thirdLibrary.tagStore.waitForSave()
    }

    @Test func remainingPhotosCountsIncompleteAndFailedPassesWhenIdle() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("People")
        let models = root.appendingPathComponent("Models")
        let selection = FaceModelSelection()
        let color = CGColor(red: 0.4, green: 0.5, blue: 0.6, alpha: 1)

        let visionOnlyURL = root.appendingPathComponent("visionOnly.jpg")
        let yuNetOnlyURL = root.appendingPathComponent("yuNetOnly.jpg")
        let completeURL = root.appendingPathComponent("complete.jpg")
        let failedURL = root.appendingPathComponent("failed.jpg")
        for url in [visionOnlyURL, yuNetOnlyURL, completeURL, failedURL] {
            try writeJPEG(width: 64, height: 64, color: color, to: url)
        }

        let visionOnly = PhotoSet(baseName: "visionOnly", mediaFiles: [visionOnlyURL], editPath: nil)
        let yuNetOnly = PhotoSet(baseName: "yuNetOnly", mediaFiles: [yuNetOnlyURL], editPath: nil)
        let complete = PhotoSet(baseName: "complete", mediaFiles: [completeURL], editPath: nil)
        let failed = PhotoSet(baseName: "failed", mediaFiles: [failedURL], editPath: nil)

        let scanner = PeopleScanner()
        let (visionFile, _) = try await scanner.lookup(visionOnlyURL, in: store, selection: selection, directory: models)
        let (yuNetFile, _) = try await scanner.lookup(yuNetOnlyURL, in: store, selection: selection, directory: models)
        let (completeFile, _) = try await scanner.lookup(completeURL, in: store, selection: selection, directory: models)
        let (failedFile, _) = try await scanner.lookup(failedURL, in: store, selection: selection, directory: models)

        let face1 = try syntheticFace()
        let face2 = try syntheticFace()
        let face3 = try syntheticFace()
        try PhotoReview(faces: [face1], completed: [.vision]).write(to: visionFile)
        try PhotoReview(faces: [face2], completed: [.yuNet]).write(to: yuNetFile)
        try PhotoReview(faces: [face3], completed: [.vision, .yuNet]).write(to: completeFile)
        try Data("corrupt plist".utf8).write(to: failedFile)

        let review = PeopleReview(store: store)
        await review.scan([visionOnly, yuNetOnly, complete, failed], selection: selection, directory: models, paused: true)
        #expect(review.faces[visionOnly.id]?.count == 1)
        #expect(review.faces[yuNetOnly.id]?.count == 1)
        #expect(review.remainingPhotos(total: 4) == 2)
        #expect(review.remainingPhotos(total: 5) == 3)

        try PhotoReview(faces: [face1], completed: [.vision, .yuNet]).write(to: visionFile)
        try PhotoReview(faces: [face2], completed: [.vision, .yuNet]).write(to: yuNetFile)
        await review.scan([visionOnly, yuNetOnly, complete, failed], selection: selection, directory: models, paused: true)
        #expect(review.remainingPhotos(total: 4) == 0)
    }

    @Test func pendingConfirmedTagCountMatchesPlanAcrossStates() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try library(at: root)
        let photos = model.photoSets
        let peopleDir = model.tagStore.peopleDirectory
        let models = root.appendingPathComponent("Models")
        let selection = FaceModelSelection()

        // Empty state before any confirmations exist.
        #expect(model.pendingConfirmedTagCount() == 0)
        #expect(model.confirmedTagPlan().isEmpty)

        let scanner = PeopleScanner()
        let url0 = try #require(photos[0].preferredPreviewURL)
        let url1 = try #require(photos[1].preferredPreviewURL)
        let url2 = try #require(photos[2].preferredPreviewURL)
        let (file0, _) = try await scanner.lookup(url0, in: peopleDir, selection: selection, directory: models)
        let (file1, _) = try await scanner.lookup(url1, in: peopleDir, selection: selection, directory: models)
        let (file2, _) = try await scanner.lookup(url2, in: peopleDir, selection: selection, directory: models)
        let face0a = try syntheticFace()
        let face0b = try syntheticFace()
        let face1 = try syntheticFace()
        let face2 = try syntheticFace()
        try PhotoReview(faces: [face0a, face0b], confirmed: [face0a.id: "Alex", face0b.id: "Sam"], completed: [.vision, .yuNet]).write(to: file0)
        try PhotoReview(faces: [face1], confirmed: [face1.id: "Alex"], completed: [.vision, .yuNet]).write(to: file1)
        try PhotoReview(faces: [face2], completed: [.vision, .yuNet]).write(to: file2)

        await model.peopleReview.scan(photos, selection: selection, directory: models, paused: true)
        #expect(model.pendingConfirmedTagCount() == 2)
        #expect(model.pendingConfirmedTagCount() == model.confirmedTagPlan().count)

        let peopleCategory = model.tagStore.addCategory(name: "People")
        let alexLower = model.tagStore.addTag(name: "alex", categoryID: peopleCategory.id)
        let sam = model.tagStore.addTag(name: "Sam", categoryID: peopleCategory.id)

        // Photo 0 has Alex applied (different case) while Sam is still missing.
        model.tagStore.setTags([alexLower.id], for: photos[0].id)
        #expect(model.pendingConfirmedTagCount() == 2)
        #expect(model.pendingConfirmedTagCount() == model.confirmedTagPlan().count)

        // Photo 0 is now fully applied; only photo 1 remains pending.
        model.tagStore.setTags([alexLower.id, sam.id], for: photos[0].id)
        #expect(model.pendingConfirmedTagCount() == 1)
        #expect(model.pendingConfirmedTagCount() == model.confirmedTagPlan().count)

        // Both photos are fully applied.
        model.tagStore.setTags([alexLower.id], for: photos[1].id)
        #expect(model.pendingConfirmedTagCount() == 0)
        #expect(model.pendingConfirmedTagCount() == model.confirmedTagPlan().count)

        await model.tagStore.waitForSave()
    }

    @Test func reviewablePhotosExcludesPhotosWithoutDetectedFaces() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try library(at: root)
        let photos = model.photoSets
        let peopleDir = model.tagStore.peopleDirectory
        let models = root.appendingPathComponent("Models")
        let selection = FaceModelSelection()

        let scanner = PeopleScanner()
        let url0 = try #require(photos[0].preferredPreviewURL)
        let url1 = try #require(photos[1].preferredPreviewURL)
        let (file0, _) = try await scanner.lookup(url0, in: peopleDir, selection: selection, directory: models)
        let (file1, _) = try await scanner.lookup(url1, in: peopleDir, selection: selection, directory: models)

        // Photo 0: scanned with 0 faces (even if tagged with a People keyword).
        // Photo 1: scanned with 1 confirmed face ("Alex").
        // Photo 2: not yet scanned (no record).
        let face1 = try syntheticFace()
        try PhotoReview(faces: [], completed: [.vision, .yuNet]).write(to: file0)
        try PhotoReview(faces: [face1], confirmed: [face1.id: "Alex"], completed: [.vision, .yuNet]).write(to: file1)

        let peopleCategory = model.tagStore.addCategory(name: "People")
        let alex = model.tagStore.addTag(name: "Alex", categoryID: peopleCategory.id)
        model.tagStore.setTags([alex.id], for: photos[0].id)

        let review = model.peopleReview
        await review.scan(photos, selection: selection, directory: models, paused: true)

        #expect(!review.hasDetectedFaces(for: photos[0].id))
        #expect(review.hasDetectedFaces(for: photos[1].id))
        #expect(!review.hasDetectedFaces(for: photos[2].id))

        let photosWithFaces = photos.filter { review.hasDetectedFaces(for: $0.id) }
        let groups = review.people(in: photosWithFaces)
        #expect(groups["Alex"] == [photos[1].id])
        #expect(review.reviewablePhotos(in: photos, groups: groups).map(\.id) == [photos[1].id])

        // Initial auto-focus picks the first photo with faces rather than photo 0 (0 faces).
        #expect(review.focused == photos[1].id)

        // Filtering by person keeps only photos with detected faces.
        review.person = "Alex"
        #expect(review.reviewablePhotos(in: photos, groups: groups).map(\.id) == [photos[1].id])

        // Explicit Shift-P inspection of a 0-face photo is preserved across rescans.
        review.inspect(photos[0].id)
        await review.scan(photos, selection: selection, directory: models, paused: true)
        #expect(review.focused == photos[0].id)

        await model.tagStore.waitForSave()
    }

    @Test func photoFilterSupportsNoneConfirmedAndHasUnconfirmed() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TagStore(storeURL: root.appendingPathComponent("tags.json"))
        let model = PhotoLibraryViewModel(
            tagStore: store,
            packLibrary: TagPackLibrary(storeURL: root.appendingPathComponent("tag-packs.json"))
        )
        let photos = try ["zero", "unreviewed", "partial", "resolved", "allIgnored"].map { name -> PhotoSet in
            let url = root.appendingPathComponent(name + ".jpg")
            try ImageFixture.writeJPEG(to: url, cameraModel: "Test", lensModel: "Lens", iso: 100)
            return PhotoSet(baseName: name, mediaFiles: [url], editPath: nil)
        }
        model.photoSets = photos

        let peopleDir = store.peopleDirectory
        let models = root.appendingPathComponent("Models")
        let selection = FaceModelSelection()
        let scanner = PeopleScanner()

        func writeRecord(_ index: Int, faces: [ReviewFace], confirmed: [UUID: String] = [:], ignored: Set<UUID> = []) async throws {
            let url = try #require(photos[index].preferredPreviewURL)
            let (file, _) = try await scanner.lookup(url, in: peopleDir, selection: selection, directory: models)
            try PhotoReview(faces: faces, confirmed: confirmed, ignored: ignored, completed: [.vision, .yuNet]).write(to: file)
        }

        let u1 = try syntheticFace(), u2 = try syntheticFace()
        let p1 = try syntheticFace(), p2 = try syntheticFace()
        let r1 = try syntheticFace()
        let i1 = try syntheticFace()

        try await writeRecord(0, faces: [])
        try await writeRecord(1, faces: [u1, u2])
        try await writeRecord(2, faces: [p1, p2], confirmed: [p1.id: "Alex"])
        try await writeRecord(3, faces: [r1], confirmed: [r1.id: "Alex"])
        try await writeRecord(4, faces: [i1], ignored: [i1.id])

        let review = model.peopleReview
        await review.scan(photos, selection: selection, directory: models, paused: true)

        let photosWithFaces = photos.filter { review.hasDetectedFaces(for: $0.id) }
        let groups = review.people(in: photosWithFaces)

        review.photoFilter = .allWithFaces
        #expect(review.reviewablePhotos(in: photos, groups: groups).map(\.id) == [photos[1].id, photos[2].id, photos[3].id, photos[4].id])

        review.photoFilter = .noneConfirmed
        #expect(review.reviewablePhotos(in: photos, groups: groups).map(\.id) == [photos[1].id])

        review.photoFilter = .hasUnconfirmed
        #expect(review.reviewablePhotos(in: photos, groups: groups).map(\.id) == [photos[1].id, photos[2].id])

        review.person = "Alex"
        #expect(review.photoFilter == .person("Alex"))
        #expect(review.reviewablePhotos(in: photos, groups: groups).map(\.id) == [photos[2].id, photos[3].id])

        review.inspect(photos[0].id)
        #expect(review.photoFilter == .allWithFaces)
        #expect(review.person == nil)
        #expect(review.focused == photos[0].id)
        #expect(review.inspectedPhotoID == photos[0].id)

        // Switching sidebar filter clears explicit inspection and focuses first matching photo.
        review.selectFilter(.noneConfirmed, in: photos, groups: groups)
        #expect(review.inspectedPhotoID == nil)
        #expect(review.focused == photos[1].id)

        // If a non-inspected focused photo loses its faces on rescan, focus respects the active filter.
        try await writeRecord(1, faces: [])
        await review.scan(photos, selection: selection, directory: models, paused: true)
        #expect(review.focused == nil)

        review.photoFilter = .hasUnconfirmed
        await review.scan(photos, selection: selection, directory: models, paused: true)
        #expect(review.focused == photos[2].id)

        await store.waitForSave()
    }

    @Test func closeUpArrowKeysStepBetweenFacesUnlessEditingText() {
        // Right arrow advances from 0 -> 1 -> 2, and stops at the last face.
        #expect(FaceCloseUpKeyNavigation.targetIndex(keyCode: 124, modifiers: [], isEditingText: false, index: 0, count: 3) == 1)
        #expect(FaceCloseUpKeyNavigation.targetIndex(keyCode: 124, modifiers: [], isEditingText: false, index: 1, count: 3) == 2)
        #expect(FaceCloseUpKeyNavigation.targetIndex(keyCode: 124, modifiers: [], isEditingText: false, index: 2, count: 3) == nil)

        // Left arrow steps backward from 2 -> 1 -> 0, and stops at 0.
        #expect(FaceCloseUpKeyNavigation.targetIndex(keyCode: 123, modifiers: [], isEditingText: false, index: 2, count: 3) == 1)
        #expect(FaceCloseUpKeyNavigation.targetIndex(keyCode: 123, modifiers: [], isEditingText: false, index: 0, count: 3) == nil)

        // Ignored while editing text in the name field or when modifier keys are held.
        #expect(FaceCloseUpKeyNavigation.targetIndex(keyCode: 124, modifiers: [], isEditingText: true, index: 0, count: 3) == nil)
        #expect(FaceCloseUpKeyNavigation.targetIndex(keyCode: 123, modifiers: [.command], isEditingText: false, index: 1, count: 3) == nil)
        #expect(FaceCloseUpKeyNavigation.targetIndex(keyCode: 124, modifiers: [.shift], isEditingText: false, index: 0, count: 3) == nil)

        // Single-face photo and unrelated keys do not navigate.
        #expect(FaceCloseUpKeyNavigation.targetIndex(keyCode: 124, modifiers: [], isEditingText: false, index: 0, count: 1) == nil)
        #expect(FaceCloseUpKeyNavigation.targetIndex(keyCode: 36, modifiers: [], isEditingText: false, index: 0, count: 3) == nil)
    }

    @Test func renamePersonFixesSpellingMergesAndPersistsAcrossReload() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try library(at: root)
        let photos = model.photoSets
        let peopleDir = model.tagStore.peopleDirectory
        let models = root.appendingPathComponent("Models")
        let selection = FaceModelSelection()
        let scanner = PeopleScanner()

        let url0 = try #require(photos[0].preferredPreviewURL)
        let url1 = try #require(photos[1].preferredPreviewURL)
        let url2 = try #require(photos[2].preferredPreviewURL)
        let (file0, _) = try await scanner.lookup(url0, in: peopleDir, selection: selection, directory: models)
        let (file1, _) = try await scanner.lookup(url1, in: peopleDir, selection: selection, directory: models)
        let (file2, _) = try await scanner.lookup(url2, in: peopleDir, selection: selection, directory: models)

        let f0 = try syntheticFace()
        let f1 = try syntheticFace()
        let f2 = try syntheticFace()
        try PhotoReview(faces: [f0], confirmed: [f0.id: "Alxe"], completed: [.vision, .yuNet]).write(to: file0)
        try PhotoReview(faces: [f1], confirmed: [f1.id: "Alxe"], completed: [.vision, .yuNet]).write(to: file1)
        try PhotoReview(faces: [f2], confirmed: [f2.id: "Alex"], completed: [.vision, .yuNet]).write(to: file2)

        let review = model.peopleReview
        await review.scan(photos, selection: selection, directory: models, paused: true)
        review.addGroup("Varsity")
        review.setMembers([f0.id], in: "Varsity", included: true)

        #expect(review.confirmedFaceCount(for: "Alxe") == (faces: 2, photos: 2))
        #expect(review.confirmedFaceCount(for: "Alex") == (faces: 1, photos: 1))

        // Fix spelling into a new name first while filtering on the old name.
        review.person = "Alxe"
        let renamed = review.renamePerson(from: "Alxe", to: "Alexx")
        #expect(renamed == 2)
        #expect(review.person == "Alexx")
        #expect(review.confirmed[f0.id] == "Alexx")
        #expect(review.confirmed[f1.id] == "Alexx")
        #expect(review.groups["Varsity"]?.contains(f0.id) == true)

        // Merge "Alexx" into existing "Alex".
        let merged = review.renamePerson(from: "Alexx", to: "Alex")
        #expect(merged == 2)
        #expect(review.person == "Alex")
        #expect(review.confirmedFaceCount(for: "Alexx") == (faces: 0, photos: 0))
        #expect(review.confirmedFaceCount(for: "Alex") == (faces: 3, photos: 3))

        // Case-only spelling fix ("Alex" -> "ALEX") updates exact casing.
        let recased = review.renamePerson(from: "Alex", to: "ALEX")
        #expect(recased == 3)
        #expect(review.person == "ALEX")
        #expect(review.confirmed[f2.id] == "ALEX")

        // Verify persistence across reload and that XMP sidecars were untouched.
        let reloaded = PeopleReview(store: peopleDir)
        await reloaded.scan(photos, selection: selection, directory: models, paused: true)
        #expect(reloaded.confirmed[f0.id] == "ALEX")
        #expect(reloaded.confirmed[f1.id] == "ALEX")
        #expect(reloaded.confirmed[f2.id] == "ALEX")
        #expect(reloaded.groups["Varsity"]?.contains(f0.id) == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.hasSuffix(".xmp") })

        await model.tagStore.waitForSave()
    }

    @Test func renamePersonPreviewsOnlyConfirmedNamesAndCountsSharedPhotosOnce() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try library(at: root)
        let photo = model.photoSets[0]
        let models = root.appendingPathComponent("Models")
        let url = try #require(photo.preferredPreviewURL)
        let (file, _) = try await PeopleScanner().lookup(url, in: model.tagStore.peopleDirectory,
                                                        selection: .init(), directory: models)
        let first = try syntheticFace(), second = try syntheticFace()
        try PhotoReview(faces: [first, second], confirmed: [first.id: "Alxe", second.id: "Alex"],
                        completed: [.vision, .yuNet]).write(to: file)
        let category = model.tagStore.addCategory(name: "People")
        let tag = model.tagStore.addTag(name: "Alexandra", categoryID: category.id)
        model.tagStore.setTags([tag.id], for: photo.id)
        let review = model.peopleReview
        await review.scan([photo], selection: .init(), directory: models, paused: true)
        #expect(review.people(in: [photo])["Alexandra"] == nil)
        #expect(review.confirmedPersonNames == ["Alex", "Alxe"])
        #expect(review.renameDestination(from: "Alxe", to: " alex ") == "Alex")
        #expect(review.renameDestination(from: "Alex", to: "ALEX") == "ALEX")
        #expect(review.confirmedFaceCount(for: "Alxe", including: "Alex") == (faces: 2, photos: 1))
        #expect(review.renamePerson(from: "Alxe", to: " alex ") == 1)
        #expect(review.confirmedPersonNames == ["Alex"])
        #expect(review.confirmed[first.id] == "Alex")
        #expect(review.confirmed[second.id] == "Alex")
        await model.tagStore.waitForSave()
    }

    @Test func renamePersonIgnoresNoOpsUpdatesSuggestionsAndLeavesTagsAlone() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try library(at: root)
        let photos = model.photoSets
        let peopleDir = model.tagStore.peopleDirectory
        let models = root.appendingPathComponent("Models")
        let selection = FaceModelSelection()
        let scanner = PeopleScanner()

        let url0 = try #require(photos[0].preferredPreviewURL)
        let url1 = try #require(photos[1].preferredPreviewURL)
        let (file0, _) = try await scanner.lookup(url0, in: peopleDir, selection: selection, directory: models)
        let (file1, _) = try await scanner.lookup(url1, in: peopleDir, selection: selection, directory: models)

        // Two confirmed faces of the same misspelled person on one photo, plus an unconfirmed matching face on photo 1.
        let f0a = try syntheticFace()
        let f0b = try syntheticFace()
        let unconfirmed = try syntheticFace()
        try PhotoReview(faces: [f0a, f0b], confirmed: [f0a.id: "Alxe", f0b.id: "Alxe"], completed: [.vision, .yuNet]).write(to: file0)
        try PhotoReview(faces: [unconfirmed], completed: [.vision, .yuNet]).write(to: file1)

        // Existing People tag in TagStore should stay completely untouched by People rename.
        let peopleCategory = model.tagStore.addCategory(name: "People")
        let typoTag = model.tagStore.addTag(name: "Alxe", categoryID: peopleCategory.id)
        model.tagStore.setTags([typoTag.id], for: photos[0].id)
        let xmp = XMPTaggingService()
        try xmp.applyTagNames(["Alxe"], to: photos[0])

        let review = model.peopleReview
        await review.scan(photos, selection: selection, directory: models, paused: true)

        #expect(review.confirmedFaceCount(for: "Alxe") == (faces: 2, photos: 1))
        #expect(review.suggestion(for: unconfirmed)?.name == "Alxe")

        // No-op inputs return 0 and preserve existing state.
        #expect(review.renamePerson(from: "Alxe", to: "") == 0)
        #expect(review.renamePerson(from: "Alxe", to: "   ") == 0)
        #expect(review.renamePerson(from: "Alxe", to: " Alxe ") == 0)
        #expect(review.renamePerson(from: "Nobody", to: "Alex") == 0)
        #expect(review.confirmed[f0a.id] == "Alxe")

        // Rename trims surrounding whitespace, updates suggestions immediately, and leaves TagStore tags alone.
        #expect(review.renamePerson(from: "Alxe", to: "  Alex  ") == 2)
        #expect(review.confirmedFaceCount(for: "Alxe") == (faces: 0, photos: 0))
        #expect(review.confirmedFaceCount(for: "Alex") == (faces: 2, photos: 1))
        #expect(review.suggestion(for: unconfirmed)?.name == "Alex")
        #expect(model.tagStore.assignedTags(for: photos[0].id).map(\.name) == ["Alxe"])
        #expect(xmp.readSidecarData(from: photos[0]).tags == ["Alxe"])
        let reopened = PeopleReview(store: peopleDir)
        await reopened.scan(photos, selection: selection, directory: models, paused: true)
        #expect(reopened.people(in: photos) == ["Alex": [photos[0].id]])
        #expect(reopened.autocompleteNames(matching: "Al") == ["Alex"])

        await model.tagStore.waitForSave()
    }

    @Test func faceSetSelectionHelperSupportsDragPaintAndShiftRange() {
        let ids = (0..<6).map { _ in UUID() }

        // Width 360 with 108pt tiles + 10pt spacing fits 3 columns -> 2 rows.
        #expect(FaceSetSelectionHelper.columnCount(forWidth: 360) == 3)
        #expect(FaceSetSelectionHelper.tileIndex(at: CGPoint(x: 10, y: 10), containerWidth: 360, count: ids.count) == 0)
        #expect(FaceSetSelectionHelper.tileIndex(at: CGPoint(x: 130, y: 10), containerWidth: 360, count: ids.count) == 1)
        #expect(FaceSetSelectionHelper.tileIndex(at: CGPoint(x: 260, y: 130), containerWidth: 360, count: ids.count) == 5)
        // Out of bounds / empty space returns nil.
        #expect(FaceSetSelectionHelper.tileIndex(at: CGPoint(x: -5, y: 10), containerWidth: 360, count: ids.count) == nil)
        #expect(FaceSetSelectionHelper.tileIndex(at: CGPoint(x: 10, y: 300), containerWidth: 360, count: ids.count) == nil)
        #expect(FaceSetSelectionHelper.tileIndex(at: CGPoint(x: 10, y: 10), containerWidth: 360, count: 0) == nil)

        // Drag-paint exclude with visited deduplication.
        var excluded = Set<UUID>()
        var visited = Set<UUID>()
        #expect(FaceSetSelectionHelper.applyDragStep(to: ids[0], mode: .exclude, visited: &visited, excluded: &excluded))
        #expect(FaceSetSelectionHelper.applyDragStep(to: ids[1], mode: .exclude, visited: &visited, excluded: &excluded))
        #expect(!FaceSetSelectionHelper.applyDragStep(to: ids[0], mode: .exclude, visited: &visited, excluded: &excluded))
        #expect(excluded == [ids[0], ids[1]])

        // Drag-paint include restores faces.
        visited.removeAll()
        #expect(FaceSetSelectionHelper.applyDragStep(to: ids[1], mode: .include, visited: &visited, excluded: &excluded))
        #expect(excluded == [ids[0]])

        // Forward shift-range across rows (index 1 -> 4).
        FaceSetSelectionHelper.applyRange(from: ids[1], to: ids[4], in: ids, excluded: &excluded, exclude: true)
        #expect(excluded == [ids[0], ids[1], ids[2], ids[3], ids[4]])

        // Backward shift-range restore across rows (index 4 -> 2).
        FaceSetSelectionHelper.applyRange(from: ids[4], to: ids[2], in: ids, excluded: &excluded, exclude: false)
        #expect(excluded == [ids[0], ids[1]])
    }

    @Test func batchedLinkFacesAndUndoPersistCleanlyAcrossPhotos() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeJPEG(width: 64, height: 64, color: CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1), to: root.appendingPathComponent("a.jpg"))
        try writeJPEG(width: 64, height: 64, color: CGColor(red: 0.8, green: 0.4, blue: 0.2, alpha: 1), to: root.appendingPathComponent("b.jpg"))
        try writeJPEG(width: 64, height: 64, color: CGColor(red: 0.2, green: 0.8, blue: 0.4, alpha: 1), to: root.appendingPathComponent("c.jpg"))

        let model = try library(at: root)
        let photos = model.photoSets
        let peopleDir = model.tagStore.peopleDirectory
        let models = root.appendingPathComponent("Models")
        let selection = FaceModelSelection()
        let scanner = PeopleScanner()

        let faces = try [syntheticFace(), syntheticFace(), syntheticFace()]
        for (index, photo) in photos.prefix(3).enumerated() {
            let url = try #require(photo.preferredPreviewURL)
            let (file, _) = try await scanner.lookup(url, in: peopleDir, selection: selection, directory: models)
            try PhotoReview(faces: [faces[index]], completed: [.vision, .yuNet]).write(to: file)
        }

        let review = model.peopleReview
        await review.scan(photos, selection: selection, directory: models, paused: true)

        let ids = Set(faces.map(\.id))
        let linkedKey = try #require(review.linkFaces(ids, name: "Sam"))
        #expect(review.canUndoLink)
        #expect(review.linkedFaces[linkedKey] == ids)
        for face in faces {
            #expect(review.confirmed[face.id] == "Sam")
        }

        // Verify persisted state after reload.
        let reloadedAfterLink = PeopleReview(store: peopleDir)
        await reloadedAfterLink.scan(photos, selection: selection, directory: models, paused: true)
        for face in faces {
            #expect(reloadedAfterLink.confirmed[face.id] == "Sam")
        }

        // Verify Undo Last Set restores both in-memory and persisted state.
        review.undoLink()
        #expect(!review.canUndoLink)
        #expect(review.linkedFaces[linkedKey] == nil)
        for face in faces {
            #expect(review.confirmed[face.id] == nil)
        }

        let reloadedAfterUndo = PeopleReview(store: peopleDir)
        await reloadedAfterUndo.scan(photos, selection: selection, directory: models, paused: true)
        for face in faces {
            #expect(reloadedAfterUndo.confirmed[face.id] == nil)
        }

        await model.tagStore.waitForSave()
    }
}
