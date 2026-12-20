//
//  LargeImageViewer.swift
//  DuckSort
//
//  Large image viewer overlay containing filmstrip navigation and right sidebar.
//  Extends full-height with clean border layout.
//

import SwiftUI
import AppKit

struct LargeImageViewer: View {
    @ObservedObject var viewModel: PhotoLibraryViewModel

    var body: some View {
        ZStack(alignment: .trailing) {
            VStack(spacing: 0) {
                imagePane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, 52)
                    .padding(.horizontal, Theme.Space.s12)
                    .padding(.bottom, Theme.Space.s12)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        NSApp.keyWindow?.makeFirstResponder(nil)
                    }
                    .overlay(alignment: .topLeading) {
                        if viewModel.isInspectorOpen && viewModel.viewerInspectorTab == .adjust && viewModel.showHistogramHUD {
                            FloatingHistogramHUD(histogram: viewModel.liveHistogram)
                                .padding(.top, 12)
                                .padding(.leading, 12)
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if let toast = viewModel.cullingToast {
                            HStack(spacing: Theme.Space.s6) {
                                Image(systemName: toast.icon)
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(
                                        toast.isWarning ? Theme.Color.warning
                                            : (toast.isPositive ? Theme.Color.success : Theme.Color.textPrimary)
                                    )
                                Text(toast.text)
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .foregroundStyle(Theme.Color.textPrimary)
                            }
                            .padding(.horizontal, Theme.Space.s14)
                            .padding(.vertical, Theme.Space.s8)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(
                                Capsule().stroke(.white.opacity(0.22), lineWidth: Theme.Stroke.hairline)
                            )
                            .shadow(color: Theme.Color.overlayScrim, radius: 10, y: 4)
                            .padding(.bottom, Theme.Space.s20)
                            .allowsHitTesting(false)
                            .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        }
                    }
                    .animation(.spring(response: 0.22, dampingFraction: 0.85), value: viewModel.cullingToast?.id)

                FilmstripView(viewModel: viewModel)
                    .zIndex(2)
            }
            .padding(.trailing, viewModel.isInspectorOpen ? 310 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if viewModel.isInspectorOpen {
                LargeImageViewerSidebar(viewModel: viewModel)
                    .padding(.top, 56)
                    .padding(.trailing, 10)
                    .padding(.bottom, 10)
                    .zIndex(3)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .background(Theme.Color.background)
        .animation(.easeInOut(duration: 0.2), value: viewModel.isInspectorOpen)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .onAppear {
            viewModel.loadActiveEditRecipe(for: viewModel.currentFocusedPhotoSet?.id)
        }
        .onChange(of: viewModel.currentFocusedPhotoSet?.id) { _, newID in
            viewModel.singleZoomState.reset()
            viewModel.loadActiveEditRecipe(for: newID)
        }
        .onChange(of: viewModel.selectedPhotoSets.map(\.id)) { _, _ in
            viewModel.sharedZoomState.reset()
        }
        .onChange(of: viewModel.viewerInspectorTab) { _, newTab in
            if newTab != .adjust {
                viewModel.isEyedropperActive = false
            }
        }
    }

    // MARK: - Component Views

    @ViewBuilder
    private var imagePane: some View {
        let selected = viewModel.selectedPhotoSets
        Group {
            if selected.count >= 2 && selected.count <= 4 {
                comparisonGrid(for: selected)
            } else if viewModel.filteredPhotoSets.isEmpty {
                VStack {
                    Spacer()
                    Text("No photos to display")
                        .foregroundStyle(Theme.Color.textSecondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.Color.background, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
            } else if let activePhoto = viewModel.currentFocusedPhotoSet {
                let isAdjustVisible = viewModel.isInspectorOpen && viewModel.viewerInspectorTab == .adjust
                let hasInteractiveTool: Bool = {
                    guard isAdjustVisible else { return false }
                    if viewModel.developToolMode == .crop || viewModel.developToolMode == .retouch { return true }
                    if viewModel.isEyedropperActive || viewModel.isSelectiveColorEyedropperActive { return true }
                    if viewModel.showVignetteOnCanvas {
                        let activeAdj = viewModel.selectedMaskLayer?.adjustments ?? viewModel.activeEditRecipe.base
                        if activeAdj.vignetteEnabled { return true }
                    }
                    if let kind = viewModel.selectedMaskLayer?.kind {
                        return kind == .brush || kind == .linearGradient || kind == .radialGradient || kind == .objectSelect
                    }
                    return false
                }()
                // Render only the focused photo directly instead of laying out a
                // LazyHStack of thousands of full-screen pages on open.
                LargeImagePane(
                    photoSet: activePhoto,
                    zoomState: viewModel.singleZoomState,
                    editRecipe: viewModel.activeEditRecipe,
                    showOriginal: viewModel.isComparingOriginal,
                    editVersion: viewModel.editVersionByPhotoID[activePhoto.id] ?? 0,
                    viewModel: viewModel,
                    isAdjustOverlayVisible: isAdjustVisible,
                    developToolMode: viewModel.developToolMode,
                    preferRAWPreview: viewModel.preferRAWPreviewInViewer,
                    hasInteractiveOverlayTool: hasInteractiveTool,
                    showClippingOverlay: isAdjustVisible && viewModel.showClippingOverlay,
                    isSplitCompare: viewModel.isSplitCompareEnabled,
                    clipsToBounds: false
                )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private func comparisonGrid(for selected: [PhotoSet]) -> some View {
        switch selected.count {
        case 2:
            HStack(spacing: Theme.Space.s12) {
                ForEach(selected) { photo in
                    LargeImagePane(photoSet: photo, zoomState: viewModel.sharedZoomState) {
                        viewModel.openFocusedPhotoInPhotomator()
                    }
                        .background(Theme.Color.background, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl))
                }
            }
        case 3:
            HStack(spacing: Theme.Space.s12) {
                ForEach(selected) { photo in
                    LargeImagePane(photoSet: photo, zoomState: viewModel.sharedZoomState) {
                        viewModel.openFocusedPhotoInPhotomator()
                    }
                        .background(Theme.Color.background, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl))
                }
            }
        case 4:
            VStack(spacing: Theme.Space.s12) {
                HStack(spacing: Theme.Space.s12) {
                    LargeImagePane(photoSet: selected[0], zoomState: viewModel.sharedZoomState) {
                        viewModel.openFocusedPhotoInPhotomator()
                    }
                        .background(Theme.Color.background, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl))
                    LargeImagePane(photoSet: selected[1], zoomState: viewModel.sharedZoomState) {
                        viewModel.openFocusedPhotoInPhotomator()
                    }
                        .background(Theme.Color.background, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl))
                }
                HStack(spacing: Theme.Space.s12) {
                    LargeImagePane(photoSet: selected[2], zoomState: viewModel.sharedZoomState) {
                        viewModel.openFocusedPhotoInPhotomator()
                    }
                        .background(Theme.Color.background, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl))
                    LargeImagePane(photoSet: selected[3], zoomState: viewModel.sharedZoomState) {
                        viewModel.openFocusedPhotoInPhotomator()
                    }
                        .background(Theme.Color.background, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl))
                }
            }
        default:
            EmptyView()
        }
    }
}




