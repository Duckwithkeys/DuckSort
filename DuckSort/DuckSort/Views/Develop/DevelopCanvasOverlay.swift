//
//  DevelopCanvasOverlay.swift
//  DuckSort
//
//  Interactive on-canvas overlay matching Photomator's live editing tools:
//  - Red rubylith mask overlay with AI badge icon (Subject / Sky / People)
//  - Draggable Linear Gradient start/end handles + dashed line
//  - Draggable Radial Gradient / Inverted Vignette center + ellipse resize handle
//  - Interactive Brush add/erase painter with live cursor outline
//  - Interactive Crop frame with white corner/edge brackets & all 7 composition guides
//  - Click-to-sample Grey Eyedropper for White Balance
//

import SwiftUI

struct DevelopCanvasOverlay: View {
    @ObservedObject var viewModel: PhotoLibraryViewModel
    let photo: PhotoSet
    let imageSize: CGSize
    var zoomScale: CGFloat = 1.0

    @State private var currentStrokePoints: [NormalizedPoint] = []
    @State private var pendingStroke: BrushStroke? = nil
    @State private var hoverLocation: CGPoint? = nil
    @State private var cropDragStartRect: NormalizedRect? = nil
    @State private var cropPanStartRect: NormalizedRect? = nil

    private var invZoom: CGFloat { 1.0 / max(zoomScale, 0.5) }

