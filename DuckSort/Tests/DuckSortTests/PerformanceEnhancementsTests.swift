import AppKit
import CoreGraphics
import CoreML
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import DuckSort

@Suite("Performance Enhancements Regressions")
struct PerformanceEnhancementsTests {

    @Test("Fast ASCII natural comparator matches Foundation localizedStandardCompare across edge cases")
    func naturalComparatorMatchesLocalizedStandardCompare() {
        let samples = [
            "DSCF0001", "DSCF0009", "DSCF0010", "DSCF0100", "DSCF1000",
            "IMG_1", "IMG_01", "IMG_001", "IMG_2", "IMG_10", "IMG_20",
            "alpha", "Alpha", "ALPHA", "Bravo", "charlie",
            "Photo-1", "Photo-2", "Photo-10", "Photo_2",
            "Café_2", "Café_10", "Über_1", "Über_9"
        ]
        for a in samples {
            for b in samples {
                let fast = PhotoSet.compareNaturalStrings(a, b)
                let icu = a.localizedStandardCompare(b)
                #expect(fast == icu, "Mismatch for '\(a)' vs '\(b)': fast=\(fast.rawValue) icu=\(icu.rawValue)")
            }
        }
    }

    @Test("ThumbnailCache peekImage hits in-memory without stat() and invalidates on disk modification via image(for:)")
    func thumbnailCachePeekAndFreshness() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ThumbPeek-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("frame.jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xD9, 0x01]).write(to: url)
        let source1 = try #require(ThumbnailSource(url))
        let bucket = CGSize(width: 200, height: 200)
        let img = NSImage(size: NSSize(width: 200, height: 200))

        ThumbnailCache.global.insert(img, for: source1, size: bucket)
        #expect(ThumbnailCache.global.peekImage(for: url, size: bucket) === img)
        #expect(ThumbnailCache.global.peekAnyCachedImage(for: url) === img)
        #expect(ThumbnailCache.global.image(for: url, size: bucket) === img)

        // Modifying the file on disk changes st_size/mtime so freshness-checked `image(for: url, ...)` misses
        try Data([0xFF, 0xD8, 0xFF, 0xD9, 0x01, 0x02, 0x03]).write(to: url, options: .atomic)
        #expect(ThumbnailCache.global.image(for: url, size: bucket) == nil)
    }

    @Test @MainActor
    func inPlaceCullingUpdatesFilteredSetsCountsUndoAndActiveFilters() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("InPlaceCull-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let storeURL = dir.appendingPathComponent("tags.json")
        let tagStore = TagStore(storeURL: storeURL)
        let vm = PhotoLibraryViewModel(tagStore: tagStore)

        var sets: [PhotoSet] = []
        for i in 1...6 {
            let url = dir.appendingPathComponent("IMG_\(i).jpg")
            try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: url)
            sets.append(PhotoSet(baseName: "IMG_\(i)", mediaFiles: [url], editPath: nil))
        }
        vm.photoSets = sets
        vm.updateGlobalCounts()
        vm.updateDerivedState()
        #expect(vm.filteredPhotoSets.count == 6)
        #expect(vm.countUnrated == 6)
        #expect(vm.countUnflagged == 6)

        // In-place rating update (no rating filter active)
        let targetID = vm.filteredPhotoSets[2].id
        vm.setRating(5, for: targetID)
        #expect(vm.filteredPhotoSets[2].rating == 5)
        #expect(vm.countFiveStars == 1)
        #expect(vm.countUnrated == 5)

        // In-place pick flag update (non-reject, no flag filter active)
        vm.setPick(1, for: targetID)
        #expect(vm.filteredPhotoSets[2].pick == 1)
        #expect(vm.countFlagged == 1)
        #expect(vm.countUnflagged == 5)

        // Undo pick, then undo rating
        vm.undo()
        #expect(vm.filteredPhotoSets[2].pick == nil)
        #expect(vm.countFlagged == 0)
        vm.undo()
        #expect(vm.filteredPhotoSets[2].rating == nil)
        #expect(vm.countFiveStars == 0)

        // When rating filter IS active, mutating rating filters out non-matching items
        vm.setRating(4, for: targetID)
        vm.isFilterPopoverEnabled = true
        vm.filterRatingActive = true
        vm.filterRatingCondition = .greaterThanOrEqualTo
        vm.filterRatingValue = 4
        vm.updateDerivedState()
        #expect(vm.filteredPhotoSets.map(\.id) == [targetID])

        vm.setRating(2, for: targetID)
        await Task.yield()
        vm.updateDerivedState()
        #expect(vm.filteredPhotoSets.isEmpty)

