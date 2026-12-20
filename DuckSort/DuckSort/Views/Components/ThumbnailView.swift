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
    var duckEditURL: URL? = nil
    var editMasterURL: URL? = nil
    var editVersion: Int = 0
    @StateObject private var loader = ThumbnailLoader()

    var body: some View {
        let bucketed = ThumbnailService.bucketSize(for: size)
        let displayedImage = loader.url == url ? loader.image : nil
        let showSpinner = displayedImage == nil && url != nil && (loader.url != url || loader.isLoading)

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
                    } else if showSpinner {
                        ProgressView()
                            .controlSize(.small)
                            .opacity(0.75)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            }
        .task(id: ThumbnailTaskKey(url: url, bucket: Int(bucketed.width), duckEditURL: duckEditURL, editVersion: editVersion)) {
            loader.image = nil
            loader.url = url
            guard let url else {
                loader.isLoading = false
                return
            }
            loader.isLoading = true
            defer {
                if loader.url == url {
                    loader.isLoading = false
                }
            }
            let scale = NSScreen.main?.backingScaleFactor ?? 2

            // Fast path for edited photos: hit EditedThumbnailCache immediately if available.
            if let duckEditURL {
                let mtime = ((try? FileManager.default.attributesOfItem(atPath: duckEditURL.path))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                let editKey = "\(duckEditURL.path)|\(editVersion)|\(Int(mtime))|\(Int(bucketed.width))"
                if let cachedEdited = EditedThumbnailCache.shared.image(forKey: editKey) {
                    loader.image = cachedEdited
                    return
                }
            }

            guard let source = await ThumbnailService.shared.source(for: url),
                  !Task.isCancelled else { return }
            if let hit = ThumbnailCache.global.image(for: source, size: bucketed) {
                loader.image = hit
            } else {
                loader.image = ThumbnailCache.global.anyCachedImage(for: source)

                // Stage 1 (Instant, ~0.3–1 ms for ALL photo types: JPEG, HEIF, RAW):
                if loader.image == nil,
                   let preview = await ThumbnailService.shared.embeddedPreview(for: source, maxPixels: 320) {
                    guard !Task.isCancelled else { return }
                    loader.image = preview
                }

                // While actively scrolling, hold off on full-resolution Retina upgrades
                // until scroll settles if we already have an embedded preview on screen.
                if loader.image != nil && ScrollStateObserver.shared.isScrolling {
                    for await isScrolling in ScrollStateObserver.shared.$isScrolling.values {
                        if !isScrolling { break }
                    }
                }

                guard !Task.isCancelled else { return }

                // Stage 2 (Crisp Retina Upgrade): decode full bucketed resolution.
                if let result = await ThumbnailService.shared.thumbnail(for: source, size: bucketed, scale: scale) {
                    guard !Task.isCancelled else { return }
                    loader.image = result
                }
            }

            // Stage 3 (Only for photos with a `.duckedit` sidecar): render non-destructive edits.
            if let duckEditURL, let recipe = EditSidecarStore.load(from: duckEditURL), !recipe.isIdentity {
                guard !Task.isCancelled else { return }
                let mtime = ((try? FileManager.default.attributesOfItem(atPath: duckEditURL.path))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                let editKey = "\(duckEditURL.path)|\(editVersion)|\(Int(mtime))|\(Int(bucketed.width))"
                let masterURL = editMasterURL ?? url
                let maxDim = max(bucketed.width, bucketed.height) * scale
                if let cg = await PhotoEditRenderer.shared.renderPreview(sourceURL: masterURL, recipe: recipe, maxDimension: maxDim),
                   !Task.isCancelled {
                    let rendered = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    EditedThumbnailCache.shared.insert(rendered, forKey: editKey)
                    loader.image = rendered
                }
            }
        }
    }
}

private struct ThumbnailTaskKey: Equatable {
    let url: URL?
    let bucket: Int
    let duckEditURL: URL?
    let editVersion: Int
}

final class EditedThumbnailCache: @unchecked Sendable {
    static let shared = EditedThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 400
    }

    func image(forKey key: String) -> NSImage? {
        cache.object(forKey: key as NSString)
    }

    func insert(_ image: NSImage, forKey key: String) {
        cache.setObject(image, forKey: key as NSString)
    }

    func evictAll() {
        cache.removeAllObjects()
    }
}

// MARK: - Loader

