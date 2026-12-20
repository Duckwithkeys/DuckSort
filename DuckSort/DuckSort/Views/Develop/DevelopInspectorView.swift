//
//  DevelopInspectorView.swift
//  DuckSort
//
//  Photomator-faithful layer-based Develop & Crop inspector matching the
//  reference screenshots:
//  - Top tool mode switcher (`Adjustments` | `Crop`) + Mask Overlay & Histogram toggles
//  - Layer Dropdown + Layers Popover with B&W mask thumbnails + `+` Add Layer menu
//  - Full `AdjustmentSet` stack scoped to whichever layer is active (`Image Layer` or mask)
//  - Exact Photomator cards: White Balance, Basic, Selective Clarity, Hue & Saturation,
//    Selective Color (8-band HSL), Color Balance (Master + 3-Way Wheels), Levels, Curves,
//    Replace Color, Fade, Black & White, Color Monochrome, Channel Mixer, Vignette
//    (incl. Inverted Vignette), Sharpen, Grain
//  - Pinned footer: Layer Intensity (0–100%), Reset, and `•••` actions menu
//  - Full Crop panel with Aspect Ratio, Rotate/Flip, Straighten, Auto Straighten,
//    Perspective V/H, and Composition Overlay picker
//

import SwiftUI

struct DevelopInspectorView: View {
    @ObservedObject var viewModel: PhotoLibraryViewModel
    let photo: PhotoSet

    @State private var showLayersPopover = false
    @State private var activeWheelMode: WheelViewMode = .threeWay
    @State private var activeChannelMixerOutput: ChannelMixerOutput = .red
    @State private var showSavePresetPopover = false
    @State private var newPresetName = ""
    @ObservedObject private var userPresets = UserDevelopPresetStore.shared

    enum WheelViewMode: String, CaseIterable, Identifiable {
        case master = "Master"
        case threeWay = "3-Way Color"
        var id: String { rawValue }
    }

    enum ChannelMixerOutput: String, CaseIterable, Identifiable {
        case red = "Red"
        case green = "Green"
        case blue = "Blue"
        var id: String { rawValue }
    }

    private var activeLayerName: String {
        viewModel.selectedMaskLayer?.name ?? "Image Layer"
    }

    private var activeAdjustmentBinding: Binding<AdjustmentSet> {
        Binding(
            get: {
                if let id = viewModel.selectedMaskLayerID,
                   let layer = viewModel.activeEditRecipe.masks.first(where: { $0.id == id }) {
                    return layer.adjustments
                }
                return viewModel.activeEditRecipe.base
            },
            set: { updated in
                viewModel.updateActiveAdjustments(updated, for: photo.id)
            }
        )
    }

