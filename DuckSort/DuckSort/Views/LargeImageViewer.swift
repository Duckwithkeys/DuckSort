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
    var isOverlayActive: Bool = false
    var isFullScreen: Bool = false
    @State private var isCloseHovered = false
    @State private var isDevelopHovered = false
    @State private var isInspectorHovered = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                // Clean 52pt titlebar band strictly inside the main viewer column:
                // stays flush to the left of the inspector divider when open, and
                // glides all the way to the right window edge when closed.
                // In full screen the window toolbar is hidden and the left navigation
                // controls render here so windowed and full screen look identical.
                HStack(spacing: Theme.Space.s10) {
                    if isFullScreen {
                        fullScreenLeadingControls
                            .padding(.leading, Theme.Space.s12)
                    }
                    Spacer(minLength: 0)
                    viewerActionButtons
                        .padding(.trailing, Theme.Space.s12)
                }
                .frame(height: 52)
                .frame(maxWidth: .infinity)
                .background(Theme.Color.sidebarBackground)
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
                    .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.85), value: viewModel.cullingToast?.id)

                FilmstripView(viewModel: viewModel)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.Color.background)

            if viewModel.isInspectorOpen {
                LargeImageViewerSidebar(viewModel: viewModel)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: viewModel.isInspectorOpen)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .onChange(of: viewModel.currentFocusedPhotoSet?.id) { _, _ in
            viewModel.singleZoomState.reset()
        }
        .onChange(of: viewModel.selectedPhotoIDs) { _, _ in
            viewModel.sharedZoomState.reset()
        }
    }

    // MARK: - Component Views

    @ViewBuilder
    private var fullScreenLeadingControls: some View {
        HStack(spacing: Theme.Space.s8) {
            Button {
                viewModel.closeLargeImageViewer()
            } label: {
                Image(systemName: "rectangle.grid.3x3")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isCloseHovered ? Theme.Color.accent : Theme.Color.textPrimary)
                    .frame(width: 30, height: 26)
                    .background(
                        Capsule()
                            .fill(isCloseHovered ? Theme.Color.rowHoverFill : Color.clear)
                    )
                    .contentShape(Capsule())
            }
            .buttonStyle(ViewerToolbarPressStyle())
            .onHover { isCloseHovered = $0 }
            .accessibilityLabel("Close Viewer")
            .help("Close viewer (Esc)")
            .padding(.horizontal, 3)
            .padding(.vertical, 3)
            .ifTrue(reduceTransparency) { view in
                view
                    .background(Theme.Color.toolbarBackground, in: Capsule())
                    .overlay(Capsule().stroke(Theme.Color.separator, lineWidth: 1))
            }
            .ifTrue(!reduceTransparency) { view in
                view.glassEffect(.regular.interactive(), in: Capsule())
            }

            if let photo = viewModel.currentFocusedPhotoSet {
                let mediaOptions = viewModel.viewerMediaOptions(for: photo)

                Text(photo.baseName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.Color.textPrimary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.leading, 4)
                    .padding(.trailing, 8)

                let formatKey = mediaOptions.map(\.label).joined(separator: "-")
                Group {
                    if mediaOptions.count > 1 {
                        Picker("Source Format", selection: $viewModel.viewerPreferredFormat) {
                            ForEach(mediaOptions, id: \.label) { opt in
                                Text(opt.label).tag(opt.isRaw ? "RAW" : "COMPANION")
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                        .help("Switch between RAW and companion preview")
                    } else if let only = mediaOptions.first {
                        Text(only.label)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(only.isRaw ? Color.blue : Color.green)
                            .fixedSize()
                            .padding(.leading, 4)
                            .padding(.trailing, 6)
                    }
                }
                .id(formatKey)
            }
        }
    }

    private var viewerActionButtons: some View {
        let ddShortcut = (viewModel.duckDevelopHotkey ?? "").trimmingCharacters(in: .whitespaces).uppercased()

        return HStack(spacing: 4) {
            Button {
                viewModel.openSelectedInDuckDevelop()
            } label: {
                Image(systemName: "camera.aperture")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isDevelopHovered ? Theme.Color.accent : Theme.Color.textPrimary)
                    .frame(width: 32, height: 26)
                    .background(
                        Capsule()
                            .fill(isDevelopHovered ? Theme.Color.rowHoverFill : Color.clear)
                    )
                    .contentShape(Capsule())
            }
            .buttonStyle(ViewerToolbarPressStyle())
            .onHover { isDevelopHovered = $0 }
            .accessibilityLabel("Open in DuckDevelop")
            .help(ddShortcut.isEmpty ? "Open in DuckDevelop" : "Open in DuckDevelop (\(ddShortcut))")

            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    viewModel.isInspectorOpen.toggle()
                }
            } label: {
                Image(systemName: "sidebar.right")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(
                        viewModel.isInspectorOpen
                            ? Theme.Color.accent
                            : Theme.Color.textPrimary
                    )
                    .frame(width: 32, height: 26)
                    .background(
                        Capsule()
                            .fill(isInspectorHovered ? Theme.Color.rowHoverFill : Color.clear)
                    )
                    .contentShape(Capsule())
            }
            .buttonStyle(ViewerToolbarPressStyle())
            .onHover { isInspectorHovered = $0 }
            .accessibilityLabel(viewModel.isInspectorOpen ? "Hide Inspector" : "Show Inspector")
            .help(viewModel.isInspectorOpen ? "Hide Inspector (I)" : "Show Inspector (I)")
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .ifTrue(reduceTransparency) { view in
            view
                .background(Theme.Color.toolbarBackground, in: Capsule())
                .overlay(Capsule().stroke(Theme.Color.separator, lineWidth: 1))
        }
        .ifTrue(!reduceTransparency) { view in
            view.glassEffect(.regular.interactive(), in: Capsule())
        }
    }

    private func sensorPixelSize(for photo: PhotoSet) -> CGSize? {
        guard let meta = viewModel.photoMetadata[photo.id],
              let w = meta.pixelWidth, let h = meta.pixelHeight,
              w > 0, h > 0 else { return nil }
        if let orient = meta.orientation, (orient >= 5 && orient <= 8) {
            return CGSize(width: h, height: w)
        }
        return CGSize(width: w, height: h)
    }

    @ViewBuilder
    private var imagePane: some View {
        let selCount = viewModel.selectedCount
        Group {
            if selCount >= 2 && selCount <= 4 {
                comparisonGrid(for: viewModel.selectedPhotoSets)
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
                // Render only the focused photo directly instead of laying out a
                // LazyHStack of thousands of full-screen pages on open.
                let isExplicitRaw = viewModel.viewerPreferredFormat == "RAW"
                    && viewModel.viewerMediaOptions(for: activePhoto).count > 1
                LargeImagePane(
                    photoSet: activePhoto,
                    zoomState: viewModel.singleZoomState,
                    overrideURL: viewModel.activeViewerURL(for: activePhoto),
                    forceRawDemosaic: isExplicitRaw,
                    sensorPixelSize: sensorPixelSize(for: activePhoto),
                    isInteractive: !isOverlayActive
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
                    LargeImagePane(
                        photoSet: photo,
                        zoomState: viewModel.sharedZoomState,
                        sensorPixelSize: sensorPixelSize(for: photo),
                        isInteractive: !isOverlayActive
                    ) {
                        viewModel.openSelectedInDuckDevelop()
                    }
                        .background(Theme.Color.background, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl))
                }
            }
        case 3:
            HStack(spacing: Theme.Space.s12) {
                ForEach(selected) { photo in
                    LargeImagePane(
                        photoSet: photo,
                        zoomState: viewModel.sharedZoomState,
                        sensorPixelSize: sensorPixelSize(for: photo),
                        isInteractive: !isOverlayActive
                    ) {
                        viewModel.openSelectedInDuckDevelop()
                    }
                        .background(Theme.Color.background, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl))
                }
            }
        case 4:
            VStack(spacing: Theme.Space.s12) {
                HStack(spacing: Theme.Space.s12) {
                    LargeImagePane(
                        photoSet: selected[0],
                        zoomState: viewModel.sharedZoomState,
                        sensorPixelSize: sensorPixelSize(for: selected[0]),
                        isInteractive: !isOverlayActive
                    ) {
                        viewModel.openSelectedInDuckDevelop()
                    }
                        .background(Theme.Color.background, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl))
                    LargeImagePane(
                        photoSet: selected[1],
                        zoomState: viewModel.sharedZoomState,
                        sensorPixelSize: sensorPixelSize(for: selected[1]),
                        isInteractive: !isOverlayActive
                    ) {
                        viewModel.openSelectedInDuckDevelop()
                    }
                        .background(Theme.Color.background, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl))
                }
                HStack(spacing: Theme.Space.s12) {
                    LargeImagePane(
                        photoSet: selected[2],
                        zoomState: viewModel.sharedZoomState,
                        sensorPixelSize: sensorPixelSize(for: selected[2]),
                        isInteractive: !isOverlayActive
                    ) {
                        viewModel.openSelectedInDuckDevelop()
                    }
                        .background(Theme.Color.background, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl))
                    LargeImagePane(
                        photoSet: selected[3],
                        zoomState: viewModel.sharedZoomState,
                        sensorPixelSize: sensorPixelSize(for: selected[3]),
                        isInteractive: !isOverlayActive
                    ) {
                        viewModel.openSelectedInDuckDevelop()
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

private struct ViewerToolbarPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                Capsule()
                    .fill(configuration.isPressed ? Color.white.opacity(0.32) : Color.clear)
            )
            .scaleEffect(configuration.isPressed ? 0.92 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}