@MainActor
final class ThumbnailLoader: ObservableObject {
    var url: URL?
    @Published var image: NSImage?
    @Published var isLoading: Bool = false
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
    /// so Filmstrip (120 pt -> 240 px) and Grid (200 / 300 / 400 pt -> 400 / 600 / 800 px)
    /// decode at optimal speed without wasting CPU on oversized textures.
    nonisolated static func bucketSize(for size: CGSize) -> CGSize {
        let maxDim = max(size.width, size.height)
        if maxDim <= 100 {
            return CGSize(width: 120, height: 120)
        } else if maxDim <= 210 {
            return CGSize(width: 200, height: 200)
        } else if maxDim <= 310 {
            return CGSize(width: 300, height: 300)
        } else {
            return CGSize(width: 400, height: 400)
        }
    }

    // Dedicated fast-lane semaphore for Stage 1 embedded EXIF/header previews
    // (~15 KB reads, ~0.3–1 ms each) so instant previews are NEVER blocked
    // behind full-resolution Stage 2 decodes.
    private let previewSemaphore = AsyncSemaphore(limit: 32)

    // Use all available CPU cores for Stage 2 full Retina decodes.
    private let semaphore = AsyncSemaphore(
        limit: max(8, ProcessInfo.processInfo.activeProcessorCount * 2)
    )
    private let activeCountLock = NSLock()
    private var _activeDecodes: Int = 0

    /// Count of currently active thumbnail decodes (used to politely throttle
    /// background EXIF scanning while visible thumbnails are decoding).
    var activeDecodeCount: Int {
        activeCountLock.withLock { _activeDecodes }
    }

    private init() {}

    nonisolated func source(for url: URL) async -> ThumbnailSource? {
        await withCheckedContinuation { continuation in
            Self.decodeQueue.async {
                continuation.resume(returning: ThumbnailSource(url))
            }
        }
    }

    /// Stage 1 instant embedded EXIF/header preview (~0.3–1 ms, ~15 KB read).
    /// Works for ALL photo types:
    /// - RAWs: Photo Mechanic–style zero-copy header extraction (`FastRAWPreviewExtractor`)
    /// - JPEGs & HEIFs: ImageIO embedded EXIF thumbnail (`CreateThumbnailFromImageIfAbsent: false`)
    /// Runs on its own 32-slot fast-lane semaphore so scrolling is never blocked by Stage 2.
    nonisolated func embeddedPreview(for source: ThumbnailSource, maxPixels: CGFloat = 320) async -> NSImage? {
        guard !Task.isCancelled else { return nil }
        let url = source.url
        let previewSize = CGSize(width: 160, height: 160)
        if let hit = ThumbnailCache.global.image(for: source, size: previewSize) {
            return hit
        }

        do {
            try Task.checkCancellation()
            try await self.previewSemaphore.acquire()
        } catch {
            return nil
        }

        if let hit = ThumbnailCache.global.image(for: source, size: previewSize) {
            await self.previewSemaphore.release()
            return hit
        }

        let ext = url.pathExtension.lowercased()
        let isRaw = FileExtension.rawLikeExtensions.contains(ext) && !FileExtension.heifLikeExtensions.contains(ext)

        var resolvedCG: CGImage? = nil
        if isRaw {
            resolvedCG = await withCheckedContinuation { continuation in
                Self.decodeQueue.async {
                    continuation.resume(returning: FastRAWPreviewExtractor.decodePreviewCGImage(from: url, maxPixels: maxPixels))
                }
            }
        }
        if resolvedCG == nil && !Task.isCancelled {
            resolvedCG = await decodeWithImageIO(url: url, maxPixels: maxPixels, alwaysCreate: false)
        }

        await self.previewSemaphore.release()

        guard !Task.isCancelled, let finalCG = resolvedCG else { return nil }
        let ns = NSImage(cgImage: finalCG, size: NSSize(width: finalCG.width, height: finalCG.height))
        ThumbnailCache.global.insert(ns, for: source, size: previewSize)
        return ns
    }

