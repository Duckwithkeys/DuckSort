import Foundation
import Testing
import Accelerate
@testable import DuckSort

/// Run separately with DUCKSORT_PEOPLE_BENCHMARK pointing to a private TSV.
/// Rows contain sortable session, pipe-separated keywords and absolute photo path.
/// Keep photos, identities and embeddings out of test output.
struct PeopleBenchmark {
    @Test func detectionsMatchOneToOneInSourceCoordinates() {
        let a = CGRect(x: 0.1, y: 0.25, width: 0.2, height: 0.2)
        let b = a.offsetBy(dx: 0.4, dy: 0)
        let apple = [b, a.offsetBy(dx: 0.07, dy: 0), a]
        #expect(Self.pairs([a, b], apple, minimum: 0.3) == [0: 2, 1: 0])
        #expect(Self.pairs([a, a], [a], minimum: 0.3).count == 1)
        #expect(Self.pairs([a], [apple[1]], minimum: 0.5).isEmpty)
        #expect(Self.pairs([a], [apple[1]], minimum: 0.3) == [0: 0])
    }

    private static func pairs(_ original: [CGRect], _ detected: [CGRect], minimum: CGFloat) -> [Int: Int] {
        var candidates: [(Int, Int, CGFloat)] = []
        for (i, a) in original.enumerated() {
            for (j, b) in detected.enumerated() where a.intersects(b) {
                let overlap = a.intersection(b)
                let area = overlap.width * overlap.height
                let iou = area / (a.width * a.height + b.width * b.height - area)
                if iou >= minimum { candidates.append((i, j, iou)) }
            }
        }
        var result: [Int: Int] = [:]
        for (i, j, _) in candidates.sorted(by: { $0.2 > $1.2 }) where result[i] == nil && !result.values.contains(j) {
            result[i] = j
        }
        return result
    }

