//
//  ThumbnailView.swift
//  PhotomatorSort
//
//  Performance-critical path: thumbnails must load without ever blocking the
//  main thread or triggering the beach ball.
//
//  Architecture
//  ───────────
//  • ThumbnailView       — SwiftUI view (main actor). Observes ThumbnailLoader.
//  • ThumbnailLoader     — @MainActor ObservableObject. Only stores the result
//                          image; delegates ALL I/O to ThumbnailService.
//  • ThumbnailService    — Global actor (not MainActor). Owns an async semaphore
//                          that caps concurrent decodes to core-count (4–8).
//                          All CGImageSource, QL, and NSWorkspace calls happen
//                          here, never on main.
//  • ThumbnailCache      — Thread-safe NSCache wrapper (memory tier).
//                          Reads & writes happen on ThumbnailService's executor.
//  • DiskThumbnailCache  — Actor-isolated disk cache (JPEG on disk).
//                          Two-tier lookup: memory → disk → decode.
//

import AppKit
import ImageIO
import QuickLookThumbnailing
import SwiftUI

// MARK: - View

struct ThumbnailView: View {
    let url: URL?
    var size: CGSize = CGSize(width: 600, height: 600)
    var cornerRadius: CGFloat = Theme.Radius.xl
    var contentMode: ContentMode = .fill
    @StateObject private var loader = ThumbnailLoader()
    @State private var isLoading = true

    var body: some View {
        let bucketed = ThumbnailService.bucketSize(for: size)
        let cachedHit = url.flatMap {
            ThumbnailCache.global.image(for: $0, size: bucketed)
                ?? ThumbnailCache.global.anyCachedImage(for: $0)
        }
        let displayedImage = loader.image ?? cachedHit

        Color.clear
            .overlay {
                ZStack {
                    // Placeholder / skeleton
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Theme.Color.cellBackground,
                                    Theme.Color.separator.opacity(0.6)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )

                    if let image = displayedImage {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: contentMode)
                    } else {
                        // Show subtle animated shimmer while loading
                        ShimmerView()
                            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                            .opacity(isLoading ? 1 : 0)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            }
        .task(id: ThumbnailTaskKey(url: url, bucket: Int(bucketed.width))) {
            guard let url else {
                isLoading = false
                return
            }

            // Fast synchronous memory-cache hit (already rendered above)
            if let hit = ThumbnailCache.global.image(for: url, size: bucketed) {
                loader.image = hit
                isLoading = false
                return
            }

            isLoading = true
            let scale = NSScreen.main?.backingScaleFactor ?? 2
            let ext = url.pathExtension.lowercased()
            let isRaw = FileExtension.rawLikeExtensions.contains(ext) && !FileExtension.heifLikeExtensions.contains(ext)

            // Stage 1 (Instant): for heavy RAW files only, grab the embedded EXIF preview
            // first (<2 ms) so RAW grids pop in immediately. JPEGs/HEIFs go straight to
            // hardware-accelerated single-pass decode to avoid opening the file twice.
            if isRaw, loader.image == nil,
               let preview = await ThumbnailService.shared.embeddedPreview(for: url, maxPixels: 320) {
                guard !Task.isCancelled else { return }
                loader.image = preview
            }

            // While actively scrolling, hold off on full Retina upgrades until scroll settles
            // if we already have a preview on screen.
            if loader.image != nil && ScrollStateObserver.shared.isScrolling {
                for await isScrolling in ScrollStateObserver.shared.$isScrolling.values {
                    if !isScrolling { break }
                }
            }

            guard !Task.isCancelled else { return }

            // Stage 2 (Crisp Retina Decode): decode full bucketed resolution and cache to disk.
            if let result = await ThumbnailService.shared.thumbnail(for: url, size: bucketed, scale: scale) {
                guard !Task.isCancelled else { return }
                loader.image = result
            }
            isLoading = false
        }
    }
}

private struct ThumbnailTaskKey: Equatable {
    let url: URL?
    let bucket: Int
}

// MARK: - Shimmer placeholder

/// Lightweight animated shimmer shown while thumbnails decode.
private struct ShimmerView: View {
    @State private var phase: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            Rectangle()
                .fill(
                    LinearGradient(
                        stops: [
                            .init(color: Theme.Color.cellBackground.opacity(0.6), location: 0),
                            .init(color: Theme.Color.separator.opacity(0.4), location: 0.4),
                            .init(color: Theme.Color.cellBackground.opacity(0.6), location: 1)
                        ],
                        startPoint: UnitPoint(x: phase - 0.3, y: 0.5),
                        endPoint: UnitPoint(x: phase + 0.3, y: 0.5)
                    )
                )
                .onAppear {
                    withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) {
                        phase = 1.3
                    }
                }
        }
    }
}