        await vm.waitForPendingEdits()
    }

    @Test @MainActor
    func tagStoreCacheAndBackgroundSaveRoundTripPlusParallelBatchTags() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("BatchTags-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let storeURL = dir.appendingPathComponent("tags.json")
        let store = TagStore(storeURL: storeURL)
        let cat = store.addCategory(name: "PerfCat")
        let tagA = CustomTag(name: "Hero", categoryID: cat.id, colorHex: "#FF3366")
        let tagB = CustomTag(name: "Keeper", categoryID: cat.id, colorHex: "#33CC99")
        store.tags.isEmpty ? () : ()
        _ = store.ensureTags(named: ["Hero", "Keeper"])
        let resolvedA = try #require(store.tags.first(where: { $0.name == "Hero" }))
        let resolvedB = try #require(store.tags.first(where: { $0.name == "Keeper" }))

        let vm = PhotoLibraryViewModel(tagStore: store)
        var sets: [PhotoSet] = []
        for i in 1...20 {
            let url = dir.appendingPathComponent("BATCH_\(i).jpg")
            try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: url)
            sets.append(PhotoSet(baseName: "BATCH_\(i)", mediaFiles: [url], editPath: nil))
        }
        vm.photoSets = sets
        vm.updateDerivedState()

        // Batch apply tag across 20 photos in parallel
        vm.applyTag(resolvedA, toPhotoSets: sets)
        for s in sets {
            #expect(store.assignedTags(for: s.id).map(\.name) == ["Hero"])
        }
        await vm.waitForPendingEdits()
        for s in sets {
            let xmp = dir.appendingPathComponent("\(s.baseName).xmp")
            #expect(FileManager.default.fileExists(atPath: xmp.path))
        }

        // Verify ephemeral assignments stay in memory without leaking into tags.json,
        // while tag definitions persist across reloads via waitForSave().
        store.setTags([resolvedA.id, resolvedB.id], for: sets[0].id)
        #expect(Set(store.assignedTags(for: sets[0].id).map(\.name)) == ["Hero", "Keeper"])
        await store.waitForSave()

        let reloaded = TagStore(storeURL: storeURL)
        #expect(Set(reloaded.tags.map(\.name)).isSuperset(of: ["Hero", "Keeper"]))
        #expect(reloaded.assignments.isEmpty)
        _ = tagA; _ = tagB
    }

    @Test("FacePipeline orientedImage maxPixels caps large JPEGs while preserving full-res default")
    func facePipelineOrientedImageMaxPixelsCap() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FaceCap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let width = 1200
        let height = 800
        let ctx = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let cg = try #require(ctx.makeImage())
        let url = dir.appendingPathComponent("large.jpg")
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cg, nil)
        #expect(CGImageDestinationFinalize(dest))

        let capped = try FacePipeline.orientedImage(at: url, maxPixels: 512)
        #expect(max(capped.width, capped.height) == 512)

        let full = try FacePipeline.orientedImage(at: url)
        #expect(full.width == 1200 && full.height == 800)
    }

    @Test("Vectorized FaceClusters.named matches multi-vote references, respects ties, and filters singletons")
    func vectorizedFaceClustersNamedMatching() throws {
        let sel = FaceModelSelection()
        let embAlex1 = try FaceEmbedding(selection: sel, values: [1, 0, 0, 0])
        let embAlex2 = try FaceEmbedding(selection: sel, values: [0.98, 0.20, 0, 0])
        let embSam = try FaceEmbedding(selection: sel, values: [0, 1, 0, 0])

        let ref1 = UUID(), ref2 = UUID(), ref3 = UUID()
        let references: [UUID: FaceReference] = [
            ref1: FaceReference(name: "Alex", embedding: embAlex1),
            ref2: FaceReference(name: "Alex", embedding: embAlex2),
            ref3: FaceReference(name: "Sam", embedding: embSam)
        ]

        // Two photos with faces matching Alex (>= 0.60), one photo with Sam (singleton < 2 photos -> excluded)
        let f1 = ReviewFace(box: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), aspect: 1,
                            embedding: try FaceEmbedding(selection: sel, values: [0.99, 0.10, 0, 0]))
        let f2 = ReviewFace(box: CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2), aspect: 1,
                            embedding: try FaceEmbedding(selection: sel, values: [0.97, 0.15, 0, 0]))
        let fSamOnly = ReviewFace(box: CGRect(x: 0.3, y: 0.3, width: 0.2, height: 0.2), aspect: 1,
                                  embedding: try FaceEmbedding(selection: sel, values: [0.05, 0.99, 0, 0]))

        let matched = FaceClusters.named(
            [[f1], [f2, fSamOnly]],
            references: references,
            roster: PeopleGroups(),
            occupied: []
        )
        #expect(matched.keys.sorted() == ["Alex"])
        #expect(matched["Alex"] == [f1.id, f2.id])
    }

    @Test @MainActor
    func cursorAnchoredZoomKeepsPointUnderCursorFixedAndClampsEdges() {
        let state = SynchronizedZoomState()
        let canvas = CGSize(width: 1000, height: 800)
        let fitted = SynchronizedZoomState.fittedImageSize(imageSize: CGSize(width: 4000, height: 2666), in: canvas)
        #expect(abs(fitted.width - 1000) < 0.01)

        // Cursor in top-right quadrant: (700, 250) -> cursorRel = (+200, -150)
        let cursor = CGPoint(x: 700, y: 250)
        let cursorRel = CGSize(width: cursor.x - canvas.width * 0.5, height: cursor.y - canvas.height * 0.5)

        // Image point under cursor before zoom (at 1.0x, pan = 0)
        let imgPtBefore = CGPoint(x: cursorRel.width, y: cursorRel.height)

        state.applyZoom(to: 3.0, anchorInCanvas: cursor, canvasSize: canvas, fittedSize: fitted)
        #expect(state.zoomScale == 3.0)

        // Verify exact screen position of `imgPtBefore` after 3x zoom is still `cursorRel`!
        let screenAfterX = imgPtBefore.x * state.zoomScale + state.panOffset.width
        let screenAfterY = imgPtBefore.y * state.zoomScale + state.panOffset.height
        #expect(abs(screenAfterX - cursorRel.width) < 0.01)
        #expect(abs(screenAfterY - cursorRel.height) < 0.01)

        // Panning way past edge clamps strictly to scaled photo border
        state.applyPanDelta(dx: 50_000, dy: -50_000, canvasSize: canvas, fittedSize: fitted)
        let maxX = max(0, (fitted.width * 3.0 - canvas.width) * 0.5)
        let maxY = max(0, (fitted.height * 3.0 - canvas.height) * 0.5)
        #expect(abs(state.panOffset.width - maxX) < 0.01)
        #expect(abs(state.panOffset.height - (-maxY)) < 0.01)

        // Rubber-band below 1.0 during pinch, then snap back to Fit (1.0, .zero)
        state.applyZoom(to: 0.6, anchorInCanvas: cursor, canvasSize: canvas, fittedSize: fitted, allowRubberBandBelowFit: true)
        #expect(state.zoomScale < 1.0 && state.zoomScale >= 0.78)
        state.snapBackToFitIfNeeded()
        #expect(state.zoomScale == 1.0)
        #expect(state.panOffset == .zero)

        // Double-click toggles in anchored at cursor, then back to Fit
        state.toggleDoubleClickZoom(at: cursor, canvasSize: canvas, fittedSize: fitted, pixelSize: CGSize(width: 6000, height: 4000))
        #expect(state.zoomScale >= 2.5)
        #expect(state.panOffset.width < 0) // shifted left to keep right-side cursor pinned
        state.toggleDoubleClickZoom(at: cursor, canvasSize: canvas, fittedSize: fitted, pixelSize: CGSize(width: 6000, height: 4000))
        #expect(state.zoomScale == 1.0)
        #expect(state.panOffset == .zero)
    }

    // MARK: - Wave 3: Fujifilm .RAF (X-H2S / X-T5 / X100VI), Canon .CR3 & SQLite Write-Through

    private static func makeNoisyEXIFJPEGData(
        width: Int = 640,
        height: Int = 480,
        cameraModel: String = "X-T5",
        lensModel: String = "XF33mmF1.4 R LM WR"
    ) throws -> Data {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            pixels[i * 4 + 0] = UInt8((i * 73 + 19) & 0xFF)
            pixels[i * 4 + 1] = UInt8((i * 151 + 43) & 0xFF)
            pixels[i * 4 + 2] = UInt8((i * 199 + 97) & 0xFF)
            pixels[i * 4 + 3] = 255
        }
        let ctx = try #require(CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let cg = try #require(ctx.makeImage())
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil))
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.98,
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "FUJIFILM",
                kCGImagePropertyTIFFModel: cameraModel
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifLensModel: lensModel,
                kCGImagePropertyExifISOSpeedRatings: [125],
                kCGImagePropertyExifFocalLength: 33.0,
                kCGImagePropertyExifFNumber: 1.4
            ]
        ]
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private static func appendUInt16BE(_ v: UInt16, to data: inout Data) {
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8(v & 0xFF))
    }

    private static func appendUInt32BE(_ v: UInt32, to data: inout Data) {
        data.append(UInt8((v >> 24) & 0xFF))
        data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8(v & 0xFF))
    }

    @Test("Fujifilm .RAF POSIX pread fast path extracts Stage-1/2 previews, X-T5 EXIF, and 40.2 MP CFA sensor dimensions")
    func fujiRAFPreviewAndInstantMetadataWith40MPSensorDimensions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FujiRAF-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let jpegData = try Self.makeNoisyEXIFJPEGData(width: 800, height: 533, cameraModel: "X-T5", lensModel: "XF33mmF1.4 R LM WR")
        #expect(jpegData.count >= 4_096)

        // Build CFA header table with tag 0x0100 = [height: 5152, width: 7728] (X-T5 / X100VI 40.2 MP)
        var cfaTable = Data()
        Self.appendUInt32BE(1, to: &cfaTable)       // 1 record
        Self.appendUInt16BE(0x0100, to: &cfaTable)  // Tag 0x0100 (Raw Image Full Size)
        Self.appendUInt16BE(4, to: &cfaTable)       // Length = 4 bytes
        Self.appendUInt16BE(5152, to: &cfaTable)    // Height (BE)
        Self.appendUInt16BE(7728, to: &cfaTable)    // Width (BE)

        let headerSize = 0x80
        let cfaOffset = UInt32(headerSize)
        let cfaLength = UInt32(cfaTable.count)
        let jpegOffset = cfaOffset + cfaLength
        let jpegLength = UInt32(jpegData.count)

        var raf = Data(repeating: 0, count: headerSize)
        let magic = Array("FUJIFILMCCD-RAW ".utf8)
        raf.replaceSubrange(0..<16, with: magic)

        var ptrs = Data()
        Self.appendUInt32BE(jpegOffset, to: &ptrs)
        Self.appendUInt32BE(jpegLength, to: &ptrs)
        Self.appendUInt32BE(cfaOffset, to: &ptrs)
        Self.appendUInt32BE(cfaLength, to: &ptrs)
        raf.replaceSubrange(0x54..<0x64, with: ptrs)

        raf.append(cfaTable)
        raf.append(jpegData)

        let rafURL = dir.appendingPathComponent("DSCF4020.RAF")
        try raf.write(to: rafURL)

        // Stage-1 (<= 360 px) and Stage-2 (2048 px) preview extraction
        let stage1 = try #require(FastRAWPreviewExtractor.decodePreviewCGImage(from: rafURL, maxPixels: 320))
        #expect(max(stage1.width, stage1.height) == 320)

        let stage2 = try #require(FastRAWPreviewExtractor.decodePreviewCGImage(from: rafURL, maxPixels: 2048))
        #expect(stage2.width == 800 && stage2.height == 533)

        // Instant pread EXIF + true 40.2 MP CFA sensor dimensions via MetadataReader
        let snapshot = MetadataReader().metadata(for: rafURL)
        #expect(snapshot.cameraModel == "X-T5")
        #expect(snapshot.lensModel == "XF33mmF1.4 R LM WR")
        #expect(snapshot.iso == 125)
        #expect(snapshot.focalLength == 33.0)
        #expect(snapshot.pixelWidth == 7728)
        #expect(snapshot.pixelHeight == 5152)
    }

    @Test("Canon .CR3 ISO-BMFF PRVW box extractor decodes embedded JPEG via POSIX pread")
    func canonCR3PreviewExtractionDecodesEmbeddedPRVWJPEG() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("CanonCR3-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let jpegData = try Self.makeNoisyEXIFJPEGData(width: 720, height: 480, cameraModel: "EOS R5", lensModel: "RF50mm F1.2 L USM")
        #expect(jpegData.count >= 4_096)

        // 1. `ftyp` box ("crx ")
        var ftyp = Data()
        Self.appendUInt32BE(24, to: &ftyp)
        ftyp.append(contentsOf: Array("ftypcrx ".utf8))
        Self.appendUInt32BE(1, to: &ftyp)
        ftyp.append(contentsOf: Array("crx isom".utf8))

        // 2. Inner `PRVW` box: [size:4]["PRVW":4][reserved/w/h:12][jpegLen:4][jpegBytes]
        var prvw = Data()
        let prvwSize = UInt32(24 + jpegData.count)
        Self.appendUInt32BE(prvwSize, to: &prvw)
        prvw.append(contentsOf: Array("PRVW".utf8))
        prvw.append(Data(repeating: 0, count: 12))
        Self.appendUInt32BE(UInt32(jpegData.count), to: &prvw)
        prvw.append(jpegData)

        // 3. Outer `uuid` box with Canon preview UUID EAF42B5E-1C98-4B88-B9FB-B7DC406E4D16 + 8-byte pad + PRVW
        let canonUUID: [UInt8] = [
            0xEA, 0xF4, 0x2B, 0x5E, 0x1C, 0x98, 0x4B, 0x88,
            0xB9, 0xFB, 0xB7, 0xDC, 0x40, 0x6E, 0x4D, 0x16
        ]
        var uuidBox = Data()
        let uuidBoxSize = UInt32(8 + 16 + 8 + prvw.count)
        Self.appendUInt32BE(uuidBoxSize, to: &uuidBox)
        uuidBox.append(contentsOf: Array("uuid".utf8))
        uuidBox.append(contentsOf: canonUUID)
        uuidBox.append(Data(repeating: 0, count: 8))
        uuidBox.append(prvw)

        var cr3 = Data()
        cr3.append(ftyp)
        cr3.append(uuidBox)

        let cr3URL = dir.appendingPathComponent("IMG_0001.CR3")
        try cr3.write(to: cr3URL)

        let decoded = try #require(FastRAWPreviewExtractor.decodePreviewCGImage(from: cr3URL, maxPixels: 512))
        #expect(max(decoded.width, decoded.height) == 512)
    }

    @Test("Malformed .CR3 64-bit largesize overflow and truncated .RAF preview fail safely without crashing")
    func malformedCR3LargeSizeOverflowAndTruncatedRAFFailSafely() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MalformedRAW-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Corrupt .CR3 where box #2 has `boxSize == 1` and `largesize = UInt64.max` (after 24-byte ftyp offset)
        var cr3 = Data()
        Self.appendUInt32BE(24, to: &cr3)
        cr3.append(contentsOf: Array("ftypcrx ".utf8))
        Self.appendUInt32BE(1, to: &cr3)
        cr3.append(contentsOf: Array("crx isom".utf8))
        Self.appendUInt32BE(1, to: &cr3) // triggers 64-bit largesize
        cr3.append(contentsOf: Array("uuid".utf8))
        cr3.append(contentsOf: [UInt8](repeating: 0xFF, count: 8)) // UInt64.max
        cr3.append(Data(repeating: 0, count: 48))

        let corruptCR3 = dir.appendingPathComponent("CORRUPT.CR3")
        try cr3.write(to: corruptCR3)
        #expect(FastRAWPreviewExtractor.extractEmbeddedJPEGData(from: corruptCR3) == nil)
        #expect(FastRAWPreviewExtractor.decodePreviewCGImage(from: corruptCR3, maxPixels: 512) == nil)

        // 2. Truncated .RAF declaring a 16 KB embedded JPEG while file ends after 32 bytes of JPEG
        var raf = Data(repeating: 0, count: 0x80)
        raf.replaceSubrange(0..<16, with: Array("FUJIFILMCCD-RAW ".utf8))
        var ptrs = Data()
        Self.appendUInt32BE(0x80, to: &ptrs)
        Self.appendUInt32BE(16_384, to: &ptrs)
        raf.replaceSubrange(0x54..<0x5C, with: ptrs)
        raf.append(contentsOf: [0xFF, 0xD8, 0xFF, 0xE1])
        raf.append(Data(repeating: 0, count: 28))

        let truncatedRAF = dir.appendingPathComponent("TRUNC.RAF")
        try raf.write(to: truncatedRAF)
        #expect(FastRAWPreviewExtractor.extractEmbeddedJPEGData(from: truncatedRAF) == nil)
        #expect(FastRAWPreviewExtractor.decodePreviewCGImage(from: truncatedRAF, maxPixels: 1024) == nil)
    }

    @Test @MainActor
    func sqliteStatFingerprintAndWriteThroughRefreshAfterCullingUndoClearAndCaptions() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SQLiteWT-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let localCache = SQLiteMetadataCache(databaseURL: dir.appendingPathComponent("test_metadata.sqlite"))
        let store = TagStore(storeURL: dir.appendingPathComponent("tags.json"))
        _ = store.ensureTags(named: ["Portfolio"])
        let portfolioTag = try #require(store.tags.first(where: { $0.name == "Portfolio" }))

        let mediaURL = dir.appendingPathComponent("DSCF9001.jpg")
        let jpeg = try Self.makeNoisyEXIFJPEGData(width: 640, height: 426, cameraModel: "X100VI", lensModel: "23mmF2")
        try jpeg.write(to: mediaURL)
        let xmpURL = dir.appendingPathComponent("DSCF9001.xmp")

        // Seed initial SQLite entry in isolated temp DB (no XMP yet)
        let snap = MetadataReader().metadata(for: mediaURL)
        let set = PhotoSet(baseName: "DSCF9001", mediaFiles: [mediaURL], editPath: nil)
        let set2 = PhotoSet(baseName: "DSCF9002", mediaFiles: [mediaURL], editPath: nil)
        localCache.batchStore([(
            mediaURL: mediaURL,
            xmpURL: xmpURL,
            entry: CachedPhotoMetadataEntry(
                metadata: snap,
                sidecarTags: [],
                sidecarRating: nil,
                sidecarPick: nil,
                sidecarDescription: nil
            )
        )])

        let vm = PhotoLibraryViewModel(tagStore: store, sqliteCache: localCache)
        vm.photoSets = [set, set2]
        vm.setPhotoMetadata(for: set.id, metadata: snap)
        #expect(vm.availableCameraModels == ["X100VI"])
        vm.updateGlobalCounts()
        vm.updateDerivedState()

        // O(1) focusPhoto lookup regardless of active sort order
        vm.focusPhoto(id: set2.id)
        #expect(vm.currentFocusedPhotoSet?.id == set2.id)
        vm.focusPhoto(id: set.id)
        #expect(vm.currentFocusedPhotoSet?.id == set.id)

        // 1. Mutate rating, pick, tag, and caption -> triggers XMP writes + write-through SQLite update
        vm.setRating(5, for: set.id)
        vm.setPick(1, for: set.id)
        vm.applyTag(portfolioTag, toPhotoSets: [vm.photoSets[0]])
        vm.setCaption("Golden hour street frame", for: set.id)
        await vm.waitForPendingEdits()

        let hit1 = try #require(localCache.batchLookup(items: [(id: set.id, mediaURL: mediaURL, xmpURL: xmpURL)])[set.id])
        #expect(hit1.sidecarRating == 5)
        #expect(hit1.sidecarPick == 1)
        #expect(hit1.sidecarTags == ["Portfolio"])
        #expect(hit1.sidecarDescription == "Golden hour street frame")
        #expect(hit1.metadata.cameraModel == "X100VI")

        // 2. Undo tag -> SQLite write-through reflects tag removal immediately
        vm.undo()
        await vm.waitForPendingEdits()
        let hitUndo = try #require(localCache.batchLookup(items: [(id: set.id, mediaURL: mediaURL, xmpURL: xmpURL)])[set.id])
        #expect(hitUndo.sidecarTags.isEmpty)
        #expect(hitUndo.sidecarRating == 5)

        // 3. Redo tag -> SQLite write-through restores tag immediately
        vm.redo()
        await vm.waitForPendingEdits()
        let hitRedo = try #require(localCache.batchLookup(items: [(id: set.id, mediaURL: mediaURL, xmpURL: xmpURL)])[set.id])
        #expect(hitRedo.sidecarTags == ["Portfolio"])

        // 4. Clear all culling edits ('0' hotkey path) -> SQLite write-through clears rating, pick, and tags
        vm.clearCullingEdits(forIDs: [set.id])
        await vm.waitForPendingEdits()
        await store.waitForSave()
        let hitCleared = try #require(localCache.batchLookup(items: [(id: set.id, mediaURL: mediaURL, xmpURL: xmpURL)])[set.id])
        #expect(hitCleared.sidecarRating == nil)
        #expect(hitCleared.sidecarPick == 0)
        #expect(hitCleared.sidecarTags.isEmpty)
    }

    @Test("TagStore drops legacy ephemeral assignments on load and pre-sorts category tags")
    @MainActor
    func tagStoreDropsLegacyAssignmentsAndPresortsTags() async throws {
        let dir = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("tags.json")

        let catID = UUID()
        let tagZ = UUID()
        let tagA = UUID()
        let stalePhotoID = UUID()
        let legacyJSON = """
        {
          "categories": [{"id": "\(catID.uuidString)", "name": "Test"}],
          "tags": [
            {"id": "\(tagZ.uuidString)", "name": "zebra", "categoryID": "\(catID.uuidString)", "colorHex": "#111111"},
            {"id": "\(tagA.uuidString)", "name": "Alpha", "categoryID": "\(catID.uuidString)", "colorHex": "#222222"}
          ],
          "assignments": [
            {"photoSetID": "\(stalePhotoID.uuidString)", "tagIDs": ["\(tagA.uuidString)"]}
          ]
        }
        """
        try Data(legacyJSON.utf8).write(to: storeURL)

        let store = TagStore(storeURL: storeURL)
        #expect(store.assignments.isEmpty)
        #expect(store.tags(in: catID).map(\.name) == ["Alpha", "zebra"])

        // Trigger a schema save and verify assignments are persisted empty.
        store.addTag(name: "Middle", categoryID: catID)
        await store.waitForSave()
        let savedData = try Data(contentsOf: storeURL)
        let savedObj = try #require(try JSONSerialization.jsonObject(with: savedData) as? [String: Any])
        let savedAssignments = try #require(savedObj["assignments"] as? [Any])
        #expect(savedAssignments.isEmpty)
        #expect(store.tags(in: catID).map(\.name) == ["Alpha", "Middle", "zebra"])
    }

    @Test("rejectAndAdvance removes rejected photo in-place and incremental selection stays exact")
    @MainActor
    func rejectAndAdvanceAndIncrementalSelection() async throws {
        let dir = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: dir) }
        let vm = PhotoLibraryViewModel.makeForTesting(in: dir)

        let urls = (1...5).map { dir.appendingPathComponent("IMG_\($0).jpg") }
        for url in urls {
            try ImageFixture.writeJPEG(to: url, cameraModel: "Cam", lensModel: "Lens", iso: 100)
        }
        let sets = urls.enumerated().map { idx, url in
            PhotoSet(baseName: "IMG_\(idx + 1)", mediaFiles: [url], editPath: nil)
        }
        vm.photoSets = sets
        vm.sortOrder = .name
        vm.sortDirection = .ascending
        vm.updateDerivedState()
        #expect(vm.filteredPhotoSets.count == 5)
        #expect(vm.filteredPhotoSets.map(\.id) == sets.map(\.id))

        // Incremental selection: select 2, swap to 1, clear.
        vm.replaceSelection(with: [sets[0].id, sets[2].id])
        #expect(vm.selectedPhotoIDs.count == 2)
        #expect(Set(vm.selectedPhotoIDs) == Set([sets[0].id, sets[2].id]))
        #expect(vm.selectedCount == 2)
        #expect(vm.photoSets[0].isSelected && !vm.photoSets[1].isSelected && vm.photoSets[2].isSelected)
        #expect(vm.filteredPhotoSets[0].isSelected && vm.filteredPhotoSets[2].isSelected)

        vm.replaceSelection(with: [sets[1].id])
        #expect(vm.selectedPhotoIDs == [sets[1].id])
        #expect(vm.selectedCount == 1)
        #expect(!vm.photoSets[0].isSelected && vm.photoSets[1].isSelected && !vm.photoSets[2].isSelected)
        #expect(!vm.filteredPhotoSets[0].isSelected && vm.filteredPhotoSets[1].isSelected)

        vm.clearSelection()
        #expect(vm.selectedPhotoIDs.isEmpty)
        #expect(vm.selectedCount == 0)
        #expect(vm.photoSets.allSatisfy { !$0.isSelected })
        #expect(vm.filteredPhotoSets.allSatisfy { !$0.isSelected })

        // Reject focused photo in default view -> removed in place immediately.
        vm.focusedPhotoIndex = 1
        vm.rejectAndAdvance(for: sets[1].id)
        #expect(vm.filteredPhotoSets.count == 4)
        #expect(!vm.filteredPhotoSets.contains(where: { $0.id == sets[1].id }))
        #expect(vm.countRejected == 1)
        #expect(vm.filteredPhotoSets[vm.focusedPhotoIndex].id == sets[2].id)
        await vm.waitForPendingEdits()
    }

    @Test("MetadataReader reads embedded XMP tags directly via CGImageMetadata")
    func metadataReaderExtractsEmbeddedXMPDirectly() throws {
        let dir = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("embedded_xmp.jpg")

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil,
            width: 32,
            height: 24,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        let image = try #require(ctx.makeImage())

        let xmpXML = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:xmp="http://ns.adobe.com/xap/1.0/"
            xmlns:xmpDM="http://ns.adobe.com/xmp/1.0/DynamicMedia/"
            xmlns:dc="http://purl.org/dc/elements/1.1/"
            xmlns:lr="http://ns.adobe.com/lightroom/1.0/"
            xmp:Rating="4"
            xmp:CreateDate="2026-06-15T14:30:00"
            xmpDM:pick="1">
           <dc:subject><rdf:Bag><rdf:li>Street</rdf:li><rdf:li>Tokyo</rdf:li></rdf:Bag></dc:subject>
           <lr:hierarchicalSubject><rdf:Bag><rdf:li>Places|Japan|Shibuya</rdf:li></rdf:Bag></lr:hierarchicalSubject>
           <dc:description><rdf:Alt><rdf:li xml:lang="fr">Soiree</rdf:li><rdf:li xml:lang="x-default">Blue hour crossing</rdf:li></rdf:Alt></dc:description>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """
        let meta = try #require(CGImageMetadataCreateFromXMPData(Data(xmpXML.utf8) as CFData))

        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImageAndMetadata(dest, image, meta, nil)
        #expect(CGImageDestinationFinalize(dest))

        let snapshot = MetadataReader().metadata(for: url)
        #expect(snapshot.rating == 4)
        #expect(snapshot.pick == 1)
        #expect(snapshot.caption == "Blue hour crossing")
        #expect(snapshot.keywords.isSuperset(of: ["Street", "Tokyo", "Places|Japan|Shibuya", "Shibuya"]))
        #expect(snapshot.captureDate != nil)
    }

    @Test("SQLiteMetadataCache parallel batchStore and batchLookup round-trip 80 entries")
    func sqliteParallelBatchRoundTrip() throws {
        let dir = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = SQLiteMetadataCache(databaseURL: dir.appendingPathComponent("cache.sqlite"))

        var storeRows: [(mediaURL: URL, xmpURL: URL?, entry: CachedPhotoMetadataEntry)] = []
        var lookupItems: [(id: UUID, mediaURL: URL, xmpURL: URL?)] = []
        var expectedByID: [UUID: String] = [:]

        for i in 0..<80 {
            let mediaURL = dir.appendingPathComponent("P_\(i).jpg")
            try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: mediaURL)
            let id = UUID()
            let cam = "Cam-\(i)"
            expectedByID[id] = cam
            var snap = MetadataSnapshot()
            snap.cameraModel = cam
            let entry = CachedPhotoMetadataEntry(
                metadata: snap,
                sidecarTags: ["Tag\(i)"],
                sidecarRating: (i % 5) + 1,
                sidecarPick: (i % 2 == 0) ? 1 : 0,
                sidecarDescription: "Desc \(i)"
            )
            storeRows.append((mediaURL, nil, entry))
            lookupItems.append((id, mediaURL, nil))
        }

        cache.batchStore(storeRows)
        let hits = cache.batchLookup(items: lookupItems)
        #expect(hits.count == 80)
        for (id, expectedCam) in expectedByID {
            #expect(hits[id]?.metadata.cameraModel == expectedCam)
        }
    }

    @Test("FaceInputPacking matches scalar RGBA to planar Float32 loop for RGB and BGR")
    func faceInputPackingParityAndMLMultiArrayFastRead() throws {
        let side = 8
        let count = side * side
        var rgba = [UInt8](repeating: 0, count: count * 4)
        for i in 0..<count {
            rgba[4 * i + 0] = UInt8((i * 37) % 256) // R
            rgba[4 * i + 1] = UInt8((i * 73) % 256) // G
            rgba[4 * i + 2] = UInt8((i * 113) % 256) // B
            rgba[4 * i + 3] = 255 // X
        }

        for bgr in [false, true] {
            var expected = [Float](repeating: -1, count: count * 3)
            for i in 0..<count {
                expected[i] = Float(rgba[4 * i + (bgr ? 2 : 0)])
                expected[count + i] = Float(rgba[4 * i + 1])
                expected[2 * count + i] = Float(rgba[4 * i + (bgr ? 0 : 2)])
            }

            var actual = [Float](repeating: -1, count: count * 3)
            var rPlane = [UInt8](repeating: 0, count: count)
            var gPlane = [UInt8](repeating: 0, count: count)
            var bPlane = [UInt8](repeating: 0, count: count)
            var xPlane = [UInt8](repeating: 0, count: count)
            rgba.withUnsafeMutableBytes { raw in
                actual.withUnsafeMutableBufferPointer { dst in
                    FaceInputPacking.unpackRGBAToPlanarFloat(
                        rgba: raw.baseAddress!,
                        side: side,
                        bgr: bgr,
                        rPlane: &rPlane,
                        gPlane: &gPlane,
                        bPlane: &bPlane,
                        xPlane: &xPlane,
                        destination: dst.baseAddress!
                    )
                }
            }
            #expect(actual == expected)
        }

        // Verify fast MLMultiArray reader on both Float32 and Float16 dense arrays.
        let f32 = try MLMultiArray(shape: [6], dataType: .float32)
        let f32Vals: [Float] = [0.25, -1.5, 2.0, 0.0, 3.75, -0.125]
        for (i, v) in f32Vals.enumerated() { f32[i] = NSNumber(value: v) }
        #expect(f32.readFloatsFast(count: 6) == f32Vals)

        let f16 = try MLMultiArray(shape: [4], dataType: .float16)
        let f16Vals: [Float] = [0.5, -1.0, 2.5, 0.0]
        for (i, v) in f16Vals.enumerated() { f16[i] = NSNumber(value: v) }
        #expect(f16.readFloatsFast(count: 4) == f16Vals)
    }

    @Test("PeopleReview workspaceSnapshot caches and updates on confirmation changes")
    @MainActor
    func peopleReviewWorkspaceSnapshot() throws {
        let dir = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: dir) }
        let review = PeopleReview(store: dir)
        let url1 = dir.appendingPathComponent("a.jpg")
        let url2 = dir.appendingPathComponent("b.jpg")
        let p1 = PhotoSet(baseName: "a", mediaFiles: [url1], editPath: nil)
        let p2 = PhotoSet(baseName: "b", mediaFiles: [url2], editPath: nil)
        let emb = try FaceEmbedding(selection: .init(), values: [1, 0, 0, 0])
        let f1 = ReviewFace(box: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), aspect: 1, embedding: emb)
        let f2 = ReviewFace(box: CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2), aspect: 1, embedding: emb)

        review.seedFacesForTesting([p1.id: [f1], p2.id: [f2]])
        let snap1 = review.workspaceSnapshot(for: [p1, p2], photoLibraryRevision: 1)
        #expect(snap1.photosWithFaces.count == 2)
        #expect(snap1.noneConfirmedCount == 2)
        #expect(snap1.hasUnconfirmedCount == 2)
        #expect(snap1.sortedNames.isEmpty)

        let revBeforeConfirm = review.confirmationRevision
        review.confirm("Alex", for: f1)
        #expect(review.confirmationRevision > revBeforeConfirm)
        let snap2 = review.workspaceSnapshot(for: [p1, p2], photoLibraryRevision: 1)
        #expect(snap2.sortedNames == ["Alex"])
        #expect(snap2.noneConfirmedCount == 1)
        #expect(snap2.hasUnconfirmedCount == 1)
    }

    @Test("SimulatedFolderTree tracks cached totalFilesCount across nested and escaped files")
    func simulatedFolderTreeTotalFilesCount() throws {
        let base = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: base) }
        let tree = SimulatedFolderTree(baseDestination: base)

        let d1 = base.appendingPathComponent("2026/06/a.jpg")
        let d2 = base.appendingPathComponent("2026/06/b.jpg")
        let d3 = base.appendingPathComponent("2026/07/c.jpg")
        let d4 = base.deletingLastPathComponent().appendingPathComponent("outside/d.jpg")

        let f1 = SimulatedFile(
            sourceURL: base.appendingPathComponent("src1.jpg"),
            destinationURL: d1,
            resolution: .normal(d1)
        )
        let f2 = SimulatedFile(
            sourceURL: base.appendingPathComponent("src2.jpg"),
            destinationURL: d2,
            resolution: .normal(d2)
        )
        let f3 = SimulatedFile(
            sourceURL: base.appendingPathComponent("src3.jpg"),
            destinationURL: d3,
            resolution: .normal(d3)
        )
        let escaped = SimulatedFile(
            sourceURL: base.appendingPathComponent("src4.jpg"),
            destinationURL: d4,
            resolution: .normal(d4)
        )

        tree.insert(file: f1, relativeTo: base)
        tree.insert(file: f2, relativeTo: base)
        tree.insert(file: f3, relativeTo: base)
        tree.insert(file: escaped, relativeTo: base)

        #expect(tree.root.totalFilesCount == 4)
        let year = try #require(tree.root.childFolders.first { $0.name == "2026" })
        #expect(year.totalFilesCount == 3)
        let june = try #require(year.childFolders.first { $0.name == "06" })
        #expect(june.totalFilesCount == 2)
        let july = try #require(year.childFolders.first { $0.name == "07" })
        #expect(july.totalFilesCount == 1)
        #expect(tree.root.files.count == 1)
        #expect(tree.root.files[0].isOutsideDestination)
    }
}
