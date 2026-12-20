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
    static let minZoom: CGFloat = 0.5
    static let maxZoom: CGFloat = 32.0

    @Published var zoomScale: CGFloat = 1.0
    @Published var pinchScale: CGFloat = 1.0
    @Published var panOffset: CGSize = .zero
    @Published var accumulatedPan: CGSize = .zero

    static func clampedZoom(_ value: CGFloat) -> CGFloat {
        max(minZoom, min(maxZoom, value))
    }

    static func zoomToSlider(_ zoom: CGFloat) -> Double {
        log2(Double(clampedZoom(zoom)))
    }

    static func sliderToZoom(_ value: Double) -> CGFloat {
        clampedZoom(CGFloat(pow(2.0, value)))
    }

    static func clampedPanOffset(
        _ offset: CGSize,
        fittedSize: CGSize,
        viewportSize: CGSize,
        zoom: CGFloat
    ) -> CGSize {
        let maxX = max(0, (fittedSize.width * zoom - viewportSize.width) * 0.5 + 48)
        let maxY = max(0, (fittedSize.height * zoom - viewportSize.height) * 0.5 + 48)
        if zoom <= 1.0 { return .zero }
        return CGSize(
            width: min(max(offset.width, -maxX), maxX),
            height: min(max(offset.height, -maxY), maxY)
        )
    }

    var effectiveZoom: CGFloat {
        Self.clampedZoom(zoomScale * pinchScale)
    }

    func reset() {
        zoomScale = 1.0
        pinchScale = 1.0
        panOffset = .zero
        accumulatedPan = .zero
    }

    func zoomToFit() {
        reset()
    }

    func zoomIn() {
        let next = Self.clampedZoom(zoomScale * 1.35)
        zoomScale = next
        pinchScale = 1.0
        if next <= 1.0 {
            panOffset = .zero
            accumulatedPan = .zero
        }
    }

    func zoomOut() {
        let next = Self.clampedZoom(zoomScale / 1.35)
        zoomScale = next
        pinchScale = 1.0
        if next <= 1.0 {
            panOffset = .zero
            accumulatedPan = .zero
        }
    }

    func toggleFitOrZoom() {
        if zoomScale > 1.05 {
            reset()
        } else {
            zoomScale = 2.0
            pinchScale = 1.0
            panOffset = .zero
            accumulatedPan = .zero
        }
    }

    func setZoom(_ value: CGFloat) {
        let next = Self.clampedZoom(value)
        zoomScale = next
        pinchScale = 1.0
        if next <= 1.0 {
            panOffset = .zero
            accumulatedPan = .zero
        }
    }
}

struct LargeImagePane: View {
    let photoSet: PhotoSet
    @ObservedObject var zoomState: SynchronizedZoomState
    var editRecipe: PhotoEditRecipe? = nil
    var showOriginal: Bool = false
    var editVersion: Int = 0
    var viewModel: PhotoLibraryViewModel? = nil
    var isAdjustOverlayVisible: Bool = false
    var developToolMode: PhotoLibraryViewModel.DevelopToolMode = .adjust
    var preferRAWPreview: Bool = false
    var hasInteractiveOverlayTool: Bool = false
    var showClippingOverlay: Bool = false
    var isSplitCompare: Bool = false
    var clipsToBounds: Bool = true
    var onEdit: (() -> Void)? = nil
    @StateObject private var imageLoader = LargeImageLoader()
    @State private var editedPreview: NSImage? = nil
    @State private var editedPreviewPhotoID: UUID? = nil