// MARK: - Loader

@MainActor
final class ThumbnailLoader: ObservableObject {
    @Published var image: NSImage?
}

// MARK: - Service

// MARK: - ThumbnailService (lock-free, full-core parallel decode pipeline)

final class ThumbnailService: @unchecked Sendable {
    static let shared = ThumbnailService()

    /// Dedicated `.default` QoS queue for ImageIO decodes so SwiftUI `.userInitiated`
    /// tasks never block the cooperative pool or invert priority against ImageIO's
    /// internal `.default`-QoS codec threads.
    nonisolated private static let decodeQueue = DispatchQueue(
        label: "com.ducksort.thumbnail.decode",
        qos: .default,
        attributes: .concurrent
    )

    /// Quantize thumbnail decode dimensions into crisp Retina tiers (points)
    /// so Filmstrip (120 pt -> 240 px) and Grid (220 / 320 / 440 pt -> 440 / 640 / 880 px)
    /// decode at optimal speed without wasting CPU on oversized textures.
    nonisolated static func bucketSize(for size: CGSize) -> CGSize {
        let maxDim = max(size.width, size.height)
        if maxDim <= 100 {
            return CGSize(width: 120, height: 120)
        } else if maxDim <= 180 {
            return CGSize(width: 220, height: 220)
        } else if maxDim <= 320 {
            return CGSize(width: 320, height: 320)
        } else {
            return CGSize(width: 440, height: 440)
        }
    }

    // Use all available CPU cores (2x core count so I/O + hardware JPEG/HEIF
    // decoders stay saturated without stalling on disk reads).
    private let semaphore = AsyncSemaphore(
        limit: max(8, ProcessInfo.processInfo.activeProcessorCount * 2)
    )
    private let inFlightLock = NSLock()
    private var inFlightTasks: [String: Task<NSImage?, Never>] = [:]

    /// Count of currently active thumbnail decodes (used to politely throttle
    /// background EXIF scanning while visible thumbnails are decoding).
    var activeDecodeCount: Int {
        inFlightLock.withLock { inFlightTasks.count }
    }

    private init() {}

    /// Stage 1 instant embedded EXIF/JPEG preview (no full RAW demosaic).
    /// Tries Photo Mechanic–style header extraction first (~1 ms, skips RawCamera.bundle),
    /// falling back to ImageIO embedded preview.
    nonisolated func embeddedPreview(for url: URL, maxPixels: CGFloat = 320) async -> NSImage? {
        let previewSize = CGSize(width: 160, height: 160)
        if let hit = ThumbnailCache.global.image(for: url, size: previewSize) {
            return hit
        }
        let cg: CGImage? = await withCheckedContinuation { continuation in
            Self.decodeQueue.async {
                if let fast = FastRAWPreviewExtractor.decodePreviewCGImage(from: url, maxPixels: maxPixels) {
                    continuation.resume(returning: fast)
                    return
                }
                continuation.resume(returning: nil)
            }
        }
        let resolvedCG: CGImage?
        if let cg {
            resolvedCG = cg
        } else {
            resolvedCG = await decodeWithImageIO(url: url, maxPixels: maxPixels, alwaysCreate: false)
        }
        guard let finalCG = resolvedCG else { return nil }
        let ns = NSImage(cgImage: finalCG, size: NSSize(width: finalCG.width, height: finalCG.height))
        ThumbnailCache.global.insert(ns, for: url, size: previewSize)
        return ns
    }

    /// Prefetch a batch of upcoming thumbnails in the background at low priority.
    nonisolated static func prefetch(urls: [URL], size: CGSize, scale: CGFloat = 2.0) {
        let bucketed = Self.bucketSize(for: size)
        Task.detached(priority: .utility) {
            for url in urls {
                if ThumbnailCache.global.image(for: url, size: bucketed) != nil { continue }
                _ = await ThumbnailService.shared.thumbnail(for: url, size: bucketed, scale: scale)
            }
        }
    }

    private func diskCacheSize(for size: CGSize) -> CGSize {
        Self.bucketSize(for: size)
    }

