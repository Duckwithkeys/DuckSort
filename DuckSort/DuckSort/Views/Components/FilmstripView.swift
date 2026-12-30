//
//  FilmstripView.swift
//  DuckSort
//
//  O(1) recycled AppKit CALayer horizontal filmstrip.
//  Fixed 80 pt cell stride means even a 50,000-photo shoot keeps at most
//  ~30 live recycled cells on screen with zero SwiftUI ForEach diffing or
//  ScrollViewReader layout walks on arrow-key scrubbing.
//

import AppKit
import QuartzCore
import SwiftUI

struct FilmstripView: View {
    @ObservedObject var viewModel: PhotoLibraryViewModel
    @ObservedObject private var preferences = UserPreferences.shared

    var body: some View {
        let sets = viewModel.filteredPhotoSets
        let total = sets.count

        HStack(spacing: 0) {
            FilmstripScrollRepresentable(
                sets: sets,
                setsRevision: viewModel.filteredSetsRevision,
                focusedIndex: viewModel.focusedPhotoIndex,
                accentColor: NSColor(preferences.customAccent.color),
                onSelect: { id in
                    viewModel.focusPhoto(id: id)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if total > 0 {
                Text("\(viewModel.focusedPhotoIndex + 1) / \(total)")
                    .font(Theme.Font.monoCaption)
                    .foregroundStyle(Theme.Color.textInverse)
                    .padding(.horizontal, Theme.Space.s8)
                    .padding(.vertical, Theme.Space.s4)
                    .background(Theme.Color.overlayDim, in: Capsule())
                    .padding(.trailing, Theme.Space.s12)
                    .padding(.leading, Theme.Space.s16)
            }
        }
        .frame(height: Theme.Space.s64)
        .background(.regularMaterial)
    }
}

// MARK: - O(1) Recycled CALayer Filmstrip Bridge

private struct FilmstripScrollRepresentable: NSViewRepresentable {
    let sets: [PhotoSet]
    let setsRevision: UInt64
    let focusedIndex: Int
    let accentColor: NSColor
    let onSelect: (UUID) -> Void

    func makeNSView(context: Context) -> FilmstripScrollHost {
        let host = FilmstripScrollHost()
        host.update(
            sets: sets,
            setsRevision: setsRevision,
            focusedIndex: focusedIndex,
            accentColor: accentColor,
            onSelect: onSelect
        )
        return host
    }

    func updateNSView(_ nsView: FilmstripScrollHost, context: Context) {
        nsView.update(
            sets: sets,
            setsRevision: setsRevision,
            focusedIndex: focusedIndex,
            accentColor: accentColor,
            onSelect: onSelect
        )
    }

    static func dismantleNSView(_ nsView: FilmstripScrollHost, coordinator: ()) {
        nsView.teardown()
    }
}

// MARK: - Pre-rendered Badge Bitmaps (created once, zero per-cell allocation)

@MainActor
private enum FilmstripBadgeImages {
    static let star: CGImage? = renderCircleBadge(symbol: "star.fill", bg: NSColor.systemYellow, size: 14, symbolSize: 9)
    static let pickFlag: CGImage? = renderCircleBadge(symbol: "flag.fill", bg: NSColor.systemRed, size: 14, symbolSize: 9)
    static let rejectFlag: CGImage? = renderCircleBadge(symbol: "flag.slash.fill", bg: NSColor.systemOrange, size: 14, symbolSize: 9)
    static let edited: CGImage? = renderCircleBadge(symbol: "wand.and.stars", bg: NSColor.systemOrange, size: 16, symbolSize: 9)
    static let selected: CGImage? = renderCircleBadge(symbol: "checkmark", bg: NSColor.systemGreen, size: 16, symbolSize: 9)

    private static func renderCircleBadge(symbol: String, bg: NSColor, size: CGFloat, symbolSize: CGFloat) -> CGImage? {
        let scale: CGFloat = 2.0
        let px = Int(size * scale)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px,
            pixelsHigh: px,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        rep.size = NSSize(width: size, height: size)

        NSGraphicsContext.saveGraphicsState()
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            return nil
        }
        NSGraphicsContext.current = ctx
        let rect = NSRect(x: 0, y: 0, width: size, height: size)
        bg.setFill()
        NSBezierPath(ovalIn: rect).fill()

        let cfg = NSImage.SymbolConfiguration(pointSize: symbolSize, weight: .bold)
        if let sym = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg) {
            let tinted = NSImage(size: sym.size, flipped: false) { r in
                sym.draw(in: r)
                NSColor.white.set()
                r.fill(using: .sourceAtop)
                return true
            }
            let symRect = NSRect(
                x: (size - sym.size.width) * 0.5,
                y: (size - sym.size.height) * 0.5,
                width: sym.size.width,
                height: sym.size.height
            )
            tinted.draw(in: symRect)
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }
}

// MARK: - Recycled Filmstrip Cell View

private final class FilmstripCellView: NSView {
    override var isFlipped: Bool { true }