    /// Ultra-fast scroll-ahead prefetcher for Stage 1 embedded EXIF/header previews.
    /// Reads only ~15 KB per photo across 24 workers so 60 upcoming photos populate
    /// `ThumbnailCache.global` in ~15–20 ms without touching Stage 2's semaphore.
    @discardableResult
    nonisolated static func prefetchPreviews(urls: [URL]) -> Task<Void, Never> {
        return Task.detached(priority: .userInitiated) {
            let maxWorkers = 24
            await withTaskGroup(of: Void.self) { group in
                var inFlight = 0
                for url in urls {
                    if Task.isCancelled { break }
                    if inFlight >= maxWorkers {
                        await group.next()
                        inFlight -= 1
                    }
                    if Task.isCancelled { break }
                    inFlight += 1
                    group.addTask {
                        guard !Task.isCancelled else { return }
                        guard let source = await ThumbnailService.shared.source(for: url) else { return }
                        _ = await ThumbnailService.shared.embeddedPreview(for: source, maxPixels: 320)
                    }
                }
                await group.waitForAll()
            }
        }
    }

    /// Prefetch a batch of upcoming thumbnails in parallel across CPU cores.
    /// Returns a cancellable Task so fast scrolling can immediately cancel stale
    /// prefetch windows and redirect all cores to the new scroll destination.
    @discardableResult
    nonisolated static func prefetch(urls: [URL], size: CGSize, scale: CGFloat = 2.0) -> Task<Void, Never> {
        let bucketed = Self.bucketSize(for: size)
        return Task.detached(priority: .utility) {
            let maxWorkers = max(4, ProcessInfo.processInfo.activeProcessorCount)
            await withTaskGroup(of: Void.self) { group in
                var inFlight = 0
                for url in urls {
                    if Task.isCancelled { break }
                    if inFlight >= maxWorkers {
                        await group.next()
                        inFlight -= 1
                    }
                    if Task.isCancelled { break }
                    inFlight += 1
                    group.addTask {
                        guard !Task.isCancelled else { return }
                        _ = await ThumbnailService.shared.thumbnail(for: url, size: bucketed, scale: scale)
                    }
                }
                await group.waitForAll()
            }
        }
    }

    private func diskCacheSize(for size: CGSize) -> CGSize {
        Self.bucketSize(for: size)
    }

    func thumbnail(for url: URL?, size: CGSize, scale: CGFloat = 2.0, skipMemoryCache: Bool = false) async -> NSImage? {
        guard let url else { return nil }
        guard !Task.isCancelled else { return nil }

        guard let source = await source(for: url) else { return nil }
        return await thumbnail(for: source, size: size, scale: scale, skipMemoryCache: skipMemoryCache)
    }

    func thumbnail(for source: ThumbnailSource, size: CGSize, scale: CGFloat, skipMemoryCache: Bool = false) async -> NSImage? {
        guard !Task.isCancelled else { return nil }
        let url = source.url
        let bucketSize = diskCacheSize(for: size)

        // 1. Memory cache (lock-free NSCache lookup, zero actor hops)
        if !skipMemoryCache, let hit = ThumbnailCache.global.image(for: source, size: bucketSize) {
            return hit
        }

        let ext = url.pathExtension.lowercased()
        let isJPEG = (ext == "jpg" || ext == "jpeg")

        // 2. Structured, immediately-cancellable decode path!
        // Running inside the caller's structured task means scrolling a cell off-screen
        // cancels it immediately before it ever touches disk or consumes a semaphore slot.
        activeCountLock.withLock { _activeDecodes += 1 }
        defer { activeCountLock.withLock { _activeDecodes = max(0, _activeDecodes - 1) } }

        // 2a. Disk cache (only check for non-JPEGs — hardware JPEG downscale is faster than
        // SHA-256 hashing + disk-cache lookup + re-encoding!)
        if !isJPEG {
            guard !Task.isCancelled else { return nil }
            let diskHit: NSImage? = await withCheckedContinuation { continuation in
                Self.decodeQueue.async {
                    continuation.resume(returning: DiskThumbnailCache.shared.image(for: source, size: bucketSize))
                }
            }
            if let diskHit {
                ThumbnailCache.global.insert(diskHit, for: source, size: bucketSize)
                return diskHit
            }
        }

        do {
            try Task.checkCancellation()
            try await self.semaphore.acquire()
        } catch {
            return nil
        }

        // Re-check RAM cache after acquiring semaphore: a scroll-ahead prefetch
        // may have finished decoding this exact URL while we waited.
        if !skipMemoryCache, let hit = ThumbnailCache.global.image(for: source, size: bucketSize) {
            await self.semaphore.release()
            return hit
        }

        do {
            let result = try await self.decode(source: source, size: bucketSize, scale: scale, bucketSize: bucketSize, persistToDisk: !isJPEG)
            await self.semaphore.release()
            return result
        } catch {
            await self.semaphore.release()
            return nil
        }
    }

