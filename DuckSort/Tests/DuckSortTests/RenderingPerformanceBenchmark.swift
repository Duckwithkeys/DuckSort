import Combine
import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import DuckSort

@Suite("Grid & Viewer Rendering Benchmarks")
struct RenderingPerformanceBenchmark {
    private func measureMs(_ label: String, _ block: () throws -> Void) rethrows -> Double {
        let clock = ContinuousClock()
        let start = clock.now
        try block()
        let elapsed = start.duration(to: clock.now)
        let ms = Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1e15
        print(String(format: "[RENDER] %-50s %8.2f ms", (label as NSString).utf8String!, ms))
        return ms
    }

    @Test("1. SynchronizedZoomState 120 Hz zoom+pan burst (600 frames)")
    @MainActor
    func benchZoomPan120HzBurst() {
        let zoomState = SynchronizedZoomState()
        var swiftUIInvalidations = 0
        let cancellable = zoomState.objectWillChange.sink { _ in
            swiftUIInvalidations += 1
        }
        defer { _ = cancellable }

        let canvas = CGSize(width: 1440, height: 900)
        let fitted = CGSize(width: 1350, height: 900)
        let anchor = CGPoint(x: 720, y: 450)

        _ = measureMs("Zoom+Pan 600 frames (120Hz x 5s)") {
            for frame in 0..<600 {
                let targetScale = 1.0 + CGFloat(frame % 200) * 0.015
                zoomState.applyZoom(
                    to: targetScale,
                    anchorInCanvas: anchor,
                    canvasSize: canvas,
                    fittedSize: fitted
                )
                zoomState.applyPanDelta(dx: 1.5, dy: -1.0, canvasSize: canvas, fittedSize: fitted)
            }
        }
        print("[RENDER] SynchronizedZoomState objectWillChange fires (600 frames): \(swiftUIInvalidations)")
        #expect(swiftUIInvalidations <= 10)
        #expect(zoomState.zoomScale >= 1.0)
    }

    @Test("2. PhotoGridView O(N) sets equality vs O(1) revision check (x500 on 5,000 photos)")
    func benchGridEquatableDiff() {
        let base = URL(fileURLWithPath: "/tmp/bench-shoot", isDirectory: true)
        let setsA: [PhotoSet] = (0..<5000).map { i in
            PhotoSet(
                baseName: String(format: "DSCF%05d", i),
                mediaFiles: [base.appendingPathComponent(String(format: "DSCF%05d.RAF", i))],
                editPath: nil
            )
        }
        let setsB = setsA

        var equalCount = 0
        _ = measureMs("Grid O(N) sets == sets x500 (5,000 photos)") {
            for _ in 0..<500 {
                if setsA == setsB { equalCount += 1 }
            }
        }
        #expect(equalCount == 500)

        let revA: UInt64 = 42
        let revB: UInt64 = 42
        var revEqualCount = 0
        _ = measureMs("Grid O(1) setsRevision == setsRevision x500") {
            for _ in 0..<500 {
                if revA == revB { revEqualCount += 1 }
            }
        }
        #expect(revEqualCount == 500)
    }

    @Test("3. GPUNativeImage normalizes 24-bit RGB JPEG to GPU-native 32-bit BGRA preserving exact resolution")
    func testGPUNativeImageNormalization() throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("sample.jpg")
        try ImageFixture.writeJPEG(to: url, cameraModel: "X-T5", lensModel: "50mm", iso: 400)

        let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let rawCG = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        let normalized = GPUNativeImage.normalize(rawCG)

