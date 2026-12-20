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

    private var activeZoomState: SynchronizedZoomState {
        let count = viewModel.selectedPhotoSets.count
        return (count >= 2 && count <= 4) ? viewModel.sharedZoomState : viewModel.singleZoomState
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                // Keep the macOS titlebar band completely clean so the traffic lights
                // and native liquid glass sidebar button never overlap viewer controls.
                Theme.Color.sidebarBackground
                    .frame(height: 52)
                    .overlay(
                        Rectangle()
                            .fill(Theme.Color.separator)
                            .frame(height: 1),
                        alignment: .bottom
                    )

                // Dedicated flush 40pt viewer control bar (RAW/JPEG badge + Pro Zoom + Actions)
                viewerControlBar
                    .frame(height: 40)
                    .padding(.horizontal, Theme.Space.s12)
                    .background(Color(white: 0.11))
                    .overlay(
                        Rectangle()
                            .fill(Theme.Color.separator)
                            .frame(height: 1),
                        alignment: .bottom
                    )

                imagePane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, Theme.Space.s12)
                    .padding(.bottom, Theme.Space.s12)
                    .padding(.top, Theme.Space.s12)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        NSApp.keyWindow?.makeFirstResponder(nil)
                    }
                    .overlay(alignment: .topLeading) {
                        if viewModel.isInspectorOpen && viewModel.viewerInspectorTab == .adjust && viewModel.showHistogramHUD {
                            FloatingHistogramHUD(histogram: viewModel.liveHistogram)
                                .padding(14)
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
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.Color.background)

            if viewModel.isInspectorOpen {
                LargeImageViewerSidebar(viewModel: viewModel)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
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

    private func sourceColor(for kind: ActiveViewerSourceKind) -> Color {
        switch kind {
        case .raw:   return .blue
        case .jpeg:  return .green
        case .heif:  return .purple
        case .png:   return .teal
        case .tiff:  return .orange
        case .other: return .gray
        }
    }

    private var viewerControlBar: some View {
        ViewerControlBarContent(
            viewModel: viewModel,
            zoomState: activeZoomState,
            sourceColor: sourceColor
        )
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
                    if viewModel.developToolMode == .crop { return true }
                    if viewModel.isEyedropperActive { return true }
                    if viewModel.showVignetteOnCanvas {
                        let activeAdj = viewModel.selectedMaskLayer?.adjustments ?? viewModel.activeEditRecipe.base
                        if activeAdj.vignetteEnabled { return true }
                    }
                    if let kind = viewModel.selectedMaskLayer?.kind {
                        return kind == .brush || kind == .linearGradient || kind == .radialGradient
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
                    hasInteractiveOverlayTool: hasInteractiveTool
                )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.Color.background, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl))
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

private struct ViewerControlBarContent: View {
    @ObservedObject var viewModel: PhotoLibraryViewModel
    @ObservedObject var zoomState: SynchronizedZoomState
    let sourceColor: (ActiveViewerSourceKind) -> Color

    private var zoomLabel: String {
        let z = zoomState.effectiveZoom
        if abs(z - 1.0) < 0.02 { return "Fit" }
        return "\(Int((z * 100.0).rounded()))%"
    }

    var body: some View {
        let activePhoto = viewModel.currentFocusedPhotoSet
        let activeKind = viewModel.activeViewerSourceKind
        let hasDevelopEdit = !viewModel.activeEditRecipe.isIdentity

        HStack(spacing: Theme.Space.s10) {
            // Left: Filename + Color-Coded Active Source Pill(s)
            HStack(spacing: Theme.Space.s8) {
                if let photo = activePhoto {
                    Text(photo.baseName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.Color.textPrimary)
                        .lineLimit(1)

                    if photo.hasRAWAndJPEG {
                        HStack(spacing: 2) {
                            sourceTogglePill(
                                label: "RAW",
                                color: .blue,
                                isActive: activeKind == .raw,
                                isInteractive: !hasDevelopEdit && !viewModel.isComparingOriginal
                            ) {
                                viewModel.preferRAWPreviewInViewer = true
                            }
                            sourceTogglePill(
                                label: "JPEG",
                                color: .green,
                                isActive: activeKind == .jpeg,
                                isInteractive: !hasDevelopEdit && !viewModel.isComparingOriginal
                            ) {
                                viewModel.preferRAWPreviewInViewer = false
                            }
                        }
                        .padding(2)
                        .background(Color.white.opacity(0.08), in: Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.7))
                        .help(hasDevelopEdit
                              ? "Developing non-destructively from RAW master (Blue). Toggle Compare to inspect original JPEG."
                              : "Active preview source — Blue = RAW, Green = JPEG. Click to switch.")
                    } else {
                        let col = sourceColor(activeKind)
                        HStack(spacing: 4) {
                            Circle()
                                .fill(col)
                                .frame(width: 6, height: 6)
                            Text(activeKind.rawValue)
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(col.opacity(0.28), in: Capsule())
                        .overlay(Capsule().stroke(col.opacity(0.75), lineWidth: 0.9))
                        .help("Viewing \(activeKind.rawValue) (\(viewModel.activeViewerSourceFilename))")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Center: Pro Zoom Control Bar
            HStack(spacing: 6) {
                Button {
                    zoomState.zoomOut()
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.Color.textSecondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Zoom Out (⌘−)")

                Slider(
                    value: Binding(
                        get: { Double(zoomState.zoomScale) },
                        set: { zoomState.setZoom(CGFloat($0)) }
                    ),
                    in: Double(SynchronizedZoomState.minZoom)...Double(SynchronizedZoomState.maxZoom)
                )
                .controlSize(.mini)
                .frame(width: 110)
                .help("Zoom (\(Int((zoomState.effectiveZoom * 100).rounded()))%)")

                Button {
                    zoomState.zoomIn()
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.Color.textSecondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Zoom In (⌘+)")

                Button {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                        zoomState.toggleFitOrZoom()
                    }
                } label: {
                    Text(zoomLabel)
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(abs(zoomState.effectiveZoom - 1.0) < 0.02 ? Theme.Color.textSecondary : .white)
                        .frame(minWidth: 38)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            abs(zoomState.effectiveZoom - 1.0) < 0.02 ? Color.white.opacity(0.08) : Color.accentColor.opacity(0.35),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .help("Toggle Fit / 200% Zoom (⌘0 for Fit, ⌘1 for 200%)")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Color.white.opacity(0.05), in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 0.7))

            // Right: Revert to Original, Compare, Export Menu, Photomator, Inspector, Close
            HStack(spacing: Theme.Space.s6) {
                if hasDevelopEdit || (activePhoto?.hasDuckEdit == true) {
                    Button {
                        viewModel.revertFocusedPhotoToOriginal()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 10, weight: .bold))
                            Text("Revert to Original")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.white.opacity(0.11), in: Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.7))
                    }
                    .buttonStyle(.plain)
                    .help("Remove all adjustments, masks, and the .duckedit sidecar for this photo")
                }

                if hasDevelopEdit {
                    Button {
                        viewModel.isComparingOriginal.toggle()
                    } label: {
                        Image(systemName: "rectangle.split.2x1")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(viewModel.isComparingOriginal ? Theme.Color.warning : Theme.Color.textSecondary)
                            .frame(width: 24, height: 24)
                            .background(viewModel.isComparingOriginal ? Theme.Color.warning.opacity(0.18) : Color.clear, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Compare Original vs Edited")
                }

                Menu {
                    Section("Export Edited File") {
                        ForEach(ExportImageFormat.allCases) { fmt in
                            Button {
                                viewModel.exportFocusedPhoto(format: fmt, quality: 0.92)
                            } label: {
                                Label("Export as \(fmt.displayName)…", systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.Color.textSecondary)
                        .frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 24)
                .help("Export edited photo (JPEG, HEIC, HEIF, PNG, TIFF)")

                Button {
                    viewModel.openFocusedPhotoInPhotomator()
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.Color.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Open in Photomator (E)")

                Divider()
                    .frame(height: 14)

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        viewModel.isInspectorOpen.toggle()
                    }
                } label: {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(viewModel.isInspectorOpen ? Theme.Color.accent : Theme.Color.textPrimary)
                        .frame(width: 26, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(viewModel.isInspectorOpen ? "Hide Inspector (I)" : "Show Inspector (I)")

                Button {
                    viewModel.closeLargeImageViewer()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.Color.textPrimary)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Close Viewer (Esc)")
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func sourceTogglePill(
        label: String,
        color: Color,
        isActive: Bool,
        isInteractive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            if isInteractive { action() }
        } label: {
            HStack(spacing: 4) {
                if isActive {
                    Circle()
                        .fill(color)
                        .frame(width: 6, height: 6)
                        .shadow(color: color.opacity(0.9), radius: 2.5)
                }
                Text(label)
                    .font(.system(size: 10, weight: isActive ? .bold : .medium, design: .rounded))
                    .foregroundStyle(isActive ? .white : Theme.Color.textTertiary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(isActive ? color.opacity(0.32) : Color.clear, in: Capsule())
            .overlay(
                Capsule()
                    .stroke(isActive ? color.opacity(0.85) : Color.clear, lineWidth: 0.9)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}