    private func fittedSize(for imageSize: CGSize, in containerSize: CGSize) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return containerSize
        }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }

    var body: some View {
        ErrorBoundaryView(errorMessage: imageLoader.loadError, retryAction: {
            Task {
                await imageLoader.load(url: photoSet.preferredPreviewURL)
            }
        }) {
            ZStack {
                Color.clear
                    .ignoresSafeArea()

                let isCropMode = (isAdjustOverlayVisible && developToolMode == .crop)
                let preferRAW = (preferRAWPreview && photoSet.hasRAWAndJPEG && !showOriginal)
                let activeEditImage: NSImage? = {
                    guard let recipe = editRecipe, (!recipe.isIdentity || isCropMode || preferRAW), !showOriginal,
                          editedPreviewPhotoID == photoSet.id else { return nil }
                    return editedPreview
                }()
                let highResImage = activeEditImage
                    ?? (imageLoader.loadedURL == photoSet.preferredPreviewURL ? imageLoader.image : nil)
                    ?? LargeImageLoader.cachedImage(for: photoSet.preferredPreviewURL)
                let lowResImage = photoSet.preferredPreviewURL.flatMap {
                    ThumbnailCache.global.anyCachedImage(for: $0)
                }

                if let activeImg = highResImage ?? lowResImage {
                    GeometryReader { geometry in
                        let fitSize = fittedSize(for: activeImg.size, in: geometry.size)
                        let effZoom = zoomState.effectiveZoom
                        let clampedPan = SynchronizedZoomState.clampedPanOffset(
                            zoomState.panOffset,
                            fittedSize: fitSize,
                            viewportSize: geometry.size,
                            zoom: effZoom
                        )

                        ZStack {
                            Color.clear

                            // Unified image + Develop overlay container so zoom & pan ALWAYS keep them 1:1 aligned.
                            ZStack {
                                if let lowRes = lowResImage, highResImage == nil {
                                    Image(nsImage: lowRes)
                                        .resizable()
                                        .interpolation(.medium)
                                        .frame(width: fitSize.width, height: fitSize.height)
                                        .opacity(0.9)
                                        .grayscale(photoSet.pick == -1 ? 0.8 : 0)
                                }

                                if let highRes = highResImage {
                                    let originalImg = (imageLoader.loadedURL == photoSet.preferredPreviewURL ? imageLoader.image : nil)
                                        ?? LargeImageLoader.cachedImage(for: photoSet.preferredPreviewURL)
                                    let editedImg = (editedPreviewPhotoID == photoSet.id) ? editedPreview : nil
                                    let showingSplit = showOriginal && isSplitCompare && editedImg != nil && originalImg != nil && (editRecipe?.isIdentity == false)

                                    if showingSplit, let ed = editedImg, let orig = originalImg, let vm = viewModel {
                                        let splitPos = min(max(vm.splitComparePosition, 0.04), 0.96)
                                        let splitX = fitSize.width * splitPos

                                        ZStack(alignment: .leading) {
                                            Image(nsImage: ed)
                                                .resizable()
                                                .interpolation(effZoom >= 10.0 ? .none : .high)
                                                .frame(width: fitSize.width, height: fitSize.height)

                                            Image(nsImage: orig)
                                                .resizable()
                                                .interpolation(effZoom >= 10.0 ? .none : .high)
                                                .frame(width: fitSize.width, height: fitSize.height)
                                                .mask(alignment: .leading) {
                                                    Rectangle().frame(width: splitX, height: fitSize.height)
                                                }

                                            // Labels
                                            HStack {
                                                Text("Original")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(.white)
                                                    .padding(.horizontal, 7)
                                                    .padding(.vertical, 3)
                                                    .background(.ultraThinMaterial, in: Capsule())
                                                Spacer()
                                                Text("Edited")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(.white)
                                                    .padding(.horizontal, 7)
                                                    .padding(.vertical, 3)
                                                    .background(.ultraThinMaterial, in: Capsule())
                                            }
                                            .padding(10)
                                            .frame(width: fitSize.width, height: fitSize.height, alignment: .top)
                                            .allowsHitTesting(false)

                                            // Draggable divider line + handle
                                            Rectangle()
                                                .fill(Color.white.opacity(0.9))
                                                .frame(width: 1.5, height: fitSize.height)
                                                .shadow(color: .black.opacity(0.6), radius: 2)
                                                .overlay {
                                                    Circle()
                                                        .fill(.ultraThinMaterial)
                                                        .frame(width: 26, height: 26)
                                                        .overlay(Circle().stroke(Color.white.opacity(0.85), lineWidth: 1.2))
                                                        .overlay {
                                                            Image(systemName: "chevron.left.chevron.right")
                                                                .font(.system(size: 9, weight: .bold))
                                                                .foregroundStyle(.white)
                                                        }
                                                        .shadow(color: .black.opacity(0.45), radius: 4)
                                                }
                                                .position(x: splitX, y: fitSize.height * 0.5)
                                                .gesture(
                                                    DragGesture(minimumDistance: 0)
                                                        .onChanged { drag in
                                                            vm.splitComparePosition = min(max(drag.location.x / max(fitSize.width, 1), 0.04), 0.96)
                                                        }
                                                )
                                        }
                                        .frame(width: fitSize.width, height: fitSize.height)
                                    } else {
                                        Image(nsImage: highRes)
                                            .resizable()
                                            .interpolation(effZoom >= 10.0 ? .none : .high)
                                            .frame(width: fitSize.width, height: fitSize.height)
                                            .transition(.opacity)
                                            .grayscale(photoSet.pick == -1 ? 0.8 : 0)
                                    }
                                }

                                if let vm = viewModel, isAdjustOverlayVisible {
                                    DevelopCanvasOverlay(
                                        viewModel: vm,
                                        photo: photoSet,
                                        imageSize: activeImg.size,
                                        zoomScale: effZoom
                                    )
                                    .frame(width: fitSize.width, height: fitSize.height)
                                }
                            }
                            .frame(width: fitSize.width, height: fitSize.height)
                            .scaleEffect(effZoom)
                            .offset(clampedPan)

                            // Scroll-wheel pan (when zoomed) and ⌘/⌥-scroll zoom (always works even during Brush/Crop)
                            ViewerScrollEventView(
                                onPan: { deltaX, deltaY in
                                    guard zoomState.zoomScale > 1.0 else { return }
                                    let next = CGSize(
                                        width: zoomState.panOffset.width + deltaX,
                                        height: zoomState.panOffset.height + deltaY
                                    )
                                    let bounded = SynchronizedZoomState.clampedPanOffset(
                                        next,
                                        fittedSize: fitSize,
                                        viewportSize: geometry.size,
                                        zoom: zoomState.zoomScale
                                    )
                                    zoomState.panOffset = bounded
                                    zoomState.accumulatedPan = bounded
                                },
                                onZoom: { delta in
                                    let factor = exp(delta * 0.03)
                                    let next = SynchronizedZoomState.clampedZoom(zoomState.zoomScale * factor)
                                    zoomState.zoomScale = next
                                    zoomState.pinchScale = 1.0
                                    if next <= 1.0 {
                                        zoomState.panOffset = .zero
                                        zoomState.accumulatedPan = .zero
                                    } else {
                                        let bounded = SynchronizedZoomState.clampedPanOffset(
                                            zoomState.panOffset,
                                            fittedSize: fitSize,
                                            viewportSize: geometry.size,
                                            zoom: next
                                        )
                                        zoomState.panOffset = bounded
                                        zoomState.accumulatedPan = bounded
                                    }
                                }
                            )
                            .allowsHitTesting(false)
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .contentShape(Rectangle())
                        .gesture(
                            MagnificationGesture()
                                .onChanged { value in
                                    zoomState.pinchScale = max(0.05, value)
                                }
                                .onEnded { value in
                                    let next = SynchronizedZoomState.clampedZoom(zoomState.zoomScale * max(0.05, value))
                                    zoomState.zoomScale = next
                                    zoomState.pinchScale = 1.0
                                    if next <= 1.0 {
                                        zoomState.panOffset = .zero
                                        zoomState.accumulatedPan = .zero
                                    } else {
                                        let bounded = SynchronizedZoomState.clampedPanOffset(
                                            zoomState.panOffset,
                                            fittedSize: fitSize,
                                            viewportSize: geometry.size,
                                            zoom: next
                                        )
                                        zoomState.panOffset = bounded
                                        zoomState.accumulatedPan = bounded
                                    }
                                }
                        )
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 4)
                                .onChanged { value in
                                    guard !hasInteractiveOverlayTool,
                                          zoomState.effectiveZoom > 1.0 else { return }
                                    let next = CGSize(
                                        width: zoomState.accumulatedPan.width + value.translation.width,
                                        height: zoomState.accumulatedPan.height + value.translation.height
                                    )
                                    zoomState.panOffset = SynchronizedZoomState.clampedPanOffset(
                                        next,
                                        fittedSize: fitSize,
                                        viewportSize: geometry.size,
                                        zoom: zoomState.effectiveZoom
                                    )
                                }
                                .onEnded { _ in
                                    guard !hasInteractiveOverlayTool else { return }
                                    zoomState.accumulatedPan = zoomState.panOffset
                                }
                        )
                        .simultaneousGesture(
                            TapGesture(count: 2)
                                .onEnded {
                                    guard !hasInteractiveOverlayTool else { return }
                                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                        zoomState.toggleFitOrZoom()
                                    }
                                }
                        )
                        .contextMenu {
                            PhotoPeopleActions(photoID: photoSet.id)
                            Divider()
                            Button("Reveal in Finder") {
                                if let url = photoSet.preferredPreviewURL {
                                    NSWorkspace.shared.activateFileViewerSelecting([url])
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clippedIf(clipsToBounds)
                } else if imageLoader.loadError == nil {
                    ProgressView()
                        .tint(.white)
                }
            }
        }
        .task(id: photoSet.id) {
            editedPreview = nil
            editedPreviewPhotoID = nil
            await imageLoader.load(url: photoSet.preferredPreviewURL)
            if let vm = viewModel,
               let img = (imageLoader.loadedURL == photoSet.preferredPreviewURL ? imageLoader.image : nil) {
                if img.size.height > 0 {
                    vm.focusedPreviewAspectRatio = Double(img.size.width / img.size.height)
                }
                if vm.viewerInspectorTab == .adjust,
                   let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    vm.liveHistogram = PhotoEditRenderer.computeHistogram(from: cg)
                }
            }
        }
        .task(id: EditedPreviewTaskKey(
            photoID: photoSet.id,
            version: editVersion,
            showOriginal: showOriginal,
            hasRecipe: (editRecipe?.isIdentity == false),
            isCropMode: (isAdjustOverlayVisible && developToolMode == .crop),
            preferRAW: preferRAWPreview,
            highResZoom: zoomState.zoomScale > 2.2,
            clipping: showClippingOverlay
        )) {
            let isCropMode = (isAdjustOverlayVisible && developToolMode == .crop)
            let hasRecipe = (editRecipe?.isIdentity == false)
            let preferRAW = (preferRAWPreview && photoSet.hasRAWAndJPEG)
            let highResZoom = zoomState.zoomScale > 2.2
            let needsUncroppedRender = isCropMode && editRecipe != nil && !(editRecipe?.cropRect.isFull ?? true)
            let shouldRenderFromMaster = (hasRecipe || needsUncroppedRender || preferRAW || showClippingOverlay) && (!showOriginal || isSplitCompare)

            if let vm = viewModel {
                let resolved = photoSet.activeViewerSource(
                    isRenderingDevelopEdit: (hasRecipe || needsUncroppedRender) && !showOriginal,
                    preferRAWPreview: preferRAW && !showOriginal
                )
                vm.activeViewerSourceKind = resolved.kind
                vm.activeViewerSourceFilename = resolved.url?.lastPathComponent ?? ""
            }

            guard shouldRenderFromMaster,
                  let sourceURL = photoSet.preferredEditMasterURL ?? photoSet.preferredPreviewURL else {
                editedPreview = nil
                editedPreviewPhotoID = nil
                if let vm = viewModel,
                   let img = (imageLoader.loadedURL == photoSet.preferredPreviewURL ? imageLoader.image : nil) {
                    if img.size.height > 0 {
                        vm.focusedPreviewAspectRatio = Double(img.size.width / img.size.height)
                    }
                    if let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                        let hist = PhotoEditRenderer.computeHistogram(from: cg)
                        vm.liveHistogram = hist
                    }
                }
                return
            }
            let targetPhotoID = photoSet.id
            let recipeToRender = editRecipe ?? .identity
            let regions = viewModel?.personRegions(for: targetPhotoID) ?? [:]
            if let cg = await PhotoEditRenderer.shared.renderPreview(
                sourceURL: sourceURL,
                recipe: recipeToRender,
                maxDimension: highResZoom ? 3600 : 1800,
                skipCropRect: isCropMode,
                showClippingOverlay: showClippingOverlay,
                personRegions: regions
            ), !Task.isCancelled {
                editedPreview = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                editedPreviewPhotoID = targetPhotoID
                if let vm = viewModel {
                    if cg.height > 0 && isCropMode {
                        vm.focusedPreviewAspectRatio = Double(cg.width) / Double(cg.height)
                    }
                    vm.liveHistogram = PhotoEditRenderer.computeHistogram(from: cg)
                }
            }
        }
    }

    private struct EditedPreviewTaskKey: Equatable {
        let photoID: UUID
        let version: Int
        let showOriginal: Bool
        let hasRecipe: Bool
        let isCropMode: Bool
        let preferRAW: Bool
        let highResZoom: Bool
        let clipping: Bool
    }
}