    private let imageLayer = CALayer()
    private let borderLayer = CALayer()
    private let starLayer = CALayer()
    private let flagLayer = CALayer()
    private let editLayer = CALayer()
    private let selectedLayer = CALayer()

    private var boundPhotoSet: PhotoSet?
    private var boundURL: URL?
    private var loadTask: Task<Void, Never>?
    private var isFocusedCell: Bool = false
    private var isHoveredCell: Bool = false
    private var accentColor: NSColor = .controlAccentColor
    private var trackingAreaRef: NSTrackingArea?

    var onClick: ((UUID) -> Void)?

    private static let cellSize = CGSize(width: 72, height: 48)
    private static let bucketedSize = ThumbnailService.bucketSize(for: cellSize)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        guard let root = self.layer else { return }
        root.masksToBounds = false

        imageLayer.frame = CGRect(origin: .zero, size: Self.cellSize)
        imageLayer.cornerRadius = Theme.Radius.s
        imageLayer.masksToBounds = true
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.minificationFilter = .trilinear
        imageLayer.magnificationFilter = .linear
        imageLayer.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.18).cgColor
        root.addSublayer(imageLayer)

        borderLayer.frame = CGRect(origin: .zero, size: Self.cellSize)
        borderLayer.cornerRadius = Theme.Radius.s
        borderLayer.masksToBounds = true
        borderLayer.backgroundColor = NSColor.clear.cgColor
        root.addSublayer(borderLayer)