    func thumbnail(for url: URL?, size: CGSize, scale: CGFloat = 2.0, skipMemoryCache: Bool = false) async -> NSImage? {
        guard let url else { return nil }

        let bucketSize = diskCacheSize(for: size)

        // 1. Memory cache (lock-free NSCache lookup, zero actor hops)
        if !skipMemoryCache, let hit = ThumbnailCache.global.image(for: url, size: bucketSize) {
            return hit
        }

        // 2. In-flight task deduplication (lightweight NSLock, zero actor serialization)
        let key = "\(url.path)_\(Int(bucketSize.width))x\(Int(bucketSize.height))"
        let task: Task<NSImage?, Never> = inFlightLock.withLock {
            if let existing = inFlightTasks[key] {
                return existing
            }
            let created = Task<NSImage?, Never>(priority: .medium) {
                defer {
                    self.inFlightLock.withLock {
                        _ = self.inFlightTasks.removeValue(forKey: key)
                    }
                }

                // 2a. Disk cache (pre-decompressed off main thread!)
                let diskHit: NSImage? = await withCheckedContinuation { continuation in
                    Self.decodeQueue.async {
                        continuation.resume(returning: DiskThumbnailCache.shared.image(for: url, size: bucketSize))
                    }
                }
                if let diskHit {
                    ThumbnailCache.global.insert(diskHit, for: url, size: bucketSize)
                    return diskHit
                }

                do {
                    try Task.checkCancellation()
                    try await self.semaphore.acquire()
                } catch {
                    return nil
                }

                do {
                    let result = try await self.decode(url: url, size: bucketSize, scale: scale, bucketSize: bucketSize)
                    await self.semaphore.release()
                    return result
                } catch {
                    await self.semaphore.release()
                    return nil
                }
            }
            inFlightTasks[key] = created
            return created
        }

        return await task.value
    }

    private func decode(url: URL, size: CGSize, scale: CGFloat, bucketSize: CGSize) async throws -> NSImage? {
        try Task.checkCancellation()

        let maxPixels = max(size.width, size.height) * scale
        let ext = url.pathExtension.lowercased()
        let isRaw = FileExtension.rawLikeExtensions.contains(ext) && !FileExtension.heifLikeExtensions.contains(ext)

        // 0. Ultra-fast RAW embedded JPEG path (bypasses RawCamera.bundle completely: ~1–2 ms!)
        if isRaw {
            let fastCG: CGImage? = await withCheckedContinuation { continuation in
                Self.decodeQueue.async {
                    continuation.resume(returning: FastRAWPreviewExtractor.decodePreviewCGImage(from: url, maxPixels: maxPixels))
                }
            }
            if let fastCG {
                try Task.checkCancellation()
                let ns = NSImage(cgImage: fastCG, size: NSSize(width: fastCG.width, height: fastCG.height))
                ThumbnailCache.global.insert(ns, for: url, size: bucketSize)
                Task(priority: .background) {
                    await DiskThumbnailCache.shared.insert(ns, for: url, size: bucketSize)
                }
                return ns
            }
        }

        // 1. Fast path: ImageIO (hardware JPEG / HEIF / RAW fallback)
        if let cgImage = await decodeWithImageIO(url: url, maxPixels: maxPixels, alwaysCreate: true) {
            try Task.checkCancellation()
            let ns = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            ThumbnailCache.global.insert(ns, for: url, size: bucketSize)
            Task(priority: .background) {
                await DiskThumbnailCache.shared.insert(ns, for: url, size: bucketSize)
            }
            return ns
        }

        // 1b. HEIF / HEIC fallback using optimized load
        if FileExtension.heifLikeExtensions.contains(ext) {
            if let cg = await loadWithImageIOFallback(url: url, maxPixels: maxPixels) {
                try Task.checkCancellation()
                let ns = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                ThumbnailCache.global.insert(ns, for: url, size: size)
                Task(priority: .background) {
                    await DiskThumbnailCache.shared.insert(ns, for: url, size: bucketSize)
                }
                return ns
            }
        }

        // 2. Slow path: QuickLook
        try Task.checkCancellation()
        
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: size,
            scale: scale,
            representationTypes: .thumbnail
        )
        
