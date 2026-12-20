//
//  PhotomatorControls.swift
//  DuckSort
//
//  Photomator-faithful dark pro UI controls matching the reference screenshots:
//  - `PhotomatorCard` (title + optional ML badge + reset + blue toggle switch)
//  - `PhotomatorGradientSlider` (colored gradient track + vertical pill thumb)
//  - `ColorWheelControl` (circular wheel + curved sat/luma side arcs)
//  - `LevelsControl` (channel dropdown + histogram + draggable triangles)
//  - `CurvesControl` (4x4 grid + histogram + interactive control points)
//  - `SelectiveColorControl` (hue spectrum bar + 8 swatch tabs + HSL sliders)
//  - `FloatingHistogramHUD` (top-left compact RGB histogram overlay)
//

import SwiftUI

// MARK: - Photomator Card

struct PhotomatorCard<Content: View>: View {
    let title: String
    @Binding var isEnabled: Bool
    var showML: Bool = false
    var isModified: Bool = false
    var onML: (() -> Void)? = nil
    var onReset: (() -> Void)? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: isEnabled ? 10 : 0) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if isModified, let onReset {
                    Button(action: onReset) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.65))
                    }
                    .buttonStyle(.plain)
                    .help("Reset \(title)")
                }

                if showML, let onML {
                    Button(action: onML) {
                        Text("ML")
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Auto-adjust \(title)")
                }

                Toggle("", isOn: $isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .tint(Color.accentColor)
            }
            .contentShape(Rectangle())

            if isEnabled {
                content()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(0.09), lineWidth: 0.8)
        )
    }
}

// MARK: - Photomator Gradient Slider

struct PhotomatorGradientSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var suffix: String = "%"
    var resetValue: Double = 0
    var decimals: Int = 0
    var trackColors: [Color]? = nil
    var showCenterTick: Bool = true
    var leadingIcon: String? = nil
    var trailingIcon: String? = nil
    var onEditingChanged: (() -> Void)? = nil

    private var formattedValue: String {
        if decimals > 0 {
            return String(format: "%.\(decimals)f%@", value, suffix)
        }
        return "\(Int(value.rounded()))\(suffix)"
    }

    private var normalized: Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return min(max((value - range.lowerBound) / span, 0), 1)
    }

    private var isCenteredZero: Bool {
        showCenterTick && range.lowerBound < 0 && range.upperBound > 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(.white.opacity(0.86))
                Spacer()
                Text(formattedValue)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(abs(value - resetValue) > (decimals > 0 ? 0.005 : 0.4) ? .white : .white.opacity(0.55))
                    .monospacedDigit()
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                value = resetValue
                onEditingChanged?()
            }

            HStack(spacing: 6) {
                if let leadingIcon {
                    Image(systemName: leadingIcon)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.55))
                }
                GeometryReader { geo in
                    let w = geo.size.width
                    let thumbX = w * CGFloat(normalized)

                    ZStack(alignment: .leading) {
                        // Track
                        if let trackColors {
                            Capsule()
                                .fill(LinearGradient(colors: trackColors, startPoint: .leading, endPoint: .trailing))
                                .frame(height: 4)
                        } else {
                            Capsule()
                                .fill(Color.white.opacity(0.2))
                                .frame(height: 4)
                        }

                        // Optional center zero notch
                        if isCenteredZero {
                            Rectangle()
                                .fill(Color.white.opacity(0.35))
                                .frame(width: 1, height: 8)
                                .position(x: w * 0.5, y: geo.size.height * 0.5)
                        }

                        // Vertical pill thumb (Photomator style)
                        Capsule()
                            .fill(Color(white: 0.72))
                            .overlay(Capsule().stroke(Color.black.opacity(0.35), lineWidth: 0.5))
                            .frame(width: 7, height: 14)
                            .shadow(color: .black.opacity(0.45), radius: 1.5, y: 1)
                            .position(x: max(3.5, min(w - 3.5, thumbX)), y: geo.size.height * 0.5)
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { drag in
                                let frac = min(max(Double(drag.location.x / max(w, 1)), 0), 1)
                                value = range.lowerBound + frac * (range.upperBound - range.lowerBound)
                            }
                            .onEnded { _ in
                                onEditingChanged?()
                            }
                    )
                    .onTapGesture(count: 2) {
                        value = resetValue
                        onEditingChanged?()
                    }
                }
                .frame(height: 16)

                if let trailingIcon {
                    Image(systemName: trailingIcon)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
        }
        .help("Double-click \(title) to reset")
    }
}

