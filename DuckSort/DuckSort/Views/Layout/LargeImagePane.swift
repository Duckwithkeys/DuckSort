//
//  LargeImagePane.swift
//  PhotomatorSort
//
//  Full-canvas image viewer for the culling flow. Displays the focused
//  photo at high resolution with pan/zoom support. Uses QuickLook
//  thumbnailing for fast initial load.
//

import AppKit
import QuickLookThumbnailing
import SwiftUI
import ImageIO

final class SynchronizedZoomState: ObservableObject, @unchecked Sendable {
    @Published var zoomScale: CGFloat = 1.0
    @Published var currentAmount: CGFloat = 0.0
    @Published var panOffset: CGSize = .zero
    @Published var accumulatedPan: CGSize = .zero

    func reset() {
        zoomScale = 1.0
        currentAmount = 0.0
        panOffset = .zero
        accumulatedPan = .zero
    }
}

struct LargeImagePane: View {
    let photoSet: PhotoSet
    @ObservedObject var zoomState: SynchronizedZoomState
    var overrideURL: URL? = nil
    var forceRawDemosaic: Bool = false
    var onEdit: (() -> Void)? = nil
    @StateObject private var imageLoader = LargeImageLoader()

    private var activeURL: URL? { overrideURL ?? photoSet.preferredPreviewURL }

    private struct LoadKey: Equatable {
        let url: URL?
        let forceRawDemosaic: Bool
    }

    private let minZoom: CGFloat = 0.5
    private let maxZoom: CGFloat = 5.0