        do {
            let rep = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            try Task.checkCancellation()
            let image = rep.nsImage
            ThumbnailCache.global.insert(image, for: url, size: size)
            Task(priority: .background) {
                await DiskThumbnailCache.shared.insert(image, for: url, size: bucketSize)
            }
            return image
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            ThumbnailCache.global.insert(icon, for: url, size: size)
            return icon
        }
    }

    /// Applies EXIF orientation to a CGImage when decoded via CGImageSourceCreateImageAtIndex.
    nonisolated static func applyOrientation(from source: CGImageSource, to cgImage: CGImage) -> CGImage {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawOrientation = properties[kCGImagePropertyOrientation] as? UInt32,
              let orientation = CGImagePropertyOrientation(rawValue: rawOrientation),
              orientation != .up else {
            return cgImage
        }
        
        let width = cgImage.width
        let height = cgImage.height
        let isTransposed = (orientation == .left || orientation == .right || orientation == .leftMirrored || orientation == .rightMirrored)
        let targetW = isTransposed ? height : width
        let targetH = isTransposed ? width : height
        
        guard let colorSpace = cgImage.colorSpace,
              let context = CGContext(
                  data: nil,
                  width: targetW,
                  height: targetH,
                  bitsPerComponent: cgImage.bitsPerComponent,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: cgImage.bitmapInfo.rawValue
              ) else { return cgImage }
        
        switch orientation {
        case .up:
            break
        case .upMirrored:
            context.translateBy(x: CGFloat(targetW), y: 0)
            context.scaleBy(x: -1.0, y: 1.0)
        case .down:
            context.translateBy(x: CGFloat(targetW), y: CGFloat(targetH))
            context.rotate(by: .pi)
        case .downMirrored:
            context.translateBy(x: 0, y: CGFloat(targetH))
            context.scaleBy(x: 1.0, y: -1.0)
        case .leftMirrored:
            context.rotate(by: .pi / 2.0)
            context.scaleBy(x: 1.0, y: -1.0)
        case .right:
            context.translateBy(x: CGFloat(targetW), y: 0)
            context.rotate(by: .pi / 2.0)
        case .rightMirrored:
            context.translateBy(x: CGFloat(targetW), y: CGFloat(targetH))
            context.rotate(by: .pi / 2.0)
            context.scaleBy(x: -1.0, y: 1.0)
        case .left:
            context.translateBy(x: 0, y: CGFloat(targetH))
            context.rotate(by: -.pi / 2.0)
        @unknown default:
            break
        }
        
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? cgImage
    }

    nonisolated private func decodeWithImageIO(url: URL, maxPixels: CGFloat, alwaysCreate: Bool) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return await withCheckedContinuation { continuation in
            Self.decodeQueue.async {
                let ext = url.pathExtension.lowercased()
                var sourceOptions: [CFString: Any] = [
                    kCGImageSourceShouldCache: true
                ]
                if let typeHint = FileExtension.typeIdentifierHint(for: ext) {
                    sourceOptions[kCGImageSourceTypeIdentifierHint] = typeHint
                }
                guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
                    continuation.resume(returning: nil)
                    return
                }

                var decodeOptions: [CFString: Any] = [
                    kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceShouldAllowFloat: true
                ]
                if alwaysCreate {
                    decodeOptions[kCGImageSourceCreateThumbnailFromImageAlways] = true
                } else {
                    // Instant path: only return embedded EXIF/JPEG preview if present.
                    decodeOptions[kCGImageSourceCreateThumbnailFromImageIfAbsent] = false
                }
                guard let result = CGImageSourceCreateThumbnailAtIndex(source, 0, decodeOptions as CFDictionary) else {
                    continuation.resume(returning: nil)
                    return
                }
                let oriented = Self.ensureOrientedIfNeeded(from: source, thumbnail: result)
                continuation.resume(returning: oriented)
            }
        }
    }

    nonisolated private static func ensureOrientedIfNeeded(from source: CGImageSource, thumbnail: CGImage) -> CGImage {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawOrientation = properties[kCGImagePropertyOrientation] as? UInt32,
              let orientation = CGImagePropertyOrientation(rawValue: rawOrientation),
              orientation != .up,
              let rawW = properties[kCGImagePropertyPixelWidth] as? Int,
              let rawH = properties[kCGImagePropertyPixelHeight] as? Int,
              rawW != rawH else {
            return thumbnail
        }
        let isTransposed = (orientation == .left || orientation == .right || orientation == .leftMirrored || orientation == .rightMirrored)
        if isTransposed && (rawW > rawH) == (thumbnail.width > thumbnail.height) {
            return Self.applyOrientation(from: source, to: thumbnail)
        }
        return thumbnail
    }

    nonisolated private func loadWithImageIOFallback(url: URL, maxPixels: CGFloat) async -> CGImage? {
        await withCheckedContinuation { continuation in
            Self.decodeQueue.async {
                let ext = url.pathExtension.lowercased()
                var sourceOptions: [CFString: Any] = [
                    kCGImageSourceShouldCache: true
                ]
                if let typeHint = FileExtension.typeIdentifierHint(for: ext) {
                    sourceOptions[kCGImageSourceTypeIdentifierHint] = typeHint
                }
                guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
                    continuation.resume(returning: nil)
                    return
                }

                let decodeOptions: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true
                ]
                if let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, decodeOptions as CFDictionary) {
                    continuation.resume(returning: thumb)
                    return
                }

                guard let rawCGImage = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
                    continuation.resume(returning: nil)
                    return
                }
                let orientedImage = Self.applyOrientation(from: source, to: rawCGImage)
                let width = CGFloat(orientedImage.width)
                let height = CGFloat(orientedImage.height)
                let scale = min(maxPixels / max(width, height), 1.0)
                guard scale < 1.0 else {
                    continuation.resume(returning: orientedImage)
                    return
                }
                let targetW = Int(width * scale)
                let targetH = Int(height * scale)
                guard let colorSpace = orientedImage.colorSpace,
                      let context = CGContext(
                          data: nil,
                          width: targetW,
                          height: targetH,
                          bitsPerComponent: orientedImage.bitsPerComponent,
                          bytesPerRow: 0,
                          space: colorSpace,
                          bitmapInfo: orientedImage.bitmapInfo.rawValue
                      ) else {
                    continuation.resume(returning: orientedImage)
                    return
                }
                context.interpolationQuality = .high
                context.draw(orientedImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
                continuation.resume(returning: context.makeImage() ?? orientedImage)
            }
        }
    }
}