// MARK: - Photomator 3-Way Color Wheel Control (Screenshot 6)

struct ColorWheelControl: View {
    let label: String
    @Binding var value: ColorWheelValue

    private let wheelSize: CGFloat = 108

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                // Left arc: Saturation / Intensity
                ArcSliderShape(startAngle: .degrees(145), endAngle: .degrees(215))
                    .stroke(Color.white.opacity(0.18), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .frame(width: wheelSize + 30, height: wheelSize + 30)

                ArcSliderShape(
                    startAngle: .degrees(215),
                    endAngle: .degrees(215 - 70 * (value.saturation / 100.0))
                )
                .stroke(Color.red.opacity(0.85), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .frame(width: wheelSize + 30, height: wheelSize + 30)

                // Right arc: Luminance
                ArcSliderShape(startAngle: .degrees(-35), endAngle: .degrees(35))
                    .stroke(Color.white.opacity(0.18), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .frame(width: wheelSize + 30, height: wheelSize + 30)

                let lumaFrac = (value.luminance + 100.0) / 200.0
                ArcSliderShape(
                    startAngle: .degrees(35),
                    endAngle: .degrees(35 - 70 * lumaFrac)
                )
                .stroke(Color.white.opacity(0.75), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .frame(width: wheelSize + 30, height: wheelSize + 30)

                // Main Color Wheel
                Canvas { ctx, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let radius = min(size.width, size.height) / 2
                    let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                    let colors = (0...12).map { Color(hue: Double($0) / 12.0, saturation: 0.72, brightness: 0.78) }
                    ctx.fill(
                        Path(ellipseIn: rect),
                        with: .conicGradient(Gradient(colors: colors), center: center)
                    )
                    ctx.fill(
                        Path(ellipseIn: rect),
                        with: .radialGradient(
                            Gradient(colors: [Color(white: 0.25), Color.clear]),
                            center: center,
                            startRadius: 0,
                            endRadius: radius
                        )
                    )
                    ctx.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(0.15)), lineWidth: 1)

                    // Crosshair at center
                    var ch = Path()
                    ch.move(to: CGPoint(x: center.x - 10, y: center.y))
                    ch.addLine(to: CGPoint(x: center.x + 10, y: center.y))
                    ch.move(to: CGPoint(x: center.x, y: center.y - 10))
                    ch.addLine(to: CGPoint(x: center.x, y: center.y + 10))
                    ctx.stroke(ch, with: .color(.white.opacity(0.35)), lineWidth: 0.8)

                    // Draggable puck
                    let rad = value.hue * .pi / 180.0
                    let r = radius * CGFloat(value.saturation / 100.0)
                    let px = center.x + CGFloat(cos(rad)) * r
                    let py = center.y + CGFloat(sin(rad)) * r
                    let puckRect = CGRect(x: px - 7, y: py - 7, width: 14, height: 14)
                    ctx.fill(Path(ellipseIn: puckRect), with: .color(.white))
                    ctx.stroke(Path(ellipseIn: puckRect), with: .color(.black.opacity(0.4)), lineWidth: 1)
                }
                .frame(width: wheelSize, height: wheelSize)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            let cx = wheelSize / 2
                            let cy = wheelSize / 2
                            let dx = drag.location.x - cx
                            let dy = drag.location.y - cy
                            let dist = min(hypot(dx, dy), cx)
                            var deg = atan2(Double(dy), Double(dx)) * 180.0 / .pi
                            if deg < 0 { deg += 360 }
                            value.hue = deg
                            value.saturation = Double(dist / cx) * 100.0
                        }
                )
                .onTapGesture(count: 2) {
                    value = ColorWheelValue()
                }

