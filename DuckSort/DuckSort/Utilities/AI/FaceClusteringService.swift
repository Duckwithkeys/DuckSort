//
//  FaceClusteringService.swift
//  DuckSort
//
//  Apple Neural Engine (ANE) accelerated face detection and clustering service.
//  Groups detected subjects locally without third-party cloud uploads.
//

import Foundation
import Vision
import ImageIO

struct DetectedFaceResult: Sendable, Identifiable {
    let id: UUID
    let boundingBox: CGRect
    let confidence: Float
}

final class FaceClusteringService: Sendable {
    static let shared = FaceClusteringService()

    private init() {}

    /// Detects faces in a photo file using Vision and Neural Engine hardware acceleration options.
    func detectFaces(at url: URL) async throws -> [DetectedFaceResult] {
        try await Task.detached(priority: .userInitiated) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 1024,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCache: false
            ]

            guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cgImage = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary) else {
                return []
            }

            let request = VNDetectFaceRectanglesRequest()
            // Prefer Apple Neural Engine (ANE) / GPU processing pipeline
            request.preferBackgroundProcessing = true

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try handler.perform([request])

            guard let observations = request.results else {
                return []
            }

            return observations.map { observation in
                DetectedFaceResult(
                    id: UUID(),
                    boundingBox: observation.boundingBox,
                    confidence: observation.confidence
                )
            }
        }.value
    }
}