        for badge in [starLayer, flagLayer, editLayer, selectedLayer] {
            badge.contentsGravity = .resizeAspect
            badge.contentsScale = 2.0
            badge.isHidden = true
            root.addSublayer(badge)
        }
        starLayer.contents = FilmstripBadgeImages.star
        editLayer.contents = FilmstripBadgeImages.edited
        selectedLayer.contents = FilmstripBadgeImages.selected
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHoveredCell = true
        updateBorder()
    }

    override func mouseExited(with event: NSEvent) {
        isHoveredCell = false
        updateBorder()
    }

    override func mouseDown(with event: NSEvent) {
        if let id = boundPhotoSet?.id {
            onClick?(id)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let photoSet = boundPhotoSet else { return nil }
        let menu = NSMenu()
        let openItem = NSMenuItem(
            title: "Open in DuckDevelop",
            action: #selector(handleOpenInDuckDevelop),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)
        menu.addItem(.separator())
        let revealItem = NSMenuItem(
            title: "Reveal in Finder",
            action: #selector(handleRevealInFinder),
            keyEquivalent: ""
        )
        revealItem.target = self
        revealItem.isEnabled = (photoSet.preferredPreviewURL != nil || !photoSet.allFiles.isEmpty)
        menu.addItem(revealItem)
        return menu
    }

    @objc private func handleOpenInDuckDevelop() {
        guard let photoSet = boundPhotoSet else { return }
        DuckDevelopLauncher.open(photoSet: photoSet)
    }

    @objc private func handleRevealInFinder() {
        guard let photoSet = boundPhotoSet else { return }
        DuckDevelopLauncher.revealInFinder(photoSet)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        loadTask = nil
        boundPhotoSet = nil
        boundURL = nil
        isFocusedCell = false
        isHoveredCell = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = nil
        borderLayer.borderWidth = 0
        borderLayer.borderColor = NSColor.clear.cgColor
        starLayer.isHidden = true
        flagLayer.isHidden = true
        editLayer.isHidden = true
        selectedLayer.isHidden = true
        CATransaction.commit()
    }

    func setFocused(_ focused: Bool, accentColor: NSColor) {
        self.isFocusedCell = focused
        self.accentColor = accentColor
        updateBorder()
    }

    func bind(photoSet: PhotoSet, isFocused: Bool, accentColor: NSColor) {
        let newURL = photoSet.preferredPreviewURL
        let urlChanged = (boundURL != newURL)
        self.boundPhotoSet = photoSet
        self.isFocusedCell = isFocused
        self.accentColor = accentColor

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateBorderLocked()
        updateBadgesLocked(for: photoSet)
        if urlChanged {
            boundURL = newURL
            loadTask?.cancel()
            loadTask = nil
            if let url = newURL, let peek = Self.peekCGImage(for: url) {
                imageLayer.contents = peek
            } else {
                imageLayer.contents = nil
            }
        }
        CATransaction.commit()

        if urlChanged, let url = newURL {
            // If we already have the exact bucketed thumbnail in RAM, no async task needed!
            if ThumbnailCache.global.peekImage(for: url, size: Self.bucketedSize) != nil {
                return
            }
            startLoad(for: url)
        }
    }

    private static func peekCGImage(for url: URL) -> CGImage? {
        if let hit = ThumbnailCache.global.peekImage(for: url, size: bucketedSize),
           let cg = hit.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return cg
        }
        if let any = ThumbnailCache.global.peekAnyCachedImage(for: url),
           let cg = any.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return cg
        }
        return LargeImageLoader.peekPreviewCGImage(for: url)
    }

    private func startLoad(for url: URL) {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        loadTask = Task { @MainActor [weak self] in
            guard let source = await ThumbnailService.shared.source(for: url),
                  !Task.isCancelled,
                  let self, self.boundURL == url else { return }

            if let hit = ThumbnailCache.global.image(for: source, size: Self.bucketedSize),
               let cg = hit.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                self.setContents(cg)
                return
            }

            if self.imageLayer.contents == nil {
                if let fallback = ThumbnailCache.global.anyCachedImage(for: source),
                   let cg = fallback.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    self.setContents(cg)
                } else if let fast = await ThumbnailService.shared.embeddedPreview(for: source, maxPixels: 320),
                          !Task.isCancelled,
                          self.boundURL == url,
                          let cg = fast.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    self.setContents(cg)
                }
            }

            // Pause Stage-2 Retina upgrades & disk writes while scrolling or arrow-scrubbing.
            if self.imageLayer.contents != nil && ScrollStateObserver.shared.isScrolling {
                for await isScrolling in ScrollStateObserver.shared.$isScrolling.values {
                    if !isScrolling { break }
                    if Task.isCancelled { return }
                }
            }

            guard !Task.isCancelled, self.boundURL == url else { return }
            if let full = await ThumbnailService.shared.thumbnail(for: source, size: Self.bucketedSize, scale: scale),
               !Task.isCancelled,
               self.boundURL == url,
               let cg = full.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                self.setContents(cg)
            }
        }
    }

    private func setContents(_ cgImage: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = cgImage
        CATransaction.commit()
    }

    private func updateBorder() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateBorderLocked()
        CATransaction.commit()
    }

    private func updateBorderLocked() {
        if isFocusedCell {
            borderLayer.borderWidth = Theme.Stroke.heavy
            borderLayer.borderColor = accentColor.cgColor
        } else if isHoveredCell {
            borderLayer.borderWidth = Theme.Stroke.hairline
            borderLayer.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        } else {
            borderLayer.borderWidth = 0
            borderLayer.borderColor = NSColor.clear.cgColor
        }
    }

    private func updateBadgesLocked(for photoSet: PhotoSet) {
        var topX: CGFloat = 3
        if let rating = photoSet.rating, rating > 0 {
            starLayer.isHidden = false
            starLayer.frame = CGRect(x: topX, y: 3, width: 14, height: 14)
            topX += 17
        } else {
            starLayer.isHidden = true
        }

        if let pick = photoSet.pick, pick == 1 || pick == -1 {
            flagLayer.isHidden = false
            flagLayer.contents = (pick == 1) ? FilmstripBadgeImages.pickFlag : FilmstripBadgeImages.rejectFlag
            flagLayer.frame = CGRect(x: topX, y: 3, width: 14, height: 14)
        } else {
            flagLayer.isHidden = true
        }

        var bottomRightX: CGFloat = Self.cellSize.width - 2
        if photoSet.isSelected {
            bottomRightX -= 16
            selectedLayer.isHidden = false
            selectedLayer.frame = CGRect(x: bottomRightX, y: Self.cellSize.height - 18, width: 16, height: 16)
            bottomRightX -= 3
        } else {
            selectedLayer.isHidden = true
        }

        if photoSet.hasEdit {
            bottomRightX -= 16
            editLayer.isHidden = false
            editLayer.frame = CGRect(x: bottomRightX, y: Self.cellSize.height - 18, width: 16, height: 16)
        } else {
            editLayer.isHidden = true
        }
    }
}

