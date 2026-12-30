//
//  FilmstripView.swift
//  DuckSort
//

import SwiftUI

struct FilmstripView: View {
    @ObservedObject var viewModel: PhotoLibraryViewModel
    @State private var prefetchTask: Task<Void, Never>? = nil

    private static let thumbSize = CGSize(width: 72, height: 48)

    var body: some View {
        HStack(spacing: 0) {
            ScrollViewReader { scrollProxy in
                let sets = viewModel.filteredPhotoSets
                let focusedID = (viewModel.focusedPhotoIndex >= 0 && viewModel.focusedPhotoIndex < sets.count)
                    ? sets[viewModel.focusedPhotoIndex].id
                    : nil
                ScrollView(.horizontal, showsIndicators: false) {
                    EquatableView(content: FilmstripContent(
                        sets: sets,
                        setsRevision: viewModel.filteredSetsRevision,
                        focusedID: focusedID,
                        onSelect: { id in
                            withAnimation(.spring(response: 0.25, dampingFraction: 1.0)) {
                                viewModel.focusPhoto(id: id)
                            }
                        }
                    ))
                    .padding(.horizontal, Theme.Space.s14)
                    .padding(.vertical, Theme.Space.s8)
                }
                .onChange(of: viewModel.focusedPhotoIndex) { _, newIndex in
                    if newIndex >= 0 && newIndex < viewModel.filteredPhotoSets.count {
                        let targetID = viewModel.filteredPhotoSets[newIndex].id
                        scrollProxy.scrollTo(targetID, anchor: .center)
                    }
                    schedulePrefetchNeighbors(around: newIndex, immediate: false)
                }
                .onAppear {
                    if viewModel.focusedPhotoIndex >= 0 && viewModel.focusedPhotoIndex < viewModel.filteredPhotoSets.count {
                        let targetID = viewModel.filteredPhotoSets[viewModel.focusedPhotoIndex].id
                        scrollProxy.scrollTo(targetID, anchor: .center)
                    }
                    schedulePrefetchNeighbors(around: viewModel.focusedPhotoIndex, immediate: true)
                }
                .onDisappear {
                    prefetchTask?.cancel()
                }
            }

            let total = viewModel.filteredPhotoSets.count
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

    /// Warm the thumbnail cache for photos around the focused index using
    /// zero-syscall `peekImage` checks and cancelling stale prefetch tasks
    /// during rapid X-H2S 40 fps burst arrow-key scrubbing.
    private func schedulePrefetchNeighbors(around index: Int, immediate: Bool) {
        prefetchTask?.cancel()
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        prefetchTask = Task { @MainActor in
            if !immediate {
                try? await Task.sleep(for: .milliseconds(140))
                guard !Task.isCancelled else { return }
            }
            let list = viewModel.filteredPhotoSets
            guard !list.isEmpty else { return }
            let clampedIdx = max(0, min(index, list.count - 1))
            let window = 12
            let start = max(0, clampedIdx - window)
            let end = min(list.count - 1, clampedIdx + window)
            guard start <= end else { return }
            let bucketed = ThumbnailService.bucketSize(for: Self.thumbSize)
            var urlsToPrefetch: [URL] = []
            urlsToPrefetch.reserveCapacity(end - start + 1)
            for i in start...end {
                guard let url = list[i].preferredPreviewURL else { continue }
                if ThumbnailCache.global.peekImage(for: url, size: bucketed) != nil { continue }
                urlsToPrefetch.append(url)
            }
            guard !urlsToPrefetch.isEmpty, !Task.isCancelled else { return }
            let worker = ThumbnailService.prefetch(urls: urlsToPrefetch, size: bucketed, scale: scale)
            await withTaskCancellationHandler {
                _ = await worker.value
            } onCancel: {
                worker.cancel()
            }
        }
    }
}

struct FilmstripThumbnailCell: View, Equatable {
    let photoSet: PhotoSet
    let previewURL: URL?
    let isFocused: Bool
    let onSelect: () -> Void

    @State private var isHovered = false

    nonisolated static func == (lhs: FilmstripThumbnailCell, rhs: FilmstripThumbnailCell) -> Bool {
        lhs.photoSet == rhs.photoSet &&
        lhs.previewURL == rhs.previewURL &&
        lhs.isFocused == rhs.isFocused
    }

    var body: some View {
        Button(action: onSelect) {
            ZStack(alignment: .bottomTrailing) {
                ThumbnailView(url: previewURL, size: Self.thumbSize, cornerRadius: Theme.Radius.s)
                    .frame(width: Self.thumbSize.width, height: Self.thumbSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.s))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.s)
                            .stroke(
                                isFocused ? Theme.Color.accent
                                          : (isHovered ? Theme.Color.textInverse.opacity(0.3) : Color.clear),
                                lineWidth: isFocused ? Theme.Stroke.heavy : Theme.Stroke.hairline
                            )
                    )

                // Top-left indicators (Rating and Pick flag)
                HStack(spacing: 3) {
                    if let rating = photoSet.rating, rating > 0 {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 14, height: 14)
                            .background(Theme.Color.rating, in: Circle())
                    }
                    if let pick = photoSet.pick, pick == 1 || pick == -1 {
                        Image(systemName: pick == 1 ? "flag.fill" : "flag.slash.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 14, height: 14)
                            .background(pick == 1 ? Theme.Color.danger : Theme.Color.warning, in: Circle())
                    }
                }
                .padding(3)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                HStack(spacing: Theme.Space.s4) {
                    if photoSet.hasEdit {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Theme.Color.textInverse)
                            .padding(Theme.Space.s4)
                            .background(Theme.Color.warning, in: Circle())
                    }
                    if photoSet.isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Theme.Color.textInverse)
                            .padding(Theme.Space.s4)
                            .background(Theme.Color.success, in: Circle())
                    }
                }
                .padding(Theme.Space.s2)
            }
            .frame(width: Self.thumbSize.width, height: Self.thumbSize.height)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                DuckDevelopLauncher.open(photoSet: photoSet)
            } label: {
                Label("Open in DuckDevelop", systemImage: "camera.aperture")
            }
            Divider()
            Button {
                DuckDevelopLauncher.revealInFinder(photoSet)
            } label: {
                Label("Reveal in Finder", systemImage: "folder")
            }
            .disabled(photoSet.preferredPreviewURL == nil && photoSet.allFiles.isEmpty)
        }
        .onHover { hovering in
            withAnimation(.spring(response: 0.25, dampingFraction: 1.0)) { isHovered = hovering }
        }
    }

    private static let thumbSize = CGSize(width: 72, height: 48)
}

private struct FilmstripContent: View, Equatable {
    let sets: [PhotoSet]
    let setsRevision: UInt64
    let focusedID: UUID?
    let onSelect: (UUID) -> Void

    nonisolated static func == (lhs: FilmstripContent, rhs: FilmstripContent) -> Bool {
        lhs.setsRevision == rhs.setsRevision && lhs.focusedID == rhs.focusedID
    }

    var body: some View {
        LazyHStack(spacing: Theme.Space.s8) {
            ForEach(sets) { photoSet in
                let isFocused = photoSet.id == focusedID
                let previewURL = photoSet.preferredPreviewURL

                EquatableView(content: FilmstripThumbnailCell(
                    photoSet: photoSet,
                    previewURL: previewURL,
                    isFocused: isFocused,
                    onSelect: { onSelect(photoSet.id) }
                ))
                .id(photoSet.id)
            }
        }
    }
}
