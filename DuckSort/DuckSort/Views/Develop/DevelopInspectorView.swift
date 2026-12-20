//
//  DevelopInspectorView.swift
//  DuckSort
//
//  Photomator-inspired non-destructive Develop inspector sidebar.
//  Calibrated ranges: Exposure ±200% with soft filmic roll-off;
//  all other bipolar sliders ±100%; unipolar sliders 0...100%.
//

import SwiftUI

struct DevelopInspectorView: View {
    @ObservedObject var viewModel: PhotoLibraryViewModel
    let photo: PhotoSet

    @State private var showLightness = true
    @State private var showColor = true
    @State private var showDetail = false
    @State private var showMasks = true
    @State private var showGeometry = false

    private var recipeBinding: Binding<PhotoEditRecipe> {
        Binding(
            get: { viewModel.activeEditRecipe },
            set: { viewModel.updateActiveEditRecipe($0, for: photo.id) }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.s14) {
                // Source master badge (RAW+JPEG always shows editing RAW)
                if let master = photo.preferredEditMasterURL {
                    HStack(spacing: Theme.Space.s6) {
                        Image(systemName: "photo.badge.checkmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.Color.accent)
                        Text("Editing \(master.lastPathComponent)")
                            .font(Theme.Font.caption2)
                            .foregroundStyle(Theme.Color.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        if photo.hasDuckEdit {
                            Text("EDITED")
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .foregroundStyle(Theme.Color.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Theme.Color.accent.opacity(0.15), in: Capsule())
                        }
                    }
                    .padding(.horizontal, Theme.Space.s10)
                    .padding(.vertical, 5)
                    .background(Theme.Color.surfaceRaised.opacity(0.45), in: RoundedRectangle(cornerRadius: Theme.Radius.m))
                }

                // Auto Enhance & Quick Actions
                topActionBar

                // Presets Strip
                presetsStrip

                // Lightness (Exposure ±200%, rest ±100% / 0...100%)
                collapsibleCard("Lightness", icon: "sun.max.fill", isExpanded: $showLightness) {
                    VStack(spacing: Theme.Space.s8) {
                        DevelopSliderRow(title: "Exposure", value: recipeBinding.exposure, range: EditSliderRange.exposure, suffix: "%")
                        DevelopSliderRow(title: "Brightness", value: recipeBinding.brightness, range: EditSliderRange.bipolar, suffix: "%")
                        DevelopSliderRow(title: "Contrast", value: recipeBinding.contrast, range: EditSliderRange.bipolar, suffix: "%")
                        DevelopSliderRow(title: "Highlights", value: recipeBinding.highlights, range: EditSliderRange.bipolar, suffix: "%")
                        DevelopSliderRow(title: "Shadows", value: recipeBinding.shadows, range: EditSliderRange.bipolar, suffix: "%")
                        DevelopSliderRow(title: "Whites", value: recipeBinding.whites, range: EditSliderRange.bipolar, suffix: "%")
                        DevelopSliderRow(title: "Black Point", value: recipeBinding.blackPoint, range: EditSliderRange.bipolar, suffix: "%")
                        DevelopSliderRow(title: "Texture", value: recipeBinding.texture, range: EditSliderRange.bipolar, suffix: "%")
                        DevelopSliderRow(title: "Clarity", value: recipeBinding.clarity, range: EditSliderRange.bipolar, suffix: "%")
                        DevelopSliderRow(title: "Fade", value: recipeBinding.fade, range: EditSliderRange.unipolar, suffix: "%")
                    }
                }

                // Color & White Balance
                collapsibleCard("Color", icon: "paintpalette.fill", isExpanded: $showColor) {
                    VStack(spacing: Theme.Space.s8) {
                        DevelopSliderRow(title: "Temperature", value: recipeBinding.temperature, range: EditSliderRange.bipolar, suffix: "%")
                        DevelopSliderRow(title: "Tint", value: recipeBinding.tint, range: EditSliderRange.bipolar, suffix: "%")
                        DevelopSliderRow(title: "Vibrance", value: recipeBinding.vibrance, range: EditSliderRange.bipolar, suffix: "%")
                        DevelopSliderRow(title: "Saturation", value: recipeBinding.saturation, range: EditSliderRange.bipolar, suffix: "%")
                        DevelopSliderRow(title: "Hue", value: recipeBinding.hue, range: EditSliderRange.bipolar, suffix: "%")

                        Divider().padding(.vertical, 2)

                        Toggle("Black & White", isOn: recipeBinding.blackAndWhite.isEnabled)
                            .font(Theme.Font.caption)
                            .toggleStyle(.switch)
                            .controlSize(.mini)

                        if viewModel.activeEditRecipe.blackAndWhite.isEnabled {
                            DevelopSliderRow(title: "B&W Red", value: recipeBinding.blackAndWhite.red, range: EditSliderRange.bipolar, suffix: "%")
                            DevelopSliderRow(title: "B&W Green", value: recipeBinding.blackAndWhite.green, range: EditSliderRange.bipolar, suffix: "%")
                            DevelopSliderRow(title: "B&W Blue", value: recipeBinding.blackAndWhite.blue, range: EditSliderRange.bipolar, suffix: "%")
                            DevelopSliderRow(title: "B&W Contrast", value: recipeBinding.blackAndWhite.contrast, range: EditSliderRange.bipolar, suffix: "%")
                        }

                        DevelopSliderRow(title: "Monochrome", value: recipeBinding.monochromeIntensity, range: EditSliderRange.unipolar, suffix: "%")
                        Toggle("Invert Colors", isOn: recipeBinding.invertColors)
                            .font(Theme.Font.caption)
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                    }
                }

                // Selective Masks (Subject, Sky, Background, People, Faces, Gradients, Inverted Vignette, Ranges)
                masksSection

                // Vignette & Detail
                collapsibleCard("Vignette & Detail", icon: "circle.lefthalf.filled", isExpanded: $showDetail) {
                    VStack(spacing: Theme.Space.s8) {
                        DevelopSliderRow(
                            title: viewModel.activeEditRecipe.vignette > 0 ? "Vignette (Inv)" : "Vignette",
                            value: recipeBinding.vignette,
                            range: EditSliderRange.bipolar,
                            suffix: "%"
                        )
                        DevelopSliderRow(title: "Softness", value: recipeBinding.vignetteSoftness, range: EditSliderRange.unipolar, suffix: "%")
                        DevelopSliderRow(title: "Black Point", value: recipeBinding.vignetteBlackPoint, range: EditSliderRange.unipolar, suffix: "%")
                        Divider().padding(.vertical, 2)
                        DevelopSliderRow(title: "Sharpen", value: recipeBinding.sharpen, range: EditSliderRange.unipolar, suffix: "%")
                        DevelopSliderRow(title: "Grain", value: recipeBinding.grain, range: EditSliderRange.unipolar, suffix: "%")
                    }
                }

                // Geometry & Straighten
                collapsibleCard("Crop & Straighten", icon: "crop.rotate", isExpanded: $showGeometry) {
                    VStack(spacing: Theme.Space.s10) {
                        DevelopSliderRow(title: "Straighten", value: recipeBinding.straightenAngle, range: EditSliderRange.straighten, suffix: "°")

                        HStack(spacing: Theme.Space.s6) {
                            Button {
                                var r = viewModel.activeEditRecipe
                                r.rotationQuarterTurns = (r.rotationQuarterTurns + 3) % 4
                                viewModel.updateActiveEditRecipe(r, for: photo.id)
                            } label: {
                                Label("Rotate L", systemImage: "rotate.left")
                                    .font(Theme.Font.caption2)
                                    .frame(maxWidth: .infinity)
                            }
                            .controlSize(.small)

                            Button {
                                var r = viewModel.activeEditRecipe
                                r.rotationQuarterTurns = (r.rotationQuarterTurns + 1) % 4
                                viewModel.updateActiveEditRecipe(r, for: photo.id)
                            } label: {
                                Label("Rotate R", systemImage: "rotate.right")
                                    .font(Theme.Font.caption2)
                                    .frame(maxWidth: .infinity)
                            }
                            .controlSize(.small)
                        }

                        HStack(spacing: Theme.Space.s6) {
                            Button {
                                var r = viewModel.activeEditRecipe
                                r.flipHorizontal.toggle()
                                viewModel.updateActiveEditRecipe(r, for: photo.id)
                            } label: {
                                Label("Flip H", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                                    .font(Theme.Font.caption2)
                                    .frame(maxWidth: .infinity)
                            }
                            .controlSize(.small)

                            Button {
                                var r = viewModel.activeEditRecipe
                                r.flipVertical.toggle()
                                viewModel.updateActiveEditRecipe(r, for: photo.id)
                            } label: {
                                Label("Flip V", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down")
                                    .font(Theme.Font.caption2)
                                    .frame(maxWidth: .infinity)
                            }
                            .controlSize(.small)
                        }

                        Toggle("HDR / EDR Preview", isOn: recipeBinding.hdrEnabled)
                            .font(Theme.Font.caption)
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                    }
                }
            }
            .padding(Theme.Space.s12)
        }
    }

    // MARK: - Top Bar & Presets

    private var topActionBar: some View {
        VStack(spacing: Theme.Space.s6) {
            Button {
                viewModel.autoEnhanceFocusedPhoto()
            } label: {
                HStack(spacing: Theme.Space.s6) {
                    if viewModel.isAutoEnhancing {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    Text(viewModel.isAutoEnhancing ? "Enhancing…" : "Auto Enhance")
                        .font(.system(size: 12, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(viewModel.isAutoEnhancing)

            HStack(spacing: Theme.Space.s6) {
                Button {
                    viewModel.isComparingOriginal.toggle()
                } label: {
                    Label(viewModel.isComparingOriginal ? "Original" : "Compare", systemImage: "rectangle.split.2x1")
                        .font(Theme.Font.caption2)
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
                .tint(viewModel.isComparingOriginal ? Theme.Color.warning : nil)
                .help("Toggle Before / After comparison")

                Button {
                    viewModel.copyFocusedPhotoEdits()
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11))
                }
                .controlSize(.small)
                .help("Copy Edits")

                Button {
                    viewModel.pasteEditsToSelection()
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 11))
                }
                .controlSize(.small)
                .disabled(viewModel.copiedEditRecipe == nil)
                .help("Paste Edits")

                Button {
                    viewModel.resetFocusedPhotoEdits()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 11))
                }
                .controlSize(.small)
                .disabled(viewModel.activeEditRecipe.isIdentity)
                .help("Reset All Adjustments")
            }
        }
    }

    private var presetsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.s6) {
                ForEach(DevelopPreset.builtIns) { preset in
                    let isActive = viewModel.activeEditRecipe.appliedPresetName == preset.name
                    Button {
                        var next = preset.recipe
                        let cur = viewModel.activeEditRecipe
                        next.cropRect = cur.cropRect
                        next.straightenAngle = cur.straightenAngle
                        next.rotationQuarterTurns = cur.rotationQuarterTurns
                        next.flipHorizontal = cur.flipHorizontal
                        next.flipVertical = cur.flipVertical
                        next.masks = cur.masks
                        viewModel.updateActiveEditRecipe(next, for: photo.id)
                    } label: {
                        Text(preset.name)
                            .font(Theme.Font.caption2)
                            .fontWeight(isActive ? .semibold : .regular)
                            .foregroundStyle(isActive ? Theme.Color.textInverse : Theme.Color.textPrimary)
                            .padding(.horizontal, Theme.Space.s8)
                            .padding(.vertical, 4)
                            .background(
                                isActive ? Theme.Color.accent : Theme.Color.surfaceRaised.opacity(0.65),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .help(preset.subtitle)
                }
            }
            .padding(.vertical, 1)
        }
    }

    // MARK: - Masks Stack

    private var masksSection: some View {
        collapsibleCard("Masks & Selective", icon: "square.stack.3d.up.fill", isExpanded: $showMasks) {
            VStack(alignment: .leading, spacing: Theme.Space.s8) {
                Menu {
                    Section("AI Selections") {
                        addMaskButton(.subject)
                        addMaskButton(.sky)
                        addMaskButton(.background)
                    }
                    Section("People (DuckSort)") {
                        addMaskButton(.peopleAll)
                        addMaskButton(.peopleFaces)
                    }
                    Section("Gradients & Vignettes") {
                        addMaskButton(.linearGradient)
                        addMaskButton(.radialGradient)
                        Button {
                            var r = viewModel.activeEditRecipe
                            r.masks.append(.makeDefault(kind: .radialGradient, inverted: true))
                            viewModel.updateActiveEditRecipe(r, for: photo.id)
                        } label: {
                            Label("Inverted Vignette", systemImage: "circle.inset.filled")
                        }
                    }
                    Section("Range Masks") {
                        addMaskButton(.colorRange)
                        addMaskButton(.luminanceRange)
                    }
                } label: {
                    Label("Add Mask…", systemImage: "plus.circle.fill")
                        .font(Theme.Font.caption)
                        .fontWeight(.medium)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .menuStyle(.borderedButton)
                .controlSize(.small)

                if viewModel.activeEditRecipe.masks.isEmpty {
                    Text("Target Sky, Subject, People, Faces, or add Linear, Radial, and Inverted Vignette masks.")
                        .font(Theme.Font.caption2)
                        .foregroundStyle(Theme.Color.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(Array(viewModel.activeEditRecipe.masks.enumerated()), id: \.element.id) { index, layer in
                        MaskLayerCard(
                            layer: Binding(
                                get: {
                                    guard index < viewModel.activeEditRecipe.masks.count else { return layer }
                                    return viewModel.activeEditRecipe.masks[index]
                                },
                                set: { updatedLayer in
                                    var r = viewModel.activeEditRecipe
                                    guard index < r.masks.count else { return }
                                    r.masks[index] = updatedLayer
                                    viewModel.updateActiveEditRecipe(r, for: photo.id)
                                }
                            ),
                            onDelete: {
                                var r = viewModel.activeEditRecipe
                                guard index < r.masks.count else { return }
                                r.masks.remove(at: index)
                                viewModel.updateActiveEditRecipe(r, for: photo.id)
                            }
                        )
                    }
                }
            }
        }
    }

    private func addMaskButton(_ kind: SelectiveMaskKind) -> some View {
        Button {
            var r = viewModel.activeEditRecipe
            r.masks.append(.makeDefault(kind: kind))
            viewModel.updateActiveEditRecipe(r, for: photo.id)
        } label: {
            Label(kind.displayName, systemImage: kind.systemImage)
        }
    }

    // MARK: - Helpers

    private func collapsibleCard<Content: View>(
        _ title: String,
        icon: String,
        isExpanded: Binding<Bool>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s8) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isExpanded.wrappedValue.toggle()
                }
            } label: {
                HStack(spacing: Theme.Space.s6) {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.Color.accent)
                        .frame(width: 14)
                    Text(title)
                        .font(Theme.Font.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(Theme.Color.textPrimary)
                    Spacer()
                    Image(systemName: isExpanded.wrappedValue ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.Color.textTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded.wrappedValue {
                content()
            }
        }
        .padding(Theme.Space.s10)
        .background(Theme.Color.surfaceRaised.opacity(0.35), in: RoundedRectangle(cornerRadius: Theme.Radius.l))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.l)
                .stroke(Theme.Color.separator, lineWidth: Theme.Stroke.hairline)
        )
    }
}

// MARK: - Slider Row

private struct DevelopSliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var suffix: String = ""
    var resetValue: Double = 0
    var decimals: Int = 0