// MARK: - Flipped Document View

private final class FlippedFilmstripDocumentView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - O(1) Recycled Filmstrip Scroll Host

@MainActor
private final class FilmstripScrollHost: NSView {
    private static let cellWidth: CGFloat = 72
    private static let cellHeight: CGFloat = 48
    private static let cellSpacing: CGFloat = 8
    private static let strideX: CGFloat = cellWidth + cellSpacing // 80 pt
    private static let horizontalPadding: CGFloat = 14
    private static let verticalPadding: CGFloat = 8

    private let scrollView = NSScrollView()
    private let documentView = FlippedFilmstripDocumentView()

    private var sets: [PhotoSet] = []
    private var lastSetsRevision: UInt64 = .max
    private var lastCount: Int = -1
    private var focusedIndex: Int = -1
    private var lastSyncedFocusedIndex: Int = -1
    private var accentColor: NSColor = .controlAccentColor
    private var onSelect: ((UUID) -> Void)?

    private var activeCells: [Int: FilmstripCellView] = [:]
    private var reusePool: [FilmstripCellView] = []
    private var prefetchTask: Task<Void, Never>?
    nonisolated(unsafe) private var boundsObserver: NSObjectProtocol?
    private var isProgrammaticScroll: Bool = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.borderType = .noBorder
        scrollView.horizontalScrollElasticity = .allowed
        scrollView.verticalScrollElasticity = .none
        scrollView.documentView = documentView
        scrollView.contentView.postsBoundsChangedNotifications = true
        addSubview(scrollView)

        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !self.isProgrammaticScroll {
                    ScrollStateObserver.shared.notifyScrollActivity()
                }
                self.layoutVisibleCells(forceRebind: false)
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let observer = boundsObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func teardown() {
        prefetchTask?.cancel()
        prefetchTask = nil
        if let observer = boundsObserver {
            NotificationCenter.default.removeObserver(observer)
            boundsObserver = nil
        }
        for cell in activeCells.values {
            cell.prepareForReuse()
            cell.removeFromSuperview()
        }
        activeCells.removeAll()
        reusePool.removeAll()
    }

    override func layout() {
        super.layout()
        let sizeChanged = scrollView.frame.size != bounds.size
        scrollView.frame = bounds
        if sizeChanged {
            updateDocumentFrame()
            if focusedIndex >= 0 && focusedIndex < sets.count {
                centerCell(at: focusedIndex)
            }
            layoutVisibleCells(forceRebind: false)
        }
    }

    func update(
        sets: [PhotoSet],
        setsRevision: UInt64,
        focusedIndex: Int,
        accentColor: NSColor,
        onSelect: @escaping (UUID) -> Void
    ) {
        self.sets = sets
        self.accentColor = accentColor
        self.onSelect = onSelect

        let setsChanged = (setsRevision != lastSetsRevision || sets.count != lastCount)
        let focusChanged = (focusedIndex != self.focusedIndex)
        let oldFocused = self.focusedIndex
        self.focusedIndex = focusedIndex

        if setsChanged {
            lastSetsRevision = setsRevision
            lastCount = sets.count
            updateDocumentFrame()
        }

        if focusChanged || setsChanged {
            if let oldCell = activeCells[oldFocused] {
                oldCell.setFocused(false, accentColor: accentColor)
            }
            if let newCell = activeCells[focusedIndex] {
                newCell.setFocused(true, accentColor: accentColor)
            }
            if focusedIndex != lastSyncedFocusedIndex && focusedIndex >= 0 && focusedIndex < sets.count {
                lastSyncedFocusedIndex = focusedIndex
                centerCell(at: focusedIndex)
            }
            layoutVisibleCells(forceRebind: setsChanged)
            schedulePrefetchNeighbors(around: focusedIndex)
        }
    }

    private func updateDocumentFrame() {
        let count = sets.count
        let contentW: CGFloat = count == 0
            ? 0
            : Self.horizontalPadding * 2 + CGFloat(count) * Self.strideX - Self.cellSpacing
        let targetW = max(bounds.width, contentW)
        let targetH = max(bounds.height, Self.cellHeight + Self.verticalPadding * 2)
        if abs(documentView.frame.width - targetW) > 0.5 || abs(documentView.frame.height - targetH) > 0.5 {
            documentView.frame = CGRect(x: 0, y: 0, width: targetW, height: targetH)
        }
    }

