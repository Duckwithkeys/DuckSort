import Accelerate
import CoreML
import ImageIO
import Vision

enum FaceModelError: LocalizedError, Equatable {
    case unavailable, incompatible, invalidOutput, unreadable, noFace, multipleFaces, photoCount

    var errorDescription: String? {
        switch self {
        case .photoCount: "Choose exactly two photos."
        case .unavailable: "Install the selected Core ML models first."
        case .incompatible: "Compare faces processed with the same models."
        case .invalidOutput: "The face model returned unexpected data."
        case .unreadable: "Couldn’t read the photo."
        case .noFace: "No clear face detected. Choose a closer photo."
        case .multipleFaces: "Choose photos of one person each."
        }
    }
}

struct FaceModelSelection: Hashable, Codable, Sendable {
    enum Detector: String, Codable, CaseIterable {
        case yuNet = "YuNet", yuNetHalf = "YuNetHalf", yuNet1280 = "YuNet1280"
        var side: Int { self == .yuNet1280 ? 1280 : 640 }
    }
    enum Recognizer: String, Codable, CaseIterable {
        case sFace = "SFace", sFaceHalf = "SFaceHalf", auraFace = "AuraFace"
    }

    var detector: Detector = .yuNet1280
    var recognizer: Recognizer = .sFace

    static let all = Detector.allCases.flatMap { detector in
        Recognizer.allCases.map { FaceModelSelection(detector: detector, recognizer: $0) }
    }

    // Include preprocessing and weight releases when reusing cached embeddings.
    var indexKey: String {
        let version = recognizer == .auraFace ? "v1" : "202112"
        return "v2-\(detector.rawValue)-202303-\(recognizer.rawValue)-\(version)"
    }

    func isInstalled(in directory: URL) -> Bool {
        PeopleModelStore.files(in: directory, selection: self).values.allSatisfy {
            FileManager.default.fileExists(atPath: $0.path)
        }
    }
}

struct FaceEmbedding: Codable, Sendable {
    let selection: FaceModelSelection
    let values: [Float]

    init(selection: FaceModelSelection, values: [Float]) throws {
        let length = sqrt(values.reduce(0) { $0 + $1 * $1 })
        guard length.isFinite, length > 0 else { throw FaceModelError.invalidOutput }
        self.selection = selection
        self.values = values.map { $0 / length }
    }

    func similarity(to other: FaceEmbedding) throws -> Float {
        guard selection == other.selection, values.count == other.values.count else {
            throw FaceModelError.incompatible
        }
        return vDSP.dot(values, other.values)
    }
}

struct FaceDetection {
    let box: CGRect
    let points: [CGPoint]
}

struct ReviewFace: Identifiable, Sendable, Codable {
    private(set) var id = UUID()
    let box: CGRect
    let aspect: CGFloat
    let embedding: FaceEmbedding
    // Normalized eye centers and nose position in the oriented source.
    var landmarks: [CGPoint]?

    static func merging(_ candidates: [Self], into existing: [Self]) -> [Self] {
        // Each detector already suppresses its own duplicates. Compare only across passes.
        existing + candidates.filter { candidate in
            !existing.contains { $0.coversSameFace(as: candidate) }
        }
    }

    private func coversSameFace(as other: Self) -> Bool {
        let b = other.box
        let overlap = box.intersection(b)
        guard !overlap.isNull, !overlap.isEmpty else { return false }
        let area = overlap.width * overlap.height
        let a1 = box.width * box.height, a2 = b.width * b.height
        let iou = area / (a1 + a2 - area)
        if iou >= 0.55 { return true }
        let width = max(box.width, b.width), height = max(box.height, b.height)
        let dx = abs(box.midX - b.midX) / width, dy = abs(box.midY - b.midY) / height
        guard dx < 0.45, dy < 0.45 else { return false }
        if let p = landmarks, let q = other.landmarks, p.count == 3, q.count == 3 {
            let distances = zip(p, q).map { hypot(($0.x - $1.x) / width, ($0.y - $1.y) / height) }
            return distances.sorted()[1] <= 0.24
        }
        return iou >= 0.30 || (area / min(a1, a2) >= 0.80 && dx <= 0.30 && dy <= 0.30)
    }
}

