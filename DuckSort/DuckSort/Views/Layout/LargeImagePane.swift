//
//  LargeImagePane.swift
//  PhotomatorSort
//
//  Full-canvas image viewer for the culling flow. Displays the focused
//  photo at high resolution with native 120 Hz cursor-anchored zoom,
//  two-finger trackpad momentum panning, and instant settle full-res pop-in.
//

import AppKit
import QuickLookThumbnailing
import SwiftUI
import ImageIO

@MainActor
final class SynchronizedZoomState: ObservableObject {
    static let minZoom: CGFloat = 1.0
    static let maxZoom: CGFloat = 10.0

    var zoomScale: CGFloat = 1.0
    var currentAmount: CGFloat = 0.0
    var panOffset: CGSize = .zero
    var accumulatedPan: CGSize = .zero

    /// Only publishes when crossing the 1.75× ultra-resolution threshold so
    /// 120 Hz zoom/pan gestures cause ZERO SwiftUI body evaluations.
    @Published private(set) var needsUltraRes: Bool = false

    private var transformObservers: [UUID: @MainActor (CGFloat, CGSize, Bool) -> Void] = [:]

    func addTransformObserver(_ handler: @escaping @MainActor (CGFloat, CGSize, Bool) -> Void) -> UUID {
        let id = UUID()
        transformObservers[id] = handler
        handler(zoomScale + currentAmount, panOffset, false)
        return id
    }

    func removeTransformObserver(_ id: UUID) {
        transformObservers.removeValue(forKey: id)
    }

    private func notifyTransformChanged(animated: Bool = false) {
        let wantUltra = zoomScale > 1.75
        if needsUltraRes != wantUltra {
            needsUltraRes = wantUltra
        }
        let effectiveScale = zoomScale + currentAmount
        let pan = panOffset
        for observer in transformObservers.values {
            observer(effectiveScale, pan, animated)
        }
    }

    func reset() {
        zoomScale = 1.0
        currentAmount = 0.0
        panOffset = .zero
        accumulatedPan = .zero
        notifyTransformChanged(animated: false)
    }

    static func fittedImageSize(imageSize: CGSize, in canvasSize: CGSize) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0,
              canvasSize.width > 0, canvasSize.height > 0 else {
            return canvasSize
        }
        let scale = min(canvasSize.width / imageSize.width, canvasSize.height / imageSize.height)
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }

    static func clampedPan(
        _ pan: CGSize,
        scale: CGFloat,
        canvasSize: CGSize,
        fittedSize: CGSize
    ) -> CGSize {
        guard scale > 1.0 else { return .zero }
        let maxX = max(0, (fittedSize.width * scale - canvasSize.width) * 0.5)
        let maxY = max(0, (fittedSize.height * scale - canvasSize.height) * 0.5)
        return CGSize(
            width: min(maxX, max(-maxX, pan.width)),
            height: min(maxY, max(-maxY, pan.height))
        )
    }

    /// Cursor-anchored multiplicative zoom so the exact pixel under the cursor
    /// stays pinned while zooming in or out.
    @MainActor
    func applyZoom(
        to rawTargetScale: CGFloat,
        anchorInCanvas: CGPoint,
        canvasSize: CGSize,
        fittedSize: CGSize,
        allowRubberBandBelowFit: Bool = false,
        animated: Bool = false
    ) {
        let newScale: CGFloat
        if rawTargetScale < Self.minZoom {
            if allowRubberBandBelowFit {
                let deficit = min(0.65, Self.minZoom - rawTargetScale)
                newScale = max(0.78, Self.minZoom - deficit * 0.34)
            } else {
                newScale = Self.minZoom
            }
        } else {
            newScale = min(Self.maxZoom, rawTargetScale)
        }

        let oldScale = max(0.1, zoomScale)
        let cursorRel = CGSize(
            width: anchorInCanvas.x - canvasSize.width * 0.5,
            height: anchorInCanvas.y - canvasSize.height * 0.5
        )
        let ratio = newScale / oldScale
        let rawPan = CGSize(
            width: cursorRel.width - ratio * (cursorRel.width - panOffset.width),
            height: cursorRel.height - ratio * (cursorRel.height - panOffset.height)
        )
        let finalPan = newScale <= Self.minZoom
            ? .zero
            : Self.clampedPan(rawPan, scale: newScale, canvasSize: canvasSize, fittedSize: fittedSize)

        zoomScale = newScale
        currentAmount = 0
        panOffset = finalPan
        accumulatedPan = finalPan
        notifyTransformChanged(animated: animated)
    }

    @MainActor
    func applyPanDelta(
        dx: CGFloat,
        dy: CGFloat,
        canvasSize: CGSize,
        fittedSize: CGSize
    ) {
        guard zoomScale > 1.001 else {
            if panOffset != .zero {
                panOffset = .zero
                accumulatedPan = .zero
                notifyTransformChanged(animated: false)
            }
            return
        }
        let rawPan = CGSize(width: panOffset.width + dx, height: panOffset.height + dy)
        let clamped = Self.clampedPan(rawPan, scale: zoomScale, canvasSize: canvasSize, fittedSize: fittedSize)
        panOffset = clamped
        accumulatedPan = clamped
        notifyTransformChanged(animated: false)
    }

    @MainActor
    func snapBackToFitIfNeeded() {
        if zoomScale < 1.005 {
            zoomScale = 1.0
            currentAmount = 0.0
            panOffset = .zero
            accumulatedPan = .zero
            notifyTransformChanged(animated: true)
        }
    }

    @MainActor
    func toggleDoubleClickZoom(
        at anchorInCanvas: CGPoint,
        canvasSize: CGSize,
        fittedSize: CGSize,
        pixelSize: CGSize?,
        backingScale: CGFloat? = nil
    ) {
        if zoomScale > 1.02 {
            zoomScale = 1.0
            currentAmount = 0.0
            panOffset = .zero
            accumulatedPan = .zero
            notifyTransformChanged(animated: true)
        } else {
            let effectiveBacking = backingScale ?? NSScreen.main?.backingScaleFactor ?? 2.0
            let oneToOneScale: CGFloat
            if let px = pixelSize, px.width > 0, fittedSize.width > 0 {
                oneToOneScale = (px.width / effectiveBacking) / fittedSize.width
            } else {
                oneToOneScale = 2.5
            }
            let targetScale = min(5.0, max(2.5, oneToOneScale))
            applyZoom(
                to: targetScale,
                anchorInCanvas: anchorInCanvas,
                canvasSize: canvasSize,
                fittedSize: fittedSize,
                allowRubberBandBelowFit: false,
                animated: true
            )
        }
    }
}