    private func centerCell(at index: Int) {
        let viewportW = scrollView.contentView.bounds.width
        guard viewportW > 0 else { return }
        let cellCenterX = Self.horizontalPadding + CGFloat(index) * Self.strideX + Self.cellWidth * 0.5
        let maxX = max(0, documentView.frame.width - viewportW)
        let targetX = max(0, min(maxX, cellCenterX - viewportW * 0.5))
        let currentX = scrollView.contentView.bounds.origin.x
        if abs(currentX - targetX) > 0.5 {
            isProgrammaticScroll = true
            scrollView.contentView.scroll(to: NSPoint(x: targetX, y: 0))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            isProgrammaticScroll = false
        }
    }

    private func layoutVisibleCells(forceRebind: Bool) {
        let count = sets.count
        guard count > 0 else {
            for (_, cell) in activeCells {
                cell.prepareForReuse()
                cell.removeFromSuperview()
                reusePool.append(cell)
            }
            activeCells.removeAll()
            return
        }

        let visibleRect = scrollView.contentView.bounds
        let viewportW = max(visibleRect.width, bounds.width, 400)
        let buffer = 3
        let rawMin = Int(floor((visibleRect.minX - Self.horizontalPadding) / Self.strideX)) - buffer
        let rawMax = Int(ceil((visibleRect.minX + viewportW - Self.horizontalPadding) / Self.strideX)) + buffer
        let minIdx = max(0, rawMin)
        let maxIdx = min(count - 1, rawMax)

        // Recycle any cells that moved outside the visible range.
        var toRecycle: [Int] = []
        for idx in activeCells.keys where idx < minIdx || idx > maxIdx {
            toRecycle.append(idx)
        }
        for idx in toRecycle {
            if let cell = activeCells.removeValue(forKey: idx) {
                cell.prepareForReuse()
                cell.removeFromSuperview()
                reusePool.append(cell)
            }
        }

        guard minIdx <= maxIdx else { return }
        let yOffset = max(0, (documentView.frame.height - Self.cellHeight) * 0.5)

        for idx in minIdx...maxIdx {
            let photoSet = sets[idx]
            let isFocused = (idx == focusedIndex)
            let frame = CGRect(
                x: Self.horizontalPadding + CGFloat(idx) * Self.strideX,
                y: yOffset,
                width: Self.cellWidth,
                height: Self.cellHeight
            )
            if let existing = activeCells[idx] {
                if existing.frame != frame {
                    existing.frame = frame
                }
                if forceRebind {
                    existing.bind(photoSet: photoSet, isFocused: isFocused, accentColor: accentColor)
                }
            } else {
                let cell = reusePool.popLast() ?? FilmstripCellView(frame: frame)
                cell.frame = frame
                cell.onClick = { [weak self] id in
                    self?.onSelect?(id)
                }
                cell.bind(photoSet: photoSet, isFocused: isFocused, accentColor: accentColor)
                documentView.addSubview(cell)
                activeCells[idx] = cell
            }
        }
    }

    private func schedulePrefetchNeighbors(around index: Int) {
        prefetchTask?.cancel()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        prefetchTask = Task { @MainActor [weak self] in
            // Wait until scrubbing settles before fetching Stage-2 Retina filmstrip thumbnails.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, !self.sets.isEmpty else { return }
            let clamped = max(0, min(index, self.sets.count - 1))
            let windowSize = 14
            let start = max(0, clamped - windowSize)
            let end = min(self.sets.count - 1, clamped + windowSize)
            guard start <= end else { return }
            let bucketed = ThumbnailService.bucketSize(for: CGSize(width: Self.cellWidth, height: Self.cellHeight))
            var urls: [URL] = []
            urls.reserveCapacity(end - start + 1)
            for i in start...end {
                guard let url = self.sets[i].preferredPreviewURL else { continue }
                if ThumbnailCache.global.peekImage(for: url, size: bucketed) != nil { continue }
                urls.append(url)
            }
            guard !urls.isEmpty, !Task.isCancelled else { return }
            let worker = ThumbnailService.prefetch(urls: urls, size: bucketed, scale: scale)
            await withTaskCancellationHandler {
                _ = await worker.value
            } onCancel: {
                worker.cancel()
            }
        }
    }
}