protocol FaceDetector {
    func landmarks(in image: CGImage) throws -> [FaceDetection]
}

protocol FaceRecognizer {
    func features(in image: CGImage, landmarks: [CGPoint]) throws -> [Float]
}

struct FacePipeline {
    private let detector: any FaceDetector
    private let recognizer: any FaceRecognizer
    private let selection: FaceModelSelection

    init(selection: FaceModelSelection, directory: URL) throws {
        let files = PeopleModelStore.files(in: directory, selection: selection)
        func load(_ name: String) throws -> MLModel {
            guard let file = files[name], FileManager.default.fileExists(atPath: file.path) else {
                throw FaceModelError.unavailable
            }
            return try MLModel(contentsOf: file)
        }
        self.selection = selection
        detector = try YuNet(model: try load(selection.detector.rawValue), side: selection.detector.side)
        recognizer = try AlignedFaceRecognizer(model: try load(selection.recognizer.rawValue),
                                               variant: selection.recognizer)
    }

    func compare(_ photos: [URL]) throws -> Float {
        guard photos.count == 2 else { throw FaceModelError.photoCount }
        return try embedding(at: photos[0]).similarity(to: embedding(at: photos[1]))
    }

    func embedding(at url: URL) throws -> FaceEmbedding {
        let faces = try embeddings(at: url, requireSingle: true)
        guard let face = faces.first else { throw FaceModelError.noFace }
        return face
    }

    func embeddings(at url: URL, requireSingle: Bool = false) throws -> [FaceEmbedding] {
        try reviewFaces(at: url, requireSingle: requireSingle).map(\.embedding)
    }

    static func orientedImage(at url: URL, maxPixels: Int? = nil) throws -> CGImage {
        let ext = url.pathExtension.lowercased()
        let rawCap = CGFloat(maxPixels ?? 6000)
        if FileExtension.rawLikeExtensions.contains(ext) && !FileExtension.heifLikeExtensions.contains(ext),
           let preview = FastRAWPreviewExtractor.decodePreviewCGImage(from: url, maxPixels: rawCap, minLongEdge: 1600) {
            return preview
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { throw FaceModelError.unreadable }
        let fullEdge = max(width, height)
        let targetMaxPixels = maxPixels.map { min(fullEdge, $0) } ?? fullEdge
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: targetMaxPixels,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw FaceModelError.unreadable }
        return FileExtension.heifLikeExtensions.contains(ext)
            ? ThumbnailService.ensureOrientedIfNeeded(from: source, thumbnail: image)
            : image
    }

    static func cropRect(_ box: CGRect, in size: CGSize, padding: CGFloat) -> CGRect {
        let face = box.applying(.init(scaleX: size.width, y: size.height))
        let side = ceil(max(box.width * size.width, box.height * size.height) * padding)
        let width = min(size.width, side)
        let height = min(size.height, side)
        return CGRect(x: min(size.width - width, max(0, (face.midX - width / 2).rounded())),
                      y: min(size.height - height, max(0, (face.midY - height / 2).rounded())),
                      width: width, height: height)
    }

    static func closeUp(_ box: CGRect, in image: CGImage, padding: CGFloat) -> CGImage? {
        image.cropping(to: cropRect(box, in: CGSize(width: image.width, height: image.height), padding: padding))
    }

    struct Observation {
        let box: CGRect
        let face: ReviewFace?
        var embedding: FaceEmbedding? { face?.embedding }
    }

    private func reviewFace(_ box: CGRect, points: [CGPoint], image: CGImage) throws -> ReviewFace {
        let values = try recognizer.features(in: image, landmarks: points)
        let width = CGFloat(image.width), height = CGFloat(image.height)
        return ReviewFace(box: box, aspect: width / height,
                          embedding: try FaceEmbedding(selection: selection, values: values),
                          landmarks: points.prefix(3).map { CGPoint(x: $0.x / width, y: $0.y / height) })
    }

    /// Cap detector/recognizer decode resolution at 3200 px so 40–60 MP JPEGs/HEIFs
    /// use hardware DCT/HEVC downsampling (~3–4× faster, ~3.5× less RAM) without
    /// starving `YuNet1280` (`1280` px) or `SFace`/`AuraFace` (`112×112` crops).
    private static let inferenceMaxDecodePixels = 3200