struct LargeImagePane: View {
    let photoSet: PhotoSet
    @ObservedObject var zoomState: SynchronizedZoomState
    var overrideURL: URL? = nil
    var forceRawDemosaic: Bool = false
    var sensorPixelSize: CGSize? = nil
    var isInteractive: Bool = true
    var onEdit: (() -> Void)? = nil
    @StateObject private var imageLoader = LargeImageLoader()

    private var activeURL: URL? { overrideURL ?? photoSet.preferredPreviewURL }

    private struct LoadKey: Equatable {
        let url: URL?
        let forceRawDemosaic: Bool
    }

    private struct UltraZoomKey: Equatable {
        let url: URL?
        let forceRawDemosaic: Bool
        let needsUltraRes: Bool
    }

    var body: some View {
        ErrorBoundaryView(errorMessage: imageLoader.loadError, retryAction: {
            Task {
                await imageLoader.load(url: activeURL, forceRawDemosaic: forceRawDemosaic)
            }
        }) {
            ZStack {
                Color.clear

                let source = (imageLoader.loadError == nil) ? activeURL.flatMap { ThumbnailSource.peek(for: $0) } : nil
                let loadedMatches = (imageLoader.loadedURL == activeURL && imageLoader.loadedRawDemosaic == forceRawDemosaic)
                let ultraCG = loadedMatches ? imageLoader.ultraCGImage : nil
                let highResCG = ultraCG
                    ?? (loadedMatches ? imageLoader.loadedCGImage : nil)
                    ?? source.flatMap { LargeImageLoader.cachedCGImage(for: $0, forceRawDemosaic: forceRawDemosaic) }
                let highResImage = (loadedMatches ? imageLoader.image : nil)
                    ?? source.flatMap { LargeImageLoader.cachedImage(for: $0, forceRawDemosaic: forceRawDemosaic) }
                let fastPreviewCG: CGImage? = (imageLoader.loadedURL == activeURL ? imageLoader.previewCGImage : nil)
                    ?? (imageLoader.loadError == nil ? activeURL.flatMap { LargeImageLoader.peekPreviewCGImage(for: $0) } : nil)
                    ?? source.flatMap { LargeImageLoader.cachedPreviewCGImage(for: $0) }
                let lowResImage = (imageLoader.loadedURL == activeURL ? imageLoader.previewImage : nil)
                    ?? (imageLoader.loadError == nil ? activeURL.flatMap { ThumbnailCache.global.peekAnyCachedImage(for: $0) } : nil)
                    ?? source.flatMap { ThumbnailCache.global.anyCachedImage(for: $0) }
                let lowResCG = fastPreviewCG ?? lowResImage?.cgImage(forProposedRect: nil, context: nil, hints: nil)

                let referencePixelSize: CGSize? = {
                    if let cg = highResCG ?? lowResCG {
                        return CGSize(width: cg.width, height: cg.height)
                    }
                    if let ns = highResImage ?? lowResImage, ns.size.width > 0, ns.size.height > 0 {
                        return ns.size
                    }
                    return nil
                }()

                let displayCG: CGImage? = highResCG
                    ?? highResImage?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                    ?? lowResCG

                // Keep ZoomCanvasEventBridge permanently mounted so scrubbing across
                // uncached photos swaps ONLY `imageLayer.contents` in 1 ns without
                // destroying/recreating the NSView, CALayer, or NSEvent local monitor.
                GeometryReader { geometry in
                    let fittedSize = SynchronizedZoomState.fittedImageSize(
                        imageSize: referencePixelSize ?? geometry.size,
                        in: geometry.size
                    )

                    ZoomCanvasEventBridge(
                        cgImage: displayCG,
                        isRejected: photoSet.pick == -1,
                        zoomState: zoomState,
                        canvasSize: geometry.size,
                        fittedSize: fittedSize,
                        pixelSize: sensorPixelSize ?? referencePixelSize,
                        isInteractive: isInteractive
                    )
                    .frame(width: geometry.size.width, height: geometry.size.height)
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
                            DuckDevelopLauncher.revealInFinder(photoSet)
                        } label: {
                            Label("Reveal in Finder", systemImage: "folder")
                        }
                        .disabled(photoSet.preferredPreviewURL == nil && photoSet.allFiles.isEmpty)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

                if displayCG == nil && imageLoader.loadError == nil {
                    ProgressView()
                        .tint(.white)
                        .allowsHitTesting(false)
                }
            }
        }
        .task(id: LoadKey(url: activeURL, forceRawDemosaic: forceRawDemosaic)) {
            await imageLoader.load(url: activeURL, forceRawDemosaic: forceRawDemosaic)
        }
        .task(id: UltraZoomKey(url: activeURL, forceRawDemosaic: forceRawDemosaic, needsUltraRes: zoomState.needsUltraRes)) {
            guard zoomState.needsUltraRes else { return }
            await imageLoader.upgradeToFullSensorIfNeeded(url: activeURL, forceRawDemosaic: forceRawDemosaic)
        }
    }
}

// MARK: - Direct 120 Hz GPU CALayer Image Renderer + Trackpad / Mouse Zoom & Pan Bridge

private struct ZoomCanvasEventBridge: NSViewRepresentable {
    let cgImage: CGImage?
    let isRejected: Bool
    let zoomState: SynchronizedZoomState
    let canvasSize: CGSize
    let fittedSize: CGSize
    let pixelSize: CGSize?
    let isInteractive: Bool

    func makeNSView(context: Context) -> ZoomEventHostView {
        let view = ZoomEventHostView()
        view.configure(
            cgImage: cgImage,
            isRejected: isRejected,
            zoomState: zoomState,
            canvasSize: canvasSize,
            fittedSize: fittedSize,
            pixelSize: pixelSize,
            isInteractive: isInteractive
        )
        return view
    }

    func updateNSView(_ nsView: ZoomEventHostView, context: Context) {
        nsView.configure(
            cgImage: cgImage,
            isRejected: isRejected,
            zoomState: zoomState,
            canvasSize: canvasSize,
            fittedSize: fittedSize,
            pixelSize: pixelSize,
            isInteractive: isInteractive
        )
    }