                // Reset icon top-right
                if !value.isIdentity {
                    Button {
                        value = ColorWheelValue()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .buttonStyle(.plain)
                    .offset(x: wheelSize * 0.62, y: -wheelSize * 0.44)
                }
            }
            .frame(height: wheelSize + 24)

            // Compact inline Saturation / Luminance fine sliders
            PhotomatorGradientSlider(title: "Luminance", value: $value.luminance, range: -100...100)

            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.8))
        }
    }
}

private struct ArcSliderShape: Shape {
    let startAngle: Angle
    let endAngle: Angle

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        let cw = endAngle.degrees < startAngle.degrees
        path.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: cw)
        return path
    }
}

// MARK: - Selective Color 8-Band Control (Screenshot 5)

struct SelectiveColorControl: View {
    @Binding var settings: SelectiveColorSettings
    let histogram: HistogramData?
    var selectedBand: Binding<SelectiveColorBand>? = nil
    @State private var localBand: SelectiveColorBand = .red

    private var activeBand: SelectiveColorBand {
        selectedBand?.wrappedValue ?? localBand
    }

    private func setActiveBand(_ band: SelectiveColorBand) {
        if let selectedBand {
            selectedBand.wrappedValue = band
        } else {
            localBand = band
        }
    }

    private func swatchColor(_ band: SelectiveColorBand) -> Color {
        switch band {
        case .red:     return Color(red: 1.0, green: 0.25, blue: 0.22)
        case .orange:  return Color(red: 1.0, green: 0.60, blue: 0.18)
        case .yellow:  return Color(red: 1.0, green: 0.90, blue: 0.22)
        case .green:   return Color(red: 0.28, green: 0.90, blue: 0.30)
        case .cyan:    return Color(red: 0.20, green: 0.88, blue: 0.92)
        case .blue:    return Color(red: 0.20, green: 0.45, blue: 1.0)
        case .purple:  return Color(red: 0.58, green: 0.35, blue: 1.0)
        case .magenta: return Color(red: 1.0, green: 0.30, blue: 0.86)
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            // 64-bin Hue Spectrum Bar
            Canvas { ctx, size in
                let bins = histogram?.hueSpectrum ?? Array(repeating: 0.18, count: 64)
                let barW = size.width / CGFloat(max(bins.count, 1))
                for (idx, val) in bins.enumerated() {
                    let h = max(2, size.height * CGFloat(val))
                    let rect = CGRect(x: CGFloat(idx) * barW, y: size.height - h, width: max(1, barW - 1), height: h)
                    let col = Color(hue: Double(idx) / Double(bins.count), saturation: 0.8, brightness: 0.9)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 0.5), with: .color(col.opacity(0.85)))
                }
            }
            .frame(height: 54)
            .padding(6)
            .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 8))

            // 8 colored swatch pill tabs
            HStack(spacing: 2) {
                ForEach(SelectiveColorBand.allCases) { band in
                    let isSelected = activeBand == band
                    Button {
                        setActiveBand(band)
                    } label: {
                        RoundedRectangle(cornerRadius: 3.5)
                            .fill(swatchColor(band))
                            .frame(width: 13, height: 13)
                            .padding(.vertical, 5)
                            .frame(maxWidth: .infinity)
                            .background(
                                isSelected ? Color.accentColor : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))

            let bandColor = swatchColor(activeBand)
            let bandBinding = Binding<HSLBandAdjustment>(
                get: { settings[activeBand] },
                set: { settings[activeBand] = $0 }
            )

            PhotomatorGradientSlider(
                title: "Hue",
                value: bandBinding.hue,
                range: EditSliderRange.bipolar,
                trackColors: [.purple, .pink, bandColor, .orange, .yellow]
            )
            PhotomatorGradientSlider(
                title: "Saturation",
                value: bandBinding.saturation,
                range: EditSliderRange.bipolar,
                trackColors: [.gray.opacity(0.5), bandColor]
            )
            PhotomatorGradientSlider(
                title: "Brightness",
                value: bandBinding.luminance,
                range: EditSliderRange.bipolar,
                trackColors: [bandColor.opacity(0.25), bandColor, .white.opacity(0.85)]
            )
        }
    }
}

