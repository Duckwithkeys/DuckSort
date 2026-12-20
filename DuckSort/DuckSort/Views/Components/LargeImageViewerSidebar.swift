//
//  LargeImageViewerSidebar.swift
//  DuckSort
//

import SwiftUI

struct LargeImageViewerSidebar: View {
    @ObservedObject var viewModel: PhotoLibraryViewModel
    @ObservedObject private var preferences = UserPreferences.shared

    @State private var isEditHovered = false
    @State private var isFlagHovered = false
    @State private var isRejectHovered = false
    @State private var hoverStarRating: Int? = nil
    @State private var tagSearchText = ""
    @State private var targetCategoryID: UUID? = nil
    @FocusState private var isTagSearchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            // Keep the macOS titlebar band clear so the Info | Adjust picker
            // sits cleanly below the window toolbar and stays clickable.
            (viewModel.viewerInspectorTab == .adjust ? Color(white: 0.095) : Theme.Color.sidebarBackground)
                .frame(height: 52)
                .overlay(
                    Rectangle()
                        .fill(Theme.Color.separator)
                        .frame(height: 1),
                    alignment: .bottom
                )

            Picker("Inspector Tab", selection: $viewModel.viewerInspectorTab) {
                ForEach(PhotoLibraryViewModel.ViewerInspectorTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, Theme.Space.s12)
            .padding(.vertical, Theme.Space.s8)
            .background(viewModel.viewerInspectorTab == .adjust ? Color(white: 0.095) : Color.clear)

            Divider()
                .background(Theme.Color.separator)

            if viewModel.viewerInspectorTab == .adjust, let photo = viewModel.currentFocusedPhotoSet {
                DevelopInspectorView(viewModel: viewModel, photo: photo)
            } else {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.s20) {
                    quickActionsSection

                    // Section 1: Tags with Search & In-Place Creation
                    VStack(alignment: .leading, spacing: Theme.Space.s10) {
                        HStack {
                            sectionHeader("TAGS")
                            Spacer()
                            if let photo = viewModel.currentFocusedPhotoSet {
                                Menu {
                                    ForEach(viewModel.tagStore.categories) { category in
                                        let catTags = viewModel.tags(in: category.id)
                                        if !catTags.isEmpty {
                                            Section(category.name) {
                                                ForEach(catTags) { tag in
                                                    Button {
                                                        let isAssigned = viewModel.assignedTags(for: photo).contains(where: { $0.id == tag.id })
                                                        if isAssigned {
                                                            viewModel.removeTag(tag, from: photo.id)
                                                        } else {
                                                            viewModel.applyTag(tag, to: photo.id)
                                                        }
                                                        dismissFocus()
                                                    } label: {
                                                        let isAssigned = viewModel.assignedTags(for: photo).contains(where: { $0.id == tag.id })
                                                        Label(tag.name, systemImage: isAssigned ? "checkmark" : "tag")
                                                    }
                                                }
                                            }
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 3) {
                                        Image(systemName: "plus.circle.fill")
                                            .font(.system(size: 11, weight: .semibold))
                                        Text("Add Tag")
                                            .font(Theme.Font.caption2)
                                    }
                                    .foregroundStyle(Theme.Color.accent)
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                            }
                        }

                        if let photo = viewModel.currentFocusedPhotoSet {
                            // Category Selector for New Tag Creation
                            if !viewModel.tagStore.categories.isEmpty {
                                HStack(spacing: Theme.Space.s4) {
                                    Text("Category:")
                                        .font(Theme.Font.caption2)
                                        .foregroundStyle(Theme.Color.textSecondary)

                                    Menu {
                                        Button("Default / First Category") {
                                            targetCategoryID = nil
                                        }
                                        Divider()
                                        ForEach(viewModel.tagStore.categories) { cat in
                                            Button {
                                                targetCategoryID = cat.id
                                            } label: {
                                                HStack {
                                                    Text(cat.name)
                                                    if (targetCategoryID ?? viewModel.tagStore.categories.first?.id) == cat.id {
                                                        Image(systemName: "checkmark")
                                                    }
                                                }
                                            }
                                        }
                                    } label: {
                                        let catName = targetCategoryID.flatMap { viewModel.tagStore.categoryName(id: $0) } ?? viewModel.tagStore.categories.first?.name ?? "General"
                                        Text(catName)
                                            .font(Theme.Font.caption2)
                                            .fontWeight(.semibold)
                                            .foregroundStyle(Theme.Color.accent)
                                    }
                                    .menuStyle(.borderlessButton)
                                    .fixedSize()

                                    Spacer()
                                }
                            }

                            // Inline Tag Search / Add Field
                            HStack(spacing: Theme.Space.s6) {
                                Image(systemName: "magnifyingglass")
                                    .font(Theme.Font.caption2)
                                    .foregroundStyle(Theme.Color.textSecondary)

                                TextField("Search or add custom tag…", text: $tagSearchText)
                                    .textFieldStyle(.plain)
                                    .font(Theme.Font.caption)
                                    .focused($isTagSearchFocused)
                                    .autocorrectionDisabled()
                                    .writingToolsBehavior(.disabled)
                                    .onSubmit {
                                        let trimmed = tagSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
                                        if !trimmed.isEmpty {
                                            viewModel.createAndApplyTag(named: trimmed, categoryID: targetCategoryID, to: photo.id)
                                            tagSearchText = ""
                                        }
                                        dismissFocus()
                                    }

                                if !tagSearchText.isEmpty {
                                    Button {
                                        tagSearchText = ""
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(Theme.Font.caption2)
                                            .foregroundStyle(Theme.Color.textSecondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, Theme.Space.s8)
                            .padding(.vertical, Theme.Space.s6)
                            .background(Color(NSColor.textBackgroundColor).opacity(0.4), in: RoundedRectangle(cornerRadius: Theme.Radius.m))
                            .overlay(
                                RoundedRectangle(cornerRadius: Theme.Radius.m)
                                    .stroke(isTagSearchFocused ? Theme.Color.accent : Theme.Color.separator.opacity(0.6), lineWidth: isTagSearchFocused ? 1.5 : Theme.Stroke.hairline)
                            )
                            .background {
                                Button("") {
                                    dismissFocus()
                                }
                                .keyboardShortcut(.cancelAction)
                                .opacity(0)
                                .frame(width: 0, height: 0)
                            }

                            // Matching Tag Suggestions / Create Tag Pill
                            if !tagSearchText.isEmpty {
                                let query = tagSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
                                let assignedIDs = Set(viewModel.assignedTags(for: photo).map(\.id))
                                let matchingUnassigned = viewModel.tagStore.tags.filter {
                                    $0.name.localizedCaseInsensitiveContains(query) && !assignedIDs.contains($0.id)
                                }
                                let exactMatchExists = viewModel.tagStore.tags.contains {
                                    $0.name.localizedCaseInsensitiveCompare(query) == .orderedSame
                                }

                                VStack(alignment: .leading, spacing: Theme.Space.s4) {
                                    ForEach(matchingUnassigned.prefix(4)) { tag in
                                        Button {
                                            viewModel.applyTag(tag, to: photo.id)
                                            tagSearchText = ""
                                            dismissFocus()
                                        } label: {
                                            HStack(spacing: Theme.Space.s6) {
                                                Circle().fill(tag.color).frame(width: 7, height: 7)
                                                Text("Add \(tag.name)")
                                                    .font(Theme.Font.caption)
                                                    .foregroundStyle(Theme.Color.textPrimary)
                                                Spacer()
                                                if let catName = viewModel.tagStore.categoryName(id: tag.categoryID) {
                                                    Text(catName)
                                                        .font(Theme.Font.badgeTiny)
                                                        .foregroundStyle(Theme.Color.textTertiary)
                                                }
                                                Image(systemName: "plus")
                                                    .font(.system(size: 9, weight: .bold))
                                                    .foregroundStyle(Theme.Color.accent)
                                            }
                                            .padding(.horizontal, Theme.Space.s8)
                                            .padding(.vertical, Theme.Space.s4)
                                            .background(Theme.Color.rowHoverFill, in: RoundedRectangle(cornerRadius: Theme.Radius.s))
                                        }
                                        .buttonStyle(.responsive)
                                    }

                                    if !exactMatchExists && !query.isEmpty {
                                        let catName = targetCategoryID.flatMap { viewModel.tagStore.categoryName(id: $0) } ?? viewModel.tagStore.categories.first?.name ?? "General"
                                        Button {
                                            viewModel.createAndApplyTag(named: query, categoryID: targetCategoryID, to: photo.id)
                                            tagSearchText = ""
                                            dismissFocus()
                                        } label: {
                                            HStack(spacing: Theme.Space.s6) {
                                                Image(systemName: "plus.circle.fill")
                                                    .foregroundStyle(Theme.Color.accent)
                                                    .font(.system(size: 11, weight: .bold))
                                                Text("Create tag \"\(query)\" in \(catName)")
                                                    .font(Theme.Font.caption)
                                                    .fontWeight(.semibold)
                                                    .foregroundStyle(Theme.Color.accent)
                                                Spacer()
                                            }
                                            .padding(.horizontal, Theme.Space.s8)
                                            .padding(.vertical, Theme.Space.s6)
                                            .background(Theme.Color.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.s))
                                        }
                                        .buttonStyle(.responsive)
                                    }
                                }
                                .padding(.vertical, 2)
                            }

                            // Active Tags List with Two-Finger Click / Right-Click Category Switcher
                            let assignedTags = viewModel.assignedTags(for: photo)
                            if assignedTags.isEmpty && tagSearchText.isEmpty {
                                Text("No tags applied")
                                    .font(Theme.Font.caption)
                                    .foregroundStyle(Theme.Color.textSecondary)
                            } else {
                                VStack(alignment: .leading, spacing: Theme.Space.s6) {
                                    ForEach(assignedTags) { tag in
                                        HStack(spacing: Theme.Space.s6) {
                                            Circle()
                                                .fill(tag.color)
                                                .frame(width: 8, height: 8)
                                            Text(tag.name)
                                                .font(Theme.Font.caption)
                                                .foregroundStyle(Theme.Color.textPrimary)
                                            Spacer()
                                            if let catName = viewModel.tagStore.categoryName(id: tag.categoryID) {
                                                Text(catName)
                                                    .font(Theme.Font.badgeTiny)
                                                    .foregroundStyle(Theme.Color.textTertiary)
                                            }
                                            Button {
                                                viewModel.removeTag(tag, from: photo.id)
                                            } label: {
                                                Image(systemName: "xmark.circle.fill")
                                                    .font(Theme.Font.caption2)
                                                    .foregroundStyle(Theme.Color.textSecondary)
                                            }
                                            .buttonStyle(.plain)
                                            .help("Remove tag")
                                        }
                                        .padding(.horizontal, Theme.Space.s8)
                                        .padding(.vertical, Theme.Space.s4)
                                        .background(tag.color.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.m))
                                        .contextMenu {
                                            Menu("Move to Category") {
                                                ForEach(viewModel.tagStore.categories) { category in
                                                    Button {
                                                        viewModel.moveTag(tag, to: category.id)
                                                    } label: {
                                                        HStack {
                                                            Text(category.name)
                                                            if tag.categoryID == category.id {
                                                                Image(systemName: "checkmark")
                                                            }
                                                        }
                                                    }
                                                }
                                            }

                                            Divider()

                                            Button("Remove from this Photo") {
                                                viewModel.removeTag(tag, from: photo.id)
                                            }
                                        }
                                    }
                                }
                            }
                        } else {
                            Text("No photo selected")
                                .font(Theme.Font.caption)
                                .foregroundStyle(Theme.Color.textSecondary)
                        }
                    }

                    Divider()

                    PeopleSuggestionsSection(library: viewModel, review: viewModel.peopleReview)

                    // Section 2: Metadata
                    VStack(alignment: .leading, spacing: Theme.Space.s12) {
                        sectionHeader("IMAGE METADATA")

                        if let photo = viewModel.currentFocusedPhotoSet {
                            let meta = viewModel.metadata(for: photo)

                            VStack(alignment: .leading, spacing: Theme.Space.s10) {
                                metadataField(label: "Filename", value: photo.baseName, systemImage: "photo")
                                filesInSet(photo)
                                metadataField(label: "Captured", value: meta.captureDate.map(formatDate) ?? "—", systemImage: "calendar")
                                metadataField(label: "Camera",   value: meta.cameraModel ?? "—", systemImage: "camera")
                                metadataField(label: "Lens",     value: meta.lensModel ?? "—", systemImage: "magnifyingglass.circle")
                                metadataField(label: "Aperture", value: formatAperture(meta.aperture), systemImage: "camera.aperture")
                                metadataField(label: "Shutter",  value: formatShutter(meta.shutterSpeed), systemImage: "timer")
                                metadataField(label: "ISO",      value: formatISO(meta.iso), systemImage: "sensor.fill")
                            }
                        } else {
                            Text("No photo selected")
                                .font(Theme.Font.caption)
                                .foregroundStyle(Theme.Color.textSecondary)
                        }
                    }

                    Divider()

                    // Section 2.6: Caption / Description
                    if let photo = viewModel.currentFocusedPhotoSet {
                        CaptionEditorView(viewModel: viewModel, photoSet: photo)
                    }

                    Divider()

                    // Section 2.7: Auto-tag suggestions (machine learning)
                    AutoTagSuggestionsView(viewModel: viewModel)

                    Divider()

                    // Section 3: Advanced EXIF (toggle-gated by menu bar)
                    if preferences.showAdvancedEXIF {
                        VStack(alignment: .leading, spacing: Theme.Space.s12) {
                            sectionHeader("ADVANCED EXIF")

                            if let photo = viewModel.currentFocusedPhotoSet {
                                let meta = viewModel.metadata(for: photo)

                                VStack(alignment: .leading, spacing: Theme.Space.s10) {
                                    metadataField(
                                        label: "Focal Length",
                                        value: formatFocalLength(meta.focalLength, equivalent35mm: meta.focalLengthIn35mm),
                                        systemImage: "viewfinder"
                                    )
                                    metadataField(
                                        label: "White Balance",
                                        value: meta.whiteBalance ?? "—",
                                        systemImage: "thermometer.sun"
                                    )
                                    metadataField(
                                        label: "Flash",
                                        value: formatFlash(fired: meta.flashFired, mode: meta.flashMode),
                                        systemImage: "bolt.fill"
                                    )
                                    metadataField(
                                        label: "Exposure Program",
                                        value: meta.exposureProgram ?? "—",
                                        systemImage: "slider.horizontal.3"
                                    )
                                    metadataField(
                                        label: "Metering Mode",
                                        value: meta.meteringMode ?? "—",
                                        systemImage: "scope"
                                    )
                                    metadataField(
                                        label: "Exposure Bias",
                                        value: formatExposureBias(meta.exposureBias),
                                        systemImage: "plus.forwardslash.minus"
                                    )
                                    metadataField(
                                        label: "Dimensions",
                                        value: formatDimensions(width: meta.pixelWidth, height: meta.pixelHeight),
                                        systemImage: "ruler"
                                    )
                                    metadataField(
                                        label: "Color Space",
                                        value: meta.colorSpace ?? "—",
                                        systemImage: "paintpalette"
                                    )
                                    metadataField(
                                        label: "Color Profile",
                                        value: meta.colorProfile ?? "—",
                                        systemImage: "swatchpalette"
                                    )
                                    metadataField(
                                        label: "Orientation",
                                        value: formatOrientation(meta.orientation),
                                        systemImage: "rotate.right"
                                    )
                                    metadataField(
                                        label: "GPS Coordinates",
                                        value: formatGPS(latitude: meta.gpsLatitude, longitude: meta.gpsLongitude),
                                        systemImage: "location"
                                    )
                                    metadataField(
                                        label: "GPS Altitude",
                                        value: formatAltitude(meta.gpsAltitude),
                                        systemImage: "mountain.2"
                                    )
                                }
                            } else {
                                Text("No photo selected")
                                    .font(Theme.Font.caption)
                                    .foregroundStyle(Theme.Color.textSecondary)
                            }
                        }

                        Divider()
                    }

                    // Section 6: Export Preview (moved to bottom)
                    VStack(alignment: .leading, spacing: Theme.Space.s10) {
                        sectionHeader("ROUTED EXPORT PREVIEW")

                        if let photo = viewModel.currentFocusedPhotoSet {
                            let meta = viewModel.metadata(for: photo)
                            let tags = viewModel.assignedTags(for: photo)

                            VStack(alignment: .leading, spacing: Theme.Space.s8) {
                                if let rule = viewModel.ruleStore.selectedRule {
                                    VStack(alignment: .leading, spacing: Theme.Space.s4) {
                                        Text("Active Rule")
                                            .font(Theme.Font.caption)
                                            .foregroundStyle(Theme.Color.textSecondary)
                                        Text(rule.name)
                                            .font(Theme.Font.caption)
                                    }

                                    if let dest = viewModel.destinationDirectory {
                                        let folders = ExportPathRouter.destinationFolders(
                                            base: dest,
                                            rule: rule.components,
                                            metadata: meta,
                                            assignedTags: tags
                                        ) {
                                            viewModel.tagStore.categoryName(id: $0)
                                        }

                                        VStack(alignment: .leading, spacing: Theme.Space.s4) {
                                            Text(folders.count <= 1 ? "Folder Destination" : "Folder Destinations")
                                                .font(Theme.Font.caption)
                                                .foregroundStyle(Theme.Color.textSecondary)
                                            ForEach(folders, id: \.self) { folder in
                                                Text(folder.path)
                                                    .font(Theme.Font.monoBody)
                                                    .foregroundStyle(Theme.Color.textSecondary)
                                                    .lineLimit(2)
                                                    .truncationMode(.middle)
                                            }
                                        }
                                    }
                                } else {
                                    Text("No rule selected")
                                        .font(Theme.Font.caption)
                                        .foregroundStyle(Theme.Color.warning)
                                }
                            }
                            .padding(Theme.Space.s10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.Color.cellBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.m))
                            .overlay(
                                RoundedRectangle(cornerRadius: Theme.Radius.m)
                                    .stroke(Theme.Color.separator, lineWidth: Theme.Stroke.hairline)
                            )
                        }
                    }
                }
                .padding(Theme.Space.s14)
            }
            }
        }
        .frame(width: 290)
        .background(.regularMaterial)
        .overlay(Divider(), alignment: .leading)
    }

    @ViewBuilder
    private var quickActionsSection: some View {
        if let photo = viewModel.currentFocusedPhotoSet {
            let rating = photo.rating ?? 0
            
            VStack(alignment: .leading, spacing: Theme.Space.s10) {
                sectionHeader("QUICK ACTIONS")
                
                HStack(spacing: 8) {
                    // Star Rating Control
                    HStack(spacing: 2) {
                        ForEach(1...5, id: \.self) { star in
                            Button {
                                let newRating = (rating == star) ? 0 : star
                                viewModel.setRating(newRating == 0 ? nil : newRating, for: photo.id)
                            } label: {
                                let displayFilled = star <= (hoverStarRating ?? rating)
                                Image(systemName: displayFilled ? "star.fill" : "star")
                                    .font(.system(size: 13))
                                    .foregroundStyle(displayFilled ? Theme.Color.rating : Theme.Color.textSecondary)
                                    .frame(width: 18, height: 18)
                            }
                            .buttonStyle(.plain)
                            .onHover { isHovered in
                                if isHovered {
                                    hoverStarRating = star
                                } else {
                                    hoverStarRating = nil
                                }
                            }
                        }
                    }
                    .help("Set Star Rating")
                    
                    Spacer()
                    
                    // Pick Flag Button
                    Button {
                        viewModel.setPick(photo.pick == 1 ? 0 : 1, forIDs: [photo.id])
                    } label: {
                        Image(systemName: photo.pick == 1 ? "flag.fill" : "flag")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(photo.pick == 1 ? Theme.Color.danger : (isFlagHovered ? Theme.Color.accent : Theme.Color.textSecondary))
                            .frame(width: 24, height: 24)
                            .background(Theme.Color.cellBackground)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.s))
                            .overlay(
                                RoundedRectangle(cornerRadius: Theme.Radius.s)
                                    .stroke(Theme.Color.separator, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .onHover { isFlagHovered = $0 }
                    .help("Toggle Pick Flag")
                    
                    // Reject Flag Button
                    Button {
                        viewModel.setPick(photo.pick == -1 ? 0 : -1, forIDs: [photo.id])
                    } label: {
                        Image(systemName: photo.pick == -1 ? "flag.slash.fill" : "flag.slash")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(photo.pick == -1 ? Theme.Color.warning : (isRejectHovered ? Theme.Color.accent : Theme.Color.textSecondary))
                            .frame(width: 24, height: 24)
                            .background(Theme.Color.cellBackground)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.s))
                            .overlay(
                                RoundedRectangle(cornerRadius: Theme.Radius.s)
                                    .stroke(Theme.Color.separator, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .onHover { isRejectHovered = $0 }
                    .help("Toggle Reject Flag")
                    
                    // Edit Button (Photomator)
                    Button {
                        viewModel.openFocusedPhotoInPhotomator()
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(isEditHovered ? Theme.Color.accent : Theme.Color.textSecondary)
                            .frame(width: 24, height: 24)
                            .background(Theme.Color.cellBackground)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.s))
                            .overlay(
                                RoundedRectangle(cornerRadius: Theme.Radius.s)
                                    .stroke(Theme.Color.separator, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .onHover { isEditHovered = $0 }
                    .help("Open in Photomator")
                }
                .padding(.horizontal, Theme.Space.s12)
                .padding(.vertical, Theme.Space.s8)
                .background(Theme.Color.cellBackground.opacity(0.4))
                .cornerRadius(Theme.Radius.m)
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.m)
                        .stroke(Theme.Color.separator, lineWidth: 1)
                )
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(Theme.Font.subheadline)
            .foregroundStyle(Theme.Color.textSecondary)
    }

    private func metadataField(label: String, value: String, systemImage: String, iconColor: Color = Theme.Color.textSecondary) -> some View {
        HStack(alignment: .top, spacing: Theme.Space.s8) {
            Image(systemName: systemImage)
                .font(Theme.Font.caption)
                .foregroundStyle(iconColor.opacity(0.8))
                .frame(width: 14, alignment: .center)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(Theme.Font.caption2)
                    .foregroundStyle(Theme.Color.textSecondary.opacity(0.6))
                Text(value)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textPrimary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func dismissFocus() {
        isTagSearchFocused = false
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    /// Replaces the old "N files + edit" summary with a real file list.
    /// Each row shows the actual filename (e.g. "DSCF0142.RAW") and a
    /// colour-coded chip describing its role. Right-click reveals the
    /// file in Finder.
    @ViewBuilder
    private func filesInSet(_ photo: PhotoSet) -> some View {
        let breakdown = photo.fileBreakdown
        VStack(alignment: .leading, spacing: Theme.Space.s6) {
            HStack(spacing: Theme.Space.s6) {
                Image(systemName: photo.hasEdit ? "wand.and.stars" : "link")
                    .font(Theme.Font.caption)
                    .foregroundStyle(photo.hasEdit ? Theme.Color.warning : Theme.Color.textSecondary)
                    .frame(width: 14, alignment: .center)
                Text("Files in Set")
                    .font(Theme.Font.caption2)
                    .foregroundStyle(Theme.Color.textSecondary.opacity(0.6))
                Spacer(minLength: 0)
                Text("\(breakdown.count) file\(breakdown.count == 1 ? "" : "s")")
                    .font(Theme.Font.caption2)
                    .foregroundStyle(Theme.Color.textTertiary)
            }

            VStack(alignment: .leading, spacing: Theme.Space.s4) {
                ForEach(breakdown) { entry in
                    FileListRow(entry: entry, photoID: photo.id)
                }
            }
            .padding(.leading, 22) // align with metadata values below the label
        }
    }

    private static let captureDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private func formatDate(_ date: Date) -> String {
        Self.captureDateFormatter.string(from: date)
    }

    private func formatAperture(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "f/%.1f", value)
    }

    private func formatShutter(_ value: Double?) -> String {
        guard let value = value, value > 0 else { return "—" }
        if value >= 1 {
            return String(format: "%.1fs", value)
        } else {
            return String(format: "1/%d", Int(round(1.0 / value)))
        }
    }

    private func formatISO(_ value: Int?) -> String {
        guard let value else { return "—" }
        return "\(value)"
    }

    private func formatFocalLength(_ value: Double?, equivalent35mm: Double?) -> String {
        guard let value else { return "—" }
        let base = String(format: "%.0fmm", value)
        if let eq35 = equivalent35mm, abs(eq35 - value) > 0.5 {
            return "\(base) (≈\(Int(eq35))mm eq.)"
        }
        return base
    }

    private func formatFlash(fired: Bool?, mode: String?) -> String {
        guard fired != nil || mode != nil else { return "—" }
        let parts: [String] = [
            mode ?? "",
            fired == true ? "Fired" : (fired == false ? "Did not fire" : "")
        ].filter { !$0.isEmpty }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private func formatExposureBias(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%+.1f EV", value)
    }

    private func formatDimensions(width: Int?, height: Int?) -> String {
        guard let width, let height else { return "—" }
        let megapixels = Double(width * height) / 1_000_000.0
        return "\(width) × \(height) (~\(String(format: "%.1f", megapixels)) MP)"
    }

    private func formatOrientation(_ value: Int?) -> String {
        guard let value else { return "—" }
        switch value {
        case 1: return "Normal (1)"
        case 2: return "Mirrored (2)"
        case 3: return "Rotated 180° (3)"
        case 4: return "Mirrored + 180° (4)"
        case 5: return "Mirrored + 270° (5)"
        case 6: return "Rotated 90° CW (6)"
        case 7: return "Mirrored + 90° CW (7)"
        case 8: return "Rotated 270° CW (8)"
        default: return "Unknown (\(value))"
        }
    }

    private func formatGPS(latitude: Double?, longitude: Double?) -> String {
        guard let latitude, let longitude else { return "—" }
        return String(format: "%.5f°, %.5f°", latitude, longitude)
    }

    private func formatAltitude(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.1f m", value)
    }
}

// MARK: - File list row

private struct FileListRow: View {
    let entry: FileBreakdownEntry
    let photoID: UUID
    @State private var isHovered = false

    private var chipColor: Color {
        switch entry.role {
        case .jpeg:   return Theme.Color.FileColor.jpeg
        case .heif:   return Theme.Color.FileColor.heif
        case .raw:    return Theme.Color.FileColor.raw
        case .edit:     return Theme.Color.warning
        case .duckEdit: return Theme.Color.accent
        case .other:    return Theme.Color.FileColor.other
        }
    }

    var body: some View {
        HStack(spacing: Theme.Space.s6) {
            Text(entry.roleLabel)
                .font(.system(size: 9, weight: .heavy, design: .rounded))
                .tracking(0.5)
                .foregroundStyle(Theme.Color.textInverse)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Capsule().fill(chipColor)
                )
                .fixedSize()

            Text(entry.displayName)
                .font(Theme.Font.monoCaption)
                .foregroundStyle(Theme.Color.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(entry.url.path)
        }
        .padding(.horizontal, Theme.Space.s6)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.s)
                .fill(isHovered ? Theme.Color.rowSelectedFill.opacity(0.6) : Color.clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.s))
        .onHover { hovering in
            withAnimation(.spring(response: 0.25, dampingFraction: 1.0)) { isHovered = hovering }
        }
        .contextMenu {
            PhotoPeopleActions(photoID: photoID)
            Divider()
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([entry.url])
            }
            Button("Copy Filename") {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(entry.displayName, forType: .string)
            }
        }
    }
}