    static func dismantleNSView(_ nsView: ZoomEventHostView, coordinator: ()) {
        nsView.teardownMonitor()
    }
}

private final class ZoomEventHostView: NSView {
    override var isFlipped: Bool { true }

    private let imageLayer = CALayer()
    private var currentCGImage: CGImage?
    private var currentRejected: Bool?
    private weak var zoomState: SynchronizedZoomState?
    private var transformObserverID: UUID?
    private var canvasSize: CGSize = .zero
    private var fittedSize: CGSize = .zero
    private var pixelSize: CGSize?
    private var isInteractive: Bool = true
    nonisolated(unsafe) private var monitor: Any?
    nonisolated(unsafe) private var isDragging = false
    private var lastDragPoint: CGPoint = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        if let rootLayer = self.layer {
            rootLayer.masksToBounds = true
            imageLayer.contentsGravity = .resizeAspect
            imageLayer.minificationFilter = .trilinear
            imageLayer.magnificationFilter = .linear
            imageLayer.frame = bounds
            rootLayer.addSublayer(imageLayer)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.transform = CATransform3DIdentity
        imageLayer.frame = bounds
        if let state = zoomState {
            applyTransform(scale: state.zoomScale + state.currentAmount, pan: state.panOffset, animated: false)
        }
        CATransaction.commit()
    }

    private func applyTransform(scale: CGFloat, pan: CGSize, animated: Bool) {
        let s = max(0.5, scale)
        let transform = CATransform3DConcat(
            CATransform3DMakeScale(s, s, 1),
            CATransform3DMakeTranslation(pan.width, pan.height, 0)
        )
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.18)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        imageLayer.transform = transform
        CATransaction.commit()
    }

    func configure(
        cgImage: CGImage?,
        isRejected: Bool,
        zoomState: SynchronizedZoomState,
        canvasSize: CGSize,
        fittedSize: CGSize,
        pixelSize: CGSize?,
        isInteractive: Bool
    ) {
        if self.zoomState !== zoomState || transformObserverID == nil {
            if let oldID = transformObserverID, let oldState = self.zoomState {
                oldState.removeTransformObserver(oldID)
                transformObserverID = nil
            }
            self.zoomState = zoomState
            registerZoomObserverIfNeeded()
        }
        self.canvasSize = canvasSize
        self.fittedSize = fittedSize
        self.pixelSize = pixelSize
        self.isInteractive = isInteractive

        if currentCGImage !== cgImage || currentRejected != isRejected {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if currentCGImage !== cgImage {
                currentCGImage = cgImage
                imageLayer.contents = cgImage
            }
            if currentRejected != isRejected {
                currentRejected = isRejected
                imageLayer.opacity = isRejected ? 0.55 : 1.0
            }
            CATransaction.commit()
        }

        if !isInteractive {
            endDragIfNeeded()
        }
        installMonitorIfNeeded()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            registerZoomObserverIfNeeded()
            installMonitorIfNeeded()
        } else {
            teardownMonitor()
        }
    }

    private func registerZoomObserverIfNeeded() {
        guard transformObserverID == nil, let zoomState else { return }
        transformObserverID = zoomState.addTransformObserver { [weak self] scale, pan, animated in
            self?.applyTransform(scale: scale, pan: pan, animated: animated)
        }
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        if isDragging {
            isDragging = false
            if Thread.isMainThread {
                NSCursor.pop()
            } else {
                DispatchQueue.main.async { NSCursor.pop() }
            }
        }
    }

    func teardownMonitor() {
        if let oldID = transformObserverID, let oldState = zoomState {
            oldState.removeTransformObserver(oldID)
            transformObserverID = nil
        }
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        endDragIfNeeded()
    }

    private func installMonitorIfNeeded() {
        guard monitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [
            .magnify,
            .smartMagnify,
            .scrollWheel,
            .leftMouseDown,
            .leftMouseDragged,
            .leftMouseUp
        ]
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self else { return event }
            return self.handleEvent(event)
        }
    }

    private func localPointIfInside(_ event: NSEvent) -> CGPoint? {
        guard isInteractive,
              let win = self.window,
              event.window === win,
              win.attachedSheet == nil,
              !self.isHiddenOrHasHiddenAncestor,
              bounds.width > 1,
              bounds.height > 1 else {
            return nil
        }
        let pt = convert(event.locationInWindow, from: nil)
        guard bounds.contains(pt) else { return nil }
        return pt
    }

    @MainActor
    private func handleEvent(_ event: NSEvent) -> NSEvent? {
        guard let state = zoomState else { return event }
        let cSize = canvasSize.width > 0 ? canvasSize : bounds.size
        let fSize = fittedSize.width > 0 ? fittedSize : cSize

        switch event.type {
        case .magnify:
            guard let local = localPointIfInside(event) else { return event }
            if event.phase == .ended || event.phase == .cancelled {
                state.snapBackToFitIfNeeded()
                return nil
            }
            let factor = max(0.25, 1.0 + event.magnification)
            let target = state.zoomScale * factor
            state.applyZoom(
                to: target,
                anchorInCanvas: local,
                canvasSize: cSize,
                fittedSize: fSize,
                allowRubberBandBelowFit: true
            )
            return nil

        case .smartMagnify:
            guard let local = localPointIfInside(event) else { return event }
            let screenScale = window?.screen?.backingScaleFactor ?? window?.backingScaleFactor
            state.toggleDoubleClickZoom(
                at: local,
                canvasSize: cSize,
                fittedSize: fSize,
                pixelSize: pixelSize,
                backingScale: screenScale
            )
            return nil

        case .scrollWheel:
            guard let local = localPointIfInside(event) else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let isModifierZoom = mods.contains(.command) || mods.contains(.option)
            let isMouseWheelZoom = !event.hasPreciseScrollingDeltas && event.momentumPhase == []

            if isModifierZoom || isMouseWheelZoom {
                let rawDelta = event.hasPreciseScrollingDeltas
                    ? event.scrollingDeltaY * 0.012
                    : event.deltaY * 0.14
                guard abs(rawDelta) > 0.0001 else { return nil }
                let factor = exp(rawDelta)
                state.applyZoom(
                    to: state.zoomScale * factor,
                    anchorInCanvas: local,
                    canvasSize: cSize,
                    fittedSize: fSize,
                    allowRubberBandBelowFit: false
                )
                return nil
            }

            if state.zoomScale > 1.001 {
                state.applyPanDelta(
                    dx: event.scrollingDeltaX,
                    dy: event.scrollingDeltaY,
                    canvasSize: cSize,
                    fittedSize: fSize
                )
                return nil
            }
            return event

        case .leftMouseDown:
            // Preserve macOS Control + Click context menu access even when zoomed in.
            if event.modifierFlags.contains(.control) {
                return event
            }
            guard let local = localPointIfInside(event) else { return event }
            // Do not hijack clicks on any floating AppKit controls if one exists inside bounds.
            if let hit = window?.contentView?.hitTest(event.locationInWindow),
               hit is NSControl {
                return event
            }
            window?.makeFirstResponder(nil)
            if event.clickCount == 2 {
                endDragIfNeeded()
                let screenScale = window?.screen?.backingScaleFactor ?? window?.backingScaleFactor
                state.toggleDoubleClickZoom(
                    at: local,
                    canvasSize: cSize,
                    fittedSize: fSize,
                    pixelSize: pixelSize,
                    backingScale: screenScale
                )
                return nil
            }
            if state.zoomScale > 1.001 {
                endDragIfNeeded()
                isDragging = true
                lastDragPoint = local
                NSCursor.closedHand.push()
                return nil
            }
            return event

        case .leftMouseDragged:
            guard isDragging else { return event }
            guard let win = self.window, event.window === win else {
                endDragIfNeeded()
                return event
            }
            let local = convert(event.locationInWindow, from: nil)
            let dx = local.x - lastDragPoint.x
            let dy = local.y - lastDragPoint.y
            lastDragPoint = local
            state.applyPanDelta(dx: dx, dy: dy, canvasSize: cSize, fittedSize: fSize)
            return nil

        case .leftMouseUp:
            guard isDragging else { return event }
            endDragIfNeeded()
            return nil

        default:
            return event
        }
    }

    private func endDragIfNeeded() {
        if isDragging {
            isDragging = false
            NSCursor.pop()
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
            c.totalCostLimit = 800 * 1024 * 1024
        } else if memoryGB >= 16 {
            c.countLimit = 60
            c.totalCostLimit = 450 * 1024 * 1024
        } else {
            c.countLimit = 30
            c.totalCostLimit = 180 * 1024 * 1024
        }
        return c
    }()

    /// Dedicated fast-scrub preview cache (~960 px) holding hundreds of photos
    /// so holding arrow keys forward or backward paints in 0 ms from RAM.
    let previewCache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        c.countLimit = 250
        c.totalCostLimit = 220 * 1024 * 1024
        return c
    }()
}