// MARK: - Levels Control (Screenshot 8)

struct LevelsControl: View {
    @Binding var levels: LevelsSettings
    let histogram: HistogramData?
    @State private var channel: LevelsTargetChannel = .rgb
    @State private var activeHandle: Handle? = nil

    private enum Handle {
        case black, mid, white
    }

    var body: some View {
        let chBinding = Binding<LevelsChannel>(
            get: { levels[channel] },
            set: { levels[channel] = $0 }
        )

        VStack(spacing: 8) {
            Picker("Channel", selection: $channel) {
                ForEach(LevelsTargetChannel.allCases) { ch in
                    Text(ch.rawValue).tag(ch)
                }
            }
            .labelsHidden()
            .controlSize(.small)

            HistogramCanvasView(histogram: histogram, height: 70)
                .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))

            // Single unified track gesture for Black / Mid / White handles
            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                let h = geo.size.height
                let c = chBinding.wrappedValue
                let pad: CGFloat = 6
                let usableW = max(w - pad * 2, 1)
                let xFor: (Double) -> CGFloat = { pad + usableW * CGFloat(min(max($0, 0), 1)) }

                ZStack {
                    Capsule()
                        .fill(Color.white.opacity(0.18))
                        .frame(height: 2)
                        .padding(.horizontal, pad)

                    Image(systemName: "arrowtriangle.up.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(white: 0.28))
                        .shadow(color: .black.opacity(0.6), radius: 1)
                        .position(x: xFor(c.black), y: h * 0.5)

                    Image(systemName: "arrowtriangle.up.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(white: 0.62))
                        .shadow(color: .black.opacity(0.6), radius: 1)
                        .position(x: xFor(c.mid), y: h * 0.5)

                    Image(systemName: "arrowtriangle.up.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 1)
                        .position(x: xFor(c.white), y: h * 0.5)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            let current = chBinding.wrappedValue
                            let handle: Handle
                            if let existing = activeHandle {
                                handle = existing
                            } else {
                                let dB = abs(drag.startLocation.x - xFor(current.black))
                                let dM = abs(drag.startLocation.x - xFor(current.mid))
                                let dW = abs(drag.startLocation.x - xFor(current.white))
                                if dB <= dM && dB <= dW {
                                    handle = .black
                                } else if dW <= dM {
                                    handle = .white
                                } else {
                                    handle = .mid
                                }
                                activeHandle = handle
                            }
                            let f = min(max(Double((drag.location.x - pad) / usableW), 0), 1)
                            var updated = current
                            switch handle {
                            case .black:
                                updated.black = min(f, updated.white - 0.05)
                            case .mid:
                                updated.mid = min(max(f, 0.05), 0.95)
                            case .white:
                                updated.white = max(f, updated.black + 0.05)
                            }
                            chBinding.wrappedValue = updated
                        }
                        .onEnded { _ in
                            activeHandle = nil
                        }
                )
            }
            .frame(height: 20)
        }
    }
}

// MARK: - Curves Control (Screenshot 10)

struct CurvesControl: View {
    @Binding var curves: CurvesSettings
    let histogram: HistogramData?
    @State private var channel: CurvesTargetChannel = .rgb
    @State private var draggingIndex: Int? = nil