    /// Probe a local photo against an independent export. Print ranks by first example index for privacy.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_VISION_IMAGE"] != nil))
    func visionAlignment() async throws {
        let env = ProcessInfo.processInfo.environment
        let url = URL(fileURLWithPath: try #require(env["DUCKSORT_VISION_IMAGE"]))
        let directory = URL(fileURLWithPath: try #require(env["DUCKSORT_FACE_FIXTURES"])).appendingPathComponent("PeopleModels")
        let pack = try FaceExamples.read(URL(fileURLWithPath: try #require(env["DUCKSORT_FACE_EXAMPLES"])))
        let selection = FaceModelSelection(recognizer: .auraFace)
        let references = try pack.references(for: selection)
        let preview = try await FaceClusteringService.shared.detectFaces(at: url)
        print("Vision preview \(preview.map(\.boundingBox))")
        let pipeline = try FacePipeline(selection: selection, directory: directory)
        let detections = try pipeline.reviewFaces(at: url)
        print("YuNet boxes \(detections.map(\.box))")
        func report(_ embedding: FaceEmbedding, method: String) throws {
            var scores: [String: [Float]] = [:]
            for ref in references.values {
                let score = try embedding.similarity(to: ref.embedding)
                try #require(score.isFinite)
                scores[ref.name, default: []].append(score)
            }
            let ranked = scores.mapValues { $0.sorted(by: >) }.sorted { $0.value[0] > $1.value[0] }
            for (name, matches) in ranked.prefix(3) {
                let index = try #require(pack.examples.firstIndex { $0.name == name })
                print("Aura \(method) example \(index) scores \(matches.prefix(3)) of \(matches.count)")
            }
        }
        for detection in detections { try report(detection.embedding, method: "YuNet") }
        let results = try pipeline.visionFaces(at: url)
        print("Vision full \(results.map(\.box))")
        for result in results { try report(try #require(result.embedding), method: "Vision") }
    }

    private struct Trial {
        let photo: Int
        let name: String
        let original: FaceEmbedding
        let vision: FaceEmbedding?
    }

    private func evaluate(_ trials: [Trial], usingVision: Bool, gallery: [Trial], visionGallery: Bool) {
        var eligible = 0, scored = 0, correct = 0, accepted = 0, wrong = 0, review = 0, wrongReview = 0
        for trial in trials {
            let others = gallery.filter { $0.photo != trial.photo && (!visionGallery || $0.vision != nil) }
            guard others.contains(where: { $0.name == trial.name }) else { continue }
            eligible += 1
            guard let query = usingVision ? trial.vision : trial.original else { continue }
            scored += 1
            var scores: [String: [Float]] = [:]
            for other in others {
                guard let ref = visionGallery ? other.vision : other.original else { continue }
                scores[other.name, default: []].append(vDSP.dot(query.values, ref.values))
            }
            let ranked = scores.mapValues { $0.sorted(by: >) }.sorted { $0.value[0] > $1.value[0] }
            guard let best = ranked.first else { continue }
            let hit = best.key == trial.name
            if hit { correct += 1 }
            if best.value[0] >= 0.60 {
                accepted += 1
                if !hit { wrong += 1 }
            }
            if best.value[0] >= 0.60 || (best.value.count > 1 && best.value[1] >= 0.45) {
                review += 1
                if !hit { wrongReview += 1 }
            }
        }
        print("Face scores vision=\(usingVision) visionGallery=\(visionGallery) eligible=\(eligible) scored=\(scored) correct=\(correct) accepted=\(accepted) wrong=\(wrong) review=\(review) wrongReview=\(wrongReview)")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_VISION_LIBRARY"] != nil))
    func visionCoverage() async throws {
        let env = ProcessInfo.processInfo.environment
        let root = URL(fileURLWithPath: try #require(env["DUCKSORT_VISION_LIBRARY"]))
        let store = env["DUCKSORT_BEFORE_VISION"].map { URL(fileURLWithPath: $0) } ?? root.appendingPathComponent("People")
        let directory = URL(fileURLWithPath: try #require(env["DUCKSORT_FACE_FIXTURES"])).appendingPathComponent("PeopleModels")
        let pack = try FaceExamples.read(URL(fileURLWithPath: try #require(env["DUCKSORT_FACE_EXAMPLES"])))
        let selection = FaceModelSelection(recognizer: .auraFace)
        let refs = try pack.references(for: selection)
        let urls = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Photos"),
            includingPropertiesForKeys: nil).filter { ["jpg", "jpeg", "heic"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.path < $1.path }
        let scanner = PeopleScanner()
        let pipeline = try FacePipeline(selection: selection, directory: directory)
        var trials: [Trial] = []
        var original = 0, vision = 0, paired = 0, pairedStrict = 0, confirmed = 0, strict = 0
        var missingLandmarks = 0, visionEmpty = 0, originalEmpty = 0, gained = 0, lost = 0
        var samples = 0, visionTime = Duration.zero, baselineTime = Duration.zero, totalTime = Duration.zero
        var seen = Set<UUID>()
        var extraConfident = 0
        for (index, url) in urls.enumerated() {
            let (_, saved) = try await scanner.lookup(url, in: store,
                                                      selection: selection, directory: directory)
            let record = try #require(saved)
            try #require(record.completed == nil || record.completed == [.yuNet], "Use a YuNet-only snapshot")
            let boxes = record.faces.map(\.box)
            let sample = index % 30 == 15
            func baseline() throws -> Duration {
                let start = ContinuousClock.now
                _ = try autoreleasepool { try pipeline.reviewFaces(at: url) }
                return start.duration(to: .now)
            }
            if sample && samples.isMultiple(of: 2) { baselineTime += try baseline() }
            let start = ContinuousClock.now
            let observations = try autoreleasepool { try pipeline.visionFaces(at: url) }
            let elapsed = start.duration(to: .now)
            totalTime += elapsed
            if sample {
                if !samples.isMultiple(of: 2) { baselineTime += try baseline() }
                visionTime += elapsed
                samples += 1
            }
            let detections = observations.map(\.box)
            let matches = Self.pairs(boxes, detections, minimum: 0.30)
            let tighter = Self.pairs(boxes, detections, minimum: 0.50)
            original += boxes.count
            vision += observations.count
            missingLandmarks += observations.filter { $0.embedding == nil }.count
            paired += matches.count
            pairedStrict += tighter.count
            if observations.isEmpty { visionEmpty += 1 }
            if boxes.isEmpty { originalEmpty += 1 }
            if boxes.isEmpty && !observations.isEmpty { gained += 1 }
            if !boxes.isEmpty && observations.isEmpty { lost += 1 }
            for (i, face) in record.faces.enumerated() {
                guard let ref = refs[face.id] else { continue }
                try #require(seen.insert(face.id).inserted)
                try #require(record.confirmed[face.id] == ref.name)
                if matches[i] != nil { confirmed += 1 }
                if tighter[i] != nil { strict += 1 }
                trials.append(Trial(photo: index, name: ref.name, original: face.embedding,
                                    vision: matches[i].flatMap { observations[$0].embedding }))
            }
            for (i, observation) in observations.enumerated() where !matches.values.contains(i) {
                guard let vector = observation.embedding else { continue }
                if refs.contains(where: { record.confirmed[$0.key] == nil && vDSP.dot(vector.values, $0.value.embedding.values) >= 0.60 }) {
                    extraConfident += 1
                }
            }
            if (index + 1).isMultiple(of: 200) {
                print("Vision progress \(index + 1)/\(urls.count) confirmed=\(confirmed)/\(trials.count) time=\(totalTime)")
            }
        }
        try #require(seen == Set(refs.keys))
        print("Vision totals photos=\(urls.count) original=\(original) vision=\(vision) paired=\(paired) strict=\(pairedStrict) missingLandmarks=\(missingLandmarks) extraConfident=\(extraConfident)")
        print("Vision coverage confirmed=\(confirmed)/\(trials.count) strict=\(strict) originalEmpty=\(originalEmpty) visionEmpty=\(visionEmpty) gained=\(gained) lost=\(lost)")
        print("Vision timing samples=\(samples) original=\(baselineTime) vision=\(visionTime) full=\(totalTime)")
        evaluate(trials, usingVision: false, gallery: trials, visionGallery: false)
        evaluate(trials, usingVision: true, gallery: trials, visionGallery: false)
        evaluate(trials.filter { $0.vision != nil }, usingVision: false, gallery: trials, visionGallery: false)
        evaluate(trials, usingVision: true, gallery: trials, visionGallery: true)
    }

    struct Photo {
        let session: String
        let label: String?
        let team: Bool
        let url: URL

        init(_ row: Substring) throws {
            let fields = row.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 3, !fields[0].isEmpty, fields[2].hasPrefix("/") else {
                throw CocoaError(.fileReadCorruptFile)
            }
            session = String(fields[0])
            let tags = fields[1].split(separator: "|")
            team = tags.contains("Team")
            let names = tags.filter { $0 != "Team" }
            label = names.count == 1 ? String(names[0]) : nil
            url = URL(fileURLWithPath: String(fields[2]))
        }
    }

    @Test func labels() throws {
        #expect(try Photo("1\t\t/a").label == nil)
        #expect(try Photo("1\tTeam\t/a").label == nil)
        #expect(try Photo("1\tTeam|Alex\t/a").label == "Alex")
        #expect(try Photo("1\tTeam|Alex\t/a").team)
        #expect(try Photo("1\tAlex|Sam\t/a").label == nil)
        #expect(throws: CocoaError.self) { try Photo("1\tAlex") }
    }

    private func inputs() throws -> (URL, [Photo], [String]) {
        let env = ProcessInfo.processInfo.environment
        let path = try #require(env["DUCKSORT_PEOPLE_BENCHMARK"])
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("PeopleModels")
        let photos = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").map(Photo.init)
        let days = Set(photos.map(\.session)).sorted()
        try #require(days.count == 3)
        try #require(Set(photos.map(\.url)).count == photos.count)
        return (directory, photos, days)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_PEOPLE_BENCHMARK"] != nil))
    func teamPhotos() throws {
        let (directory, photos, days) = try inputs()
        let pipeline = try FacePipeline(selection: .init(recognizer: .auraFace), directory: directory)
        var references: [FaceEmbedding] = []
        for photo in photos where photo.session == days.first && !photo.team {
            guard photo.label != nil else { continue }
            do {
                let face = try autoreleasepool { try pipeline.embedding(at: photo.url) }
                references.append(face)
            } catch FaceModelError.noFace { continue }
            catch FaceModelError.multipleFaces { continue }
        }
        try #require(!references.isEmpty)
        let groups = photos.filter(\.team)
        try #require(!groups.isEmpty)
        var counts: [Int] = []
        var scores: [Float] = []
        for photo in groups {
            let faces = try autoreleasepool { try pipeline.embeddings(at: photo.url) }
            counts.append(faces.count)
            for face in faces {
                let similarities = try references.map { try face.similarity(to: $0) }
                scores.append(try #require(similarities.max()))
            }
        }
        for (index, count) in counts.enumerated() where count >= 5 {
            print("Team frame \(index + 1) detections=\(count)")
        }
        print("Team photos=\(groups.count) none=\(counts.filter { $0 == 0 }.count) single=\(counts.filter { $0 == 1 }.count) multiple=\(counts.filter { $0 > 1 }.count) faces=\(scores.count) maxFaces=\(counts.max() ?? 0)")
        if !scores.isEmpty { print("Median nearest reference cosine=\(scores.sorted()[scores.count / 2])") }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_PEOPLE_BENCHMARK"] != nil))
    func crossSession() throws {
        let (directory, photos, days) = try inputs()
        for choice in FaceModelSelection.all where choice.detector == .yuNet1280 && choice.recognizer != .auraFace {
            try score(choice, directory: directory, photos: photos, days: days)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_PEOPLE_BENCHMARK"] != nil))
    func crossSessionAuraFace() throws {
        let (directory, photos, days) = try inputs()
        try score(.init(recognizer: .auraFace), directory: directory, photos: photos, days: days)
    }

    private func score(_ choice: FaceModelSelection, directory: URL, photos: [Photo], days: [String]) throws {
        let pipeline = try FacePipeline(selection: choice, directory: directory)
        var references: [(String, FaceEmbedding)] = []
        for day in days {
            let batch = photos.filter { $0.session == day }
            var none = 0, multiple = 0, unknown = 0, scored = 0, agree = 0, labeled = 0
            for photo in batch {
                do {
                    let face = try autoreleasepool { try pipeline.embedding(at: photo.url) }
                    guard let label = photo.label else { continue }
                    labeled += 1
                    if day == days.first {
                        references.append((label, face))
                        continue
                    }
                    guard references.contains(where: { $0.0 == label }) else {
                        unknown += 1
                        continue
                    }
                    let matches = try references.map { ($0.0, try face.similarity(to: $0.1)) }
                    let best = try #require(matches.max { $0.1 < $1.1 })
                    scored += 1
                    if best.0 == label { agree += 1 }
                } catch FaceModelError.noFace {
                    none += 1
                } catch FaceModelError.multipleFaces {
                    multiple += 1
                }
            }
            let single = batch.count - none - multiple
            print("\(choice.indexKey) \(day) photos=\(batch.count) single=\(single) noFace=\(none) multiple=\(multiple) singleNamed=\(labeled) gallery=\(Set(references.map { $0.0 }).count) unenrolled=\(unknown) agreement=\(agree)/\(scored)")
            try #require(!references.isEmpty)
        }
    }
}