@MainActor
final class LargeImageLoader: ObservableObject {
    @Published var image: NSImage?
    private(set) var loadedCGImage: CGImage?
    private(set) var previewImage: NSImage?
    private(set) var previewCGImage: CGImage?
    private(set) var ultraCGImage: CGImage?
    private(set) var loadedURL: URL? = nil
    private(set) var loadedRawDemosaic: Bool = false
    private(set) var loadError: String? = nil

    func reset() {
        applyState(
            image: nil,
            loadedCGImage: nil,
            previewImage: nil,
            previewCGImage: nil,
            ultraCGImage: nil,
            loadedURL: nil,
            loadedRawDemosaic: false,
            loadError: nil
        )
    }

    private func applyState(
        image newImage: NSImage?,
        loadedCGImage newLoadedCGImage: CGImage?,
        previewImage newPreviewImage: NSImage?,
        previewCGImage newPreviewCGImage: CGImage?,
        ultraCGImage newUltraCGImage: CGImage? = nil,
        loadedURL newLoadedURL: URL?,
        loadedRawDemosaic newLoadedRawDemosaic: Bool,
        loadError newLoadError: String? = nil
    ) {
        let changed = (image !== newImage)
            || (loadedCGImage !== newLoadedCGImage)
            || (previewImage !== newPreviewImage)
            || (previewCGImage !== newPreviewCGImage)
            || (ultraCGImage !== newUltraCGImage)
            || (loadedURL != newLoadedURL)
            || (loadedRawDemosaic != newLoadedRawDemosaic)
            || (loadError != newLoadError)
        guard changed else { return }

        let imageWillPublish = (image !== newImage)
        // Assign non-@Published fields before `image` when `image` changes so
        // Combine `$image` sinks and SwiftUI observe one consistent snapshot.
        if !imageWillPublish {
            objectWillChange.send()
        }
        loadedCGImage = newLoadedCGImage
        previewImage = newPreviewImage
        previewCGImage = newPreviewCGImage
        ultraCGImage = newUltraCGImage
        loadedURL = newLoadedURL
        loadedRawDemosaic = newLoadedRawDemosaic
        loadError = newLoadError
        if imageWillPublish {
            image = newImage
        }
    }

    private struct InFlightEntry {
        let task: Task<CachedLargeImage?, Never>
        var waiters: Int
    }

    nonisolated private static let cacheWrapper = LargeImageCacheWrapper()
    nonisolated private static let previewCacheSize = CGSize(width: 960, height: 960)
    nonisolated private static let cacheSize = CGSize(width: 4096, height: 4096)
    nonisolated private static let ultraCacheSize = CGSize(width: 8192, height: 8192)
    nonisolated(unsafe) private static var inFlightTasks: [String: InFlightEntry] = [:]
    nonisolated(unsafe) private static var inFlightPreviewTasks: [String: Task<CGImage?, Never>] = [:]
    nonisolated(unsafe) private static var preloadTasks: [String: Task<Void, Never>] = [:]
    nonisolated(unsafe) private static var previewPrefetchTask: Task<Void, Never>?
    nonisolated private static let inFlightLock = NSLock()

    /// Dedicated high-priority queues so instant Stage-1 previews and POSIX `stat()`
    /// never wait behind heavy 4096 px / 8192 px full-resolution decodes.
    nonisolated private static let statQueue = DispatchQueue(
        label: "com.ducksort.largeimage.stat",
        qos: .userInteractive,
        attributes: .concurrent
    )
    nonisolated private static let previewQueue = DispatchQueue(
        label: "com.ducksort.largeimage.preview",
        qos: .userInteractive,
        attributes: .concurrent
    )
    nonisolated private static let previewSemaphore = AsyncSemaphore(limit: 6)
    nonisolated private static let fullResSemaphore = AsyncSemaphore(limit: 2)

