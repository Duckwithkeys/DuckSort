//
//  PhotoGridView.swift
//  DuckSort
//
//  Grid of photo sets with selection, focus, shift-click range select,
//  and drag-to-select (marquee) when starting from empty space.
//

import SwiftUI
import AppKit

struct PhotoGridView: View {
    @ObservedObject var viewModel: PhotoLibraryViewModel
    @ObservedObject private var preferences = UserPreferences.shared

    @AppStorage("gridThumbnailWidth") private var itemWidth: Double = 180
    private static let gridSpacing: CGFloat = Theme.Space.s14
    private static let horizontalPadding: CGFloat = Theme.Space.s20
    private static let topPadding: CGFloat = Theme.Space.s16

    // Non-@State scroll state holder so scrolling causes ZERO SwiftUI body re-evaluations.
    private final class ScrollOffsetBox {
        var y: CGFloat = 0
        var viewportHeight: CGFloat = 800
        var lastPrefetchRow: Int = -1
        var prefetchTask: Task<Void, Never>?
        var retinaPrefetchTask: Task<Void, Never>?
    }
    private struct ScrollGeo: Equatable {
        let offsetY: CGFloat
        let viewportHeight: CGFloat
    }
    @State private var scrollOffsetBox = ScrollOffsetBox()
    @State private var marqueeStart: CGPoint? = nil
    @State private var marqueeCurrent: CGPoint? = nil
    @State private var gridContainerWidth: CGFloat = 800

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: CGFloat(itemWidth)), spacing: Self.gridSpacing)]
    }

    private static func columnCount(forWidth width: CGFloat, itemWidth: CGFloat) -> Int {
        guard width.isFinite else { return 1 }
        let available = width - horizontalPadding * 2
        guard available > 0 && available.isFinite else { return 1 }
        let divisor = itemWidth + gridSpacing
        guard divisor > 0 else { return 1 }
        let val = (available + gridSpacing) / divisor
        guard val.isFinite else { return 1 }
        return max(1, Int(floor(val)))
    }

    /// Pure-math cell rect in the visible viewport coordinate space ("PhotoGrid"),
    /// eliminating per-cell GeometryReaders and PreferenceKey updates on every scroll frame.
    private func cellRect(at index: Int, cols: Int) -> CGRect {
        let available = max(1, gridContainerWidth - Self.horizontalPadding * 2)
        let cellW = (available - Self.gridSpacing * CGFloat(max(0, cols - 1))) / CGFloat(max(1, cols))
        // Cell height: 1:1 thumbnail + metadata bar (~38pt) + 8pt vertical padding.
        let cellH = cellW + 46
        let col = index % cols
        let row = index / cols
        let x = Self.horizontalPadding + CGFloat(col) * (cellW + Self.gridSpacing)
        let y = Self.topPadding + CGFloat(row) * (cellH + Self.gridSpacing) - scrollOffsetBox.y
        return CGRect(x: x, y: y, width: cellW, height: cellH)
    }

    private func isPointInAnyCell(_ point: CGPoint) -> Bool {
        let cols = Self.columnCount(forWidth: gridContainerWidth, itemWidth: CGFloat(itemWidth))
        let count = viewModel.filteredPhotoSets.count
        guard count > 0 else { return false }
        let available = max(1, gridContainerWidth - Self.horizontalPadding * 2)
        let cellW = (available - Self.gridSpacing * CGFloat(max(0, cols - 1))) / CGFloat(max(1, cols))
        let cellH = cellW + 46
        let contentY = point.y + scrollOffsetBox.y - Self.topPadding
        let contentX = point.x - Self.horizontalPadding
        guard contentY >= 0, contentX >= 0 else { return false }
        let row = Int(floor(contentY / (cellH + Self.gridSpacing)))
        let col = Int(floor(contentX / (cellW + Self.gridSpacing)))
        guard col >= 0, col < cols, row >= 0 else { return false }
        let idx = row * cols + col
        guard idx >= 0, idx < count else { return false }
        return cellRect(at: idx, cols: cols).contains(point)
    }

    private func photoIDsIntersecting(_ rect: CGRect) -> [PhotoSet.ID] {
        let sets = viewModel.filteredPhotoSets
        guard !sets.isEmpty else { return [] }
        let cols = Self.columnCount(forWidth: gridContainerWidth, itemWidth: CGFloat(itemWidth))
        let available = max(1, gridContainerWidth - Self.horizontalPadding * 2)
        let cellW = (available - Self.gridSpacing * CGFloat(max(0, cols - 1))) / CGFloat(max(1, cols))
        let cellH = cellW + 46
        let strideY = cellH + Self.gridSpacing

        let minRow = max(0, Int(floor((rect.minY + scrollOffsetBox.y - Self.topPadding) / strideY)))
        let maxRow = min((sets.count - 1) / cols, max(0, Int(floor((rect.maxY + scrollOffsetBox.y - Self.topPadding) / strideY))))
        guard minRow <= maxRow else { return [] }

        var hitIDs: [PhotoSet.ID] = []
        for row in minRow...maxRow {
            let startIdx = row * cols
            let endIdx = min(sets.count - 1, startIdx + cols - 1)
            for idx in startIdx...endIdx {
                if cellRect(at: idx, cols: cols).intersects(rect) {
                    hitIDs.append(sets[idx].id)
                }
            }
        }
        return hitIDs
    }

    var body: some View {
        ScrollViewReader { scrollProxy in
            ZStack(alignment: .topLeading) {
                // Layer 1: Empty-space hit area for marquee drag. Cells (above)
                // will absorb clicks first, so this gesture only ever fires
                // when the drag begins on a point not covered by any cell.
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 4, coordinateSpace: .named("PhotoGrid"))
                            .onChanged { value in
                                if marqueeStart == nil {
                                    if !isPointInAnyCell(value.startLocation) {
                                        marqueeStart = value.startLocation
                                    } else {
                                        return
                                    }
                                }
                                marqueeCurrent = value.location
                            }
                            .onEnded { value in
                                guard let start = marqueeStart else { return }
                                let end = marqueeCurrent ?? value.location
                                let rect = CGRect(
                                    x: min(start.x, end.x),
                                    y: min(start.y, end.y),
                                    width: abs(end.x - start.x),
                                    height: abs(end.y - start.y)
                                )
                                let hitIDs = photoIDsIntersecting(rect)
                                if !hitIDs.isEmpty {
                                    viewModel.replaceSelection(with: hitIDs)
                                    viewModel.selectionAnchorID = hitIDs.last
                                }
                                marqueeStart = nil
                                marqueeCurrent = nil
                            }
                    )

                // Layer 2: Edge-to-edge virtualized photo grid.
                // Wrapped in EquatableView so high-frequency ViewModel publishes
                // (exifLoadProgress, statusMessage, cullingToast, photoMetadata,
                // inspector state) skip LazyVGrid / ForEach diffing in O(1).
                let sets = viewModel.filteredPhotoSets
                let viewerOpen = viewModel.isLargeImageViewerOpen
                let focusedID = (!viewerOpen && viewModel.focusedPhotoIndex >= 0 && viewModel.focusedPhotoIndex < sets.count)
                    ? sets[viewModel.focusedPhotoIndex].id
                    : nil
                ScrollView {
                    EquatableView(content: PhotoGridContent(
                        sets: sets,
                        setsRevision: viewerOpen ? 0 : viewModel.filteredSetsRevision,
                        focusedID: focusedID,
                        itemWidth: itemWidth,
                        isScanning: viewModel.isScanning,
                        tagRevision: viewerOpen ? 0 : viewModel.tagRevision,
                        gridSpacing: Self.gridSpacing,
                        horizontalPadding: Self.horizontalPadding,
                        topPadding: Self.topPadding,
                        assignedTags: { viewModel.assignedTags(for: $0) },
                        handleClick: { photoID, click in
                            viewModel.focusAndSelectFromGrid(photoID: photoID, click: click)
                        },
                        openInViewer: { photoID in
                            viewModel.focusAndOpenInViewer(photoID: photoID)
                        }
                    ))
                }
                .onScrollGeometryChange(for: ScrollGeo.self) { geo in
                    ScrollGeo(offsetY: geo.contentOffset.y, viewportHeight: geo.containerSize.height)
                } action: { oldGeo, newGeo in
                    guard !viewModel.isLargeImageViewerOpen else { return }
                    let delta = abs(newGeo.offsetY - oldGeo.offsetY)
                    if delta > 0.5 {
                        ScrollStateObserver.shared.notifyScrollActivity()
                    }
                    let scrollingDown = newGeo.offsetY >= oldGeo.offsetY
                    scrollOffsetBox.y = newGeo.offsetY
                    scrollOffsetBox.viewportHeight = max(200, newGeo.viewportHeight)
                    scheduleScrollPrefetch(scrollingDown: scrollingDown)
                }
                .onAppear {
                    scheduleScrollPrefetch(scrollingDown: true, force: true)
                }
                .onDisappear {
                    scrollOffsetBox.prefetchTask?.cancel()
                    scrollOffsetBox.retinaPrefetchTask?.cancel()
                }
                .onChange(of: viewModel.filteredPhotoSets.count) { _, _ in
                    scrollOffsetBox.lastPrefetchRow = -1
                    scheduleScrollPrefetch(scrollingDown: true, force: true)
                }
                .onChange(of: itemWidth) { _, _ in
                    scrollOffsetBox.lastPrefetchRow = -1
                    scheduleScrollPrefetch(scrollingDown: true, force: true)
                }
                .coordinateSpace(name: "PhotoGrid")
                .background(GeometryReader { geometry in
                    Color.clear.onAppear {
                        gridContainerWidth = geometry.size.width
                        viewModel.gridColumnCount = Self.columnCount(forWidth: geometry.size.width, itemWidth: CGFloat(itemWidth))
                    }
                    .onChange(of: geometry.size.width) { _, newWidth in
                        gridContainerWidth = newWidth
                        viewModel.gridColumnCount = Self.columnCount(forWidth: newWidth, itemWidth: CGFloat(itemWidth))
                    }
                    .onChange(of: itemWidth) { _, newItemWidth in
                        viewModel.gridColumnCount = Self.columnCount(forWidth: gridContainerWidth, itemWidth: CGFloat(newItemWidth))
                    }
                })
                .onChange(of: viewModel.focusedPhotoIndex) { _, newIndex in
                    guard !viewModel.isLargeImageViewerOpen else { return }
                    if newIndex >= 0 && newIndex < viewModel.filteredPhotoSets.count {
                        let targetID = viewModel.filteredPhotoSets[newIndex].id
                        scrollProxy.scrollTo(targetID)
                    }
                }
                .onChange(of: viewModel.isLargeImageViewerOpen) { _, isOpen in
                    if !isOpen {
                        let idx = viewModel.focusedPhotoIndex
                        if idx >= 0 && idx < viewModel.filteredPhotoSets.count {
                            scrollProxy.scrollTo(viewModel.filteredPhotoSets[idx].id)
                        }
                    } else {
                        scrollOffsetBox.prefetchTask?.cancel()
                        scrollOffsetBox.retinaPrefetchTask?.cancel()
                    }
                }

                // Layer 3: Marquee rectangle overlay (visual only).
                if let start = marqueeStart, let current = marqueeCurrent {
                    let rect = CGRect(
                        x: min(start.x, current.x),
                        y: min(start.y, current.y),
                        width: abs(current.x - start.x),
                        height: abs(current.y - start.y)
                    )
                    Rectangle()
                        .stroke(Theme.Color.accent, lineWidth: 1)
                        .background(Rectangle().fill(Theme.Color.accent.opacity(0.12)))
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                        .allowsHitTesting(false)
                }
            }
        }
        .overlay(alignment: .top) {
            if viewModel.isScanning {
                ProgressView("Scanning subfolders...")
                    .padding(Theme.Space.s12)
                    .background(Theme.Color.cellBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.l))
                    .padding(.top, Theme.Space.s12)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            GridFloatingStatusPill(viewModel: viewModel)
                .padding(.trailing, Theme.Space.s16)
                .padding(.bottom, Theme.Space.s12)
        }
        .id(preferences.highContrastEnabled)
    }

    /// Proactively decodes the next 8 rows ahead of the viewport in the active
    /// scroll direction so incoming cells hit `ThumbnailCache.global` synchronously
    /// on frame 0 with zero placeholder flash.
    private func scheduleScrollPrefetch(scrollingDown: Bool, force: Bool = false) {
        let sets = viewModel.filteredPhotoSets
        guard !sets.isEmpty else { return }

        let cols = Self.columnCount(forWidth: gridContainerWidth, itemWidth: CGFloat(itemWidth))
        let available = max(1, gridContainerWidth - Self.horizontalPadding * 2)
        let cellW = (available - Self.gridSpacing * CGFloat(max(0, cols - 1))) / CGFloat(max(1, cols))
        let cellH = cellW + 46
        let strideY = max(1, cellH + Self.gridSpacing)

        let totalRows = (sets.count + cols - 1) / cols
        let firstVisibleRow = max(0, min(totalRows - 1, Int(floor((scrollOffsetBox.y - Self.topPadding) / strideY))))
        let visibleRowCount = max(1, Int(ceil(scrollOffsetBox.viewportHeight / strideY)) + 1)
        let lastVisibleRow = min(totalRows - 1, firstVisibleRow + visibleRowCount)

        if !force && firstVisibleRow == scrollOffsetBox.lastPrefetchRow {
            return
        }
        scrollOffsetBox.lastPrefetchRow = firstVisibleRow

        let startRow: Int
        let endRow: Int
        if scrollingDown {
            startRow = firstVisibleRow
            endRow = min(totalRows - 1, lastVisibleRow + 12)
        } else {
            startRow = max(0, firstVisibleRow - 12)
            endRow = lastVisibleRow
        }
        guard startRow <= endRow else { return }

        let startIndex = startRow * cols
        let endIndex = min(sets.count - 1, (endRow + 1) * cols - 1)
        guard startIndex <= endIndex else { return }

        let bucket = ThumbnailService.bucketSize(for: CGSize(width: itemWidth, height: itemWidth))
        let previewSize = CGSize(width: 160, height: 160)

        // Order URLs closest to the viewport first so immediate rows finish before deeper lookahead.
        let indices: [Int] = scrollingDown
            ? Array(startIndex...endIndex)
            : Array((startIndex...endIndex).reversed())

        var previewURLs: [URL] = []
        previewURLs.reserveCapacity(indices.count)
        for idx in indices {
            if let url = sets[idx].preferredPreviewURL,
               ThumbnailCache.global.peekImage(for: url, size: bucket) == nil,
               ThumbnailCache.global.peekImage(for: url, size: previewSize) == nil {
                previewURLs.append(url)
            }
        }

        // Prefetch ultra-fast Stage 1 embedded EXIF/header previews (~0.3–1 ms each)
        // on the dedicated fast lane so scrolling never blocks on full 26 MP decodes.
        scrollOffsetBox.prefetchTask?.cancel()
        if !previewURLs.isEmpty {
            scrollOffsetBox.prefetchTask = ThumbnailService.prefetchPreviews(urls: previewURLs)
        }

        // Once scrolling settles, warm Stage 2 crisp Retina thumbnails for the visible
        // rows plus 2 rows ahead so they upgrade immediately without per-cell latency.
        scrollOffsetBox.retinaPrefetchTask?.cancel()
        let retinaStartRow = firstVisibleRow
        let retinaEndRow = min(totalRows - 1, lastVisibleRow + 2)
        guard retinaStartRow <= retinaEndRow else { return }
        let retinaStartIdx = retinaStartRow * cols
        let retinaEndIdx = min(sets.count - 1, (retinaEndRow + 1) * cols - 1)
        guard retinaStartIdx <= retinaEndIdx else { return }
        var retinaURLs: [URL] = []
        retinaURLs.reserveCapacity(retinaEndIdx - retinaStartIdx + 1)
        for idx in retinaStartIdx...retinaEndIdx {
            if let url = sets[idx].preferredPreviewURL,
               ThumbnailCache.global.peekImage(for: url, size: bucket) == nil {
                retinaURLs.append(url)
            }
        }
        guard !retinaURLs.isEmpty else { return }
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        scrollOffsetBox.retinaPrefetchTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            _ = await ThumbnailService.prefetch(urls: retinaURLs, size: bucket, scale: scale).value
        }
    }
}