    private var isChannelModified: Bool {
        let pts = curves[channel].sorted { $0.x < $1.x }
        guard pts.count == 2 else { return true }
        return abs(pts[0].x) > 0.001 || abs(pts[0].y) > 0.001
            || abs(pts[1].x - 1.0) > 0.001 || abs(pts[1].y - 1.0) > 0.001
    }

    var body: some View {
        let pts = curves[channel].sorted { $0.x < $1.x }
        let samples = PhotoEditRenderer.evaluateMonotoneCurve(pts, samples: 96)
        let pad: CGFloat = 6

        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Picker("Channel", selection: $channel) {
                    ForEach(CurvesTargetChannel.allCases) { ch in
                        Text(ch.rawValue).tag(ch)
                    }
                }
                .labelsHidden()
                .controlSize(.small)

                if isChannelModified {
                    Button {
                        curves[channel] = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)]
                        draggingIndex = nil
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .frame(width: 22, height: 22)
                            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .help("Reset \(channel.rawValue) curve (Option-click an interior point to delete)")
                }
            }

            GeometryReader { geo in
                let innerW = max(geo.size.width - pad * 2, 1)
                let innerH = max(geo.size.height - pad * 2, 1)
                let pointPos: (CurvePoint) -> CGPoint = { pt in
                    CGPoint(x: pad + pt.x * innerW, y: pad + (1 - pt.y) * innerH)
                }

                ZStack {
                    HistogramCanvasView(histogram: histogram, height: innerH, mono: true)
                        .frame(width: innerW, height: innerH)
                        .position(x: pad + innerW * 0.5, y: pad + innerH * 0.5)
                        .opacity(0.32)

                    // 4x4 grid + identity diagonal
                    Path { p in
                        for i in 0...4 {
                            let fx = pad + innerW * CGFloat(i) / 4
                            let fy = pad + innerH * CGFloat(i) / 4
                            p.move(to: CGPoint(x: fx, y: pad))
                            p.addLine(to: CGPoint(x: fx, y: pad + innerH))
                            p.move(to: CGPoint(x: pad, y: fy))
                            p.addLine(to: CGPoint(x: pad + innerW, y: fy))
                        }
                    }
                    .stroke(Color.white.opacity(0.10), lineWidth: 0.7)

                    Path { p in
                        p.move(to: CGPoint(x: pad, y: pad + innerH))
                        p.addLine(to: CGPoint(x: pad + innerW, y: pad))
                    }
                    .stroke(Color.white.opacity(0.16), style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))

                    // Smooth monotone spline curve
                    Path { p in
                        guard samples.count >= 2 else { return }
                        for (i, yVal) in samples.enumerated() {
                            let nx = Double(i) / Double(samples.count - 1)
                            let pt = pointPos(CurvePoint(x: nx, y: Double(yVal)))
                            if i == 0 {
                                p.move(to: pt)
                            } else {
                                p.addLine(to: pt)
                            }
                        }
                    }
                    .stroke(lineColor(for: channel), lineWidth: 1.9)

                    // Control points (visual only; unified gesture below handles all drags/clicks)
                    ForEach(Array(pts.enumerated()), id: \.offset) { idx, pt in
                        let isActive = draggingIndex == idx
                        Circle()
                            .fill(isActive ? Color.accentColor : Color.white)
                            .frame(width: isActive ? 11 : 9, height: isActive ? 11 : 9)
                            .overlay(Circle().stroke(Color.black.opacity(0.45), lineWidth: 0.8))
                            .shadow(color: .black.opacity(0.55), radius: 1.5)
                            .position(pointPos(pt))
                            .allowsHitTesting(false)
                    }
                }
                .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.white.opacity(0.08), lineWidth: 0.7)
                )
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            var updated = pts
                            if draggingIndex == nil {
                                // Check if grabbing an existing point within 16pt
                                var bestIdx: Int? = nil
                                var bestDist: CGFloat = 16
                                for (idx, pt) in updated.enumerated() {
                                    let p = pointPos(pt)
                                    let d = hypot(drag.startLocation.x - p.x, drag.startLocation.y - p.y)
                                    if d < bestDist {
                                        bestDist = d
                                        bestIdx = idx
                                    }
                                }
                                if let hit = bestIdx {
                                    // Option-click deletes interior points
                                    if NSEvent.modifierFlags.contains(.option),
                                       hit > 0, hit < updated.count - 1 {
                                        updated.remove(at: hit)
                                        curves[channel] = updated
                                        draggingIndex = nil
                                        return
                                    }
                                    draggingIndex = hit
                                } else if updated.count < 9 {
                                    let nx = min(max(Double((drag.startLocation.x - pad) / innerW), 0.02), 0.98)
                                    let ny = min(max(1.0 - Double((drag.startLocation.y - pad) / innerH), 0), 1)
                                    let newPt = CurvePoint(x: nx, y: ny)
                                    let insertIdx = updated.firstIndex(where: { $0.x > nx }) ?? updated.count
                                    updated.insert(newPt, at: insertIdx)
                                    draggingIndex = insertIdx
                                    curves[channel] = updated
                                } else {
                                    return
                                }
                            }

                            guard let idx = draggingIndex, idx >= 0, idx < updated.count else { return }
                            let rawX = Double((drag.location.x - pad) / innerW)
                            let rawY = 1.0 - Double((drag.location.y - pad) / innerH)
                            let ny = min(max(rawY, 0), 1)
                            let nx: Double
                            if idx == 0 {
                                nx = 0.0
                            } else if idx == updated.count - 1 {
                                nx = 1.0
                            } else {
                                let lo = updated[idx - 1].x + 0.015
                                let hi = updated[idx + 1].x - 0.015
                                nx = min(max(rawX, lo), max(lo, hi))
                            }
                            updated[idx] = CurvePoint(x: nx, y: ny)
                            curves[channel] = updated
                        }
                        .onEnded { _ in
                            draggingIndex = nil
                        }
                )
            }
            .frame(height: 158)
        }
        .onChange(of: channel) { _, _ in
            draggingIndex = nil
        }
    }

    private func lineColor(for ch: CurvesTargetChannel) -> Color {
        switch ch {
        case .rgb:   return .white
        case .red:   return .red
        case .green: return .green
        case .blue:  return .blue
        }
    }
}