    func visionFaces(at url: URL) throws -> [Observation] {
        let image = try FacePipeline.orientedImage(at: url, maxPixels: Self.inferenceMaxDecodePixels)
        let size = CGSize(width: image.width, height: image.height)
        let rectangles = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        try handler.perform([rectangles])
        let faces = rectangles.results ?? []
        guard !faces.isEmpty else { return [] }
        let request = VNDetectFaceLandmarksRequest()
        request.inputFaceObservations = faces
        try handler.perform([request])
        return try faces.map { face in
            try Task.checkCancellation()
            let b = face.boundingBox
            let box = CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            let landmarks = request.results?.first { $0.boundingBox == b }?.landmarks
            func points(_ region: VNFaceLandmarkRegion2D?) -> [CGPoint] {
                region?.pointsInImage(imageSize: size).map { CGPoint(x: $0.x, y: size.height - $0.y) } ?? []
            }
            func center(_ region: VNFaceLandmarkRegion2D?) -> CGPoint? {
                let p = points(region)
                guard !p.isEmpty else { return nil }
                return CGPoint(x: p.map(\.x).reduce(0,+) / CGFloat(p.count), y: p.map(\.y).reduce(0,+) / CGFloat(p.count))
            }
            guard let landmarks, let left = center(landmarks.leftEye), let right = center(landmarks.rightEye),
                  let nose = points(landmarks.noseCrest).last else { return Observation(box: box, face: nil) }
            let eyes = [left, right].sorted { $0.x < $1.x }
            let dx = eyes[1].x - eyes[0].x, dy = eyes[1].y - eyes[0].y
            let mouth = points(landmarks.outerLips).sorted { $0.x * dx + $0.y * dy < $1.x * dx + $1.y * dy }
            guard let first = mouth.first, let last = mouth.last else { return Observation(box: box, face: nil) }
            let alignment = eyes + [nose, first, last]
            return Observation(box: box, face: try reviewFace(box, points: alignment, image: image))
        }
    }

    func reviewFaces(at url: URL, requireSingle: Bool = false) throws -> [ReviewFace] {
        let image = try Self.orientedImage(at: url, maxPixels: Self.inferenceMaxDecodePixels)
        let faces = try detector.landmarks(in: image)
        if requireSingle && faces.count > 1 { throw FaceModelError.multipleFaces }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        return try faces.map { face in
            let rect = face.box.intersection(bounds)
            let box = rect.applying(.init(scaleX: 1 / bounds.width, y: 1 / bounds.height))
            return try reviewFace(box, points: face.points, image: image)
        }
    }
}

enum FaceAlignment {
    // SFace's 112-pixel template, in YuNet landmark order (OpenCV face_recognize.cpp).
    static let template = [
        CGPoint(x: 38.2946, y: 51.6963), CGPoint(x: 73.5318, y: 51.5014),
        CGPoint(x: 56.0252, y: 71.7366), CGPoint(x: 41.5493, y: 92.3655),
        CGPoint(x: 70.7299, y: 92.2041)
    ]

    static func transform(for points: [CGPoint]) throws -> CGAffineTransform {
        guard points.count == template.count else { throw FaceModelError.invalidOutput }
        func center(_ points: [CGPoint]) -> CGPoint {
            let n = CGFloat(points.count)
            return CGPoint(x: points.map(\.x).reduce(0, +) / n, y: points.map(\.y).reduce(0, +) / n)
        }
        let p = center(points), q = center(template)
        // Least squares fit of a rotation and uniform scale about the centroids.
        var dot: CGFloat = 0, cross: CGFloat = 0, length: CGFloat = 0
        for (source, target) in zip(points, template) {
            let x = source.x - p.x, y = source.y - p.y
            dot += x * (target.x - q.x) + y * (target.y - q.y)
            cross += x * (target.y - q.y) - y * (target.x - q.x)
            length += x * x + y * y
        }
        guard length.isFinite, length > 0 else { throw FaceModelError.invalidOutput }
        let a = dot / length, b = cross / length
        return CGAffineTransform(a: a, b: b, c: -b, d: a,
                                 tx: q.x - a * p.x + b * p.y, ty: q.y - b * p.x - a * p.y)
    }
}

