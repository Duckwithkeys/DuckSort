import Combine
import Foundation
import Testing
@testable import DuckSort

@Suite("Runtime Performance Benchmarks")
struct RuntimePerformanceBenchmark {
    private func measureMs(_ label: String, iterations: Int = 1, _ block: () throws -> Void) rethrows -> Double {
        let clock = ContinuousClock()
        let start = clock.now
        for _ in 0..<iterations {
            try block()
        }
        let elapsed = start.duration(to: clock.now)
        let ms = Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1e15
        print(String(format: "[BENCH] %-50s %8.2f ms", (label as NSString).utf8String!, ms))
        return ms
    }

    @Test("1. CollisionResolver.plan on 3,000 photos in one folder")
    func benchCollisionResolverPlan() throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let src = root.appendingPathComponent("src", isDirectory: true)
        let dst = root.appendingPathComponent("dst", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)

        let photos: [PhotoSet] = (0..<3000).map { i in
            let url = src.appendingPathComponent(String(format: "DSCF%05d.RAF", i))
            return PhotoSet(baseName: String(format: "DSCF%05d", i), mediaFiles: [url], editPath: nil)
        }

        _ = try measureMs("CollisionResolver.plan (3,000 photos, 1 folder)") {
            var resolver = CollisionResolver()
            for p in photos {
                _ = try resolver.plan(p, in: dst, skipIdentical: true, embedMetadata: false)
            }
        }
    }

    @Test("2. RoutedTransferService containment checks on 5,000 routed entries across 5 folders")
    func benchRoutedContainment() throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let folders = (0..<5).map { root.appendingPathComponent("Person_\($0)", isDirectory: true) }
        for f in folders {
            try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        }
        let allRouted = (0..<5000).map { folders[$0 % folders.count] }

        _ = try measureMs("RoutedTransferService verify* (5,000 entries)") {
            try RoutedTransferService.verifyContained(allRouted, under: root)
            try RoutedTransferService.verifyExistingAncestorContainment(allRouted, under: root)
            try RoutedTransferService.verifyResolvedContainment(allRouted, under: root)
        }
    }

    @Test("3. pendingConfirmedTagCount repeated 200x on 2,000 photos")
    @MainActor
    func benchPendingConfirmedTagCount() throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = PhotoLibraryViewModel.makeForTesting(in: root)
        let cat = vm.tagStore.categories.first ?? vm.tagStore.addCategory(name: "People")
        let tags = (0..<10).map { vm.tagStore.addTag(name: "Person \($0)", categoryID: cat.id) }
        let emb = try FaceEmbedding(selection: .init(), values: [1] + Array(repeating: 0, count: 127))

        var sets: [PhotoSet] = []
        sets.reserveCapacity(2000)
        var faceMap: [UUID: [ReviewFace]] = [:]
        var tagBatch: [UUID: Set<UUID>] = [:]
        var confirmBatch: [(ReviewFace, String)] = []
        for i in 0..<2000 {
            let url = root.appendingPathComponent("IMG_\(i).JPG")
            let ps = PhotoSet(baseName: "IMG_\(i)", mediaFiles: [url], editPath: nil)
            sets.append(ps)
            let f1 = ReviewFace(box: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), aspect: 1, embedding: emb)
            let f2 = ReviewFace(box: CGRect(x: 0.5, y: 0.1, width: 0.2, height: 0.2), aspect: 1, embedding: emb)
            faceMap[ps.id] = [f1, f2]
            confirmBatch.append((f1, "Person \(i % 10)"))
            confirmBatch.append((f2, "Person \((i + 1) % 10)"))
            tagBatch[ps.id] = [tags[i % 10].id]
        }
        vm.photoSets = sets
        vm.peopleReview.seedFacesForTesting(faceMap)
        for (face, name) in confirmBatch {
            vm.peopleReview.confirm(name, for: face)
        }
        vm.tagStore.setTagsBatch(tagBatch)

        var total = 0
        _ = measureMs("pendingConfirmedTagCount x200 (2,000 photos)") {
            for _ in 0..<200 {
                total += vm.pendingConfirmedTagCount()
            }
        }
        #expect(total > 0)
    }

    @Test("4. TagStore.setTagsBatch on 3,000 photos")
    @MainActor
    func benchTagStoreSetTagsBatch() throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TagStore(storeURL: root.appendingPathComponent("tags.json"))
        let cat = store.categories.first ?? store.addCategory(name: "People")
        let tag = store.addTag(name: "Alex", categoryID: cat.id)
        let batch: [UUID: Set<UUID>] = Dictionary(uniqueKeysWithValues: (0..<3000).map { _ in (UUID(), [tag.id]) })

        var publishCount = 0
        let cancellable = store.objectWillChange.sink { _ in publishCount += 1 }
        defer { _ = cancellable }

        _ = measureMs("TagStore.setTagsBatch (3,000 photos)") {
            store.setTagsBatch(batch)
        }
        print("[BENCH] TagStore.setTagsBatch objectWillChange fires: \(publishCount)")
        #expect(publishCount == 1)
        #expect(store.assignments.count == 3000)
    }

    @Test("5. PhotoLibraryViewModel.hasPhotosDirectly x200 on 3,000 photos")
    @MainActor
    func benchHasPhotosDirectly() throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = PhotoLibraryViewModel.makeForTesting(in: root)
        let folderA = root.appendingPathComponent("FolderA", isDirectory: true)
        let folderEmpty = root.appendingPathComponent("EmptyFolder", isDirectory: true)

        vm.photoSets = (0..<3000).map { i in
            let url = folderA.appendingPathComponent("IMG_\(i).RAF")
            return PhotoSet(baseName: "IMG_\(i)", mediaFiles: [url], editPath: nil)
        }

        var found = 0
        _ = measureMs("hasPhotosDirectly x200 (3,000 photos)") {
            for _ in 0..<200 {
                if vm.hasPhotosDirectly(in: folderEmpty) { found += 1 }
            }
        }
        #expect(found == 0)
    }

    @Test("6. MetadataReader.parseExifDate on 50,000 camera EXIF timestamps")
    func benchParseExifDate() {
        let samples = (0..<50_000).map { i in
            String(format: "2026:09:%02d %02d:%02d:%02d", (i % 28) + 1, i % 24, i % 60, (i * 7) % 60)
        }
        var parsed = 0
        _ = measureMs("MetadataReader.parseExifDate (50,000 EXIF dates)") {
            for s in samples {
                if MetadataReader.parseExifDate(s) != nil { parsed += 1 }
            }
        }
        #expect(parsed == 50_000)
    }

    @Test("7. PeopleReview.faceSets with 150 linked sets x 3,000 faces")
    @MainActor
    func benchPeopleFaceSets() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let review = PeopleReview(store: root)
        let emb = try FaceEmbedding(selection: .init(), values: [1] + Array(repeating: 0, count: 127))
        var photos: [PhotoSet] = []
        var faceMap: [UUID: [ReviewFace]] = [:]
        var allFaces: [ReviewFace] = []
        for i in 0..<1500 {
            let url = root.appendingPathComponent("P_\(i).JPG")
            let ps = PhotoSet(baseName: "P_\(i)", mediaFiles: [url], editPath: nil)
            photos.append(ps)
            let f1 = ReviewFace(box: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), aspect: 1, embedding: emb)
            let f2 = ReviewFace(box: CGRect(x: 0.5, y: 0.1, width: 0.2, height: 0.2), aspect: 1, embedding: emb)
            faceMap[ps.id] = [f1, f2]
            allFaces.append(f1)
            allFaces.append(f2)
        }
        review.seedFacesForTesting(faceMap)
        for s in 0..<150 {
            let slice = Set(allFaces[(s * 10)..<(s * 10 + 10)].map(\.id))
            _ = review.linkFaces(slice, name: "")
        }

        let photoIDs = photos.map(\.id)
        var count = 0
        let clock = ContinuousClock()
        let start = clock.now
        for _ in 0..<5 {
            count = await review.faceSets(in: photoIDs).count
        }
        let elapsed = start.duration(to: clock.now)
        let ms = Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1e15
        print(String(format: "[BENCH] %-50s %8.2f ms", ("PeopleReview.faceSets x5 (150 sets x 3,000 faces)" as NSString).utf8String!, ms))
        #expect(count > 0)
    }

    @Test("8. PeopleReview.suggestion(for:) x200 with 1,000 references")
    @MainActor
    func benchPeopleSuggestionRepeated() throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let review = PeopleReview(store: root)
        var faceMap: [UUID: [ReviewFace]] = [:]
        var toConfirm: [(ReviewFace, String)] = []
        for i in 0..<1000 {
            var vec = Array(repeating: Float(0), count: 128)
            vec[i % 128] = 1.0
            let emb = try FaceEmbedding(selection: .init(), values: vec)
            let f = ReviewFace(box: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), aspect: 1, embedding: emb)
            faceMap[UUID()] = [f]
            toConfirm.append((f, "Person \(i % 80)"))
        }
        var qVec = Array(repeating: Float(0), count: 128)
        qVec[5] = 1.0
        let queryFace = ReviewFace(
            box: CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2),
            aspect: 1,
            embedding: try FaceEmbedding(selection: .init(), values: qVec)
        )
        faceMap[UUID()] = [queryFace]
        review.seedFacesForTesting(faceMap)
        for (f, name) in toConfirm {
            review.confirm(name, for: f)
        }

        var hits = 0
        _ = measureMs("PeopleReview.suggestion(for:) x200 (1,000 refs)") {
            for _ in 0..<200 {
                if review.suggestion(for: queryFace) != nil { hits += 1 }
            }
        }
        #expect(hits == 200)

        var nameCount = 0
        _ = measureMs("PeopleReview.confirmedPersonNames x500 (1k refs)") {
            for _ in 0..<500 {
                nameCount = review.confirmedPersonNames.count
            }
        }
        #expect(nameCount == 80)
    }

    @Test("9. applyConfirmedTags on 60 real JPEGs on disk")
    @MainActor
    func benchApplyConfirmedTags60Photos() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = PhotoLibraryViewModel.makeForTesting(in: root.appendingPathComponent("stores", isDirectory: true))
        let imgDir = root.appendingPathComponent("imgs", isDirectory: true)
        try FileManager.default.createDirectory(at: imgDir, withIntermediateDirectories: true)

        let emb = try FaceEmbedding(selection: .init(), values: [1] + Array(repeating: 0, count: 127))
        var faceMap: [UUID: [ReviewFace]] = [:]
        var plan: [UUID: Set<String>] = [:]
        var toConfirm: [(ReviewFace, String)] = []

        for i in 0..<60 {
            let url = imgDir.appendingPathComponent(String(format: "IMG_%04d.jpg", i))
            try ImageFixture.writeJPEG(to: url, cameraModel: "X-T5", lensModel: "50mm", iso: 400)
        }
        vm.importURLs([imgDir])
        let deadline = ContinuousClock.now + .seconds(20)
        while (vm.isScanning || vm.photoMetadata.count < 60) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(vm.photoMetadata.count == 60)
        let sets = vm.photoSets
        for (i, ps) in sets.enumerated() {
            let f = ReviewFace(box: CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2), aspect: 1, embedding: emb)
            faceMap[ps.id] = [f]
            let personName = "Player \(i % 12)"
            toConfirm.append((f, personName))
            plan[ps.id] = [personName]
        }
        vm.peopleReview.seedFacesForTesting(faceMap)
        for (f, name) in toConfirm {
            vm.peopleReview.confirm(name, for: f)
        }

        let selected = Set(sets.map(\.id))
        let clock = ContinuousClock()
        let start = clock.now
        let result = await vm.applyConfirmedTags(plan, selected: selected)
        let elapsed = start.duration(to: clock.now)
        let ms = Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1e15
        print(String(format: "[BENCH] %-50s %8.2f ms", ("applyConfirmedTags (60 real JPEGs + XMP)" as NSString).utf8String!, ms))
        #expect(result.changed.count == 60)
        #expect(result.failures.isEmpty)
    }

    @Test("12. pendingConfirmedTagCount invalidates when a tag is renamed")
    @MainActor
    func testPendingConfirmedTagCountInvalidatesOnTagRename() throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = PhotoLibraryViewModel.makeForTesting(in: root)
        let photoURL = root.appendingPathComponent("IMG_0001.jpg")
        let set = PhotoSet(baseName: "IMG_0001", mediaFiles: [photoURL], editPath: nil)
        vm.photoSets = [set]

        let emb = try FaceEmbedding(selection: .init(), values: [1] + Array(repeating: 0, count: 127))
        let face = ReviewFace(box: CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2), aspect: 1, embedding: emb)
        vm.peopleReview.seedFacesForTesting([set.id: [face]])
        vm.peopleReview.confirm("Alex", for: face)

        let tag = vm.tagStore.ensureTag(named: "Alex")
        vm.tagStore.setTags([tag.id], for: set.id)
        #expect(vm.pendingConfirmedTagCount() == 0)

        var renamed = tag
        renamed.name = "Alexander"
        vm.tagStore.updateTag(renamed)
        #expect(vm.pendingConfirmedTagCount() == 1)
    }

    @Test("13. FaceCropLoader.cachedCrop uses ThumbnailSource.peek and hits after crop")
    func testFaceCropLoaderCachedCropUsesPeek() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("face.jpg")
        try ImageFixture.writeJPEG(to: url, cameraModel: "X-T5", lensModel: "50mm", iso: 400)

        let loader = FaceCropLoader()
        let box = CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.4)
        #expect(loader.cachedCrop(box, at: url) == nil)

        let cropped = try await loader.crop(box, at: url)
        let cached = loader.cachedCrop(box, at: url)
        #expect(cached != nil)
        #expect(cached?.width == cropped.width)
        #expect(cached?.height == cropped.height)
    }
}