    var body: some View {
        ErrorBoundaryView(errorMessage: imageLoader.loadError, retryAction: {
            Task {
                await imageLoader.load(url: activeURL)
            }
        }) {
            ZStack {
                Color.clear
                    .ignoresSafeArea()

                let source = activeURL.flatMap { ThumbnailSource.peek(for: $0) }
                let highResCG = source.flatMap { LargeImageLoader.cachedCGImage(for: $0, forceRawDemosaic: forceRawDemosaic) }
                let highResImage = (imageLoader.loadedURL == activeURL && imageLoader.loadedRawDemosaic == forceRawDemosaic ? imageLoader.image : nil)
                    ?? source.flatMap { LargeImageLoader.cachedImage(for: $0, forceRawDemosaic: forceRawDemosaic) }
                let lowResImage = source.flatMap {
                    ThumbnailCache.global.anyCachedImage(for: $0)
                }
                let lowResCG = lowResImage?.cgImage(forProposedRect: nil, context: nil, hints: nil)

                if highResCG != nil || highResImage != nil || lowResCG != nil || lowResImage != nil {
                    GeometryReader { geometry in
                        ZStack {
                            Color.clear
                            
                            if highResCG == nil && highResImage == nil {
                                if let lowCG = lowResCG {
                                    Image(decorative: lowCG, scale: 1.0)
                                        .resizable()
                                        .interpolation(.medium)
                                        .scaledToFit()
                                        .scaleEffect(zoomState.zoomScale + zoomState.currentAmount)
                                        .offset(zoomState.panOffset)
                                        .opacity(0.9)
                                        .grayscale(photoSet.pick == -1 ? 0.8 : 0)
                                } else if let lowRes = lowResImage {
                                    Image(nsImage: lowRes)
                                        .resizable()
                                        .interpolation(.medium)
                                        .scaledToFit()
                                        .scaleEffect(zoomState.zoomScale + zoomState.currentAmount)
                                        .offset(zoomState.panOffset)
                                        .opacity(0.9)
                                        .grayscale(photoSet.pick == -1 ? 0.8 : 0)
                                }
                            }
                            
                            if let highCG = highResCG {
                                Image(decorative: highCG, scale: 1.0)
                                    .resizable()
                                    .interpolation(.high)
                                    .scaledToFit()
                                    .scaleEffect(zoomState.zoomScale + zoomState.currentAmount)
                                    .offset(zoomState.panOffset)
                                    .transition(.opacity)
                                    .grayscale(photoSet.pick == -1 ? 0.8 : 0)
                            } else if let highRes = highResImage {
                                Image(nsImage: highRes)
                                    .resizable()
                                    .interpolation(.high)
                                    .scaledToFit()
                                    .scaleEffect(zoomState.zoomScale + zoomState.currentAmount)
                                    .offset(zoomState.panOffset)
                                    .transition(.opacity)
                                    .grayscale(photoSet.pick == -1 ? 0.8 : 0)
                            }
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .gesture(
                            MagnificationGesture()
                                .onChanged { value in
                                    zoomState.currentAmount = value - 1.0
                                }
                                .onEnded { value in
                                    zoomState.zoomScale = clamp(zoomState.zoomScale + zoomState.currentAmount)
                                    zoomState.currentAmount = 0
                                }
                                .simultaneously(
                                    with: DragGesture(minimumDistance: 4)
                                        .onChanged { value in
                                            if (zoomState.zoomScale + zoomState.currentAmount) > 1.0 {
                                                zoomState.panOffset = CGSize(
                                                    width: zoomState.accumulatedPan.width + value.translation.width,
                                                    height: zoomState.accumulatedPan.height + value.translation.height
                                                )
                                            }
                                        }
                                        .onEnded { _ in
                                            zoomState.accumulatedPan = zoomState.panOffset
                                        }
                                )
                        )
                        .onTapGesture(count: 2) {
                            withAnimation(.spring()) {
                                if zoomState.zoomScale > 1.0 {
                                    zoomState.zoomScale = 1.0
                                    zoomState.panOffset = .zero
                                    zoomState.accumulatedPan = .zero
                                } else if let nsImage = highResImage ?? lowResImage {
                                    let fitScale = min(
                                        geometry.size.width / nsImage.size.width,
                                        geometry.size.height / nsImage.size.height
                                    )
                                    zoomState.zoomScale = max(fitScale * 2.0, 1.5)
                                    zoomState.panOffset = .zero
                                    zoomState.accumulatedPan = .zero
                                }
                            }
                        }
                        .contextMenu {
                            Button {
                                DuckDevelopLauncher.open(photoSet: photoSet)
                            } label: {
                                Label("Open in DuckDevelop", systemImage: "camera.aperture")
                            }
                            Divider()
                            PhotoPeopleActions(photoID: photoSet.id)
                            Divider()
                            Button {
                                if let url = photoSet.preferredPreviewURL {
                                    NSWorkspace.shared.activateFileViewerSelecting([url])
                                }
                            } label: {
                                Label("Reveal in Finder", systemImage: "folder")
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                } else if imageLoader.loadError == nil {
                    ProgressView()
                        .tint(.white)
                }
            }
        }
        .task(id: LoadKey(url: activeURL, forceRawDemosaic: forceRawDemosaic)) {
            await imageLoader.load(url: activeURL, forceRawDemosaic: forceRawDemosaic)
        }
    }

    @MainActor
    func clamp(_ value: CGFloat) -> CGFloat {
        max(minZoom, min(maxZoom, value))
    }
}

// MARK: - High-res image loader

private final class CachedLargeImage: @unchecked Sendable {
    let nsImage: NSImage
    let cgImage: CGImage

    init(nsImage: NSImage, cgImage: CGImage) {
        self.nsImage = nsImage
        self.cgImage = cgImage
    }
}

private final class LargeImageCacheWrapper: @unchecked Sendable {
    let cache: NSCache<NSString, CachedLargeImage> = {
        let c = NSCache<NSString, CachedLargeImage>()
        let memoryGB = Int(ProcessInfo.processInfo.physicalMemory / (1024 * 1024 * 1024))
        if memoryGB >= 32 {
            c.countLimit = 100
            c.totalCostLimit = 600 * 1024 * 1024
        } else if memoryGB >= 16 {
            c.countLimit = 60
            c.totalCostLimit = 350 * 1024 * 1024
        } else {
            c.countLimit = 30
            c.totalCostLimit = 150 * 1024 * 1024
        }
        return c
    }()
}

@MainActor
final class LargeImageLoader: ObservableObject {
    @Published var image: NSImage?
    @Published var loadedURL: URL? = nil
    @Published var loadedRawDemosaic: Bool = false
    @Published var loadError: String? = nil

    nonisolated private static let cacheWrapper = LargeImageCacheWrapper()
    nonisolated private static let cacheSize = CGSize(width: 3072, height: 3072)
    private static var inFlightTasks: [String: Task<NSImage?, Never>] = [:]
    private static let inFlightLock = NSLock()

    /// Downsamples `cgImage` so that neither side exceeds `maxPixels`.
    /// Performs resizing entirely in CoreGraphics without touching AppKit contexts.
    nonisolated fileprivate static func downsample(cgImage: CGImage, maxPixels: CGFloat) -> CGImage? {
        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)
        let scale = min(maxPixels / max(width, height), 1.0)
        guard scale < 1.0 else { return cgImage }
        let targetW = Int(width * scale)
        let targetH = Int(height * scale)
        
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
        
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return context.makeImage()
    }

    nonisolated private static func cacheKey(for source: ThumbnailSource, forceRawDemosaic: Bool) -> String {
        forceRawDemosaic ? "\(source.key(size: cacheSize))_raw" : source.key(size: cacheSize)
    }

    static func cachedImage(for url: URL?, forceRawDemosaic: Bool = false) -> NSImage? {
        guard let url, let source = ThumbnailSource(url) else { return nil }
        return cachedImage(for: source, forceRawDemosaic: forceRawDemosaic)
    }

    static func cachedImage(for source: ThumbnailSource, forceRawDemosaic: Bool = false) -> NSImage? {
        cacheWrapper.cache.object(forKey: cacheKey(for: source, forceRawDemosaic: forceRawDemosaic) as NSString)?.nsImage
    }

    nonisolated static func cachedCGImage(for source: ThumbnailSource, forceRawDemosaic: Bool = false) -> CGImage? {
        cacheWrapper.cache.object(forKey: cacheKey(for: source, forceRawDemosaic: forceRawDemosaic) as NSString)?.cgImage
    }

    nonisolated static func evictAll() {
        cacheWrapper.cache.removeAllObjects()
        ThumbnailSource.invalidateAll()
    }

    /// Fetches an image at high resolution with deduplication of in-flight decoding tasks.
    static func fetchImage(for url: URL) async -> NSImage? {
        guard let source = ThumbnailSource(url) else { return nil }
        return await fetchImage(for: source)
    }

    static func fetchImage(for source: ThumbnailSource, forceRawDemosaic: Bool = false) async -> NSImage? {
        let url = source.url
        let keyString = cacheKey(for: source, forceRawDemosaic: forceRawDemosaic)
        if let cached = cacheWrapper.cache.object(forKey: keyString as NSString) {
            return cached.nsImage
        }

        // Check or register in-flight decoding task
        let task: Task<NSImage?, Never> = inFlightLock.withLock {
            if let existing = inFlightTasks[keyString] {
                return existing
            }

            let newTask = Task<NSImage?, Never>(priority: .userInitiated) {
                defer {
                    _ = inFlightLock.withLock {
                        inFlightTasks.removeValue(forKey: keyString)
                    }
                }

                let cacheKey = keyString as NSString
                let store = { (nsImage: NSImage, cgImage: CGImage) -> NSImage in
                    let cost = cgImage.width * cgImage.height * 4
                    cacheWrapper.cache.setObject(CachedLargeImage(nsImage: nsImage, cgImage: cgImage), forKey: cacheKey, cost: cost)
                    ThumbnailSource.record(source)
                    return nsImage
                }

                let ext = url.pathExtension.lowercased()
                let isRaw = FileExtension.rawLikeExtensions.contains(ext) && !FileExtension.heifLikeExtensions.contains(ext)

                // 0. Photo Mechanic–style zero-copy RAW embedded JPEG extraction (~5–10 ms,
                // completely bypasses RawCamera.bundle when embedded preview >= 1600 px).
                // Skipped when the user explicitly toggles RAW on a RAW+companion pair so
                // they see the true demosaiced RAW sensor image instead of the camera preview.
                if isRaw && !forceRawDemosaic {
                    let fastCG: CGImage? = await withCheckedContinuation { continuation in
                        decodeQueue.async {
                            continuation.resume(returning: FastRAWPreviewExtractor.decodePreviewCGImage(
                                from: url,
                                maxPixels: 3072,
                                minLongEdge: 1600
                            ))
                        }
                    }
                    if let fastCG {
                        let preview = NSImage(cgImage: fastCG, size: NSSize(width: fastCG.width, height: fastCG.height))
                        return store(preview, fastCG)
                    }
                }

                // 1. Fast path for RAW only (not HEIF/HIF): ImageIO embedded JPEG preview fallback.
                if isRaw && !forceRawDemosaic,
                   let embedded = await decodeThumbnailWithImageIO(url: url, maxPixels: 3072, alwaysCreate: false),
                   max(embedded.width, embedded.height) >= 1600 {
                    let preview = NSImage(cgImage: embedded, size: NSSize(width: embedded.width, height: embedded.height))
                    return store(preview, embedded)
                }

                // 2. Primary ImageIO decode (full decode / demosaic)
                if let cgImage = await decodeThumbnailWithImageIO(url: url, maxPixels: 3072, alwaysCreate: true) {
                    let preview = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                    return store(preview, cgImage)
                }

                // 2. HEIF fallback
                if FileExtension.heifLikeExtensions.contains(ext) {
                    if let cgImage = await decodeHEIFFallback(url: url, maxPixels: 2048) {
                        let preview = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                        return store(preview, cgImage)
                    }
                }

                // 3. QuickLook backup
                let request = QLThumbnailGenerator.Request(
                    fileAt: url,
                    size: CGSize(width: 2048, height: 2048),
                    scale: NSScreen.main?.backingScaleFactor ?? 2,
                    representationTypes: .thumbnail
                )
                if let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                    return store(representation.nsImage, representation.cgImage)
                }

                return nil
            }

            inFlightTasks[keyString] = newTask
            return newTask
        }

        return await task.value
    }

    static func preload(url: URL?) {
        guard let url = url else { return }
        if cachedImage(for: url) != nil { return }
        Task(priority: .utility) {
            _ = await fetchImage(for: url)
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

    /// Dedicated `.default` QoS queue for ImageIO decodes so SwiftUI `.userInitiated`
    /// tasks don't block the cooperative pool or invert priority against ImageIO's
    /// internal `.default`-QoS codec threads.
    nonisolated private static let decodeQueue = DispatchQueue(
        label: "com.ducksort.largeimage.decode",
        qos: .default,
        attributes: .concurrent
    )

    nonisolated private static func decodeThumbnailWithImageIO(url: URL, maxPixels: CGFloat, alwaysCreate: Bool) async -> CGImage? {
        await withCheckedContinuation { continuation in
            decodeQueue.async {
                let ext = url.pathExtension.lowercased()
                var sourceOptions: [CFString: Any] = [
                    kCGImageSourceShouldCache: true
                ]
                if let typeHint = FileExtension.typeIdentifierHint(for: ext) {
                    sourceOptions[kCGImageSourceTypeIdentifierHint] = typeHint
                }
                guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
                    continuation.resume(returning: nil)
                    return
                }

                var options: [CFString: Any] = [
                    kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceShouldAllowFloat: true
                ]
                if alwaysCreate {
                    options[kCGImageSourceCreateThumbnailFromImageAlways] = true
                } else {
                    options[kCGImageSourceCreateThumbnailFromImageIfAbsent] = false
                }
                guard let result = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary) else {
                    continuation.resume(returning: nil)
                    return
                }
                // Guard against ImageIO ignoring kCGImageSourceCreateThumbnailWithTransform
                // on certain Fuji .HIF / HEIF files or embedded RAW previews.
                let oriented = Self.ensureOrientedIfNeeded(from: imageSource, thumbnail: result)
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

    nonisolated private static func decodeHEIFFallback(url: URL, maxPixels: CGFloat) async -> CGImage? {
        await withCheckedContinuation { continuation in
            decodeQueue.async {
                let ext = url.pathExtension.lowercased()
                var sourceOptions: [CFString: Any] = [
                    kCGImageSourceShouldCache: true
                ]
                if let typeHint = FileExtension.typeIdentifierHint(for: ext) {
                    sourceOptions[kCGImageSourceTypeIdentifierHint] = typeHint
                }
                guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary),
                      let rawCG = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
                    continuation.resume(returning: nil)
                    return
                }
                let orientedCG = Self.applyOrientation(from: source, to: rawCG)
                let scaled = Self.downsample(cgImage: orientedCG, maxPixels: maxPixels)
                continuation.resume(returning: scaled ?? orientedCG)
            }
        }
    }

    func load(url: URL?, forceRawDemosaic: Bool = false) async {
        loadError = nil
        guard let url = url else {
            image = nil
            loadedURL = nil
            loadedRawDemosaic = false
            return
        }

        guard let source = await ThumbnailService.shared.source(for: url) else {
            loadError = "Failed to load image"
            return
        }

        // 1. High-res cache hit (distinct key for demosaiced RAW vs embedded preview)
        if let cached = Self.cachedImage(for: source, forceRawDemosaic: forceRawDemosaic) {
            image = cached
            loadedURL = url
            loadedRawDemosaic = forceRawDemosaic
            return
        }

        // 2. Instantly promote any cached thumbnail as placeholder while high-res decodes
        if let proxy = ThumbnailCache.global.anyCachedImage(for: source) {
            image = proxy
            loadedURL = url
            loadedRawDemosaic = false
        }

        let decoded = await Self.fetchImage(for: source, forceRawDemosaic: forceRawDemosaic)
        if Task.isCancelled { return }

        if let decoded {
            self.image = decoded
            self.loadedURL = url
            self.loadedRawDemosaic = forceRawDemosaic
        } else if image == nil {
            loadError = "Failed to load image"
        }
    }
}
