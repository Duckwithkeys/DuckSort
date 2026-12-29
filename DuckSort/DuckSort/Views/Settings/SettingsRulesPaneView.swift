//
//  SettingsRulesPaneView.swift
//  DuckSort
//
//  Native macOS Rules settings pane with sidebar List and grouped Form.
//

import SwiftUI

struct SettingsRulesPaneView: View {
    @ObservedObject var ruleStore: ExportRuleStore
    @ObservedObject var tagStore: TagStore

    var body: some View {
        SettingsSplitLayout {
            RulesSidebar(ruleStore: ruleStore, tagStore: tagStore)
        } detail: {
            RulesDetailPanel(ruleStore: ruleStore, tagStore: tagStore)
        }
    }
}

// MARK: - Left Sidebar

private struct RulesSidebar: View {
    @ObservedObject var ruleStore: ExportRuleStore
    @ObservedObject var tagStore: TagStore

    var body: some View {
        VStack(spacing: 0) {
            List(selection: Binding(
                get: { ruleStore.selectedRuleID },
                set: { newID in
                    if let newID, newID != ruleStore.selectedRuleID {
                        Task { @MainActor in
                            ruleStore.selectRule(id: newID)
                        }
                    }
                }
            )) {
                Section("Export Rule Sets") {
                    ForEach(ruleStore.rules) { rule in
                        VStack(alignment: .leading, spacing: 2) {
                            Label(rule.name, systemImage: "folder")
                                .lineLimit(1)
                            if !rule.components.isEmpty {
                                Text(ExportPathRouter.describe(rule.components) {
                                    tagStore.categoryName(id: $0)
                                })
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            }
                        }
                        .tag(rule.id)
                        .contextMenu {
                            Button("Delete Rule Set", role: .destructive) {
                                ruleStore.deleteRule(id: rule.id)
                            }
                            .disabled(ruleStore.rules.count <= 1)
                        }
                    }
                }
            }
            .listStyle(.sidebar)

            Divider()

            HStack(spacing: 4) {
                Button {
                    let nextNumber = ruleStore.rules.count + 1
                    ruleStore.addRule(name: "Rule Set \(nextNumber)")
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help("Add Rule Set")

                Button {
                    if let selectedID = ruleStore.selectedRuleID {
                        ruleStore.deleteRule(id: selectedID)
                    }
                } label: {
                    Image(systemName: "minus")
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(ruleStore.selectedRuleID == nil || ruleStore.rules.count <= 1)
                .help("Remove Selected Rule Set")

                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(nsColor: .underPageBackgroundColor))
        }
    }
}

// MARK: - Right Detail Panel

private struct RulesDetailPanel: View {
    @ObservedObject var ruleStore: ExportRuleStore
    @ObservedObject var tagStore: TagStore

    var body: some View {
        if let rule = ruleStore.selectedRule {
            RuleEditorDetail(rule: rule, ruleStore: ruleStore, tagStore: tagStore)
        } else {
            ContentUnavailableView(
                "Select an Export Rule Set",
                systemImage: "folder.badge.gearshape",
                description: Text("Choose a rule set from the sidebar to configure its export folder hierarchy.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct RuleEditorDetail: View {
    let rule: ExportPathRule
    @ObservedObject var ruleStore: ExportRuleStore
    @ObservedObject var tagStore: TagStore

    var body: some View {
        Form {
            Section {
                TextField("Rule Name", text: Binding(
                    get: { rule.name },
                    set: { newName in
                        var updated = rule
                        updated.name = newName
                        ruleStore.updateRule(updated)
                    }
                ))

                LabeledContent("Path Preview") {
                    Text(
                        rule.components.isEmpty
                            ? "Destination Root (Flat)"
                            : ExportPathRouter.describe(rule.components) { tagStore.categoryName(id: $0) }
                    )
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                }
            } header: {
                Text("Rule Set")
            } footer: {
                Text("Configure automated subfolder structures created inside your destination folder when copying or moving photos.")
            }

            Section {
                if rule.components.isEmpty {
                    Text("No subfolder levels defined. Exported files will be placed directly in the destination folder.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } else {
                    ForEach(Array(rule.components.enumerated()), id: \.offset) { index, component in
                        RuleComponentRow(
                            component: component,
                            index: index,
                            rule: rule,
                            ruleStore: ruleStore,
                            tagStore: tagStore
                        )
                    }
                }

                HStack {
                    Menu {
                        Menu("Date Tokens") {
                            Button("Year") { addComponent(.year, to: rule) }
                            Button("Month") { addComponent(.month, to: rule) }
                            Button("Day") { addComponent(.day, to: rule) }
                            Button("Full Date (YYYY-MM-DD)") { addComponent(.captureDate, to: rule) }
                        }
                        Menu("Gear Tokens") {
                            Button("Camera") { addComponent(.camera, to: rule) }
                            Button("Lens") { addComponent(.lens, to: rule) }
                        }
                        Menu("Exposure Tokens") {
                            Button("ISO") { addComponent(.iso, to: rule) }
                            Button("Aperture") { addComponent(.aperture, to: rule) }
                            Button("Shutter Speed") { addComponent(.shutterSpeed, to: rule) }
                        }
                        Menu("Workflow Tokens") {
                            Button("Rating") { addComponent(.ratingStars, to: rule) }
                            Button("Flag Status") { addComponent(.flagStatus, to: rule) }
                            Button("Primary Tag") { addComponent(.primaryTag, to: rule) }
                        }
                        Divider()
                        ForEach(tagStore.categories) { category in
                            Button("Tag Category: \(category.name)") {
                                addComponent(.tagCategory(category.id), to: rule)
                            }
                        }
                        Divider()
                        Button("Custom Folder Name…") { addComponent(.customText("Custom"), to: rule) }
                    } label: {
                        Label("Add Folder Level…", systemImage: "plus")
                    }
                    .controlSize(.small)

                    Spacer()
                }
            } header: {
                Text("Subfolder Hierarchy")
            }

            Section {
                Toggle(isOn: Binding(
                    get: { rule.sortOriginals },
                    set: { on in
                        var updated = rule
                        updated.sortOriginals = on
                        ruleStore.updateRule(updated)
                    }
                )) {
                    Text("Sort originals into subfolders (RAWs, .duckdevelop, .photo-edit, .xmp)")
                }

                if !rule.sortOriginals {
                    TextField("Flat Originals Folder Suffix / Name", text: Binding(
                        get: { rule.originalsFlatFolderSuffix },
                        set: { val in
                            var updated = rule
                            updated.originalsFlatFolderSuffix = val
                            ruleStore.updateRule(updated)
                        }
                    ), prompt: Text("Optional (e.g. RAWs or leave blank)"))
                }
            } header: {
                Text("Originals & Sidecars")
            } footer: {
                Text("Turn off sorting to keep a single flat copy of every RAW and edit sidecar without duplicating large originals across multiple tagged people.")
            }

            Section {
                Toggle(isOn: Binding(
                    get: { rule.exportDevelopedCompanion },
                    set: { on in
                        var updated = rule
                        updated.exportDevelopedCompanion = on
                        ruleStore.updateRule(updated)
                    }
                )) {
                    Text("Export developed photos via DuckDevelop")
                }

                if rule.exportDevelopedCompanion {
                    TextField("Edit Folder Location (optional subfolder)", text: Binding(
                        get: { rule.developedBaseSubfolder },
                        set: { val in
                            var updated = rule
                            updated.developedBaseSubfolder = val
                            ruleStore.updateRule(updated)
                        }
                    ), prompt: Text("Same directory as destination (e.g. Deliverables)"))

                    Toggle(isOn: Binding(
                        get: { rule.exportDevelopedSorted },
                        set: { on in
                            var updated = rule
                            updated.exportDevelopedSorted = on
                            ruleStore.updateRule(updated)
                        }
                    )) {
                        Text("Sorted developed folders (mirrors rule hierarchy)")
                    }

                    if rule.exportDevelopedSorted {
                        Picker("Sorted Placement", selection: Binding(
                            get: { rule.developedPlaceNextToOriginals },
                            set: { sameFolder in
                                var updated = rule
                                updated.developedPlaceNextToOriginals = sameFolder
                                ruleStore.updateRule(updated)
                            }
                        )) {
                            Text("Dedicated Folder (Inside Destination)").tag(false)
                            Text("Next to Originals").tag(true)
                        }

                        if !rule.developedPlaceNextToOriginals {
                            TextField("Sorted Folder Suffix / Name", text: Binding(
                                get: { rule.developedFolderSuffix },
                                set: { val in
                                    var updated = rule
                                    updated.developedFolderSuffix = val
                                    ruleStore.updateRule(updated)
                                }
                            ))
                        }
                    }

                    Toggle(isOn: Binding(
                        get: { rule.exportDevelopedFlat },
                        set: { on in
                            var updated = rule
                            updated.exportDevelopedFlat = on
                            if on && updated.exportDevelopedSorted &&
                                updated.developedFolderSuffix.trimmingCharacters(in: .whitespacesAndNewlines)
                                == updated.developedFlatFolderSuffix.trimmingCharacters(in: .whitespacesAndNewlines) {
                                updated.developedFolderSuffix = " Edited Sorted"
                                updated.developedFlatFolderSuffix = " Edited"
                            }
                            ruleStore.updateRule(updated)
                        }
                    )) {
                        Text("Flat deduplicated folder (1 copy per photo for Apple Photos)")
                    }

                    if rule.exportDevelopedFlat {
                        TextField("Flat Folder Suffix / Name", text: Binding(
                            get: { rule.developedFlatFolderSuffix },
                            set: { val in
                                var updated = rule
                                updated.developedFlatFolderSuffix = val
                                ruleStore.updateRule(updated)
                            }
                        ))

                        if rule.exportDevelopedSorted && !rule.developedPlaceNextToOriginals {
                            let s = rule.developedFolderSuffix.trimmingCharacters(in: .whitespacesAndNewlines)
                            let f = rule.developedFlatFolderSuffix.trimmingCharacters(in: .whitespacesAndNewlines)
                            let effectiveS = s.isEmpty ? "Edited" : s
                            let effectiveF = f.isEmpty ? "Edited" : f
                            if effectiveS.caseInsensitiveCompare(effectiveF) == .orderedSame {
                                Label("Sorted and Flat folders have the same name; use distinct names (e.g. \"Edited Sorted\" and \"Edited\") to avoid _1 renames.", systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                    }

                    TextField("Filename Suffix (e.g. _edited)", text: Binding(
                        get: { rule.developedFileSuffix },
                        set: { val in
                            var updated = rule
                            updated.developedFileSuffix = val
                            ruleStore.updateRule(updated)
                        }
                    ))

                    Picker("Export Format", selection: Binding(
                        get: { rule.developedFormat },
                        set: { fmt in
                            var updated = rule
                            updated.developedFormat = fmt
                            ruleStore.updateRule(updated)
                        }
                    )) {
                        Text("JPEG (.jpg)").tag("jpg")
                        Text("HEIF (.heic)").tag("heic")
                        Text("TIFF 16-bit (.tif)").tag("tif")
                        Text("JPEG XL (.jxl)").tag("jxl")
                    }

                    if rule.developedFormat == "jpg" || rule.developedFormat == "heic" || rule.developedFormat == "jxl" {
                        HStack {
                            Text("Quality")
                            Slider(value: Binding(
                                get: { Double(rule.developedQuality) },
                                set: { q in
                                    var updated = rule
                                    updated.developedQuality = Int(q.rounded())
                                    ruleStore.updateRule(updated)
                                }
                            ), in: 60...100, step: 1)
                            Text("\(rule.developedQuality)%")
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 38, alignment: .trailing)
                        }
                    }

                    Toggle(isOn: Binding(
                        get: { rule.embedXMPInDeveloped },
                        set: { on in
                            var updated = rule
                            updated.embedXMPInDeveloped = on
                            ruleStore.updateRule(updated)
                        }
                    )) {
                        Text("Embed full XMP metadata (tags, ratings & IPTC)")
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Destination Preview (all saved inside chosen destination)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(editedPathPreviewLines(for: rule), id: \.self) { line in
                            Text(line)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("DuckDevelop Developed Exports")
            } footer: {
                Text("Each photo is rendered and XMP-stamped once, then placed inside your chosen destination folder. Enable both Sorted and Flat to get per-person delivery folders plus a single deduplicated folder for Apple Photos.")
            }
        }
        .formStyle(.grouped)
    }

    private func editedPathPreviewLines(for rule: ExportPathRule) -> [String] {
        let base = URL(fileURLWithPath: "/Destination", isDirectory: true)
        let described = ExportPathRouter.describe(rule.components) { tagStore.categoryName(id: $0) }
        let parts = described.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }
        var sampleOrig = base
        for part in parts where !part.isEmpty {
            sampleOrig = sampleOrig.appendingPathComponent(part, isDirectory: true)
        }
        let sampleFile = ExportPathRouter.developedFilename(
            baseName: "DSCF0189",
            fileSuffix: rule.developedFileSuffix,
            format: rule.developedFormat
        )

        func rel(_ folder: URL, file: String) -> String {
            let prefix = base.path + "/"
            let path = folder.standardizedFileURL.path
            let trimmed = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : ""
            return trimmed.isEmpty ? "Destination / \(file)" : "Destination / \(trimmed.replacingOccurrences(of: "/", with: " / ")) / \(file)"
        }

        let effectiveOrig = rule.sortOriginals
            ? sampleOrig
            : ExportPathRouter.originalsFlatFolder(
                for: sampleOrig,
                relativeTo: base,
                suffix: rule.originalsFlatFolderSuffix
            )

        var lines = ["Originals: \(rel(effectiveOrig, file: "DSCF0189.RAF"))"]
        if rule.exportDevelopedSorted {
            let sortedFolder = ExportPathRouter.developedDestinationFolder(
                for: rule.developedPlaceNextToOriginals ? effectiveOrig : sampleOrig,
                relativeTo: base,
                suffix: rule.developedFolderSuffix,
                placeNextToOriginals: rule.developedPlaceNextToOriginals,
                baseSubfolder: rule.developedBaseSubfolder
            )
            lines.append("Sorted:    \(rel(sortedFolder, file: sampleFile))")
        }
        if rule.exportDevelopedFlat {
            let flatFolder = ExportPathRouter.developedFlatFolder(
                for: sampleOrig,
                relativeTo: base,
                suffix: rule.developedFlatFolderSuffix,
                baseSubfolder: rule.developedBaseSubfolder
            )
            lines.append("Flat:      \(rel(flatFolder, file: sampleFile))")
        }
        return lines
    }

    private func addComponent(_ component: ExportPathComponent, to rule: ExportPathRule) {
        var updated = rule
        updated.components.append(component)
        ruleStore.updateRule(updated)
    }
}

private struct RuleComponentRow: View {
    let component: ExportPathComponent
    let index: Int
    let rule: ExportPathRule
    @ObservedObject var ruleStore: ExportRuleStore
    @ObservedObject var tagStore: TagStore

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                componentContent

                Button(role: .destructive, action: removeComponent) {
                    Image(systemName: "minus.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Remove folder level")
            }
        } label: {
            HStack(spacing: 8) {
                Text("Level \(index + 1)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .leading)

                Image(systemName: component.systemImage)
                    .foregroundStyle(Theme.Color.accent)
                    .frame(width: 16)

                Text(componentLabel)
                    .font(.body)
            }
        }
    }

    private var componentLabel: String {
        switch component {
        case .tagCategory:
            return "Tag Category"
        case .customText:
            return "Custom Folder"
        default:
            return component.displayName
        }
    }

    @ViewBuilder
    private var componentContent: some View {
        switch component {
        case .cameraModel, .lensModel, .captureDate,
             .year, .month, .day, .camera, .lens, .iso, .aperture, .shutterSpeed, .ratingStars, .flagStatus, .primaryTag:
            Text("Metadata token")
                .font(.caption)
                .foregroundStyle(.secondary)

        case .tagCategory(let id):
            Picker("", selection: Binding(
                get: {
                    tagStore.categories.contains(where: { $0.id == id })
                        ? id : (tagStore.categories.first?.id ?? id)
                },
                set: { newID in
                    var updated = rule
                    updated.components[index] = .tagCategory(newID)
                    ruleStore.updateRule(updated)
                }
            )) {
                ForEach(tagStore.categories) { cat in
                    Text(cat.name).tag(cat.id)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(width: 170)

        case .customText(let text):
            TextField("Folder name", text: Binding(
                get: { text },
                set: { newText in
                    var updated = rule
                    updated.components[index] = .customText(newText)
                    ruleStore.updateRule(updated)
                }
            ))
            .textFieldStyle(.roundedBorder)
            .frame(width: 170)
        }
    }

    private func removeComponent() {
        var updated = rule
        updated.components.remove(at: index)
        ruleStore.updateRule(updated)
    }
}