enum FaceInputPacking {
    /// Unpacks 8-bit `[R, G, B, X]` pixels into planar Float32 `[C, H, W]` order
    /// (`BGR` when `bgr == true`, `RGB` otherwise) using Accelerate.
    static func unpackRGBAToPlanarFloat(
        rgba: UnsafeMutableRawPointer,
        side: Int,
        bgr: Bool,
        rPlane: inout [UInt8],
        gPlane: inout [UInt8],
        bPlane: inout [UInt8],
        xPlane: inout [UInt8],
        destination: UnsafeMutablePointer<Float>
    ) {
        let count = side * side
        let rowBytes = side * 4
        var src = vImage_Buffer(data: rgba, height: vImagePixelCount(side), width: vImagePixelCount(side), rowBytes: rowBytes)
        rPlane.withUnsafeMutableBufferPointer { rBuf in
            gPlane.withUnsafeMutableBufferPointer { gBuf in
                bPlane.withUnsafeMutableBufferPointer { bBuf in
                    xPlane.withUnsafeMutableBufferPointer { xBuf in
                        // In memory order [R, G, B, X], ARGB8888toPlanar8 maps byte0->destA,
                        // byte1->destR, byte2->destG, byte3->destB.
                        var destR = vImage_Buffer(data: rBuf.baseAddress, height: vImagePixelCount(side), width: vImagePixelCount(side), rowBytes: side)
                        var destG = vImage_Buffer(data: gBuf.baseAddress, height: vImagePixelCount(side), width: vImagePixelCount(side), rowBytes: side)
                        var destB = vImage_Buffer(data: bBuf.baseAddress, height: vImagePixelCount(side), width: vImagePixelCount(side), rowBytes: side)
                        var destX = vImage_Buffer(data: xBuf.baseAddress, height: vImagePixelCount(side), width: vImagePixelCount(side), rowBytes: side)
                        vImageConvert_ARGB8888toPlanar8(&src, &destR, &destG, &destB, &destX, vImage_Flags(kvImageNoFlags))

                        let n = vDSP_Length(count)
                        if bgr {
                            vDSP_vfltu8(bBuf.baseAddress!, 1, destination, 1, n)
                            vDSP_vfltu8(gBuf.baseAddress!, 1, destination.advanced(by: count), 1, n)
                            vDSP_vfltu8(rBuf.baseAddress!, 1, destination.advanced(by: 2 * count), 1, n)
                        } else {
                            vDSP_vfltu8(rBuf.baseAddress!, 1, destination, 1, n)
                            vDSP_vfltu8(gBuf.baseAddress!, 1, destination.advanced(by: count), 1, n)
                            vDSP_vfltu8(bBuf.baseAddress!, 1, destination.advanced(by: 2 * count), 1, n)
                        }
                    }
                }
            }
        }
    }
}

extension MLMultiArray {
    /// Reads all elements into a contiguous `[Float]` without heap-boxing `NSNumber`s
    /// for `.float32` / `.float16` dense buffers.
    func readFloatsFast(count expectedCount: Int) -> [Float] {
        let count = expectedCount
        let isContiguous = isDenseContiguous
        if isContiguous && dataType == .float32 {
            var out = [Float](repeating: 0, count: count)
            withUnsafeBufferPointer(ofType: Float.self) { src in
                out.withUnsafeMutableBufferPointer { dst in
                    if let srcBase = src.baseAddress, let dstBase = dst.baseAddress {
                        dstBase.update(from: srcBase, count: count)
                    }
                }
            }
            return out
        }
        #if arch(arm64)
        if isContiguous && dataType == .float16 {
            var out = [Float](repeating: 0, count: count)
            withUnsafeBufferPointer(ofType: Float16.self) { src in
                for i in 0..<count {
                    out[i] = Float(src[i])
                }
            }
            return out
        }
        #endif
        return (0..<count).map { self[$0].floatValue }
    }

    private var isDenseContiguous: Bool {
        var expected = 1
        for dimIndex in stride(from: shape.count - 1, through: 0, by: -1) {
            if strides[dimIndex].intValue != expected { return false }
            expected *= shape[dimIndex].intValue
        }
        return true
    }

