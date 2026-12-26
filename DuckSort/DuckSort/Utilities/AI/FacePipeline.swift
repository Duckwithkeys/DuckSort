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
        return zip(values, other.values).reduce(0) { $0 + $1.0 * $1.1 }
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
        detector = YuNet(model: try load(selection.detector.rawValue), side: selection.detector.side)
        recognizer = AlignedFaceRecognizer(model: try load(selection.recognizer.rawValue),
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

private extension MLModel {
    func predict(_ image: CGImage, side: Int, transform: CGAffineTransform, bgr: Bool) throws -> MLFeatureProvider {
        let count = side * side
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data else { throw FaceModelError.unreadable }
        // Face coordinates start at the upper left. Quartz draws from the lower left.
        context.translateBy(x: 0, y: CGFloat(side))
        context.scaleBy(x: 1, y: -1)
        context.concatenate(transform)
        context.translateBy(x: 0, y: CGFloat(image.height))
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = try MLMultiArray(shape: [1, 3, NSNumber(value: side), NSNumber(value: side)], dataType: .float32)
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        defer { withExtendedLifetime(context) {} }
        pixels.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
            for i in 0..<count {
                buffer[i] = Float(bytes[4 * i + (bgr ? 2 : 0)])
                buffer[count + i] = Float(bytes[4 * i + 1])
                buffer[2 * count + i] = Float(bytes[4 * i + (bgr ? 0 : 2)])
            }
        }
        let input = try MLDictionaryFeatureProvider(dictionary: ["pixels": pixels])
        return try prediction(from: input)
    }
}

private struct AlignedFaceRecognizer: FaceRecognizer {
    let model: MLModel
    let variant: FaceModelSelection.Recognizer

    func features(in image: CGImage, landmarks: [CGPoint]) throws -> [Float] {
        let transform = try FaceAlignment.transform(for: landmarks)
        let result = try model.predict(image, side: 112, transform: transform, bgr: false)
        let aura = variant == .auraFace
        guard let output = result.featureValue(for: aura ? "embedding" : "fc1")?.multiArrayValue,
              output.count == (aura ? 512 : 128)
        else { throw FaceModelError.invalidOutput }
        return (0..<output.count).map { output[$0].floatValue }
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

private struct YuNet: FaceDetector {
    let model: MLModel
    let side: Int
    private typealias Candidate = (score: Float, box: CGRect, points: [CGPoint])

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
        let result = try model.predict(image, side: side, transform: .init(scaleX: scale, y: scale), bgr: true)
        var candidates: [Candidate] = []
        for step in [8, 16, 32] {
            let width = side / step
            func output(_ name: String, _ channels: Int) throws -> MLMultiArray {
                guard let array = result.featureValue(for: "\(name)_\(step)")?.multiArrayValue,
                      array.count == width * width * channels else { throw FaceModelError.invalidOutput }
                return array
            }
            let cls = try output("cls", 1), obj = try output("obj", 1)
            let boxes = try output("bbox", 4), keys = try output("kps", 10)
            let unit = CGFloat(step) / scale
            for i in 0..<(width * width) {
                let score = sqrt(cls[i].floatValue * obj[i].floatValue)
                guard score >= 0.85 else { continue }
                let col = CGFloat(i % width) + origin.x / unit
                let row = CGFloat(i / width) + origin.y / unit
                let w = exp(boxes[i * 4 + 2].doubleValue) * unit
                let h = exp(boxes[i * 4 + 3].doubleValue) * unit
                let box = CGRect(x: (col + boxes[i * 4].doubleValue) * unit - w / 2,
                                 y: (row + boxes[i * 4 + 1].doubleValue) * unit - h / 2,
                                 width: w, height: h)
                var points: [CGPoint] = []
                for j in 0..<5 {
                    let offset = i * 10 + j * 2
                    points.append(CGPoint(x: (col + keys[offset].doubleValue) * unit,
                                          y: (row + keys[offset + 1].doubleValue) * unit))
                }
                candidates.append((score, box, points))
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