    var body: some View {
        GeometryReader { geo in
            // Directly overlaid on the exact fitted image frame inside the zoomed/panned ZStack.
            let rect = CGRect(origin: .zero, size: geo.size)

            ZStack {
                // 1. Red rubylith mask overlay (Screenshot 2)
                if viewModel.developToolMode == .adjust,
                   viewModel.showMaskOverlay,
                   let overlayImage = viewModel.activeMaskOverlayImage {
                    Image(nsImage: overlayImage)
                        .resizable()
                        .interpolation(.medium)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                        .overlay {
                            if let layer = viewModel.selectedMaskLayer,
                               layer.kind == .subject || layer.kind == .sky || layer.kind == .peopleAll || layer.kind == .peopleFaces {
                                Image(systemName: layer.kind.systemImage)
                                    .font(.system(size: 13 * invZoom, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(6 * invZoom)
                                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 6 * invZoom))
                                    .shadow(color: .black.opacity(0.4), radius: 3 * invZoom)
                                    .position(x: rect.midX, y: rect.midY)
                                    .allowsHitTesting(false)
                            }
                        }
                }

                // 2. White Balance Grey Eyedropper click layer
                if viewModel.isEyedropperActive {
                    Color.clear
                        .contentShape(Rectangle())
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onEnded { val in
                                    let nx = min(max(Double(val.location.x / max(rect.width, 1)), 0), 1)
                                    let ny = min(max(Double(val.location.y / max(rect.height, 1)), 0), 1)
                                    viewModel.applyGreyEyedropper(at: NormalizedPoint(x: nx, y: ny))
                                }
                        )
                }

                // 2.5. Selective Color Eyedropper click layer
                if viewModel.isSelectiveColorEyedropperActive {
                    Color.clear
                        .contentShape(Rectangle())
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onEnded { val in
                                    let nx = min(max(Double(val.location.x / max(rect.width, 1)), 0), 1)
                                    let ny = min(max(Double(val.location.y / max(rect.height, 1)), 0), 1)
                                    viewModel.sampleSelectiveColorBand(at: NormalizedPoint(x: nx, y: ny))
                                }
                        )
                }

                // 3. Active Mask On-Canvas Handles
                if viewModel.developToolMode == .adjust,
                   !viewModel.isEyedropperActive,
                   !viewModel.isSelectiveColorEyedropperActive,
                   let layerID = viewModel.selectedMaskLayerID,
                   let layerIndex = viewModel.activeEditRecipe.masks.firstIndex(where: { $0.id == layerID }) {
                    let layer = viewModel.activeEditRecipe.masks[layerIndex]
                    switch layer.kind {
                    case .linearGradient:
                        linearGradientOverlay(layerIndex: layerIndex, layer: layer, rect: rect)
                    case .radialGradient:
                        radialGradientOverlay(layerIndex: layerIndex, layer: layer, rect: rect)
                    case .brush:
                        brushPainterOverlay(layerID: layer.id, rect: rect)
                    case .objectSelect:
                        objectSelectOverlay(layer: layer, rect: rect)
                    default:
                        EmptyView()
                    }
                }

                // 3.5. Interactive Retouching Overlay (Repair & Clone Brushes)
                if viewModel.developToolMode == .retouch {
                    retouchOverlay(rect: rect)
                }

                // 4. Interactive Parametric Vignette Handle
                if viewModel.developToolMode == .adjust,
                   !viewModel.isEyedropperActive,
                   viewModel.showVignetteOnCanvas {
                    let activeAdj = viewModel.selectedMaskLayer?.adjustments ?? viewModel.activeEditRecipe.base
                    if activeAdj.vignetteEnabled {
                        vignetteOnCanvasOverlay(adj: activeAdj, rect: rect)
                    }
                }

                // 5. Interactive Crop Frame & Composition Guides
                if viewModel.developToolMode == .crop {
                    cropFrameOverlay(rect: rect)
                }
            }
        }
        .onChange(of: viewModel.activeMaskOverlayImage) { _, _ in
            pendingStroke = nil
        }
        .onChange(of: photo.id) { _, _ in
            currentStrokePoints = []
            pendingStroke = nil
        }
        .onChange(of: viewModel.selectedMaskLayerID) { _, _ in
            currentStrokePoints = []
            pendingStroke = nil
        }
    }

    // MARK: - Interactive Parametric Vignette Handle

    private func updateActiveAdjustments(_ mutate: (inout AdjustmentSet) -> Void) {
        var r = viewModel.activeEditRecipe
        if let id = viewModel.selectedMaskLayerID,
           let idx = r.masks.firstIndex(where: { $0.id == id }) {
            mutate(&r.masks[idx].adjustments)
        } else {
            mutate(&r.base)
        }
        viewModel.updateActiveEditRecipe(r, for: photo.id)
    }

    private func vignetteOnCanvasOverlay(adj: AdjustmentSet, rect: CGRect) -> some View {
        let cx = rect.minX + CGFloat(adj.vignetteCenterX / 100.0) * rect.width
        let cy = rect.minY + CGFloat(adj.vignetteCenterY / 100.0) * rect.height
        let (rx, ry) = PhotoEditRenderer.vignetteRadii(
            width: rect.width,
            height: rect.height,
            size: adj.vignetteSize,
            roundness: adj.vignetteRoundness
        )
        let rotRad = CGFloat(adj.vignetteRotation * .pi / 180.0)
        let cosR = cos(rotRad)
        let sinR = sin(rotRad)
        let sizeHandle = CGPoint(x: cx + rx * cosR, y: cy + rx * sinR)
        let rotDist = ry + 26 * invZoom
        let rotHandle = CGPoint(x: cx - rotDist * sinR, y: cy + rotDist * cosR)
        let rotAnchor = CGPoint(x: cx - ry * sinR, y: cy + ry * cosR)

        return ZStack {
            Ellipse()
                .stroke(Color.amberFallback.opacity(0.9), style: StrokeStyle(lineWidth: 1.5 * invZoom, dash: [6 * invZoom, 4 * invZoom]))
                .frame(width: rx * 2, height: ry * 2)
                .rotationEffect(.degrees(adj.vignetteRotation))
                .position(x: cx, y: cy)
                .shadow(color: .black.opacity(0.6), radius: 2 * invZoom)
                .allowsHitTesting(false)

            // Stem connecting ellipse to rotation handle
            Path { path in
                path.move(to: rotAnchor)
                path.addLine(to: rotHandle)
            }
            .stroke(Color.amberFallback.opacity(0.85), lineWidth: 1.2 * invZoom)
            .allowsHitTesting(false)

            // Center position handle
            handleDot(at: CGPoint(x: cx, y: cy), color: .accentColor) { loc in
                let nx = min(max(Double((loc.x - rect.minX) / max(rect.width, 1)) * 100.0, 0), 100)
                let ny = min(max(Double((loc.y - rect.minY) / max(rect.height, 1)) * 100.0, 0), 100)
                updateActiveAdjustments { a in
                    a.vignetteCenterX = nx
                    a.vignetteCenterY = ny
                }
            }

            // Size handle (distance along ellipse major axis)
            handleDot(at: sizeHandle, color: .white) { loc in
                let dx = loc.x - cx
                let dy = loc.y - cy
                let dist = hypot(dx, dy)
                let (baseRx, _) = PhotoEditRenderer.vignetteRadii(
                    width: rect.width,
                    height: rect.height,
                    size: 100,
                    roundness: adj.vignetteRoundness
                )
                let nextSize = EditSliderRange.clamp(Double(dist / max(baseRx, 1)) * 100.0, to: EditSliderRange.vignetteSize)
                updateActiveAdjustments { a in
                    a.vignetteSize = nextSize
                }
            }

            // Rotation handle
            handleDot(at: rotHandle, color: Color.amberFallback) { loc in
                let dx = loc.x - cx
                let dy = loc.y - cy
                var deg = atan2(Double(dy), Double(dx)) * 180.0 / .pi - 90.0
                while deg > 180 { deg -= 360 }
                while deg < -180 { deg += 360 }
                updateActiveAdjustments { a in
                    a.vignetteRotation = deg.rounded()
                }
            }
        }
    }

    // MARK: - Linear Gradient Handles

    private func linearGradientOverlay(layerIndex: Int, layer: SelectiveMaskLayer, rect: CGRect) -> some View {
        let p0 = CGPoint(x: rect.minX + layer.startPoint.x * rect.width, y: rect.minY + layer.startPoint.y * rect.height)
        let p1 = CGPoint(x: rect.minX + layer.endPoint.x * rect.width, y: rect.minY + layer.endPoint.y * rect.height)

        return ZStack {
            Path { path in
                path.move(to: p0)
                path.addLine(to: p1)
            }
            .stroke(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: 1.5 * invZoom, dash: [6 * invZoom, 4 * invZoom]))
            .shadow(color: .black.opacity(0.6), radius: 2 * invZoom)
            .allowsHitTesting(false)

            handleDot(at: p0, color: .accentColor) { loc in
                var r = viewModel.activeEditRecipe
                guard layerIndex < r.masks.count else { return }
                r.masks[layerIndex].startPoint = NormalizedPoint(
                    x: min(max(Double((loc.x - rect.minX) / max(rect.width, 1)), 0), 1),
                    y: min(max(Double((loc.y - rect.minY) / max(rect.height, 1)), 0), 1)
                )
                viewModel.updateActiveEditRecipe(r, for: photo.id)
                viewModel.refreshActiveMaskOverlay()
            }

            handleDot(at: p1, color: .white) { loc in
                var r = viewModel.activeEditRecipe
                guard layerIndex < r.masks.count else { return }
                r.masks[layerIndex].endPoint = NormalizedPoint(
                    x: min(max(Double((loc.x - rect.minX) / max(rect.width, 1)), 0), 1),
                    y: min(max(Double((loc.y - rect.minY) / max(rect.height, 1)), 0), 1)
                )
                viewModel.updateActiveEditRecipe(r, for: photo.id)
                viewModel.refreshActiveMaskOverlay()
            }
        }
    }

    // MARK: - Radial Gradient / Inverted Vignette Handles

    private func radialGradientOverlay(layerIndex: Int, layer: SelectiveMaskLayer, rect: CGRect) -> some View {
        let cx = rect.minX + layer.center.x * rect.width
        let cy = rect.minY + layer.center.y * rect.height
        let rw = max(18, layer.radiusX * rect.width)
        let rh = max(18, layer.radiusY * rect.height)
        let edgeHandle = CGPoint(x: cx + rw, y: cy)

        return ZStack {
            Ellipse()
                .stroke(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: 1.5 * invZoom, dash: [6 * invZoom, 4 * invZoom]))
                .frame(width: rw * 2, height: rh * 2)
                .position(x: cx, y: cy)
                .shadow(color: .black.opacity(0.6), radius: 2 * invZoom)
                .allowsHitTesting(false)

            handleDot(at: CGPoint(x: cx, y: cy), color: .accentColor) { loc in
                var r = viewModel.activeEditRecipe
                guard layerIndex < r.masks.count else { return }
                r.masks[layerIndex].center = NormalizedPoint(
                    x: min(max(Double((loc.x - rect.minX) / max(rect.width, 1)), 0), 1),
                    y: min(max(Double((loc.y - rect.minY) / max(rect.height, 1)), 0), 1)
                )
                viewModel.updateActiveEditRecipe(r, for: photo.id)
                viewModel.refreshActiveMaskOverlay()
            }

            handleDot(at: edgeHandle, color: .white) { loc in
                var r = viewModel.activeEditRecipe
                guard layerIndex < r.masks.count else { return }
                let dx = abs(loc.x - cx) / max(rect.width, 1)
                let dy = abs(loc.y - cy) / max(rect.height, 1)
                let rad = min(max(max(dx, dy), 0.06), 1.0)
                r.masks[layerIndex].radiusX = rad
                r.masks[layerIndex].radiusY = rad
                viewModel.updateActiveEditRecipe(r, for: photo.id)
                viewModel.refreshActiveMaskOverlay()
            }
        }
    }

    // MARK: - Smooth GPU Brush Painter

    private func brushPainterOverlay(layerID: UUID, rect: CGRect) -> some View {
        let minDim = min(rect.width, rect.height)
        let cursorDiameter = max(6, CGFloat(viewModel.brushRadius) * minDim * 2)

        return ZStack {
            // Smooth GPU Canvas preview for active + pending stroke (no choppy ForEach Circles, no flicker on mouse-up)
            if !currentStrokePoints.isEmpty || pendingStroke != nil {
                Canvas { ctx, size in
                    let canvasMin = min(size.width, size.height)
                    func drawStroke(points: [NormalizedPoint], radius: Double, softness: Double, isErase: Bool) {
                        let dabRadius = max(3, CGFloat(radius) * canvasMin)
                        let spacing = max(0.002, radius * 0.22)
                        let pts = PhotoEditRenderer.interpolatedBrushPoints(from: points, spacing: spacing)
                        let tint = isErase ? Color.black.opacity(0.42) : Color(red: 1.0, green: 0.22, blue: 0.18, opacity: 0.34)
                        let innerStop = max(0.0, 1.0 - softness * 0.85)
                        let gradient = Gradient(stops: [
                            .init(color: tint, location: 0.0),
                            .init(color: tint, location: innerStop),
                            .init(color: tint.opacity(0.0), location: 1.0)
                        ])
                        for pt in pts {
                            let center = CGPoint(x: pt.x * size.width, y: pt.y * size.height)
                            let dabRect = CGRect(
                                x: center.x - dabRadius,
                                y: center.y - dabRadius,
                                width: dabRadius * 2,
                                height: dabRadius * 2
                            )
                            ctx.fill(
                                Path(ellipseIn: dabRect),
                                with: .radialGradient(gradient, center: center, startRadius: 0, endRadius: dabRadius)
                            )
                        }
                    }
                    if let pending = pendingStroke {
                        drawStroke(points: pending.points, radius: pending.radius, softness: pending.softness, isErase: pending.isErase)
                    }
                    if !currentStrokePoints.isEmpty {
                        drawStroke(points: currentStrokePoints, radius: viewModel.brushRadius, softness: viewModel.brushSoftness, isErase: viewModel.brushIsErase)
                    }
                }
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)
            }

            Color.clear
                .contentShape(Rectangle())
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let pt):
                        hoverLocation = CGPoint(x: rect.minX + pt.x, y: rect.minY + pt.y)
                    case .ended:
                        hoverLocation = nil
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { val in
                            let nx = min(max(Double(val.location.x / max(rect.width, 1)), 0), 1)
                            let ny = min(max(Double(val.location.y / max(rect.height, 1)), 0), 1)
                            hoverLocation = CGPoint(x: rect.minX + val.location.x, y: rect.minY + val.location.y)
                            let pt = NormalizedPoint(x: nx, y: ny)
                            if let last = currentStrokePoints.last {
                                if hypot(pt.x - last.x, pt.y - last.y) >= 0.0015 {
                                    currentStrokePoints.append(pt)
                                }
                            } else {
                                currentStrokePoints.append(pt)
                            }
                        }
                        .onEnded { _ in
                            if !currentStrokePoints.isEmpty {
                                let stroke = BrushStroke(
                                    points: currentStrokePoints,
                                    radius: viewModel.brushRadius,
                                    softness: viewModel.brushSoftness,
                                    isErase: viewModel.brushIsErase
                                )
                                pendingStroke = stroke
                                currentStrokePoints = []
                                viewModel.appendBrushStroke(stroke, to: layerID)
                            }
                        }
                )

            if let hoverLocation {
                Circle()
                    .stroke(viewModel.brushIsErase ? Color.white : Color.red, lineWidth: 1.5 * invZoom)
                    .frame(width: cursorDiameter, height: cursorDiameter)
                    .position(hoverLocation)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Interactive Crop Frame & 7 Composition Guides

    private func cropFrameOverlay(rect: CGRect) -> some View {
        let cr = viewModel.activeEditRecipe.cropRect
        let frame = CGRect(
            x: rect.minX + cr.x * rect.width,
            y: rect.minY + cr.y * rect.height,
            width: cr.width * rect.width,
            height: cr.height * rect.height
        )
        let showGuide = viewModel.activeEditRecipe.cropOverlayVisibility == .always
            || (viewModel.activeEditRecipe.cropOverlayVisibility == .auto && (cropDragStartRect != nil || cropPanStartRect != nil))

        return ZStack {
            // Subtle dim outside crop rect
            Path { path in
                path.addRect(rect)
                path.addRect(frame)
            }
            .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            // Interior drag surface to pan crop rect
            Color.clear
                .contentShape(Rectangle())
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { val in
                            if cropPanStartRect == nil { cropPanStartRect = viewModel.activeEditRecipe.cropRect }
                            guard let start = cropPanStartRect else { return }
                            let dx = Double(val.translation.width / max(rect.width, 1))
                            let dy = Double(val.translation.height / max(rect.height, 1))
                            var next = start
                            next.x = min(max(start.x + dx, 0), 1.0 - start.width)
                            next.y = min(max(start.y + dy, 0), 1.0 - start.height)
                            var r = viewModel.activeEditRecipe
                            r.cropRect = next
                            viewModel.updateActiveEditRecipe(r, for: photo.id)
                        }
                        .onEnded { _ in
                            cropPanStartRect = nil
                        }
                )

            // Guide lines
            if showGuide {
                if viewModel.activeEditRecipe.cropOverlayStyle == .goldenSpiral {
                    Self.goldenSpiralSubdivisions(in: frame)
                        .stroke(Color.white.opacity(0.32), lineWidth: 0.7 * invZoom)
                        .shadow(color: .black.opacity(0.35), radius: 1 * invZoom)
                        .allowsHitTesting(false)
                    Self.goldenSpiralPath(in: frame)
                        .stroke(Color.white.opacity(0.85), lineWidth: 1.2 * invZoom)
                        .shadow(color: .black.opacity(0.45), radius: 1 * invZoom)
                        .allowsHitTesting(false)
                } else {
                    cropGuidePath(style: viewModel.activeEditRecipe.cropOverlayStyle, in: frame)
                        .stroke(Color.white.opacity(0.65), lineWidth: 0.9 * invZoom)
                        .shadow(color: .black.opacity(0.4), radius: 1 * invZoom)
                        .allowsHitTesting(false)
                }
            }

            // White border + bold corner brackets (Photomator style)
            Rectangle()
                .stroke(Color.white.opacity(0.85), lineWidth: 1 * invZoom)
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
                .allowsHitTesting(false)

            cropCornerBrackets(in: frame)
                .stroke(Color.white, style: StrokeStyle(lineWidth: 3 * invZoom, lineCap: .square))
                .allowsHitTesting(false)

            // 4 draggable corner handles
            cornerHandle(at: CGPoint(x: frame.minX, y: frame.minY), rect: rect, corner: .topLeft)
            cornerHandle(at: CGPoint(x: frame.maxX, y: frame.minY), rect: rect, corner: .topRight)
            cornerHandle(at: CGPoint(x: frame.minX, y: frame.maxY), rect: rect, corner: .bottomLeft)
            cornerHandle(at: CGPoint(x: frame.maxX, y: frame.maxY), rect: rect, corner: .bottomRight)
        }
    }

    private enum CropCorner { case topLeft, topRight, bottomLeft, bottomRight }

    private func cornerHandle(at point: CGPoint, rect: CGRect, corner: CropCorner) -> some View {
        Color.clear
            .frame(width: 28 * invZoom, height: 28 * invZoom)
            .contentShape(Rectangle())
            .position(point)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { val in
                        if cropDragStartRect == nil { cropDragStartRect = viewModel.activeEditRecipe.cropRect }
                        guard let start = cropDragStartRect else { return }
                        let dx = Double(val.translation.width / max(rect.width, 1))
                        let dy = Double(val.translation.height / max(rect.height, 1))
                        var next = start
                        let preset = viewModel.activeEditRecipe.cropAspectPreset
                        let lockedRatio: Double? = {
                            if let ratio = preset.ratio { return ratio }
                            if preset == .original {
                                return Double(rect.width / max(rect.height, 1))
                            }
                            return nil
                        }()

                        if let targetRatio = lockedRatio {
                            let normRatio = targetRatio * Double(rect.height / max(rect.width, 1))
                            let anchorX = (corner == .topLeft || corner == .bottomLeft) ? (start.x + start.width) : start.x
                            let anchorY = (corner == .topLeft || corner == .topRight) ? (start.y + start.height) : start.y

                            let rawW: Double = (corner == .topLeft || corner == .bottomLeft)
                                ? (start.width - dx) : (start.width + dx)
                            let rawH: Double = (corner == .topLeft || corner == .topRight)
                                ? (start.height - dy) : (start.height + dy)

                            // Pick whichever axis moved more in ratio-normalized space
                            var newH = max(rawH, rawW / max(normRatio, 0.001))
                            var newW = newH * normRatio

                            let maxW = (corner == .topLeft || corner == .bottomLeft) ? anchorX : (1.0 - anchorX)
                            let maxH = (corner == .topLeft || corner == .topRight) ? anchorY : (1.0 - anchorY)
                            let scaleCap = min(maxW / max(newW, 0.0001), maxH / max(newH, 0.0001), 1.0)
                            newW *= scaleCap
                            newH *= scaleCap

                            let minSize = 0.08
                            if newW < minSize {
                                newW = minSize
                                newH = newW / max(normRatio, 0.001)
                            }
                            if newH < minSize {
                                newH = minSize
                                newW = newH * normRatio
                            }
                            let finalCap = min(maxW / max(newW, 0.0001), maxH / max(newH, 0.0001), 1.0)
                            newW *= finalCap
                            newH *= finalCap

                            next.width = newW
                            next.height = newH
                            next.x = (corner == .topLeft || corner == .bottomLeft) ? (anchorX - newW) : anchorX
                            next.y = (corner == .topLeft || corner == .topRight) ? (anchorY - newH) : anchorY
                        } else {
                            switch corner {
                            case .topLeft:
                                next.x = min(max(start.x + dx, 0), start.x + start.width - 0.1)
                                next.y = min(max(start.y + dy, 0), start.y + start.height - 0.1)
                                next.width = start.x + start.width - next.x
                                next.height = start.y + start.height - next.y
                            case .topRight:
                                next.y = min(max(start.y + dy, 0), start.y + start.height - 0.1)
                                next.width = min(max(start.width + dx, 0.1), 1.0 - start.x)
                                next.height = start.y + start.height - next.y
                            case .bottomLeft:
                                next.x = min(max(start.x + dx, 0), start.x + start.width - 0.1)
                                next.width = start.x + start.width - next.x
                                next.height = min(max(start.height + dy, 0.1), 1.0 - start.y)
                            case .bottomRight:
                                next.width = min(max(start.width + dx, 0.1), 1.0 - start.x)
                                next.height = min(max(start.height + dy, 0.1), 1.0 - start.y)
                            }
                        }
                        next.clampToUnit()
                        var r = viewModel.activeEditRecipe
                        r.cropRect = next
                        viewModel.updateActiveEditRecipe(r, for: photo.id)
                    }
                    .onEnded { _ in
                        cropDragStartRect = nil
                    }
            )
    }

    private func cropCornerBrackets(in f: CGRect) -> Path {
        let len = min(18, min(f.width, f.height) * 0.25)
        var p = Path()
        // Top-left
        p.move(to: CGPoint(x: f.minX, y: f.minY + len)); p.addLine(to: CGPoint(x: f.minX, y: f.minY)); p.addLine(to: CGPoint(x: f.minX + len, y: f.minY))
        // Top-right
        p.move(to: CGPoint(x: f.maxX - len, y: f.minY)); p.addLine(to: CGPoint(x: f.maxX, y: f.minY)); p.addLine(to: CGPoint(x: f.maxX, y: f.minY + len))
        // Bottom-left
        p.move(to: CGPoint(x: f.minX, y: f.maxY - len)); p.addLine(to: CGPoint(x: f.minX, y: f.maxY)); p.addLine(to: CGPoint(x: f.minX + len, y: f.maxY))
        // Bottom-right
        p.move(to: CGPoint(x: f.maxX - len, y: f.maxY)); p.addLine(to: CGPoint(x: f.maxX, y: f.maxY)); p.addLine(to: CGPoint(x: f.maxX, y: f.maxY - len))
        return p
    }

    private func cropGuidePath(style: CropOverlayStyle, in f: CGRect) -> Path {
        var p = Path()
        switch style {
        case .ruleOfThirds:
            for i in 1...2 {
                let x = f.minX + f.width * CGFloat(i) / 3
                let y = f.minY + f.height * CGFloat(i) / 3
                p.move(to: CGPoint(x: x, y: f.minY)); p.addLine(to: CGPoint(x: x, y: f.maxY))
                p.move(to: CGPoint(x: f.minX, y: y)); p.addLine(to: CGPoint(x: f.maxX, y: y))
            }
        case .grid:
            for i in 1...5 {
                let x = f.minX + f.width * CGFloat(i) / 6
                let y = f.minY + f.height * CGFloat(i) / 6
                p.move(to: CGPoint(x: x, y: f.minY)); p.addLine(to: CGPoint(x: x, y: f.maxY))
                p.move(to: CGPoint(x: f.minX, y: y)); p.addLine(to: CGPoint(x: f.maxX, y: y))
            }
        case .diagonal:
            p.move(to: CGPoint(x: f.minX, y: f.minY)); p.addLine(to: CGPoint(x: f.maxX, y: f.maxY))
            p.move(to: CGPoint(x: f.maxX, y: f.minY)); p.addLine(to: CGPoint(x: f.minX, y: f.maxY))
        case .triangle:
            p.move(to: CGPoint(x: f.minX, y: f.maxY)); p.addLine(to: CGPoint(x: f.maxX, y: f.minY))
            let denom = max(f.width * f.width + f.height * f.height, 1.0)
            let t = (f.height * f.height) / denom
            let foot1 = CGPoint(x: f.minX + f.width * t, y: f.maxY - f.height * t)
            let foot2 = CGPoint(x: f.minX + f.width * (1.0 - t), y: f.maxY - f.height * (1.0 - t))
            p.move(to: CGPoint(x: f.minX, y: f.minY)); p.addLine(to: foot1)
            p.move(to: CGPoint(x: f.maxX, y: f.maxY)); p.addLine(to: foot2)
        case .goldenRatio:
            let g1: CGFloat = 0.382, g2: CGFloat = 0.618
            for g in [g1, g2] {
                p.move(to: CGPoint(x: f.minX + f.width * g, y: f.minY)); p.addLine(to: CGPoint(x: f.minX + f.width * g, y: f.maxY))
                p.move(to: CGPoint(x: f.minX, y: f.minY + f.height * g)); p.addLine(to: CGPoint(x: f.maxX, y: f.minY + f.height * g))
            }
        case .goldenSpiral:
            p.addPath(Self.goldenSpiralSubdivisions(in: f))
            p.addPath(Self.goldenSpiralPath(in: f))
        case .center:
            p.move(to: CGPoint(x: f.midX, y: f.minY)); p.addLine(to: CGPoint(x: f.midX, y: f.maxY))
            p.move(to: CGPoint(x: f.minX, y: f.midY)); p.addLine(to: CGPoint(x: f.maxX, y: f.midY))
        }
        return p
    }

    static func goldenSpiralPath(in f: CGRect) -> Path {
        var p = Path()
        guard f.width > 0, f.height > 0 else { return p }
        let invPhi: CGFloat = (sqrt(5.0) - 1.0) / 2.0
        let k: CGFloat = 4.0 * (sqrt(2.0) - 1.0) / 3.0
        var r = f
        p.move(to: CGPoint(x: r.minX, y: r.maxY))

        for iter in 0..<10 {
            guard r.width > 0.5, r.height > 0.5 else { break }
            switch iter % 4 {
            case 0: // Left golden slice
                let splitX = r.minX + r.width * invPhi
                let w = splitX - r.minX
                let h = r.height
                p.addCurve(
                    to: CGPoint(x: splitX, y: r.minY),
                    control1: CGPoint(x: r.minX, y: r.maxY - k * h),
                    control2: CGPoint(x: splitX - k * w, y: r.minY)
                )
                r = CGRect(x: splitX, y: r.minY, width: r.maxX - splitX, height: r.height)
            case 1: // Top golden slice
                let splitY = r.minY + r.height * invPhi
                let w = r.width
                let h = splitY - r.minY
                p.addCurve(
                    to: CGPoint(x: r.maxX, y: splitY),
                    control1: CGPoint(x: r.minX + k * w, y: r.minY),
                    control2: CGPoint(x: r.maxX, y: splitY - k * h)
                )
                r = CGRect(x: r.minX, y: splitY, width: r.width, height: r.maxY - splitY)
            case 2: // Right golden slice
                let splitX = r.maxX - r.width * invPhi
                let w = r.maxX - splitX
                let h = r.height
                p.addCurve(
                    to: CGPoint(x: splitX, y: r.maxY),
                    control1: CGPoint(x: r.maxX, y: r.minY + k * h),
                    control2: CGPoint(x: splitX + k * w, y: r.maxY)
                )
                r = CGRect(x: r.minX, y: r.minY, width: splitX - r.minX, height: r.height)
            default: // Bottom golden slice
                let splitY = r.maxY - r.height * invPhi
                let w = r.width
                let h = r.maxY - splitY
                p.addCurve(
                    to: CGPoint(x: r.minX, y: splitY),
                    control1: CGPoint(x: r.maxX - k * w, y: r.maxY),
                    control2: CGPoint(x: r.minX, y: splitY + k * h)
                )
                r = CGRect(x: r.minX, y: r.minY, width: r.width, height: splitY - r.minY)
            }
        }
        return p
    }

    static func goldenSpiralSubdivisions(in f: CGRect) -> Path {
        var p = Path()
        guard f.width > 0, f.height > 0 else { return p }
        let invPhi: CGFloat = (sqrt(5.0) - 1.0) / 2.0
        var r = f

        for iter in 0..<10 {
            guard r.width > 0.5, r.height > 0.5 else { break }
            switch iter % 4 {
            case 0:
                let splitX = r.minX + r.width * invPhi
                p.move(to: CGPoint(x: splitX, y: r.minY)); p.addLine(to: CGPoint(x: splitX, y: r.maxY))
                r = CGRect(x: splitX, y: r.minY, width: r.maxX - splitX, height: r.height)
            case 1:
                let splitY = r.minY + r.height * invPhi
                p.move(to: CGPoint(x: r.minX, y: splitY)); p.addLine(to: CGPoint(x: r.maxX, y: splitY))
                r = CGRect(x: r.minX, y: splitY, width: r.width, height: r.maxY - splitY)
            case 2:
                let splitX = r.maxX - r.width * invPhi
                p.move(to: CGPoint(x: splitX, y: r.minY)); p.addLine(to: CGPoint(x: splitX, y: r.maxY))
                r = CGRect(x: r.minX, y: r.minY, width: splitX - r.minX, height: r.height)
            default:
                let splitY = r.maxY - r.height * invPhi
                p.move(to: CGPoint(x: r.minX, y: splitY)); p.addLine(to: CGPoint(x: r.maxX, y: splitY))
                r = CGRect(x: r.minX, y: r.minY, width: r.width, height: splitY - r.minY)
            }
        }
        return p
    }

    private func objectSelectOverlay(layer: SelectiveMaskLayer, rect: CGRect) -> some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onEnded { val in
                            let nx = min(max(Double(val.location.x / max(rect.width, 1)), 0), 1)
                            let ny = min(max(Double(val.location.y / max(rect.height, 1)), 0), 1)
                            viewModel.addObjectSelectPoint(NormalizedPoint(x: nx, y: ny), to: layer.id)
                        }
                )

            ForEach(Array(layer.objectPoints.enumerated()), id: \.offset) { _, pt in
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 10 * invZoom, height: 10 * invZoom)
                    .overlay(Circle().stroke(Color.white, lineWidth: 1.5 * invZoom))
                    .position(x: pt.x * rect.width, y: pt.y * rect.height)
                    .allowsHitTesting(false)
            }
        }
    }

    private func retouchOverlay(rect: CGRect) -> some View {
        let minDim = min(rect.width, rect.height)
        let cursorDiameter = max(8, CGFloat(viewModel.retouchBrushSize) * minDim * 2.0)

        return ZStack {
            if !currentStrokePoints.isEmpty {
                Canvas { ctx, size in
                    var path = Path()
                    for (idx, pt) in currentStrokePoints.enumerated() {
                        let p = CGPoint(x: pt.x * size.width, y: pt.y * size.height)
                        if idx == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    }
                    let color = viewModel.retouchMode == .repair ? Color.green.opacity(0.45) : Color.cyan.opacity(0.45)
                    ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: cursorDiameter, lineCap: .round, lineJoin: .round))
                }
                .allowsHitTesting(false)
            }

            if viewModel.retouchMode == .clone, let src = viewModel.cloneSourcePoint {
                Image(systemName: "plus.circle")
                    .font(.system(size: 16 * invZoom, weight: .bold))
                    .foregroundStyle(Color.cyan)
                    .shadow(color: .black.opacity(0.7), radius: 2 * invZoom)
                    .position(x: src.x * rect.width, y: src.y * rect.height)
                    .allowsHitTesting(false)
            }

            if let hover = hoverLocation {
                Circle()
                    .stroke(viewModel.retouchMode == .repair ? Color.green : Color.cyan, lineWidth: 1.3 * invZoom)
                    .frame(width: cursorDiameter, height: cursorDiameter)
                    .position(hover)
                    .allowsHitTesting(false)
            }

            Color.clear
                .contentShape(Rectangle())
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let loc): hoverLocation = loc
                    case .ended: hoverLocation = nil
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { val in
                            hoverLocation = val.location
                            if NSEvent.modifierFlags.contains(.option) && viewModel.retouchMode == .clone {
                                return
                            }
                            let nx = min(max(Double(val.location.x / max(rect.width, 1)), 0), 1)
                            let ny = min(max(Double(val.location.y / max(rect.height, 1)), 0), 1)
                            currentStrokePoints.append(NormalizedPoint(x: nx, y: ny))
                        }
                        .onEnded { val in
                            let nx = min(max(Double(val.startLocation.x / max(rect.width, 1)), 0), 1)
                            let ny = min(max(Double(val.startLocation.y / max(rect.height, 1)), 0), 1)
                            if NSEvent.modifierFlags.contains(.option) && viewModel.retouchMode == .clone {
                                viewModel.cloneSourcePoint = NormalizedPoint(x: nx, y: ny)
                                currentStrokePoints.removeAll()
                                return
                            }
                            if !currentStrokePoints.isEmpty {
                                if viewModel.retouchMode == .repair {
                                    viewModel.appendRepairStroke(
                                        RepairStroke(
                                            points: currentStrokePoints,
                                            radius: viewModel.retouchBrushSize,
                                            softness: viewModel.retouchBrushSoftness
                                        )
                                    )
                                } else if let src = viewModel.cloneSourcePoint, let first = currentStrokePoints.first {
                                    let offset = NormalizedPoint(x: src.x - first.x, y: src.y - first.y)
                                    viewModel.appendCloneStroke(
                                        CloneStroke(
                                            points: currentStrokePoints,
                                            sourceOffset: offset,
                                            radius: viewModel.retouchBrushSize,
                                            softness: viewModel.retouchBrushSoftness,
                                            opacity: viewModel.retouchBrushOpacity
                                        )
                                    )
                                }
                                currentStrokePoints.removeAll()
                            }
                        }
                )
        }
    }

    private func handleDot(at point: CGPoint, color: Color, onDrag: @escaping (CGPoint) -> Void) -> some View {
        Circle()
            .fill(color)
            .overlay(Circle().stroke(Color.black.opacity(0.45), lineWidth: 1 * invZoom))
            .frame(width: 14 * invZoom, height: 14 * invZoom)
            .shadow(color: .black.opacity(0.5), radius: 2 * invZoom)
            .position(point)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { val in onDrag(val.location) }
            )
    }
}

private extension Color {
    static let amberFallback = Color(red: 1.0, green: 0.72, blue: 0.16)
}