    private var recipeBinding: Binding<PhotoEditRecipe> {
        Binding(
            get: { viewModel.activeEditRecipe },
            set: { viewModel.updateActiveEditRecipe($0, for: photo.id) }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top tool bar: Adjustments | Crop + Mask Overlay + Histogram HUD
            toolModeHeader
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 6)

            if viewModel.developToolMode == .adjust {
                layerSelectorBar
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
            }

            Divider().background(Color.white.opacity(0.08))

            ScrollView {
                switch viewModel.developToolMode {
                case .crop:
                    cropInspectorContent
                        .padding(10)
                case .retouch:
                    retouchInspectorContent
                        .padding(10)
                case .adjust:
                    adjustmentsInspectorContent
                        .padding(10)
                }
            }

            Divider().background(Color.white.opacity(0.08))

            pinnedFooter
        }
        .background(Color.clear)
    }

    // MARK: - Top Tool Switcher

    private var toolModeHeader: some View {
        HStack(spacing: 6) {
            Picker("Develop Mode", selection: $viewModel.developToolMode) {
                ForEach(PhotoLibraryViewModel.DevelopToolMode.allCases) { mode in
                    Image(systemName: mode == .adjust ? "slider.horizontal.3" : (mode == .crop ? "crop" : "bandage"))
                        .help(mode.rawValue)
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 112)

            Spacer()

            if viewModel.developToolMode == .adjust && viewModel.selectedMaskLayer != nil {
                Button {
                    viewModel.showMaskOverlay.toggle()
                    viewModel.refreshActiveMaskOverlay()
                } label: {
                    Image(systemName: viewModel.showMaskOverlay ? "theatermasks.fill" : "theatermasks")
                        .font(.system(size: 12))
                        .foregroundStyle(viewModel.showMaskOverlay ? Color.red : .white.opacity(0.65))
                        .frame(width: 24, height: 22)
                        .background(viewModel.showMaskOverlay ? Color.red.opacity(0.18) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help("Show / hide red mask overlay")
            }

            Button {
                viewModel.showHistogramHUD.toggle()
            } label: {
                Image(systemName: "chart.bar.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(viewModel.showHistogramHUD ? Color.accentColor : .white.opacity(0.6))
                    .frame(width: 24, height: 22)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help("Toggle floating RGB Histogram")

            Button {
                viewModel.isComparingOriginal.toggle()
            } label: {
                Image(systemName: "rectangle.split.2x1")
                    .font(.system(size: 11))
                    .foregroundStyle(viewModel.isComparingOriginal ? Theme.Color.warning : .white.opacity(0.7))
                    .frame(width: 24, height: 22)
                    .background(viewModel.isComparingOriginal ? Theme.Color.warning.opacity(0.18) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help("Compare Original vs Edited")
        }
    }

    // MARK: - Photomator Layer Dropdown + Add Mask Menu (Screenshots 3 & 19)

    private var layerSelectorBar: some View {
        HStack(spacing: 6) {
            Button {
                showLayersPopover.toggle()
                if showLayersPopover {
                    viewModel.refreshLayerThumbnails()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.3.layers.3d")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    Text(activeLayerName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showLayersPopover, arrowEdge: .bottom) {
                layersPopoverContent
            }

            Menu {
                Button {
                    viewModel.addMaskLayer(kind: .adjustments)
                } label: {
                    Label("Adjustments", systemImage: "slider.horizontal.3")
                }
                Divider()
                Section("AI Selections") {
                    addMaskItem(.subject)
                    addMaskItem(.sky)
                    addMaskItem(.background)
                    addMaskItem(.objectSelect)
                    addMaskItem(.peopleAll)
                    addMaskItem(.peopleFaces)
                    let people = viewModel.confirmedPeopleNamesForFocusedPhoto()
                    if !people.isEmpty {
                        Menu {
                            ForEach(people, id: \.self) { name in
                                Button {
                                    viewModel.addPersonMaskLayer(personName: name)
                                } label: {
                                    Label(name, systemImage: "person.crop.circle")
                                }
                            }
                        } label: {
                            Label("Select Person", systemImage: "person.crop.circle")
                        }
                    }
                }
                Divider()
                addMaskItem(.brush)
                addMaskItem(.linearGradient)
                addMaskItem(.radialGradient)
                Button {
                    viewModel.addMaskLayer(kind: .radialGradient, inverted: true)
                } label: {
                    Label("Inverted Vignette", systemImage: "circle.dashed.inset.filled")
                }
                Divider()
                addMaskItem(.colorRange)
                addMaskItem(.luminanceRange)
            } label: {
                Image(systemName: "plus.circle")
                    .font(.system(size: 16))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 26, height: 26)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 26)
            .help("Add adjustment or mask layer")
        }
    }

    private func addMaskItem(_ kind: SelectiveMaskKind) -> some View {
        Button {
            viewModel.addMaskLayer(kind: kind)
        } label: {
            Label(kind.displayName, systemImage: kind.systemImage)
        }
    }

    private var layersPopoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Layers")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
                Text("\(viewModel.activeEditRecipe.masks.count + 1)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.55))
            }

            VStack(spacing: 6) {
                ForEach(viewModel.activeEditRecipe.masks) { layer in
                    let isSelected = viewModel.selectedMaskLayerID == layer.id
                    HStack(spacing: 10) {
                        Group {
                            if let thumb = viewModel.layerThumbnails[layer.id] {
                                Image(nsImage: thumb)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                Color.black
                                    .overlay(
                                        Image(systemName: layer.kind.systemImage)
                                            .font(.system(size: 13))
                                            .foregroundStyle(.white.opacity(0.75))
                                    )
                            }
                        }
                        .frame(width: 34, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.2), lineWidth: 0.7))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(layer.name)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            if layer.inverted {
                                Text("Inverted")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                        }
                        Spacer()

                        Button {
                            viewModel.invertMaskLayer(id: layer.id)
                        } label: {
                            Image(systemName: layer.inverted ? "circle.righthalf.filled.inverse" : "circle.lefthalf.filled")
                                .font(.system(size: 11))
                                .foregroundStyle(layer.inverted ? Color.accentColor : .white.opacity(0.55))
                        }
                        .buttonStyle(.plain)
                        .help("Invert mask")

                        Button {
                            viewModel.toggleMaskLayer(id: layer.id)
                        } label: {
                            Image(systemName: layer.isEnabled ? "checkmark.square.fill" : "square")
                                .font(.system(size: 14))
                                .foregroundStyle(layer.isEnabled ? Color.accentColor : .white.opacity(0.45))
                        }
                        .buttonStyle(.plain)

                        Button {
                            viewModel.deleteMaskLayer(id: layer.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11))
                                .foregroundStyle(.red.opacity(0.8))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(6)
                    .background(isSelected ? Color.white.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        viewModel.selectMaskLayer(layer.id)
                        showLayersPopover = false
                    }
                }

                // Base Image Layer row
                let baseSelected = viewModel.selectedMaskLayerID == nil
                HStack(spacing: 10) {
                    ThumbnailView(url: photo.preferredPreviewURL, size: CGSize(width: 68, height: 68), cornerRadius: 6)
                        .frame(width: 34, height: 34)
                    Text("Image Layer")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                }
                .padding(6)
                .background(baseSelected ? Color.white.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
                .onTapGesture {
                    viewModel.selectMaskLayer(nil)
                    showLayersPopover = false
                }
            }
        }
        .padding(12)
        .frame(width: 268)
        .background(.regularMaterial)
    }

    // MARK: - Adjustments Stack (Exact Photomator Order)

    private var adjustmentsInspectorContent: some View {
        let adj = activeAdjustmentBinding

        return VStack(alignment: .leading, spacing: 8) {
            // Active Mask Controls Card when editing a selective mask layer
            if let layerID = viewModel.selectedMaskLayerID,
               let layerIndex = viewModel.activeEditRecipe.masks.firstIndex(where: { $0.id == layerID }) {
                activeMaskControlsCard(layerIndex: layerIndex)
            }

            // One-click ML Auto Enhance All + Presets strip (only for Image Layer)
            if viewModel.selectedMaskLayerID == nil {
                Button {
                    viewModel.autoEnhanceFocusedPhoto()
                } label: {
                    HStack(spacing: 6) {
                        if viewModel.isAutoEnhancing {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        } else {
                            Image(systemName: "wand.and.stars")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        Text(viewModel.isAutoEnhancing ? "Enhancing…" : "ML Auto Enhance")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(
                        LinearGradient(
                            colors: [Color.accentColor.opacity(0.85), Color.blue.opacity(0.68)],
                            startPoint: .leading,
                            endPoint: .trailing
                        ),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.white.opacity(0.18), lineWidth: 0.8)
                    )
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isAutoEnhancing)
                .help("Automatically balance White Balance, Exposure, Tone, and Color with ML")

                presetsStrip
            }

            // 1. White Balance
            PhotomatorCard(
                title: "White Balance",
                isEnabled: adj.whiteBalanceEnabled,
                showML: true,
                isModified: adj.wrappedValue.temperature != 0 || adj.wrappedValue.tint != 0,
                onML: { viewModel.autoEnhanceCard(.whiteBalance) },
                onReset: {
                    var a = adj.wrappedValue
                    a.temperature = 0; a.tint = 0
                    adj.wrappedValue = a
                }
            ) {
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Text("Preset")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.85))
                        Menu {
                            ForEach(WhiteBalancePreset.allCases) { wb in
                                Button(wb.rawValue) {
                                    var a = adj.wrappedValue
                                    let pair = wb.temperatureAndTint
                                    a.temperature = pair.temperature
                                    a.tint = pair.tint
                                    adj.wrappedValue = a
                                }
                            }
                        } label: {
                            Text("Choose…")
                                .font(.system(size: 10.5))
                        }
                        .controlSize(.small)
                        .frame(maxWidth: 96)

                        Spacer()
                        Button {
                            viewModel.isEyedropperActive.toggle()
                            if viewModel.isEyedropperActive {
                                viewModel.isSelectiveColorEyedropperActive = false
                            }
                        } label: {
                            Image(systemName: "eyedropper")
                                .font(.system(size: 11))
                                .foregroundStyle(viewModel.isEyedropperActive ? .black : .white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(
                                    viewModel.isEyedropperActive ? Color.accentColor : Color.white.opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: 6)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("Click a neutral grey area on the photo to set White Balance")
                    }

                    PhotomatorGradientSlider(
                        title: "Temperature",
                        value: adj.temperature,
                        range: EditSliderRange.bipolar,
                        trackColors: [Color(red: 0.28, green: 0.56, blue: 0.96), Color(white: 0.55), Color(red: 0.98, green: 0.78, blue: 0.24)]
                    )
                    PhotomatorGradientSlider(
                        title: "Tint",
                        value: adj.tint,
                        range: EditSliderRange.bipolar,
                        trackColors: [Color(red: 0.30, green: 0.88, blue: 0.36), Color(white: 0.55), Color(red: 0.96, green: 0.28, blue: 0.86)]
                    )
                }
            }

            // 2. Basic (Lightness & Tone — Exposure ±200%, rest ±100%)
            PhotomatorCard(
                title: "Basic",
                isEnabled: adj.basicEnabled,
                showML: true,
                isModified: adj.wrappedValue.exposure != 0 || adj.wrappedValue.highlights != 0 || adj.wrappedValue.shadows != 0 || adj.wrappedValue.brightness != 0 || adj.wrappedValue.contrast != 0 || adj.wrappedValue.blackPoint != 0 || adj.wrappedValue.texture != 0 || adj.wrappedValue.clarity != 0,
                onML: { viewModel.autoEnhanceCard(.basic) },
                onReset: {
                    var a = adj.wrappedValue
                    a.exposure = 0; a.highlights = 0; a.shadows = 0; a.brightness = 0
                    a.contrast = 0; a.blackPoint = 0; a.whites = 0; a.texture = 0; a.clarity = 0
                    adj.wrappedValue = a
                }
            ) {
                VStack(spacing: 8) {
                    PhotomatorGradientSlider(title: "Exposure", value: adj.exposure, range: EditSliderRange.exposure)
                    PhotomatorGradientSlider(title: "Highlights", value: adj.highlights, range: EditSliderRange.bipolar)
                    PhotomatorGradientSlider(title: "Shadows", value: adj.shadows, range: EditSliderRange.bipolar)
                    PhotomatorGradientSlider(title: "Brightness", value: adj.brightness, range: EditSliderRange.bipolar)
                    PhotomatorGradientSlider(title: "Contrast", value: adj.contrast, range: EditSliderRange.bipolar)
                    PhotomatorGradientSlider(title: "Black Point", value: adj.blackPoint, range: EditSliderRange.bipolar)
                    PhotomatorGradientSlider(title: "Texture", value: adj.texture, range: EditSliderRange.bipolar)
                    PhotomatorGradientSlider(title: "Clarity", value: adj.clarity, range: EditSliderRange.bipolar)
                }
            }

            // 3. Selective Clarity
            PhotomatorCard(
                title: "Selective Clarity",
                isEnabled: adj.selectiveClarityEnabled,
                isModified: adj.wrappedValue.clarityShadows != 0 || adj.wrappedValue.clarityMidtones != 0 || adj.wrappedValue.clarityHighlights != 0,
                onReset: {
                    var a = adj.wrappedValue
                    a.clarityShadows = 0; a.clarityMidtones = 0; a.clarityHighlights = 0
                    adj.wrappedValue = a
                }
            ) {
                VStack(spacing: 8) {
                    PhotomatorGradientSlider(title: "Shadows", value: adj.clarityShadows, range: EditSliderRange.bipolar)
                    PhotomatorGradientSlider(title: "Midtones", value: adj.clarityMidtones, range: EditSliderRange.bipolar)
                    PhotomatorGradientSlider(title: "Highlights", value: adj.clarityHighlights, range: EditSliderRange.bipolar)
                }
            }

            // 4. Hue & Saturation
            PhotomatorCard(
                title: "Hue & Saturation",
                isEnabled: adj.hueSaturationEnabled,
                showML: true,
                isModified: adj.wrappedValue.hue != 0 || adj.wrappedValue.saturation != 0 || adj.wrappedValue.vibrance != 0,
                onML: { viewModel.autoEnhanceCard(.hueSaturation) },
                onReset: {
                    var a = adj.wrappedValue
                    a.hue = 0; a.saturation = 0; a.vibrance = 0
                    adj.wrappedValue = a
                }
            ) {
                VStack(spacing: 8) {
                    PhotomatorGradientSlider(
                        title: "Hue",
                        value: adj.hue,
                        range: EditSliderRange.bipolar,
                        trackColors: [.red, .yellow, .green, .cyan, .blue, .purple, .red]
                    )
                    PhotomatorGradientSlider(
                        title: "Saturation",
                        value: adj.saturation,
                        range: EditSliderRange.bipolar,
                        trackColors: [.gray.opacity(0.45), .red]
                    )
                    PhotomatorGradientSlider(title: "Vibrance", value: adj.vibrance, range: EditSliderRange.bipolar)
                }
            }

            // 5. Selective Color (8-band HSL, Screenshot 5)
            PhotomatorCard(
                title: "Selective Color",
                isEnabled: adj.selectiveColorEnabled,
                isModified: !adj.wrappedValue.selectiveColor.isIdentity,
                onReset: {
                    var a = adj.wrappedValue
                    a.selectiveColor = SelectiveColorSettings()
                    adj.wrappedValue = a
                }
            ) {
                VStack(spacing: 8) {
                    HStack {
                        Text("Sample Color Range")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.7))
                        Spacer()
                        Button {
                            viewModel.isSelectiveColorEyedropperActive.toggle()
                            if viewModel.isSelectiveColorEyedropperActive {
                                viewModel.isEyedropperActive = false
                            }
                        } label: {
                            Image(systemName: "eyedropper")
                                .font(.system(size: 11))
                                .foregroundStyle(viewModel.isSelectiveColorEyedropperActive ? .black : .white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3.5)
                                .background(
                                    viewModel.isSelectiveColorEyedropperActive ? Color.accentColor : Color.white.opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: 6)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("Click any color on the photo to select its HSL band")
                    }
                    SelectiveColorControl(
                        settings: adj.selectiveColor,
                        histogram: viewModel.liveHistogram,
                        selectedBand: $viewModel.activeSelectiveColorBand
                    )
                }
            }

            // 6. Color Balance (Master + 3-Way Wheels, Screenshots 6 & 7)
            PhotomatorCard(
                title: "Color Balance",
                isEnabled: adj.colorBalanceEnabled,
                isModified: !adj.wrappedValue.colorBalance.isIdentity,
                onReset: {
                    var a = adj.wrappedValue
                    a.colorBalance = ColorBalanceSettings()
                    adj.wrappedValue = a
                }
            ) {
                VStack(spacing: 10) {
                    Picker("Wheel Mode", selection: $activeWheelMode) {
                        ForEach(WheelViewMode.allCases) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)

                    if activeWheelMode == .master {
                        ColorWheelControl(label: "Master", value: adj.colorBalance.master)
                    } else {
                        ColorWheelControl(label: "Highlights", value: adj.colorBalance.highlights)
                        ColorWheelControl(label: "Midtones", value: adj.colorBalance.midtones)
                        ColorWheelControl(label: "Shadows", value: adj.colorBalance.shadows)
                    }
                }
            }

            // 7. Levels (Screenshot 8)
            PhotomatorCard(
                title: "Levels",
                isEnabled: adj.levelsEnabled,
                isModified: !adj.wrappedValue.levels.isIdentity,
                onReset: {
                    var a = adj.wrappedValue
                    a.levels = LevelsSettings()
                    adj.wrappedValue = a
                }
            ) {
                LevelsControl(levels: adj.levels, histogram: viewModel.liveHistogram)
            }

            // 8. Curves (Screenshot 10)
            PhotomatorCard(
                title: "Curves",
                isEnabled: adj.curvesEnabled,
                isModified: !adj.wrappedValue.curves.isIdentity,
                onReset: {
                    var a = adj.wrappedValue
                    a.curves = CurvesSettings()
                    adj.wrappedValue = a
                }
            ) {
                CurvesControl(curves: adj.curves, histogram: viewModel.liveHistogram)
            }

            // 9. Replace Color (Screenshot 11)
            PhotomatorCard(
                title: "Replace Color",
                isEnabled: adj.replaceColor.isEnabled,
                isModified: adj.wrappedValue.replaceColor.fromHue != 0 || adj.wrappedValue.replaceColor.toHue != 0.5 || adj.wrappedValue.replaceColor.range != 50 || adj.wrappedValue.replaceColor.intensity != 100,
                onReset: {
                    var a = adj.wrappedValue
                    a.replaceColor = ReplaceColorSettings()
                    adj.wrappedValue = a
                }
            ) {
                VStack(spacing: 8) {
                    PhotomatorGradientSlider(
                        title: "From Hue",
                        value: adj.replaceColor.fromHue,
                        range: 0...1,
                        suffix: "",
                        resetValue: 0,
                        decimals: 2,
                        trackColors: [.red, .yellow, .green, .cyan, .blue, .purple, .red],
                        showCenterTick: false
                    )
                    PhotomatorGradientSlider(
                        title: "To Hue",
                        value: adj.replaceColor.toHue,
                        range: 0...1,
                        suffix: "",
                        resetValue: 0.5,
                        decimals: 2,
                        trackColors: [.red, .yellow, .green, .cyan, .blue, .purple, .red],
                        showCenterTick: false
                    )
                    PhotomatorGradientSlider(title: "Range", value: adj.replaceColor.range, range: EditSliderRange.unipolar, resetValue: 50)
                    PhotomatorGradientSlider(title: "Intensity", value: adj.replaceColor.intensity, range: EditSliderRange.unipolar, resetValue: 100)
                }
            }

            // 10. Fade (Screenshot 12)
            PhotomatorCard(
                title: "Fade",
                isEnabled: adj.fadeEnabled,
                isModified: adj.wrappedValue.fadeBlacks > 0 || adj.wrappedValue.fadeWhites > 0,
                onReset: {
                    var a = adj.wrappedValue
                    a.fadeBlacks = 0; a.fadeWhites = 0
                    adj.wrappedValue = a
                }
            ) {
                VStack(spacing: 8) {
                    PhotomatorGradientSlider(title: "Blacks", value: adj.fadeBlacks, range: EditSliderRange.unipolar)
                    PhotomatorGradientSlider(title: "Whites", value: adj.fadeWhites, range: EditSliderRange.unipolar)
                }
            }

            // 11. Black & White (Screenshot 12)
            PhotomatorCard(
                title: "Black & White",
                isEnabled: adj.blackAndWhite.isEnabled,
                isModified: adj.wrappedValue.blackAndWhite.red != 0 || adj.wrappedValue.blackAndWhite.green != 0 || adj.wrappedValue.blackAndWhite.blue != 0 || adj.wrappedValue.blackAndWhite.tone != 0 || adj.wrappedValue.blackAndWhite.intensity != 100 || adj.wrappedValue.blackAndWhite.contrast != 0,
                onReset: {
                    var a = adj.wrappedValue
                    a.blackAndWhite = BlackAndWhiteSettings()
                    adj.wrappedValue = a
                }
            ) {
                VStack(spacing: 8) {
                    PhotomatorGradientSlider(title: "Red", value: adj.blackAndWhite.red, range: EditSliderRange.bipolar, trackColors: [Color(white: 0.25), .red])
                    PhotomatorGradientSlider(title: "Green", value: adj.blackAndWhite.green, range: EditSliderRange.bipolar, trackColors: [Color(white: 0.25), .green])
                    PhotomatorGradientSlider(title: "Blue", value: adj.blackAndWhite.blue, range: EditSliderRange.bipolar, trackColors: [Color(white: 0.25), .blue])
                    PhotomatorGradientSlider(title: "Tone", value: adj.blackAndWhite.tone, range: EditSliderRange.bipolar)
                    PhotomatorGradientSlider(title: "Intensity", value: adj.blackAndWhite.intensity, range: EditSliderRange.unipolar, resetValue: 100)
                }
            }

            // 12. Color Monochrome
            PhotomatorCard(
                title: "Color Monochrome",
                isEnabled: adj.monochromeEnabled,
                isModified: adj.wrappedValue.monochromeHue != 38 || adj.wrappedValue.monochromeIntensity > 0,
                onReset: {
                    var a = adj.wrappedValue
                    a.monochromeHue = 38; a.monochromeIntensity = 0
                    adj.wrappedValue = a
                }
            ) {
                VStack(spacing: 8) {
                    PhotomatorGradientSlider(
                        title: "Hue",
                        value: adj.monochromeHue,
                        range: 0...360,
                        suffix: "°",
                        resetValue: 38,
                        trackColors: [.red, .yellow, .green, .cyan, .blue, .purple, .red],
                        showCenterTick: false
                    )
                    PhotomatorGradientSlider(title: "Intensity", value: adj.monochromeIntensity, range: EditSliderRange.unipolar)
                }
            }

            // 13. Channel Mixer (Full 3×3 matrix)
            PhotomatorCard(
                title: "Channel Mixer",
                isEnabled: adj.channelMixerEnabled,
                isModified: !adj.wrappedValue.channelMixer.isIdentity,
                onReset: {
                    var a = adj.wrappedValue
                    a.channelMixer = ChannelMixerSettings()
                    adj.wrappedValue = a
                }
            ) {
                VStack(spacing: 8) {
                    Picker("Output Channel", selection: $activeChannelMixerOutput) {
                        ForEach(ChannelMixerOutput.allCases) { out in
                            Text(out.rawValue).tag(out)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)

                    switch activeChannelMixerOutput {
                    case .red:
                        PhotomatorGradientSlider(title: "Red", value: adj.channelMixer.redOutR, range: -200...200, resetValue: 100, trackColors: [Color(white: 0.25), .red])
                        PhotomatorGradientSlider(title: "Green", value: adj.channelMixer.redOutG, range: -200...200, resetValue: 0, trackColors: [Color(white: 0.25), .green])
                        PhotomatorGradientSlider(title: "Blue", value: adj.channelMixer.redOutB, range: -200...200, resetValue: 0, trackColors: [Color(white: 0.25), .blue])
                    case .green:
                        PhotomatorGradientSlider(title: "Red", value: adj.channelMixer.greenOutR, range: -200...200, resetValue: 0, trackColors: [Color(white: 0.25), .red])
                        PhotomatorGradientSlider(title: "Green", value: adj.channelMixer.greenOutG, range: -200...200, resetValue: 100, trackColors: [Color(white: 0.25), .green])
                        PhotomatorGradientSlider(title: "Blue", value: adj.channelMixer.greenOutB, range: -200...200, resetValue: 0, trackColors: [Color(white: 0.25), .blue])
                    case .blue:
                        PhotomatorGradientSlider(title: "Red", value: adj.channelMixer.blueOutR, range: -200...200, resetValue: 0, trackColors: [Color(white: 0.25), .red])
                        PhotomatorGradientSlider(title: "Green", value: adj.channelMixer.blueOutG, range: -200...200, resetValue: 0, trackColors: [Color(white: 0.25), .green])
                        PhotomatorGradientSlider(title: "Blue", value: adj.channelMixer.blueOutB, range: -200...200, resetValue: 100, trackColors: [Color(white: 0.25), .blue])
                    }
                }
            }

            // 14. Vignette (incl. Inverted Vignette when > 0 + full shape/rotation/center/highlights controls)
            PhotomatorCard(
                title: adj.wrappedValue.vignetteExposure > 0 ? "Vignette (Inverted)" : "Vignette",
                isEnabled: adj.vignetteEnabled,
                isModified: adj.wrappedValue.vignetteExposure != 0 || adj.wrappedValue.vignetteRoundness != 0 || adj.wrappedValue.vignetteRotation != 0 || adj.wrappedValue.vignetteSize != 100 || adj.wrappedValue.vignetteCenterX != 50 || adj.wrappedValue.vignetteCenterY != 50 || adj.wrappedValue.vignetteHighlights != 0 || adj.wrappedValue.vignetteBlackPoint != 0 || adj.wrappedValue.vignetteSoftness != 60,
                onReset: {
                    var a = adj.wrappedValue
                    a.vignetteExposure = 0
                    a.vignetteBlackPoint = 0
                    a.vignetteSoftness = 60
                    a.vignetteSize = 100
                    a.vignetteRoundness = 0
                    a.vignetteRotation = 0
                    a.vignetteCenterX = 50
                    a.vignetteCenterY = 50
                    a.vignetteHighlights = 0
                    adj.wrappedValue = a
                }
            ) {
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Button {
                            var a = adj.wrappedValue
                            a.vignetteRoundness = 0
                            adj.wrappedValue = a
                        } label: {
                            Text("Oval")
                                .font(.system(size: 10.5, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .background(abs(adj.wrappedValue.vignetteRoundness) < 5 ? Color.accentColor : Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)

                        Button {
                            var a = adj.wrappedValue
                            a.vignetteRoundness = 100
                            adj.wrappedValue = a
                        } label: {
                            Text("Circle")
                                .font(.system(size: 10.5, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .background(adj.wrappedValue.vignetteRoundness >= 95 ? Color.accentColor : Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)

                        Button {
                            viewModel.showVignetteOnCanvas.toggle()
                        } label: {
                            Image(systemName: viewModel.showVignetteOnCanvas ? "scope" : "plus.viewfinder")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(viewModel.showVignetteOnCanvas ? .black : .white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(viewModel.showVignetteOnCanvas ? Color.accentColor : Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .help("Show interactive Vignette position, size, and rotation handle on canvas")
                    }

                    PhotomatorGradientSlider(title: "Exposure", value: adj.vignetteExposure, range: EditSliderRange.bipolar)
                    PhotomatorGradientSlider(title: "Black Point", value: adj.vignetteBlackPoint, range: EditSliderRange.unipolar)
                    PhotomatorGradientSlider(title: "Softness", value: adj.vignetteSoftness, range: EditSliderRange.unipolar, resetValue: 60)
                    PhotomatorGradientSlider(title: "Size", value: adj.vignetteSize, range: EditSliderRange.vignetteSize, resetValue: 100)
                    PhotomatorGradientSlider(title: "Roundness", value: adj.vignetteRoundness, range: EditSliderRange.bipolar, resetValue: 0)
                    PhotomatorGradientSlider(title: "Rotation", value: adj.vignetteRotation, range: EditSliderRange.rotationDegrees, suffix: "°", resetValue: 0)
                    PhotomatorGradientSlider(title: "Highlights", value: adj.vignetteHighlights, range: EditSliderRange.unipolar, resetValue: 0)
                    PhotomatorGradientSlider(title: "Center X", value: adj.vignetteCenterX, range: EditSliderRange.unipolar, resetValue: 50)
                    PhotomatorGradientSlider(title: "Center Y", value: adj.vignetteCenterY, range: EditSliderRange.unipolar, resetValue: 50)
                }
            }

            // 15. Sharpen
            PhotomatorCard(
                title: "Sharpen",
                isEnabled: adj.sharpenEnabled,
                isModified: adj.wrappedValue.sharpenIntensity > 0,
                onReset: {
                    var a = adj.wrappedValue
                    a.sharpenIntensity = 0; a.sharpenRadius = 1.4
                    adj.wrappedValue = a
                }
            ) {
                VStack(spacing: 8) {
                    PhotomatorGradientSlider(title: "Intensity", value: adj.sharpenIntensity, range: EditSliderRange.unipolar)
                    PhotomatorGradientSlider(title: "Radius", value: adj.sharpenRadius, range: 0.5...4.0, suffix: "", resetValue: 1.4, decimals: 1)
                }
            }

            // 16. Grain (Screenshot 14: Size 0...200%, Intensity 0...100%)
            PhotomatorCard(
                title: "Grain",
                isEnabled: adj.grainEnabled,
                isModified: adj.wrappedValue.grainIntensity > 0,
                onReset: {
                    var a = adj.wrappedValue
                    a.grainSize = 50; a.grainIntensity = 0
                    adj.wrappedValue = a
                }
            ) {
                VStack(spacing: 8) {
                    PhotomatorGradientSlider(title: "Size", value: adj.grainSize, range: EditSliderRange.grainSize, resetValue: 50)
                    PhotomatorGradientSlider(title: "Intensity", value: adj.grainIntensity, range: EditSliderRange.unipolar)
                }
            }

            // 16.5. Denoise (Luminance + Color)
            PhotomatorCard(
                title: "Denoise",
                isEnabled: adj.denoiseEnabled,
                isModified: adj.wrappedValue.denoiseLuminance > 0 || adj.wrappedValue.denoiseColor > 0,
                onReset: {
                    var a = adj.wrappedValue
                    a.denoiseLuminance = 0; a.denoiseColor = 0
                    adj.wrappedValue = a
                }
            ) {
                VStack(spacing: 8) {
                    PhotomatorGradientSlider(title: "Luminance", value: adj.denoiseLuminance, range: EditSliderRange.unipolar)
                    PhotomatorGradientSlider(title: "Color", value: adj.denoiseColor, range: EditSliderRange.unipolar)
                }
            }

            // 16.8. 3D .cube LUT
            PhotomatorCard(
                title: "LUT (.cube)",
                isEnabled: adj.lutEnabled,
                isModified: adj.wrappedValue.lutPath != nil,
                onReset: {
                    var a = adj.wrappedValue
                    a.lutPath = nil; a.lutIntensity = 100
                    adj.wrappedValue = a
                }
            ) {
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Button {
                            viewModel.importCubeLUTForActiveLayer()
                        } label: {
                            Label("Import .cube…", systemImage: "square.and.arrow.down")
                                .font(.system(size: 11, weight: .medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)

                        if adj.wrappedValue.lutPath != nil {
                            Button {
                                var a = adj.wrappedValue
                                a.lutPath = nil
                                adj.wrappedValue = a
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .frame(width: 24, height: 24)
                                    .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                            .help("Clear LUT")
                        }
                    }

                    if let path = adj.wrappedValue.lutPath {
                        Text(URL(fileURLWithPath: path).lastPathComponent)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    PhotomatorGradientSlider(title: "Intensity", value: adj.lutIntensity, range: EditSliderRange.unipolar, resetValue: 100)
                }
            }

            // 17. Invert Colors
            HStack {
                Text("Invert Colors")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                Toggle("", isOn: adj.invertColors)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .tint(Color.accentColor)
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

    // MARK: - Active Mask Controls Card

    private func activeMaskControlsCard(layerIndex: Int) -> some View {
        let layerBinding = Binding<SelectiveMaskLayer>(
            get: {
                guard layerIndex < viewModel.activeEditRecipe.masks.count else {
                    return SelectiveMaskLayer.makeDefault(kind: .subject)
                }
                return viewModel.activeEditRecipe.masks[layerIndex]
            },
            set: { updated in
                var r = viewModel.activeEditRecipe
                guard layerIndex < r.masks.count else { return }
                r.masks[layerIndex] = updated
                viewModel.updateActiveEditRecipe(r, for: photo.id)
                viewModel.refreshActiveMaskOverlay()
            }
        )
        let layer = layerBinding.wrappedValue

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: layer.kind.systemImage)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.accentColor)
                Text("\(layer.name) Mask")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    viewModel.showMaskOverlay.toggle()
                    viewModel.refreshActiveMaskOverlay()
                } label: {
                    Text(viewModel.showMaskOverlay ? "Hide" : "Show")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(viewModel.showMaskOverlay ? Color.red : .white.opacity(0.85))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(viewModel.showMaskOverlay ? Color.red.opacity(0.20) : Color.white.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Show or hide red mask preview overlay")

                Button {
                    viewModel.invertMaskLayer(id: layer.id)
                } label: {
                    Label(layer.inverted ? "Inverted" : "Invert", systemImage: "circle.lefthalf.filled")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(layer.inverted ? Color.black : .white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(layer.inverted ? Color.accentColor : Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if layer.adjustments.isIdentity {
                HStack(spacing: 5) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.6))
                    Text(layer.kind == .brush && layer.brushStrokes.isEmpty
                         ? "Paint on the photo to build a mask"
                         : "Mask active — adjust sliders below to edit this area")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.72))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            PhotomatorGradientSlider(title: "Opacity", value: layerBinding.opacity, range: EditSliderRange.unipolar, resetValue: 100) {
                viewModel.refreshLayerThumbnails()
            }
            if layer.kind != .adjustments {
                PhotomatorGradientSlider(title: "Feather", value: layerBinding.feather, range: EditSliderRange.unipolar, resetValue: 25) {
                    viewModel.refreshLayerThumbnails()
                }
            }

            if layer.kind == .brush {
                HStack(spacing: 6) {
                    Button { viewModel.brushIsErase = false } label: {
                        Label("Add", systemImage: "plus.circle")
                            .font(.system(size: 11, weight: .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(!viewModel.brushIsErase ? Color.accentColor : Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    Button { viewModel.brushIsErase = true } label: {
                        Label("Erase", systemImage: "eraser")
                            .font(.system(size: 11, weight: .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(viewModel.brushIsErase ? Color.accentColor : Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    Button {
                        var r = viewModel.activeEditRecipe
                        guard layerIndex < r.masks.count else { return }
                        r.masks[layerIndex].brushStrokes = []
                        viewModel.updateActiveEditRecipe(r, for: photo.id)
                        viewModel.refreshActiveMaskOverlay()
                        viewModel.refreshLayerThumbnails()
                    } label: {
                        Label("Clear", systemImage: "trash")
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .disabled(layer.brushStrokes.isEmpty)
                    .help("Clear all brush strokes on this mask")
                }
                PhotomatorGradientSlider(title: "Brush Size", value: $viewModel.brushRadius, range: 0.01...0.22, suffix: "", resetValue: 0.06, decimals: 2)
                PhotomatorGradientSlider(title: "Softness", value: $viewModel.brushSoftness, range: 0...1, suffix: "", resetValue: 0.5, decimals: 2)
            } else if layer.kind == .colorRange {
                PhotomatorGradientSlider(
                    title: "Target Hue",
                    value: layerBinding.targetHue,
                    range: 0...1,
                    suffix: "",
                    resetValue: 0.58,
                    decimals: 2,
                    trackColors: [.red, .yellow, .green, .cyan, .blue, .purple, .red],
                    showCenterTick: false
                )
                PhotomatorGradientSlider(title: "Range", value: layerBinding.colorRangeSoftness, range: EditSliderRange.unipolar, resetValue: 35)
            } else if layer.kind == .luminanceRange {
                PhotomatorGradientSlider(title: "Min Luma", value: layerBinding.luminanceMin, range: 0...0.95, suffix: "", resetValue: 0.55, decimals: 2)
                PhotomatorGradientSlider(title: "Max Luma", value: layerBinding.luminanceMax, range: 0.05...1.0, suffix: "", resetValue: 1.0, decimals: 2)
            } else if layer.kind == .objectSelect {
                Text(layer.objectPoints.isEmpty
                     ? "Click any object on the photo to select it."
                     : "\(layer.objectPoints.count) object point(s) selected.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.75))
            }

            // Composite Sub-Masks (Add / Subtract / Intersect)
            Divider().background(Color.white.opacity(0.10))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Text("Combine")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                    Spacer()
                    ForEach(MaskCombineOperation.allCases) { op in
                        Menu {
                            ForEach([SelectiveMaskKind.subject, .sky, .background, .brush, .linearGradient, .radialGradient, .colorRange, .luminanceRange], id: \.self) { kind in
                                Button {
                                    viewModel.addSubMask(to: layer.id, kind: kind, operation: op)
                                } label: {
                                    Label(kind.displayName, systemImage: kind.systemImage)
                                }
                            }
                        } label: {
                            Text(op.symbol)
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white.opacity(0.9))
                                .frame(width: 24, height: 20)
                                .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .frame(width: 24)
                        .help("\(op.displayName) a sub-mask to this layer")
                    }
                }

                if !layer.subMasks.isEmpty {
                    ForEach(layer.subMasks) { sub in
                        HStack(spacing: 6) {
                            Text(sub.operation.symbol)
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 14)
                            Image(systemName: sub.kind.systemImage)
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.8))
                            Text(sub.kind.shortName)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.9))
                            Spacer()
                            Button {
                                viewModel.removeSubMask(id: sub.id, from: layer.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.6))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor.opacity(0.32), lineWidth: 1))
    }

    // MARK: - Retouch & AI Enhancement Panel

    private var retouchInspectorContent: some View {
        let totalStrokes = viewModel.activeEditRecipe.repairStrokes.count + viewModel.activeEditRecipe.cloneStrokes.count

        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Healing & Clone")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)

                Picker("Retouch Tool", selection: $viewModel.retouchMode) {
                    ForEach(PhotoLibraryViewModel.RetouchToolKind.allCases) { tool in
                        Text(tool.rawValue).tag(tool)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text(viewModel.retouchMode == .repair
                     ? "Paint over blemishes or distractions to heal them non-destructively."
                     : "Option-click to set the source point, then drag to clone.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.72))

                PhotomatorGradientSlider(title: "Brush Size", value: $viewModel.retouchBrushSize, range: 0.01...0.16, suffix: "", resetValue: 0.04, decimals: 2)
                PhotomatorGradientSlider(title: "Softness", value: $viewModel.retouchBrushSoftness, range: 0...1, suffix: "", resetValue: 0.65, decimals: 2)
                if viewModel.retouchMode == .clone {
                    PhotomatorGradientSlider(title: "Opacity", value: $viewModel.retouchBrushOpacity, range: 0.05...1, suffix: "", resetValue: 1.0, decimals: 2)
                }

                if totalStrokes > 0 {
                    Button(role: .destructive) {
                        viewModel.clearRetouchStrokes()
                    } label: {
                        Text("Clear \(totalStrokes) Stroke\(totalStrokes == 1 ? "" : "s")")
                            .font(.system(size: 11.5, weight: .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(12)
            .background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.09), lineWidth: 0.8))

            VStack(alignment: .leading, spacing: 8) {
                Text("AI Enhancement")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)

                Toggle("Smart Deband", isOn: recipeBinding.smartDeband)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 11.5))

                Toggle("Super Resolution (2×)", isOn: recipeBinding.superResolutionEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 11.5))

                Toggle("HDR / EDR Mode", isOn: recipeBinding.hdrEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 11.5))
            }
            .padding(12)
            .background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.09), lineWidth: 0.8))

            VStack(alignment: .leading, spacing: 6) {
                Text("Optional CoreML Packs")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)

                ForEach(DevelopModelKind.allCases) { kind in
                    let status = DevelopModelStore.shared.status(for: kind)
                    HStack {
                        Text(kind.displayName)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.85))
                        Spacer()
                        Text(status.label)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(status == .builtInFallback ? .white.opacity(0.55) : Color.green)
                    }
                }

                Button {
                    DevelopModelStore.shared.ensureRootDirectoryExists()
                    NSWorkspace.shared.open(DevelopModelStore.shared.rootDirectory)
                } label: {
                    Label("Open Models Folder", systemImage: "folder")
                        .font(.system(size: 11, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .padding(.top, 2)
            }
            .padding(12)
            .background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.09), lineWidth: 0.8))
        }
    }

    // MARK: - Photomator Crop Panel (Screenshots 15–18)

    private var cropAspectBinding: Binding<CropAspectPreset> {
        Binding(
            get: { viewModel.activeEditRecipe.cropAspectPreset },
            set: { preset in
                var r = viewModel.activeEditRecipe
                r.cropAspectPreset = preset
                if let targetRatio = preset.ratio {
                    let rawAspect = max(viewModel.focusedPreviewAspectRatio, 0.1)
                    let isRotated = (r.rotationQuarterTurns % 2) != 0
                    let imageAspect = isRotated ? (1.0 / rawAspect) : rawAspect
                    if targetRatio >= imageAspect {
                        let w = 1.0
                        let h = min(max(imageAspect / targetRatio, 0.05), 1.0)
                        r.cropRect = NormalizedRect(x: 0, y: (1.0 - h) * 0.5, width: w, height: h)
                    } else {
                        let h = 1.0
                        let w = min(max(targetRatio / imageAspect, 0.05), 1.0)
                        r.cropRect = NormalizedRect(x: (1.0 - w) * 0.5, y: 0, width: w, height: h)
                    }
                } else if preset == .original {
                    r.cropRect = .full
                }
                viewModel.updateActiveEditRecipe(r, for: photo.id)
            }
        )
    }

    private var cropInspectorContent: some View {
        VStack(spacing: 10) {
            // Aspect Ratio Picker
            Picker("Aspect", selection: cropAspectBinding) {
                ForEach(CropAspectPreset.allCases) { p in
                    Text(p.displayName).tag(p)
                }
            }
            .labelsHidden()
            .controlSize(.regular)

            // Rotate & Flip 4-button bar
            HStack(spacing: 6) {
                cropIconButton("rotate.left", help: "Rotate Left") {
                    var r = viewModel.activeEditRecipe
                    r.rotationQuarterTurns = (r.rotationQuarterTurns + 3) % 4
                    viewModel.updateActiveEditRecipe(r, for: photo.id)
                }
                cropIconButton("rotate.right", help: "Rotate Right") {
                    var r = viewModel.activeEditRecipe
                    r.rotationQuarterTurns = (r.rotationQuarterTurns + 1) % 4
                    viewModel.updateActiveEditRecipe(r, for: photo.id)
                }
                cropIconButton("arrow.left.and.right.righttriangle.left.righttriangle.right", help: "Flip Horizontal") {
                    var r = viewModel.activeEditRecipe
                    r.flipHorizontal.toggle()
                    viewModel.updateActiveEditRecipe(r, for: photo.id)
                }
                cropIconButton("arrow.up.and.down.righttriangle.up.righttriangle.down", help: "Flip Vertical") {
                    var r = viewModel.activeEditRecipe
                    r.flipVertical.toggle()
                    viewModel.updateActiveEditRecipe(r, for: photo.id)
                }
            }

            // Straighten card
            VStack(spacing: 8) {
                PhotomatorGradientSlider(title: "Straighten", value: recipeBinding.straightenAngle, range: EditSliderRange.straighten, suffix: "°")
                HStack(spacing: 6) {
                    Button {
                        viewModel.autoStraightenFocusedPhoto()
                    } label: {
                        Text("Auto Straighten")
                            .font(.system(size: 11.5, weight: .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        viewModel.autoComposeFocusedPhoto()
                    } label: {
                        Label("Auto Crop", systemImage: "sparkles")
                            .font(.system(size: 11.5, weight: .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.bordered)
                    .help("ML Auto-Compose crop from faces and salient subject")
                }
            }
            .padding(12)
            .background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.white.opacity(0.09), lineWidth: 0.8)
            )

            // Perspective card
            VStack(alignment: .leading, spacing: 8) {
                Text("Perspective")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                PhotomatorGradientSlider(title: "Vertical", value: recipeBinding.perspectiveVertical, range: EditSliderRange.bipolar)
                PhotomatorGradientSlider(title: "Horizontal", value: recipeBinding.perspectiveHorizontal, range: EditSliderRange.bipolar)
            }
            .padding(12)
            .background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.white.opacity(0.09), lineWidth: 0.8)
            )

            // Lens Correction card (Fujifilm RAF embedded profile + manual barrel/pincushion dewarp)
            let isRAF = (photo.preferredEditMasterURL?.pathExtension.lowercased() == "raf")
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Lens Correction")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    if isRAF {
                        Text("Camera Profile")
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .foregroundStyle(Color.blue)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.blue.opacity(0.18), in: Capsule())
                    }
                    Toggle("", isOn: recipeBinding.lensCorrectionEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .tint(Color.accentColor)
                }

                if viewModel.activeEditRecipe.lensCorrectionEnabled {
                    PhotomatorGradientSlider(
                        title: "Auto Lens Vignette",
                        value: recipeBinding.lensVignetteCorrection,
                        range: EditSliderRange.unipolar,
                        resetValue: 100
                    )
                    HStack {
                        Text("Chromatic Aberration")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.85))
                        Spacer()
                        Toggle("", isOn: recipeBinding.chromaticAberrationEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .tint(Color.accentColor)
                    }
                }

                PhotomatorGradientSlider(
                    title: "Manual Distortion",
                    value: recipeBinding.lensDistortion,
                    range: EditSliderRange.bipolar,
                    resetValue: 0
                )
            }
            .padding(12)
            .background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.white.opacity(0.09), lineWidth: 0.8)
            )

            // Overlay card
            VStack(alignment: .leading, spacing: 8) {
                Text("Overlay")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                Picker("Style", selection: recipeBinding.cropOverlayStyle) {
                    ForEach(CropOverlayStyle.allCases) { style in
                        Label(style.displayName, systemImage: style.systemImage).tag(style)
                    }
                }
                .labelsHidden()
                Picker("Visibility", selection: recipeBinding.cropOverlayVisibility) {
                    ForEach(CropOverlayVisibility.allCases) { vis in
                        Text(vis.displayName).tag(vis)
                    }
                }
                .labelsHidden()
            }
            .padding(12)
            .background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.white.opacity(0.09), lineWidth: 0.8)
            )
        }
    }

    private func cropIconButton(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.9))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: - Presets Strip

    private var presetsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button {
                    newPresetName = ""
                    showSavePresetPopover = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.88))
                        .frame(width: 24, height: 22)
                        .background(Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Save current adjustments as a custom preset")
                .popover(isPresented: $showSavePresetPopover, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Save Preset")
                            .font(.system(size: 12, weight: .semibold))
                        TextField("Preset name", text: $newPresetName)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 180)
                        HStack {
                            Spacer()
                            Button("Cancel") { showSavePresetPopover = false }
                                .buttonStyle(.bordered)
                            Button("Save") {
                                userPresets.savePreset(name: newPresetName, adjustments: viewModel.activeEditRecipe.base)
                                showSavePresetPopover = false
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(newPresetName.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                    .padding(12)
                }

                ForEach(userPresets.presets) { preset in
                    let isActive = viewModel.activeEditRecipe.appliedPresetName == preset.name
                    Button {
                        var next = viewModel.activeEditRecipe
                        next.base = preset.adjustments
                        next.appliedPresetName = preset.name
                        viewModel.updateActiveEditRecipe(next, for: photo.id)
                    } label: {
                        Text(preset.name)
                            .font(.system(size: 10.5, weight: isActive ? .semibold : .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(isActive ? Color.accentColor : Color.blue.opacity(0.24), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Delete Preset", role: .destructive) {
                            userPresets.deletePreset(id: preset.id)
                        }
                    }
                }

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
                        next.perspectiveVertical = cur.perspectiveVertical
                        next.perspectiveHorizontal = cur.perspectiveHorizontal
                        next.masks = cur.masks
                        viewModel.updateActiveEditRecipe(next, for: photo.id)
                    } label: {
                        Text(preset.name)
                            .font(.system(size: 10.5, weight: isActive ? .semibold : .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(isActive ? Color.accentColor : Color.white.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(preset.subtitle)
                }
            }
            .padding(.vertical, 1)
        }
    }

    // MARK: - Pinned Bottom Footer (Screenshot 4)

    private var pinnedFooter: some View {
        VStack(spacing: 8) {
            if viewModel.developToolMode == .adjust {
                PhotomatorGradientSlider(
                    title: "Intensity",
                    value: activeAdjustmentBinding.intensity,
                    range: EditSliderRange.unipolar,
                    resetValue: 100
                )
            }

            HStack(spacing: 8) {
                Button {
                    if viewModel.developToolMode == .crop {
                        var r = viewModel.activeEditRecipe
                        r.cropRect = .full
                        r.cropAspectPreset = .original
                        r.straightenAngle = 0
                        r.rotationQuarterTurns = 0
                        r.flipHorizontal = false
                        r.flipVertical = false
                        r.perspectiveVertical = 0
                        r.perspectiveHorizontal = 0
                        r.lensDistortion = 0
                        viewModel.updateActiveEditRecipe(r, for: photo.id)
                    } else {
                        viewModel.resetFocusedPhotoEdits()
                    }
                } label: {
                    Text(viewModel.developToolMode == .adjust && viewModel.selectedMaskLayerID != nil ? "Reset Layer" : "Reset")
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.bordered)

                if viewModel.developToolMode == .adjust && viewModel.selectedMaskLayerID != nil {
                    Button {
                        viewModel.revertFocusedPhotoToOriginal()
                    } label: {
                        Text("Revert")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.bordered)
                    .help("Remove all edits, masks, and the .duckedit sidecar")
                }

                if viewModel.developToolMode == .crop {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            viewModel.developToolMode = .adjust
                        }
                    } label: {
                        Text("Done")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .help("Apply crop and return to Adjust (↩)")
                }

                if viewModel.developToolMode == .adjust {
                    Menu {
                        Button {
                            viewModel.autoEnhanceFocusedPhoto()
                        } label: {
                            Label("Auto Enhance (ML)", systemImage: "sparkles")
                        }
                        if viewModel.selectedCount > 1 {
                            Button {
                                viewModel.autoEnhanceSelectedPhotos()
                            } label: {
                                Label("Batch Auto Enhance (\(viewModel.selectedCount))", systemImage: "wand.and.stars")
                            }
                        }
                        Button {
                            var r = viewModel.activeEditRecipe
                            r.smartDeband.toggle()
                            viewModel.updateActiveEditRecipe(r, for: photo.id)
                        } label: {
                            Label(viewModel.activeEditRecipe.smartDeband ? "Disable Smart Deband" : "Enable Smart Deband", systemImage: "waveform.path.ecg")
                        }
                        Button(role: .destructive) {
                            viewModel.revertFocusedPhotoToOriginal()
                        } label: {
                            Label("Revert to Original", systemImage: "arrow.uturn.backward")
                        }
                        Divider()
                        Button {
                            viewModel.copyFocusedPhotoEdits()
                        } label: {
                            Label("Copy Adjustments", systemImage: "doc.on.doc")
                        }
                        Button {
                            viewModel.pasteEditsToSelection()
                        } label: {
                            Label("Paste Adjustments", systemImage: "doc.on.clipboard")
                        }
                        .disabled(viewModel.copiedEditRecipe == nil)
                        Divider()
                        Button {
                            var r = viewModel.activeEditRecipe
                            r.hdrEnabled.toggle()
                            viewModel.updateActiveEditRecipe(r, for: photo.id)
                        } label: {
                            Label(viewModel.activeEditRecipe.hdrEnabled ? "Disable HDR" : "Enable HDR", systemImage: "sun.max")
                        }
                        Button {
                            var a = activeAdjustmentBinding.wrappedValue
                            a.invertColors.toggle()
                            activeAdjustmentBinding.wrappedValue = a
                        } label: {
                            Label(activeAdjustmentBinding.wrappedValue.invertColors ? "Disable Invert Colors" : "Invert Colors", systemImage: "circle.lefthalf.filled")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 16))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 24)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }
}
