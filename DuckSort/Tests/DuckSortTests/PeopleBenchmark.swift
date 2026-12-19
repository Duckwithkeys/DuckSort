import Foundation
import Testing
@testable import DuckSort

/// Run separately with DUCKSORT_PEOPLE_BENCHMARK pointing to a private TSV.
/// Rows contain sortable session, pipe-separated keywords and absolute photo path.
/// Keep photos, identities and embeddings out of test output.
struct PeopleBenchmark {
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