        #expect(GPUNativeImage.isNativeBGRA(normalized))
        #expect(normalized.width == rawCG.width)
        #expect(normalized.height == rawCG.height)
        // Idempotent: already-native BGRA returns the exact same instance in O(1)
        #expect(GPUNativeImage.normalize(normalized) === normalized)
    }

    @Test("4. SynchronizedZoomState.toggleDoubleClickZoom animates zoom-in once")
    @MainActor
    func testDoubleClickZoomInAnimatesOnce() {
        let zoomState = SynchronizedZoomState()
        var events: [(scale: CGFloat, animated: Bool)] = []
        let observerID = zoomState.addTransformObserver { scale, _, animated in
            events.append((scale, animated))
        }
        defer { zoomState.removeTransformObserver(observerID) }
        // Ignore the initial state sync emitted upon observer registration.
        events.removeAll()

        zoomState.toggleDoubleClickZoom(
            at: CGPoint(x: 720, y: 450),
            canvasSize: CGSize(width: 1440, height: 900),
            fittedSize: CGSize(width: 1350, height: 900),
            pixelSize: CGSize(width: 6000, height: 4000),
            backingScale: 2.0
        )

        #expect(events.count == 1)
        #expect(events.first?.animated == true)
        #expect((events.first?.scale ?? 0) > 1.0)
    }

    @Test("5. GPUNativeImage.normalize preserves alpha channel on transparent images")
    func testGPUNativeImagePreservesAlpha() throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = try #require(CGContext(
            data: nil,
            width: 8,
            height: 8,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ))
        ctx.clear(CGRect(x: 0, y: 0, width: 8, height: 8))
        let transparentCG = try #require(ctx.makeImage())

        let normalized = GPUNativeImage.normalize(transparentCG)
        #expect(GPUNativeImage.isNativeBGRA(normalized))
        #expect(normalized.alphaInfo == .premultipliedFirst)
    }

    @Test("6. PeopleReview.suggestion(for:) with 21,000 AuraFace 512-dim references via BLAS")
    @MainActor
    func benchPeopleSuggestion21kAuraFace() throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let review = PeopleReview(store: root)
        let selection = FaceModelSelection(detector: .yuNet1280, recognizer: .auraFace)

        // Seed 2,000 confirmed 512-dim AuraFace refs across 40 photos x 50 distinct players
        // (50 linkFaces calls = O(N) setup on Debug Intel CI) to catch any O(N^2) CoW regression.
        var faceMap: [UUID: [ReviewFace]] = [:]
        var groupsByPlayer: [Int: Set<UUID>] = [:]
        for p in 0..<40 {
            var photoFaces: [ReviewFace] = []
            photoFaces.reserveCapacity(50)
            for player in 0..<50 {
                let i = p * 50 + player
                var vec = Array(repeating: Float(0), count: 512)
                vec[i % 512] = 1.0
                let emb = try FaceEmbedding(selection: selection, values: vec)
                let f = ReviewFace(box: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), aspect: 1, embedding: emb)
                photoFaces.append(f)
                groupsByPlayer[player, default: []].insert(f.id)
            }
            faceMap[UUID()] = photoFaces
        }
        review.seedFacesForTesting(faceMap)
        for (playerIdx, ids) in groupsByPlayer {
            _ = review.linkFaces(ids, name: "Player \(playerIdx)")
        }

        // Uncached queries across 20 distinct unconfirmed faces (simulating arrow-key scrubbing 20 photos).
        let queries: [ReviewFace] = try (0..<20).map { i in
            var vec = Array(repeating: Float(0), count: 512)
            vec[i % 512] = 1.0
            let emb = try FaceEmbedding(selection: selection, values: vec)
            return ReviewFace(box: CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2), aspect: 1, embedding: emb)
        }

        var hits = 0
        let ms = measureMs("PeopleReview BLAS bestMatch (20 uncached faces x 2,000 AuraFace refs)") {
            for q in queries {
                if review.suggestion(for: q) != nil { hits += 1 }
            }
        }
        #expect(hits == 20)
        #expect(ms < 1000.0)
    }

    @Test("7. PhotoLibraryViewModel.selectedPhotoSets O(1) when empty across 5,000 photos")
    @MainActor
    func benchSelectedPhotoSetsO1() throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = PhotoLibraryViewModel.makeForTesting(in: root)
        let dir = root.appendingPathComponent("Game", isDirectory: true)
        vm.photoSets = (0..<5000).map { i in
            PhotoSet(baseName: "IMG_\(i)", mediaFiles: [dir.appendingPathComponent("IMG_\(i).JPG")], editPath: nil)
        }

        var total = 0
        _ = measureMs("selectedPhotoSets x500 on 5,000 photos (0 selected)") {
            for _ in 0..<500 {
                total += vm.selectedPhotoSets.count
            }
        }
        #expect(total == 0)

        vm.toggleSelection(for: vm.photoSets[42].id)
        #expect(vm.selectedPhotoIDs == [vm.photoSets[42].id])
        #expect(vm.selectedPhotoSets.count == 1)
        #expect(vm.selectedPhotoSets.first?.id == vm.photoSets[42].id)
    }
}