    private var formattedValue: String {
        if decimals > 0 {
            return String(format: "%.\(decimals)f%@", value, suffix)
        }
        return "\(Int(value.rounded()))\(suffix)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .font(Theme.Font.caption2)
                    .foregroundStyle(Theme.Color.textSecondary)
                Spacer()
                Text(formattedValue)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(abs(value - resetValue) > (decimals > 0 ? 0.005 : 0.4) ? Theme.Color.accent : Theme.Color.textTertiary)
                    .monospacedDigit()
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                value = resetValue
            }

            Slider(value: $value, in: range)
                .controlSize(.mini)
        }
        .help("Double-click label to reset \(title)")
    }
}

// MARK: - Mask Layer Card

private struct MaskLayerCard: View {
    @Binding var layer: SelectiveMaskLayer
    let onDelete: () -> Void
    @State private var expanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s6) {
            HStack(spacing: Theme.Space.s6) {
                Button {
                    layer.isEnabled.toggle()
                } label: {
                    Image(systemName: layer.isEnabled ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 12))
                        .foregroundStyle(layer.isEnabled ? Theme.Color.accent : Theme.Color.textTertiary)
                }
                .buttonStyle(.plain)

                Image(systemName: layer.kind.systemImage)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.Color.textSecondary)

                Text(layer.name)
                    .font(Theme.Font.caption2)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.Color.textPrimary)
                    .lineLimit(1)

                Spacer()

                Button {
                    layer.inverted.toggle()
                } label: {
                    Image(systemName: layer.inverted ? "circle.righthalf.filled.inverse" : "circle.lefthalf.filled")
                        .font(.system(size: 11))
                        .foregroundStyle(layer.inverted ? Theme.Color.accent : Theme.Color.textSecondary)
                }
                .buttonStyle(.plain)
                .help(layer.inverted ? "Inverted Mask (click to un-invert)" : "Invert Mask")

                Button {
                    expanded.toggle()
                } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.Color.textTertiary)
                }
                .buttonStyle(.plain)

                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.Color.danger.opacity(0.85))
                }
                .buttonStyle(.plain)
                .help("Delete Mask")
            }

            if expanded {
                VStack(spacing: Theme.Space.s6) {
                    DevelopSliderRow(title: "Opacity", value: $layer.opacity, range: EditSliderRange.unipolar, suffix: "%", resetValue: 100)
                    DevelopSliderRow(title: "Feather", value: $layer.feather, range: EditSliderRange.unipolar, suffix: "%", resetValue: 50)

                    if layer.kind == .radialGradient {
                        DevelopSliderRow(title: "Radius", value: $layer.radiusX, range: 0.08...0.95, resetValue: 0.42, decimals: 2)
                            .onChange(of: layer.radiusX) { _, newValue in
                                layer.radiusY = newValue
                            }
                    } else if layer.kind == .colorRange {
                        DevelopSliderRow(title: "Target Hue", value: $layer.targetHue, range: 0...1, resetValue: 0.58, decimals: 2)
                        DevelopSliderRow(title: "Range", value: $layer.colorRangeSoftness, range: EditSliderRange.unipolar, suffix: "%", resetValue: 35)
                    } else if layer.kind == .luminanceRange {
                        DevelopSliderRow(title: "Min Luma", value: $layer.luminanceMin, range: 0...0.95, resetValue: 0.55, decimals: 2)
                        DevelopSliderRow(title: "Max Luma", value: $layer.luminanceMax, range: 0.05...1.0, resetValue: 1.0, decimals: 2)
                    }

                    Divider().padding(.vertical, 1)

                    DevelopSliderRow(title: "Exposure", value: $layer.adjustments.exposure, range: EditSliderRange.exposure, suffix: "%")
                    DevelopSliderRow(title: "Contrast", value: $layer.adjustments.contrast, range: EditSliderRange.bipolar, suffix: "%")
                    DevelopSliderRow(title: "Highlights", value: $layer.adjustments.highlights, range: EditSliderRange.bipolar, suffix: "%")
                    DevelopSliderRow(title: "Shadows", value: $layer.adjustments.shadows, range: EditSliderRange.bipolar, suffix: "%")
                    DevelopSliderRow(title: "Temperature", value: $layer.adjustments.temperature, range: EditSliderRange.bipolar, suffix: "%")
                    DevelopSliderRow(title: "Saturation", value: $layer.adjustments.saturation, range: EditSliderRange.bipolar, suffix: "%")
                }
            }
        }
        .padding(Theme.Space.s8)
        .background(Theme.Color.background.opacity(0.6), in: RoundedRectangle(cornerRadius: Theme.Radius.m))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.m)
                .stroke(Theme.Color.separator.opacity(0.8), lineWidth: Theme.Stroke.hairline)
        )
    }
}