private struct ViewerScrollEventView: NSViewRepresentable {
    var onPan: (CGFloat, CGFloat) -> Void
    var onZoom: (CGFloat) -> Void

    func makeNSView(context: Context) -> ScrollMonitorView {
        let view = ScrollMonitorView()
        view.onPan = onPan
        view.onZoom = onZoom
        return view
    }

    func updateNSView(_ nsView: ScrollMonitorView, context: Context) {
        nsView.onPan = onPan
        nsView.onZoom = onZoom
    }

    static func dismantleNSView(_ nsView: ScrollMonitorView, coordinator: ()) {
        nsView.stopMonitoring()
    }

    final class ScrollMonitorView: NSView {
        var onPan: ((CGFloat, CGFloat) -> Void)?
        var onZoom: ((CGFloat) -> Void)?
        nonisolated(unsafe) private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                startMonitoring()
            } else {
                stopMonitoring()
            }
        }

        private func startMonitoring() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let win = self.window, event.window === win else { return event }
                let localPt = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(localPt) else { return event }
                if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
                    let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.deltaY * 10
                    if abs(delta) > 0.01 {
                        self.onZoom?(delta)
                        return nil
                    }
                } else if event.hasPreciseScrollingDeltas {
                    self.onPan?(event.scrollingDeltaX, event.scrollingDeltaY)
                }
                return event
            }
        }

        nonisolated func stopMonitoring() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit {
            stopMonitoring()
        }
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

    static func cachedImage(for url: URL?) -> NSImage? {
        guard let url, let source = ThumbnailSource(url) else { return nil }
        return cacheWrapper.cache.object(forKey: source.key(size: cacheSize) as NSString)?.nsImage
    }

    nonisolated static func cachedCGImage(for source: ThumbnailSource) -> CGImage? {
        cacheWrapper.cache.object(forKey: source.key(size: cacheSize) as NSString)?.cgImage
    }

    nonisolated static func evictAll() {
        cacheWrapper.cache.removeAllObjects()
    }

    /// Fetches an image at high resolution with deduplication of in-flight decoding tasks.
    static func fetchImage(for url: URL) async -> NSImage? {
        guard let source = ThumbnailSource(url) else { return nil }
        let keyString = source.key(size: cacheSize)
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
                    return nsImage
                }

                let ext = url.pathExtension.lowercased()
                let isRaw = FileExtension.rawLikeExtensions.contains(ext) && !FileExtension.heifLikeExtensions.contains(ext)

                // 0. Photo Mechanic–style zero-copy RAW embedded JPEG extraction (~5–10 ms,
                // completely bypasses RawCamera.bundle when embedded preview >= 1600 px).
                if isRaw {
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
                if isRaw,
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

    func load(url: URL?) async {
        loadError = nil
        guard let url = url else {
            image = nil
            loadedURL = nil
            return
        }

        // 1. High-res cache hit
        if let cached = Self.cachedImage(for: url) {
            image = cached
            loadedURL = url
            return
        }

        // 2. Instantly promote any cached thumbnail as placeholder while high-res decodes
        if let proxy = ThumbnailCache.global.anyCachedImage(for: url) {
            image = proxy
            loadedURL = url
        }

        let decoded = await Self.fetchImage(for: url)
        if Task.isCancelled { return }

        if let decoded {
            self.image = decoded
            self.loadedURL = url
        } else if image == nil {
            loadError = "Failed to load image"
        }
    }
}

private extension View {
    @ViewBuilder
    func clippedIf(_ shouldClip: Bool) -> some View {
        if shouldClip {
            self.clipped()
        } else {
            self
        }
    }
}
