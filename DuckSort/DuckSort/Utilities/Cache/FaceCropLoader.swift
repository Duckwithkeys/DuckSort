import CoreGraphics
import Foundation

// Serialize source decodes and cache bounded face crops plus a 2-entry source LRU.
actor FaceCropLoader {
    static let shared = FaceCropLoader()

    private static let cropSide = 224
    private static let cropSize = CGSize(width: cropSide, height: cropSide)
    private static let cropCost = cropSide * cropSide * 4
    private static let cropPadding: CGFloat = 1.8
    private static let maxRecentSources = 2

    private let decoder: @Sendable (URL) throws -> CGImage
    private let cropCache = NSCache<NSString, CGImage>()
    private var recentSources: [(key: String, image: CGImage)] = []

    init(decoder: @escaping @Sendable (URL) throws -> CGImage = FacePipeline.orientedImage(at:)) {
        self.decoder = decoder
        cropCache.countLimit = 600
        cropCache.totalCostLimit = 120 * 1024 * 1024
    }

    func crop(_ box: CGRect, at url: URL) throws -> CGImage {
        try Task.checkCancellation()
        guard let source = ThumbnailSource(url) else { throw FaceModelError.unreadable }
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