    /// Invokes `body` with a zero-copy float reader closure backed by raw memory for
    /// dense `.float32` / `.float16` outputs, falling back to subscripting otherwise.
    fileprivate func withFastFloatAccessor<R>(_ body: ((Int) -> Float) throws -> R) rethrows -> R {
        if isDenseContiguous && dataType == .float32 {
            return try withUnsafeBufferPointer(ofType: Float.self) { ptr in
                try body { ptr[$0] }
            }
        }
        #if arch(arm64)
        if isDenseContiguous && dataType == .float16 {
            return try withUnsafeBufferPointer(ofType: Float16.self) { ptr in
                try body { Float(ptr[$0]) }
            }
        }
        #endif
        return try body { self[$0].floatValue }
    }
}

/// Reusable per-detector/per-recognizer scratch context, planar buffers, and CoreML input
/// tensor so YuNet tiling doesn't allocate ~183 MB of transient buffers per photo.
final class CoreMLImageBuffer {
    let side: Int
    private let context: CGContext
    private let rgbaPointer: UnsafeMutableRawPointer
    private let pixels: MLMultiArray
    private let featureProvider: MLDictionaryFeatureProvider
    private var rPlane: [UInt8]
    private var gPlane: [UInt8]
    private var bPlane: [UInt8]
    private var xPlane: [UInt8]

    init(side: Int) throws {
        self.side = side
        let count = side * side
        guard let context = CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ), let data = context.data else {
            throw FaceModelError.unreadable
        }
        self.context = context
        self.rgbaPointer = data
        self.pixels = try MLMultiArray(shape: [1, 3, NSNumber(value: side), NSNumber(value: side)], dataType: .float32)
        self.featureProvider = try MLDictionaryFeatureProvider(dictionary: ["pixels": pixels])
        self.rPlane = [UInt8](repeating: 0, count: count)
        self.gPlane = [UInt8](repeating: 0, count: count)
        self.bPlane = [UInt8](repeating: 0, count: count)
        self.xPlane = [UInt8](repeating: 0, count: count)
    }

    func predict(model: MLModel, image: CGImage, transform: CGAffineTransform, bgr: Bool) throws -> MLFeatureProvider {
        context.saveGState()
        defer { context.restoreGState() }
        // Clear prior image/tile pixels so letterbox margins never leak stale content.
        context.clear(CGRect(x: 0, y: 0, width: side, height: side))
        // Face coordinates start at the upper left. Quartz draws from the lower left.
        context.translateBy(x: 0, y: CGFloat(side))
        context.scaleBy(x: 1, y: -1)
        context.concatenate(transform)
        context.translateBy(x: 0, y: CGFloat(image.height))
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))

        pixels.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
            guard let base = buffer.baseAddress else { return }
            FaceInputPacking.unpackRGBAToPlanarFloat(
                rgba: rgbaPointer,
                side: side,
                bgr: bgr,
                rPlane: &rPlane,
                gPlane: &gPlane,
                bPlane: &bPlane,
                xPlane: &xPlane,
                destination: base
            )
        }
        return try model.prediction(from: featureProvider)
    }
}

private final class AlignedFaceRecognizer: FaceRecognizer {
    let model: MLModel
    let variant: FaceModelSelection.Recognizer
    private let inputBuffer: CoreMLImageBuffer

    init(model: MLModel, variant: FaceModelSelection.Recognizer) throws {
        self.model = model
        self.variant = variant
        self.inputBuffer = try CoreMLImageBuffer(side: 112)
    }

    func features(in image: CGImage, landmarks: [CGPoint]) throws -> [Float] {
        let transform = try FaceAlignment.transform(for: landmarks)
        let result = try inputBuffer.predict(model: model, image: image, transform: transform, bgr: false)
        let aura = variant == .auraFace
        let expected = aura ? 512 : 128
        guard let output = result.featureValue(for: aura ? "embedding" : "fc1")?.multiArrayValue,
              output.count == expected
        else { throw FaceModelError.invalidOutput }
        return output.readFloatsFast(count: expected)
    }
}

enum FaceTiles {
    // Distribute overlap evenly so the last tile ends exactly at the image edge.
    static func origins(length: Int, side: Int) -> [Int] {
        guard length > side else { return [0] }
        let span = length - side
        let step = side * 3 / 4
        let intervals = (span + step - 1) / step
        return (0...intervals).map { $0 * span / intervals }
    }
}

