//
//  VisionEngineActor.swift
//  DuckSort
//
//  On-device AI classification engine using Apple's Vision framework and Neural Engine.
//  Performs scene, object, landscape, and pet detection off the main thread.
//

import Foundation
import Vision
import AppKit

@globalActor
actor VisionActor {
    static let shared = VisionActor()
}

struct VisionClassificationResult: Sendable, Identifiable {
    var id: String { identifier }
    let identifier: String
    let confidence: Float
}

@VisionActor
final class VisionEngineActor {
    static let shared = VisionEngineActor()

    private let cache = NSCache<NSURL, NSArray>()
    private let classifyRequest: VNClassifyImageRequest
    private let bodyPoseRequest: VNDetectHumanBodyPoseRequest
    private let featurePrintRequest: VNGenerateImageFeaturePrintRequest

    private init() {
        cache.countLimit = 500
        let classify = VNClassifyImageRequest()
        classify.preferBackgroundProcessing = true
        self.classifyRequest = classify

        let bodyPose = VNDetectHumanBodyPoseRequest()
        bodyPose.preferBackgroundProcessing = true
        self.bodyPoseRequest = bodyPose

        let featurePrint = VNGenerateImageFeaturePrintRequest()
        featurePrint.preferBackgroundProcessing = true
        self.featurePrintRequest = featurePrint
    }

    nonisolated private static let decodeQueue = DispatchQueue(label: "com.ducksort.vision.imageio", qos: .utility, attributes: .concurrent)

    nonisolated private static func decodeThumbnail(at url: URL, maxPixels: CGFloat) async -> CGImage? {
        let minReusableEdge = min(256, Int(maxPixels))
        if let cached = ThumbnailCache.global.peekAnyCachedImage(for: url),
           let cg = cached.cgImage(forProposedRect: nil, context: nil, hints: nil),
           max(cg.width, cg.height) >= (maxPixels <= 299 ? minReusableEdge : Int(maxPixels)) {
            return cg
        }
        if let preview = LargeImageLoader.peekPreviewCGImage(for: url),
           max(preview.width, preview.height) >= (maxPixels <= 299 ? minReusableEdge : Int(maxPixels)) {
            return preview
        }

        return await withCheckedContinuation { continuation in
            Self.decodeQueue.async {
                let ext = url.pathExtension.lowercased()
                let isRaw = FileExtension.rawLikeExtensions.contains(ext) && !FileExtension.heifLikeExtensions.contains(ext)
                if isRaw,
                   let fastPreview = FastRAWPreviewExtractor.decodePreviewCGImage(from: url, maxPixels: maxPixels) {
                    continuation.resume(returning: fastPreview)
                    return
                }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCache: false
                ]
                guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cgImage = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: cgImage)
            }
        }
    }

    /// Classifies the content of an image file asynchronously with Neural Engine acceleration.
    func classifyImage(at url: URL, confidenceThreshold: Float = 0.3) async throws -> [VisionClassificationResult] {
        let nsURL = url.standardizedFileURL as NSURL
        if let cached = cache.object(forKey: nsURL) as? [VisionClassificationResult] {
            return cached.filter { $0.confidence >= confidenceThreshold }
        }

        guard let cgImage = await Self.decodeThumbnail(at: url, maxPixels: 299) else {
            return []
        }

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([classifyRequest])

        guard let observations = classifyRequest.results else {
            return []
        }

        let results = observations.map { VisionClassificationResult(identifier: $0.identifier, confidence: $0.confidence) }
        cache.setObject(results as NSArray, forKey: nsURL)

        return results.filter { $0.confidence >= confidenceThreshold }
    }

    /// Detects human body poses within an image file.
    func detectBodyPoses(at url: URL) async throws -> Int {
        guard let cgImage = await Self.decodeThumbnail(at: url, maxPixels: 1024) else {
            return 0
        }

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([bodyPoseRequest])

        return bodyPoseRequest.results?.count ?? 0
    }

    /// Generates a Vision feature print embedding vector for similarity and burst culling lookups.
    func generateFeaturePrint(at url: URL) async throws -> [Float] {
        AppLogger.vision.debug("Generating feature print for \(url.lastPathComponent)")
        guard let cgImage = await Self.decodeThumbnail(at: url, maxPixels: 512) else {
            AppLogger.vision.warning("Failed to create CGImage source/thumbnail for feature print: \(url.lastPathComponent)")
            return []
        }

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([featurePrintRequest])
        } catch {
            AppLogger.vision.error("Feature print VNImageRequestHandler perform failed: \(error.localizedDescription) for \(url.lastPathComponent)")
            throw error
        }

        guard let observation = featurePrintRequest.results?.first as? VNFeaturePrintObservation else {
            AppLogger.vision.warning("No VNFeaturePrintObservation returned for \(url.lastPathComponent)")
            return []
        }

        guard observation.elementType == .float else {
            AppLogger.vision.warning("Unexpected VNFeaturePrintObservation elementType \(observation.elementType.rawValue) for \(url.lastPathComponent)")
            return []
        }

        let elementCount = observation.elementCount
        let requiredBytes = elementCount * MemoryLayout<Float>.stride
        let data = observation.data
        guard elementCount > 0, data.count >= requiredBytes else {
            return []
        }

        var vector = [Float](repeating: 0, count: elementCount)
        data.withUnsafeBytes { rawBuffer in
            if let floatBuffer = rawBuffer.bindMemory(to: Float.self).baseAddress {
                for i in 0..<elementCount {
                    vector[i] = floatBuffer[i]
                }
            }
        }
        return vector
    }
}