// MARK: - Thread-safe memory cache

final class ThumbnailCache {
    nonisolated(unsafe) static let global = ThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()

    init() {
        let physicalMemory = ProcessInfo.processInfo.physicalMemory
        let memoryGB = Int(physicalMemory / (1024 * 1024 * 1024))
        if memoryGB >= 32 {
            cache.countLimit = 2500
            cache.totalCostLimit = 400 * 1024 * 1024
        } else if memoryGB >= 16 {
            cache.countLimit = 1500
            cache.totalCostLimit = 200 * 1024 * 1024
        } else {
            cache.countLimit = 800
            cache.totalCostLimit = 120 * 1024 * 1024
        }
    }

    private func cacheKey(for url: URL, size: CGSize) -> NSString {
        "\(url.path)_\(Int(size.width))x\(Int(size.height))" as NSString
    }

    func image(for url: URL, size: CGSize) -> NSImage? {
        cache.object(forKey: cacheKey(for: url, size: size))
    }

    /// Returns the highest-resolution cached thumbnail available for `url` across
    /// all bucket tiers so LargeImagePane can render instantaneously on frame 0.
    func anyCachedImage(for url: URL) -> NSImage? {
        let sizes = [
            CGSize(width: 440, height: 440),
            CGSize(width: 320, height: 320),
            CGSize(width: 220, height: 220),
            CGSize(width: 120, height: 120),
            CGSize(width: 800, height: 800),
            CGSize(width: 560, height: 560),
            CGSize(width: 600, height: 600),
            CGSize(width: 160, height: 160),
            CGSize(width: 128, height: 128)
        ]
        for s in sizes {
            if let hit = cache.object(forKey: cacheKey(for: url, size: s)) {
                return hit
            }
        }
        return nil
    }

    func insert(_ image: NSImage, for url: URL, size: CGSize) {
        let rep = image.representations.first
        let pw = rep?.pixelsWide ?? Int(image.size.width)
        let ph = rep?.pixelsHigh ?? Int(image.size.height)
        let cost = Int(max(pw * ph * 4, 1))
        cache.setObject(image, forKey: cacheKey(for: url, size: size), cost: cost)
    }

    /// Removes a single entry by URL + size.
    func remove(for url: URL, size: CGSize) {
        cache.removeObject(forKey: cacheKey(for: url, size: size))
    }

    /// Evicts the entire in-memory cache. Called on memory pressure events.
    func evictAll() {
        cache.removeAllObjects()
        AppLogger.thumbnails.info("Memory cache evicted (all objects removed)")
    }
}

// MARK: - Safe AsyncSemaphore

actor AsyncSemaphore {
    private let limit: Int
    private var current = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    init(limit: Int) { self.limit = limit }

    func acquire() async throws {
        if current < limit {
            current += 1
            return
        }
        
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                waiters.append((id, continuation))
            }
        } onCancel: {
            Task { await cancelWaiter(id: id) }
        }
    }

    func release() {
        if waiters.isEmpty {
            current -= 1
        } else {
            // LIFO: wake the most recently queued (currently visible) cell first
            // so scrolling to a new area never waits behind stale off-screen tasks.
            let next = waiters.removeLast()
            next.continuation.resume()
        }
    }
    
    private func cancelWaiter(id: UUID) {
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            let cancelled = waiters.remove(at: index)
            cancelled.continuation.resume(throwing: CancellationError())
        }
    }
}

// MARK: - Comparable clamping helper

extension Comparable {
    fileprivate func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