    private func decode(source: ThumbnailSource, size: CGSize, scale: CGFloat, bucketSize: CGSize, persistToDisk: Bool) async throws -> NSImage? {
        try Task.checkCancellation()

        let url = source.url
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
                ThumbnailCache.global.insert(ns, for: source, size: bucketSize)
                return ns
            }
        }

        // 1. Fast path: ImageIO (hardware JPEG / HEIF / RAW fallback)
        if let cgImage = await decodeWithImageIO(url: url, maxPixels: maxPixels, alwaysCreate: true) {
            try Task.checkCancellation()
            let ns = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            ThumbnailCache.global.insert(ns, for: source, size: bucketSize)
            if persistToDisk {
                Task(priority: .background) {
                    await DiskThumbnailCache.shared.insert(ns, for: source, size: bucketSize)
                }
            }
            return ns
        }

        // 1b. HEIF / HEIC fallback using optimized load
        if FileExtension.heifLikeExtensions.contains(ext) {
            if let cg = await loadWithImageIOFallback(url: url, maxPixels: maxPixels) {
                try Task.checkCancellation()
                let ns = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                ThumbnailCache.global.insert(ns, for: source, size: size)
                Task(priority: .background) {
                    await DiskThumbnailCache.shared.insert(ns, for: source, size: bucketSize)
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
            ThumbnailCache.global.insert(image, for: source, size: size)
            Task(priority: .background) {
                await DiskThumbnailCache.shared.insert(image, for: source, size: bucketSize)
            }
            return image
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            ThumbnailCache.global.insert(icon, for: source, size: size)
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
                    kCGImageSourceShouldCache: false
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
                    kCGImageSourceShouldCacheImmediately: true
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
                // Only HEIF/HIF (e.g. Fuji .HIF) can ignore kCGImageSourceCreateThumbnailWithTransform;
                // skip full EXIF property parsing on JPEGs/RAWs for maximum throughput.
                let oriented = FileExtension.heifLikeExtensions.contains(ext)
                    ? Self.ensureOrientedIfNeeded(from: source, thumbnail: result)
                    : result
                continuation.resume(returning: oriented)
            }
        }
    }

    nonisolated static func ensureOrientedIfNeeded(from source: CGImageSource, thumbnail: CGImage) -> CGImage {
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
            cache.countLimit = 4000
            cache.totalCostLimit = 900 * 1024 * 1024
        } else if memoryGB >= 16 {
            cache.countLimit = 2500
            cache.totalCostLimit = 512 * 1024 * 1024
        } else {
            cache.countLimit = 1200
            cache.totalCostLimit = 256 * 1024 * 1024
        }
    }

    func image(for url: URL, size: CGSize) -> NSImage? {
        ThumbnailSource(url).flatMap { image(for: $0, size: size) }
    }

    func image(for source: ThumbnailSource, size: CGSize) -> NSImage? {
        cache.object(forKey: source.key(size: size) as NSString)
    }

    /// Returns the highest-resolution cached thumbnail available for `url` across
    /// all bucket tiers so LargeImagePane can render instantaneously on frame 0.
    func anyCachedImage(for url: URL) -> NSImage? {
        ThumbnailSource(url).flatMap { anyCachedImage(for: $0) }
    }

    func anyCachedImage(for source: ThumbnailSource) -> NSImage? {
        let sizes = [
            CGSize(width: 400, height: 400),
            CGSize(width: 300, height: 300),
            CGSize(width: 200, height: 200),
            CGSize(width: 120, height: 120),
            CGSize(width: 440, height: 440),
            CGSize(width: 320, height: 320),
            CGSize(width: 220, height: 220),
            CGSize(width: 160, height: 160)
        ]
        for s in sizes {
            if let hit = image(for: source, size: s) {
                return hit
            }
        }
        return nil
    }

    func insert(_ image: NSImage, for source: ThumbnailSource, size: CGSize) {
        let rep = image.representations.first
        let pw = rep?.pixelsWide ?? Int(image.size.width)
        let ph = rep?.pixelsHigh ?? Int(image.size.height)
        let cost = Int(max(pw * ph * 4, 1))
        cache.setObject(image, forKey: source.key(size: size) as NSString, cost: cost)
    }

    /// Removes a single entry by URL + size.
    func remove(for source: ThumbnailSource, size: CGSize) {
        cache.removeObject(forKey: source.key(size: size) as NSString)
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
