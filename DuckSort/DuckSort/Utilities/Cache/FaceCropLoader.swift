import CoreGraphics
import Foundation
import ImageIO

// Serialize source decodes and cache bounded face crops plus a 2-entry source LRU.
actor FaceCropLoader {
    static let shared = FaceCropLoader()

    private static let cropSide = 224
    private static let cropSize = CGSize(width: cropSide, height: cropSide)
    private static let cropCost = cropSide * cropSide * 4
    private static let fastCropSide = 128
    private static let fastCropCost = fastCropSide * fastCropSide * 4
    private static let cropPadding: CGFloat = 1.8
    private static let maxRecentSources = 2
    private static let fastPreviewMaxPixels: CGFloat = 640

    nonisolated(unsafe) private static let fastCropCache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 800
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    private let decoder: @Sendable (URL) throws -> CGImage
    nonisolated(unsafe) private let cropCache = NSCache<NSString, CGImage>()
    private var recentSources: [(key: String, image: CGImage)] = []

    init(decoder: @escaping @Sendable (URL) throws -> CGImage = { try FacePipeline.orientedImage(at: $0) }) {
        self.decoder = decoder
        cropCache.countLimit = 600
        cropCache.totalCostLimit = 120 * 1024 * 1024
    }

    nonisolated func cachedCrop(_ box: CGRect, at url: URL) -> CGImage? {
        guard let source = ThumbnailSource.peek(for: url) else { return nil }
        let key = "\(source.key(size: Self.cropSize))_\(box.origin.x)_\(box.origin.y)_\(box.width)_\(box.height)" as NSString
        return cropCache.object(forKey: key)
    }

    /// Fast, non-blocking low-resolution crop from an already cached thumbnail or a small
    /// embedded preview decode. Runs off the `FaceCropLoader` actor so grids paint rapidly
    /// while full-resolution HQ crops load progressively behind them.
    static func fastCrop(_ box: CGRect, at url: URL) async -> CGImage? {
        await Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled, let source = ThumbnailSource(url) else { return nil }
            ThumbnailSource.record(source)
            let fastSize = CGSize(width: fastCropSide, height: fastCropSide)
            let key = "\(source.key(size: fastSize))_\(box.origin.x)_\(box.origin.y)_\(box.width)_\(box.height)" as NSString
            if let cached = fastCropCache.object(forKey: key) {
                return cached
            }

            let previewImage: CGImage?
            if let cachedNS = ThumbnailCache.global.anyCachedImage(for: url),
               let cg = cachedNS.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                previewImage = cg
            } else if let rawPreview = FastRAWPreviewExtractor.decodePreviewCGImage(
                from: url,
                maxPixels: fastPreviewMaxPixels
            ) {
                previewImage = rawPreview
            } else if let cgSource = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) {
                previewImage = CGImageSourceCreateThumbnailAtIndex(cgSource, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: fastPreviewMaxPixels,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true
                ] as CFDictionary)
            } else {
                previewImage = nil
            }

            guard let previewImage,
                  !Task.isCancelled,
                  let crop = FacePipeline.closeUp(box, in: previewImage, padding: cropPadding),
                  let context = CGContext(
                      data: nil,
                      width: fastCropSide,
                      height: fastCropSide,
                      bitsPerComponent: 8,
                      bytesPerRow: 0,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                  ) else {
                return nil
            }
            context.interpolationQuality = .low
            context.draw(crop, in: CGRect(x: 0, y: 0, width: fastCropSide, height: fastCropSide))
            guard let result = context.makeImage() else { return nil }
            fastCropCache.setObject(result, forKey: key, cost: fastCropCost)
            return result
        }.value
    }

    func crop(_ box: CGRect, at url: URL) throws -> CGImage {
        try Task.checkCancellation()
        guard let source = ThumbnailSource(url) else { throw FaceModelError.unreadable }
        ThumbnailSource.record(source)
        let key = "\(source.key(size: Self.cropSize))_\(box.origin.x)_\(box.origin.y)_\(box.width)_\(box.height)" as NSString
        if let cached = cropCache.object(forKey: key) {
            return cached
        }

        let image: CGImage
        if let cached = LargeImageLoader.cachedCGImage(for: source) {
            let rect = FacePipeline.cropRect(
                box,
                in: CGSize(width: cached.width, height: cached.height),
                padding: Self.cropPadding
            )
            if min(rect.width, rect.height) >= CGFloat(Self.cropSide) {
                image = cached
            } else {
                image = try orientedSource(for: source)
            }
        } else {
            image = try orientedSource(for: source)
        }

        guard let crop = FacePipeline.closeUp(box, in: image, padding: Self.cropPadding),
              let context = CGContext(
                  data: nil,
                  width: Self.cropSide,
                  height: Self.cropSide,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { throw FaceModelError.unreadable }
        context.interpolationQuality = .high
        context.draw(crop, in: CGRect(x: 0, y: 0, width: Self.cropSide, height: Self.cropSide))
        guard let result = context.makeImage() else { throw FaceModelError.unreadable }
        cropCache.setObject(result, forKey: key, cost: Self.cropCost)
        return result
    }

    func orientedSource(for url: URL) throws -> CGImage {
        try Task.checkCancellation()
        guard let source = ThumbnailSource(url) else { throw FaceModelError.unreadable }
        return try orientedSource(for: source)
    }

    func evictAll() {
        cropCache.removeAllObjects()
        Self.fastCropCache.removeAllObjects()
        recentSources.removeAll()
    }

    private func orientedSource(for source: ThumbnailSource) throws -> CGImage {
        let key = source.key(size: .zero)
        if let index = recentSources.firstIndex(where: { $0.key == key }) {
            let entry = recentSources.remove(at: index)
            recentSources.append(entry)
            return entry.image
        }
        try Task.checkCancellation()
        let image = try decoder(source.url)
        recentSources.append((key: key, image: image))
        if recentSources.count > Self.maxRecentSources {
            recentSources.removeFirst(recentSources.count - Self.maxRecentSources)
        }
        return image
    }
}