    /// Tracks arrow-key / filmstrip navigation so holding or tapping through
    /// photos always shows an instant preview first and upgrades to full
    /// 4096 px resolution once the user rests on a photo for ~0.75 s.
    nonisolated(unsafe) private static var lastNavigationTime: ContinuousClock.Instant?
    nonisolated private static let navLock = NSLock()
    /// Duration to wait on a photo while actively navigating before firing the
    /// heavy 4096 px decode (~680 ms wait + ~50–70 ms decode ≈ 0.75 s settle).
    static let scrubFullResSettleMs: Int = 680

    @MainActor
    static func noteNavigation() {
        navLock.withLock {
            lastNavigationTime = ContinuousClock.now
        }
        cancelPendingPreloads()
    }

    @MainActor
    private static func shouldDeferFullResForScrub() -> Bool {
        navLock.withLock {
            guard let last = lastNavigationTime else { return false }
            return (ContinuousClock.now - last) < .milliseconds(1000)
        }
    }

    nonisolated static func cancelPendingPreloads() {
        let tasks: [Task<Void, Never>] = inFlightLock.withLock {
            let values = Array(preloadTasks.values)
            preloadTasks.removeAll()
            return values
        }
        for t in tasks { t.cancel() }
    }

    /// Synchronous, zero-syscall Frame-0 lookup of a cached viewer preview.
    nonisolated static func peekPreviewCGImage(for url: URL) -> CGImage? {
        guard let source = ThumbnailSource.peek(for: url) else { return nil }
        return cachedPreviewCGImage(for: source)
    }

    nonisolated static func cachedPreviewCGImage(for source: ThumbnailSource) -> CGImage? {
        cacheWrapper.previewCache.object(forKey: source.key(size: previewCacheSize) as NSString)
    }

    /// Rolling directional Stage-1 preview prefetcher (~960 px) so holding arrow
    /// keys across thousands of photos hits 0 ms RAM previews ahead of focus.
    nonisolated static func prefetchPreviews(urls: [URL]) {
        guard !urls.isEmpty else { return }
        let previous: Task<Void, Never>? = inFlightLock.withLock {
            let old = previewPrefetchTask
            previewPrefetchTask = Task.detached(priority: .userInitiated) {
                let maxWorkers = 4
                await withTaskGroup(of: Void.self) { group in
                    var inFlight = 0
                    for url in urls {
                        if Task.isCancelled { break }
                        if let peek = ThumbnailSource.peek(for: url),
                           cachedPreviewCGImage(for: peek) != nil || cachedCGImage(for: peek) != nil {
                            continue
                        }
                        if inFlight >= maxWorkers {
                            await group.next()
                            inFlight -= 1
                        }
                        if Task.isCancelled { break }
                        inFlight += 1
                        group.addTask {
                            guard !Task.isCancelled else { return }
                            guard let source = await resolveSource(for: url),
                                  !Task.isCancelled else { return }
                            if cachedPreviewCGImage(for: source) != nil || cachedCGImage(for: source) != nil {
                                return
                            }
                            _ = await fetchFastPreview(for: source)
                        }
                    }
                    await group.waitForAll()
                }
            }
            return old
        }
        previous?.cancel()
    }

    nonisolated private static func resolveSource(for url: URL) async -> ThumbnailSource? {
        await withCheckedContinuation { continuation in
            statQueue.async {
                let fresh = ThumbnailSource(url)
                if let fresh {
                    if ThumbnailSource.peek(for: url) != fresh {
                        ThumbnailSource.record(fresh)
                    }
                } else {
                    ThumbnailSource.invalidate(url: url)
                }
                continuation.resume(returning: fresh)
            }
        }
    }

    /// Fast Stage-1 viewer preview (~1–6 ms, ~960 px) on its own `.userInteractive`
    /// queue — completely isolated from heavy 4096 px decodes and guaranteed to
    /// produce a preview for every readable RAW, JPEG, or HEIF photo.
    nonisolated private static func fetchFastPreview(for source: ThumbnailSource) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let keyString = source.key(size: previewCacheSize)
        if let hit = cacheWrapper.previewCache.object(forKey: keyString as NSString) {
            return hit
        }