private final class YuNet: FaceDetector {
    let model: MLModel
    let side: Int
    private let inputBuffer: CoreMLImageBuffer
    private typealias Candidate = (score: Float, box: CGRect, points: [CGPoint])

    init(model: MLModel, side: Int) throws {
        self.model = model
        self.side = side
        self.inputBuffer = try CoreMLImageBuffer(side: side)
    }

    func landmarks(in image: CGImage) throws -> [FaceDetection] {
        let longest = max(image.width, image.height)
        // Keep the reference 640-pixel framing for small photos. Further enlargement
        // can move the landmark predictions without adding any source detail.
        let fitted = min(side, max(640, longest))
        var candidates = try detect(image, scale: CGFloat(fitted) / CGFloat(longest), origin: .zero)
        if longest > side {
            for y in FaceTiles.origins(length: image.height, side: side) {
                for x in FaceTiles.origins(length: image.width, side: side) {
                    try Task.checkCancellation()
                    let rect = CGRect(x: x, y: y, width: min(image.width, side), height: min(image.height, side))
                    try autoreleasepool {
                        guard let tile = image.cropping(to: rect) else { throw FaceModelError.unreadable }
                        candidates += try detect(tile, scale: 1, origin: rect.origin)
                    }
                }
            }
        }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        return suppressDuplicates(candidates.filter { bounds.intersects($0.box) })
    }

    private func detect(_ image: CGImage, scale: CGFloat, origin: CGPoint) throws -> [Candidate] {
        let result = try inputBuffer.predict(model: model, image: image, transform: .init(scaleX: scale, y: scale), bgr: true)
        var candidates: [Candidate] = []
        for step in [8, 16, 32] {
            let width = side / step
            let anchorCount = width * width
            func output(_ name: String, _ channels: Int) throws -> MLMultiArray {
                guard let array = result.featureValue(for: "\(name)_\(step)")?.multiArrayValue,
                      array.count == anchorCount * channels else { throw FaceModelError.invalidOutput }
                return array
            }
            let cls = try output("cls", 1), obj = try output("obj", 1)
            let boxes = try output("bbox", 4), keys = try output("kps", 10)
            let unit = CGFloat(step) / scale
            cls.withFastFloatAccessor { readCls in
                obj.withFastFloatAccessor { readObj in
                    boxes.withFastFloatAccessor { readBox in
                        keys.withFastFloatAccessor { readKey in
                            for i in 0..<anchorCount {
                                let score = sqrt(readCls(i) * readObj(i))
                                guard score >= 0.85 else { continue }
                                let col = CGFloat(i % width) + origin.x / unit
                                let row = CGFloat(i / width) + origin.y / unit
                                let b = i * 4
                                let w = exp(Double(readBox(b + 2))) * unit
                                let h = exp(Double(readBox(b + 3))) * unit
                                let box = CGRect(
                                    x: (col + Double(readBox(b))) * unit - w / 2,
                                    y: (row + Double(readBox(b + 1))) * unit - h / 2,
                                    width: w,
                                    height: h
                                )
                                var points: [CGPoint] = []
                                points.reserveCapacity(5)
                                for j in 0..<5 {
                                    let offset = i * 10 + j * 2
                                    points.append(CGPoint(
                                        x: (col + Double(readKey(offset))) * unit,
                                        y: (row + Double(readKey(offset + 1))) * unit
                                    ))
                                }
                                candidates.append((score, box, points))
                            }
                        }
                    }
                }
            }
        }
        return candidates
    }

    private func suppressDuplicates(_ candidates: [Candidate]) -> [FaceDetection] {
        // Merge all scales and overlapping tiles in oriented source coordinates.
        var kept: [FaceDetection] = []
        for candidate in candidates.sorted(by: { $0.score > $1.score }) {
            let duplicate = kept.contains { other in
                let intersection = other.box.intersection(candidate.box)
                let overlap = intersection.width * intersection.height
                let union = other.box.width * other.box.height + candidate.box.width * candidate.box.height - overlap
                return overlap >= 0.3 * union
            }
            if !duplicate { kept.append(FaceDetection(box: candidate.box, points: candidate.points)) }
        }
        return kept
    }
}