private struct PhotoGridContent: View, Equatable {
    let sets: [PhotoSet]
    let setsRevision: UInt64
    let focusedID: UUID?
    let itemWidth: Double
    let isScanning: Bool
    let tagRevision: UInt64
    let gridSpacing: CGFloat
    let horizontalPadding: CGFloat
    let topPadding: CGFloat
    let assignedTags: (PhotoSet) -> [CustomTag]
    let handleClick: (UUID, PhotoSetCell.MouseClick) -> Void
    let openInViewer: (UUID) -> Void

    nonisolated static func == (lhs: PhotoGridContent, rhs: PhotoGridContent) -> Bool {
        lhs.setsRevision == rhs.setsRevision &&
        lhs.focusedID == rhs.focusedID &&
        lhs.itemWidth == rhs.itemWidth &&
        lhs.isScanning == rhs.isScanning &&
        lhs.tagRevision == rhs.tagRevision
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: CGFloat(itemWidth)), spacing: gridSpacing)]
    }

    var body: some View {
        if sets.isEmpty && isScanning {
            LazyVGrid(columns: columns, spacing: gridSpacing) {
                ForEach(0..<12, id: \.self) { _ in
                    SkeletonThumbnailView()
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.top, topPadding)
            .padding(.bottom, 52)
        } else {
            let bucket = ThumbnailService.bucketSize(for: CGSize(width: itemWidth, height: itemWidth)).width
            let compact = itemWidth < 155
            LazyVGrid(columns: columns, spacing: gridSpacing) {
                ForEach(sets) { photoSet in
                    EquatableView(content: PhotoSetCell(
                        photoSet: photoSet,
                        tags: assignedTags(photoSet),
                        isFocusedGridItem: photoSet.id == focusedID,
                        thumbnailPointSize: bucket,
                        isCompact: compact,
                        handleClick: { click in handleClick(photoSet.id, click) },
                        openInViewer: { openInViewer(photoSet.id) }
                    ))
                    .id(photoSet.id)
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.top, topPadding)
            .padding(.bottom, 52)
        }
    }
}

private struct GridFloatingStatusPill: View {
    @ObservedObject var viewModel: PhotoLibraryViewModel
    @State private var showStatusToast = false
    @State private var statusFadeTask: Task<Void, Never>?

    var body: some View {
        let hasActiveWork = viewModel.exifLoadProgress != nil || viewModel.isTransferring
        let message = viewModel.statusMessage
        let showMessage = showStatusToast && !message.isEmpty

        Group {
            if hasActiveWork || showMessage {
                HStack(spacing: Theme.Space.s8) {
                    if let progress = viewModel.exifLoadProgress, progress.total > 0 {
                        ProgressView()
                            .controlSize(.mini)
                        Text("EXIF \(progress.completed)/\(progress.total)")
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.Color.textPrimary)
                            .monospacedDigit()
                        if showMessage {
                            Text("•")
                                .font(Theme.Font.caption)
                                .foregroundStyle(Theme.Color.textTertiary)
                        }
                    }
                    if showMessage {
                        Text(message)
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.Color.textSecondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, Theme.Space.s12)
                .padding(.vertical, Theme.Space.s6)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Theme.Color.surfaceDivider, lineWidth: Theme.Stroke.hairline)
                )
                .shadow(color: Theme.Color.overlayScrim, radius: 6, y: 2)
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeInOut(duration: 0.22), value: showStatusToast)
        .animation(.easeInOut(duration: 0.22), value: viewModel.exifLoadProgress != nil)
        .onChange(of: viewModel.statusMessage) { _, newMessage in
            statusFadeTask?.cancel()
            guard !newMessage.isEmpty else {
                showStatusToast = false
                return
            }
            showStatusToast = true
            statusFadeTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled else { return }
                showStatusToast = false
            }
        }
    }
}