        let task: Task<CGImage?, Never> = inFlightLock.withLock {
            if let existing = inFlightPreviewTasks[keyString] {
                return existing
            }
            let newTask = Task.detached(priority: .high) { () -> CGImage? in
                defer {
                    _ = inFlightLock.withLock {
                        inFlightPreviewTasks.removeValue(forKey: keyString)
                    }
                }
                guard !Task.isCancelled else { return nil }
                do {
                    try await previewSemaphore.acquire()
                } catch {
                    return nil
                }
                defer {
                    Task { await previewSemaphore.release() }
                }
                guard !Task.isCancelled else { return nil }
                if let hit = cacheWrapper.previewCache.object(forKey: keyString as NSString) {
                    return hit
                }

                let url = source.url
                let ext = url.pathExtension.lowercased()
                let isRaw = FileExtension.rawLikeExtensions.contains(ext) && !FileExtension.heifLikeExtensions.contains(ext)
                let maxPixels: CGFloat = 960

                let decoded: CGImage? = await withCheckedContinuation { continuation in
                    previewQueue.async {
                        if isRaw,
                           let fastRaw = FastRAWPreviewExtractor.decodePreviewCGImage(from: url, maxPixels: maxPixels) {
                            continuation.resume(returning: GPUNativeImage.normalize(fastRaw))
                            return
                        }
                        var sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
                        if let typeHint = FileExtension.typeIdentifierHint(for: ext) {
                            sourceOptions[kCGImageSourceTypeIdentifierHint] = typeHint
                        }
                        guard let imgSrc = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
                            continuation.resume(returning: nil)
                            return
                        }
                        let isHEIF = FileExtension.heifLikeExtensions.contains(ext)
                        // Try fast embedded EXIF preview first if reasonably sharp (>= 400 px),
                        // otherwise hardware-downscale directly to 960 px (~3–6 ms).
                        if let embedded = CGImageSourceCreateThumbnailAtIndex(imgSrc, 0, [
                            kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
                            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceShouldCacheImmediately: true
                        ] as CFDictionary), max(embedded.width, embedded.height) >= 400 {
                            let oriented = isHEIF ? Self.ensureOrientedIfNeeded(from: imgSrc, thumbnail: embedded) : embedded
                            continuation.resume(returning: GPUNativeImage.normalize(oriented))
                            return
                        }
                        if let quick = CGImageSourceCreateThumbnailAtIndex(imgSrc, 0, [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceShouldCacheImmediately: true
                        ] as CFDictionary) {
                            let oriented = isHEIF ? Self.ensureOrientedIfNeeded(from: imgSrc, thumbnail: quick) : quick
                            continuation.resume(returning: GPUNativeImage.normalize(oriented))
                            return
                        }
                        continuation.resume(returning: nil)
                    }
                }

                guard let decoded else { return nil }
                let cost = decoded.width * decoded.height * 4
                cacheWrapper.previewCache.setObject(decoded, forKey: keyString as NSString, cost: cost)
                ThumbnailSource.record(source)
                return decoded
            }
            inFlightPreviewTasks[keyString] = newTask
            return newTask
        }

        return await task.value
    }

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

    nonisolated private static func cacheKey(for source: ThumbnailSource, forceRawDemosaic: Bool, size: CGSize = cacheSize) -> String {
        forceRawDemosaic ? "\(source.key(size: size))_raw" : source.key(size: size)
    }

    static func cachedImage(for url: URL?, forceRawDemosaic: Bool = false) -> NSImage? {
        guard let url, let source = ThumbnailSource(url) else { return nil }
        return cachedImage(for: source, forceRawDemosaic: forceRawDemosaic)
    }

    static func cachedImage(for source: ThumbnailSource, forceRawDemosaic: Bool = false) -> NSImage? {
        cachedEntry(for: source, forceRawDemosaic: forceRawDemosaic)?.nsImage
    }

    private static func cachedEntry(for source: ThumbnailSource, forceRawDemosaic: Bool) -> CachedLargeImage? {
        cacheWrapper.cache.object(forKey: cacheKey(for: source, forceRawDemosaic: forceRawDemosaic) as NSString)
    }

    nonisolated static func cachedCGImage(for source: ThumbnailSource, forceRawDemosaic: Bool = false) -> CGImage? {
        if let ultra = cacheWrapper.cache.object(forKey: cacheKey(for: source, forceRawDemosaic: forceRawDemosaic, size: ultraCacheSize) as NSString)?.cgImage {
            return ultra
        }
        return cacheWrapper.cache.object(forKey: cacheKey(for: source, forceRawDemosaic: forceRawDemosaic) as NSString)?.cgImage
    }

    nonisolated static func evictAll() {
        cancelPendingPreloads()
        let prevTask: Task<Void, Never>? = inFlightLock.withLock {
            let t = previewPrefetchTask
            previewPrefetchTask = nil
            return t
        }
        prevTask?.cancel()
        navLock.withLock {
            lastNavigationTime = nil
        }
        cacheWrapper.cache.removeAllObjects()
        cacheWrapper.previewCache.removeAllObjects()
        ThumbnailSource.invalidateAll()
    }

    /// Fetches an image at high resolution with deduplication of in-flight decoding tasks.
    static func fetchImage(for url: URL) async -> NSImage? {
        guard let source = ThumbnailSource(url) else { return nil }
        return await fetchImage(for: source)
    }

    static func fetchImage(
        for source: ThumbnailSource,
        forceRawDemosaic: Bool = false,
        maxPixels: CGFloat = 4096
    ) async -> NSImage? {
        await fetchEntry(for: source, forceRawDemosaic: forceRawDemosaic, maxPixels: maxPixels)?.nsImage
    }

    /// Returns both representations together: the shared cache can be evicted at any
    /// moment, so callers must not look the pixels up again after a fetch.
    private static func fetchEntry(
        for source: ThumbnailSource,
        forceRawDemosaic: Bool,
        maxPixels: CGFloat
    ) async -> CachedLargeImage? {
        let targetSize = maxPixels > 4096 ? ultraCacheSize : cacheSize
        let url = source.url
        let keyString = cacheKey(for: source, forceRawDemosaic: forceRawDemosaic, size: targetSize)
        if let cached = cacheWrapper.cache.object(forKey: keyString as NSString) {
            return cached
        }

        // Check or register reference-counted detached decoding task so stage
        // transitions never hop onto MainActor and cancelling all waiters aborts I/O.
        let task: Task<CachedLargeImage?, Never> = inFlightLock.withLock {
            if var existing = inFlightTasks[keyString] {
                existing.waiters += 1
                inFlightTasks[keyString] = existing
                return existing.task
            }

            let newTask = Task.detached(priority: .userInitiated) { () -> CachedLargeImage? in
                defer {
                    _ = inFlightLock.withLock {
                        inFlightTasks.removeValue(forKey: keyString)
                    }
                }
                guard !Task.isCancelled else { return nil }
                do {
                    try await fullResSemaphore.acquire()
                } catch {
                    return nil
                }
                defer {
                    Task { await fullResSemaphore.release() }
                }
                guard !Task.isCancelled else { return nil }

                let cacheKey = keyString as NSString
                let store = { (_ nsImage: NSImage, _ cgImage: CGImage) -> CachedLargeImage in
                    let normalized = GPUNativeImage.normalize(cgImage)
                    let storedNS = (normalized === cgImage)
                        ? nsImage
                        : NSImage(cgImage: normalized, size: NSSize(width: normalized.width, height: normalized.height))
                    let cost = normalized.width * normalized.height * 4
                    let entry = CachedLargeImage(nsImage: storedNS, cgImage: normalized)
                    cacheWrapper.cache.setObject(entry, forKey: cacheKey, cost: cost)
                    ThumbnailSource.record(source)
                    return entry
                }

                let ext = url.pathExtension.lowercased()
                let isRaw = FileExtension.rawLikeExtensions.contains(ext) && !FileExtension.heifLikeExtensions.contains(ext)
                let minRawPreview = maxPixels > 4096 ? 3800 : 1600

                // 0. Photo Mechanic–style zero-copy RAW embedded JPEG extraction (~5–10 ms,
                // completely bypasses RawCamera.bundle when embedded preview >= minRawPreview).
                // Skipped when the user explicitly toggles RAW or zooms deep for 1:1 sensor pixels.
                if isRaw && !forceRawDemosaic {
                    let fastCG: CGImage? = await withCheckedContinuation { continuation in
                        decodeQueue.async {
                            continuation.resume(returning: FastRAWPreviewExtractor.decodePreviewCGImage(
                                from: url,
                                maxPixels: maxPixels,
                                minLongEdge: minRawPreview
                            ))
                        }
                    }
                    if Task.isCancelled { return nil }
                    if let fastCG {
                        let preview = NSImage(cgImage: fastCG, size: NSSize(width: fastCG.width, height: fastCG.height))
                        return store(preview, fastCG)
                    }
                }

                // 1. Fast path for RAW only (not HEIF/HIF): ImageIO embedded JPEG preview fallback.
                if isRaw && !forceRawDemosaic,
                   let embedded = await decodeThumbnailWithImageIO(url: url, maxPixels: maxPixels, alwaysCreate: false),
                   max(embedded.width, embedded.height) >= minRawPreview {
                    if Task.isCancelled { return nil }
                    let preview = NSImage(cgImage: embedded, size: NSSize(width: embedded.width, height: embedded.height))
                    return store(preview, embedded)
                }

                if Task.isCancelled { return nil }

                // 2. Primary ImageIO decode (full decode / demosaic)
                if let cgImage = await decodeThumbnailWithImageIO(url: url, maxPixels: maxPixels, alwaysCreate: true) {
                    if Task.isCancelled { return nil }
                    let preview = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                    return store(preview, cgImage)
                }

                // 2b. HEIF fallback
                if FileExtension.heifLikeExtensions.contains(ext) {
                    if let cgImage = await decodeHEIFFallback(url: url, maxPixels: maxPixels) {
                        if Task.isCancelled { return nil }
                        let preview = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                        return store(preview, cgImage)
                    }
                }

                if Task.isCancelled { return nil }

                // 3. QuickLook backup
                let request = QLThumbnailGenerator.Request(
                    fileAt: url,
                    size: CGSize(width: 2048, height: 2048),
                    scale: 2.0,
                    representationTypes: .thumbnail
                )
                if let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                    guard !Task.isCancelled else { return nil }
                    return store(representation.nsImage, representation.cgImage)
                }

                return nil
            }

            inFlightTasks[keyString] = InFlightEntry(task: newTask, waiters: 1)
            return newTask
        }

        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            let taskToCancel: Task<CachedLargeImage?, Never>? = inFlightLock.withLock {
                guard var entry = inFlightTasks[keyString] else { return nil }
                entry.waiters -= 1
                if entry.waiters <= 0 {
                    inFlightTasks.removeValue(forKey: keyString)
                    return entry.task
                } else {
                    inFlightTasks[keyString] = entry
                    return nil
                }
            }
            taskToCancel?.cancel()
        }
    }

    static func preload(url: URL?) {
        guard let url = url else { return }
        let pathKey = url.path
        inFlightLock.withLock {
            if preloadTasks[pathKey] != nil { return }
            let t = Task(priority: .utility) {
                defer {
                    _ = inFlightLock.withLock {
                        preloadTasks.removeValue(forKey: pathKey)
                    }
                }
                guard !Task.isCancelled else { return }
                guard let source = await ThumbnailService.shared.source(for: url),
                      !Task.isCancelled else { return }
                if cacheWrapper.cache.object(forKey: cacheKey(for: source, forceRawDemosaic: false) as NSString) != nil {
                    return
                }
                _ = await fetchImage(for: source, forceRawDemosaic: false)
            }
            preloadTasks[pathKey] = t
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

    /// Dedicated `.userInitiated` concurrent queue for active LargeImageViewer decodes
    /// so settling on a photo gets immediate multi-core priority.
    nonisolated private static let decodeQueue = DispatchQueue(
        label: "com.ducksort.largeimage.decode",
        qos: .userInitiated,
        attributes: .concurrent
    )

    nonisolated private static func decodeThumbnailWithImageIO(url: URL, maxPixels: CGFloat, alwaysCreate: Bool) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return await withCheckedContinuation { continuation in
            decodeQueue.async {
                let ext = url.pathExtension.lowercased()
                var sourceOptions: [CFString: Any] = [
                    kCGImageSourceShouldCache: false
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
                    kCGImageSourceShouldCacheImmediately: true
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
                let oriented = FileExtension.heifLikeExtensions.contains(ext)
                    ? Self.ensureOrientedIfNeeded(from: imageSource, thumbnail: result)
                    : result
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
        guard !Task.isCancelled else { return nil }
        return await withCheckedContinuation { continuation in
            decodeQueue.async {
                let ext = url.pathExtension.lowercased()
                var sourceOptions: [CFString: Any] = [
                    kCGImageSourceShouldCache: false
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
        guard let url = url else {
            applyState(
                image: nil,
                loadedCGImage: nil,
                previewImage: nil,
                previewCGImage: nil,
                ultraCGImage: nil,
                loadedURL: nil,
                loadedRawDemosaic: false,
                loadError: nil
            )
            return
        }

        // 0. Zero-syscall Frame-0 synchronous peek (no blank flash!), followed
        // by an off-MainActor `stat()` check on dedicated `statQueue` so external
        // disk edits or deletions still invalidate and reload accurately.
        let peek = ThumbnailSource.peek(for: url)
        if let peek {
            if let cached = Self.cachedEntry(for: peek, forceRawDemosaic: forceRawDemosaic) {
                applyState(
                    image: cached.nsImage,
                    loadedCGImage: Self.cachedCGImage(for: peek, forceRawDemosaic: forceRawDemosaic) ?? cached.cgImage,
                    previewImage: nil,
                    previewCGImage: nil,
                    ultraCGImage: nil,
                    loadedURL: url,
                    loadedRawDemosaic: forceRawDemosaic,
                    loadError: nil
                )
            } else if let cachedPreview = Self.cachedPreviewCGImage(for: peek) {
                applyState(
                    image: nil,
                    loadedCGImage: nil,
                    previewImage: nil,
                    previewCGImage: cachedPreview,
                    ultraCGImage: nil,
                    loadedURL: url,
                    loadedRawDemosaic: false,
                    loadError: nil
                )
            } else if let proxy = ThumbnailCache.global.anyCachedImage(for: peek) {
                applyState(
                    image: nil,
                    loadedCGImage: nil,
                    previewImage: proxy,
                    previewCGImage: nil,
                    ultraCGImage: nil,
                    loadedURL: url,
                    loadedRawDemosaic: false,
                    loadError: nil
                )
            }
        }

        guard let source = await Self.resolveSource(for: url),
              !Task.isCancelled else {
            if !Task.isCancelled {
                applyState(
                    image: nil,
                    loadedCGImage: nil,
                    previewImage: nil,
                    previewCGImage: nil,
                    ultraCGImage: nil,
                    loadedURL: nil,
                    loadedRawDemosaic: false,
                    loadError: "Failed to load image"
                )
            }
            return
        }

        if let peek,
           peek == source,
           loadedURL == url,
           loadedRawDemosaic == forceRawDemosaic,
           loadedCGImage != nil {
            return
        }

        if let peek, peek != source {
            // File was modified on disk since `peek` was recorded — drop stale Frame-0 preview.
            applyState(
                image: nil,
                loadedCGImage: nil,
                previewImage: nil,
                previewCGImage: nil,
                ultraCGImage: nil,
                loadedURL: loadedURL,
                loadedRawDemosaic: loadedRawDemosaic,
                loadError: nil
            )
        }

        // 1. Verified high-res cache hit (0 ms!)
        if let cached = Self.cachedEntry(for: source, forceRawDemosaic: forceRawDemosaic) {
            applyState(
                image: cached.nsImage,
                loadedCGImage: Self.cachedCGImage(for: source, forceRawDemosaic: forceRawDemosaic) ?? cached.cgImage,
                previewImage: nil,
                previewCGImage: nil,
                ultraCGImage: nil,
                loadedURL: url,
                loadedRawDemosaic: forceRawDemosaic,
                loadError: nil
            )
            return
        }

        // 2. Stage 1 — Guaranteed Instant Preview (~0–6 ms on dedicated `.userInteractive`
        // queue, completely isolated from heavy 4096 px decodes). Every single photo gets
        // a crisp ~960 px preview immediately even when holding arrow keys at 40 fps.
        if let cachedPreview = Self.cachedPreviewCGImage(for: source) {
            if loadedURL != url || previewCGImage !== cachedPreview {
                applyState(
                    image: nil,
                    loadedCGImage: nil,
                    previewImage: nil,
                    previewCGImage: cachedPreview,
                    ultraCGImage: nil,
                    loadedURL: url,
                    loadedRawDemosaic: false,
                    loadError: nil
                )
            }
        } else {
            if loadedURL != url || (image == nil && previewImage == nil && previewCGImage == nil),
               let proxy = ThumbnailCache.global.anyCachedImage(for: source) {
                applyState(
                    image: nil,
                    loadedCGImage: nil,
                    previewImage: proxy,
                    previewCGImage: nil,
                    ultraCGImage: nil,
                    loadedURL: url,
                    loadedRawDemosaic: false,
                    loadError: nil
                )
            }
            if let fastPreview = await Self.fetchFastPreview(for: source),
               !Task.isCancelled {
                applyState(
                    image: nil,
                    loadedCGImage: nil,
                    previewImage: nil,
                    previewCGImage: fastPreview,
                    ultraCGImage: nil,
                    loadedURL: url,
                    loadedRawDemosaic: false,
                    loadError: nil
                )
            }
        }

        // 3. Stage 2 — 0.75 s settle-to-full-res gate: while holding or tapping arrow
        // keys, wait ~680 ms before launching the heavy 4096 px decode so skipped photos
        // consume ZERO full-res CPU/SSD bandwidth. Staying on a photo for ~0.75 s pops
        // in the full-resolution image cleanly with every core idle and ready.
        let hasPreviewOnScreen = (previewCGImage != nil || previewImage != nil)
        if !forceRawDemosaic && hasPreviewOnScreen && Self.shouldDeferFullResForScrub() {
            try? await Task.sleep(for: .milliseconds(Self.scrubFullResSettleMs))
            if Task.isCancelled { return }
        }

        let decoded = await Self.fetchEntry(for: source, forceRawDemosaic: forceRawDemosaic, maxPixels: 4096)
        if Task.isCancelled { return }

        if let decoded {
            applyState(
                image: decoded.nsImage,
                loadedCGImage: Self.cachedCGImage(for: source, forceRawDemosaic: forceRawDemosaic) ?? decoded.cgImage,
                previewImage: previewImage,
                previewCGImage: previewCGImage,
                ultraCGImage: nil,
                loadedURL: url,
                loadedRawDemosaic: forceRawDemosaic,
                loadError: nil
            )
        } else if image == nil && previewImage == nil && previewCGImage == nil {
            applyState(
                image: image,
                loadedCGImage: loadedCGImage,
                previewImage: previewImage,
                previewCGImage: previewCGImage,
                ultraCGImage: ultraCGImage,
                loadedURL: loadedURL,
                loadedRawDemosaic: loadedRawDemosaic,
                loadError: "Failed to load image"
            )
        }
    }

    /// When zoomed past 1.75×, upgrades the current photo in-place to full native
    /// sensor resolution (up to 8192 px) so inspecting eye focus / fine detail is 1:1 sharp.
    func upgradeToFullSensorIfNeeded(url: URL?, forceRawDemosaic: Bool) async {
        guard let url,
              let source = await ThumbnailService.shared.source(for: url),
              !Task.isCancelled else { return }
        let ultraKey = Self.cacheKey(for: source, forceRawDemosaic: forceRawDemosaic, size: Self.ultraCacheSize) as NSString
        if let existing = Self.cacheWrapper.cache.object(forKey: ultraKey) {
            if self.ultraCGImage !== existing.cgImage {
                objectWillChange.send()
                self.ultraCGImage = existing.cgImage
            }
            return
        }
        let upgraded = await Self.fetchEntry(for: source, forceRawDemosaic: forceRawDemosaic, maxPixels: 8192)
        guard !Task.isCancelled else { return }
        if let upgraded, self.ultraCGImage !== upgraded.cgImage {
            objectWillChange.send()
            self.ultraCGImage = upgraded.cgImage
        }
    }
}