// MARK: - Histogram Canvas & Floating HUD

struct HistogramCanvasView: View {
    let histogram: HistogramData?
    var height: CGFloat = 64
    var mono: Bool = false

    var body: some View {
        Canvas { ctx, size in
            guard let hist = histogram else { return }
            func drawChannel(_ bins: [Float], color: Color) {
                guard bins.count > 1 else { return }
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height))
                let step = size.width / CGFloat(bins.count - 1)
                for (i, v) in bins.enumerated() {
                    let y = size.height - CGFloat(v) * size.height * 0.92
                    path.addLine(to: CGPoint(x: CGFloat(i) * step, y: y))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.closeSubpath()
                ctx.fill(path, with: .color(color.opacity(mono ? 0.35 : 0.25)))
                ctx.stroke(path, with: .color(color.opacity(mono ? 0.55 : 0.85)), lineWidth: 0.9)
            }
            if mono {
                drawChannel(hist.luma, color: .white)
            } else {
                drawChannel(hist.red, color: .red)
                drawChannel(hist.green, color: .green)
                drawChannel(hist.blue, color: .blue)
            }
        }
        .frame(height: height)
    }
}

struct FloatingHistogramHUD: View {
    let histogram: HistogramData?

    var body: some View {
        VStack(spacing: 4) {
            HistogramCanvasView(histogram: histogram, height: 68)
                .frame(width: 176)
            HStack {
                Text("RGB Histogram")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.72))
                Spacer()
            }
            .frame(width: 176)
        }
        .padding(8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.white.opacity(0.16), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
    }
}
