//
//  ExportRuleEditorView.swift
//  PhotomatorSort
//
//  Sheet for creating, renaming, and editing the ordered list of
//  ExportPathComponents that make up an export routing rule.
//

import SwiftUI

struct ExportRuleEditorView: View {
    @ObservedObject var viewModel: PhotoLibraryViewModel
    @ObservedObject var ruleStore: ExportRuleStore
    @ObservedObject var tagStore: TagStore
    var onClose: () -> Void = {}

    @State private var newRuleName: String = ""

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                ruleList
                    .frame(minWidth: 220, idealWidth: 260, maxWidth: 320)

                if let rule = ruleStore.selectedRule {
                    ruleEditor(rule)
                } else {
                    VStack {
                        Spacer()
                        Text("Select a rule to edit, or add a new one.")
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(minWidth: 460)
                }
            }
            
            Divider()
            
            HStack {
                Spacer()
                Button("Done", action: onClose)
                    .keyboardShortcut(.defaultAction)
                Button("", action: onClose)
                    .keyboardShortcut(.cancelAction)
                    .hidden()
            }
            .padding(12)
        }
        .frame(minWidth: 820, minHeight: 540)
        .background(.ultraThinMaterial)
    }

    private var ruleList: some View {
        VStack(alignment: .leading, spacing: 0) {
            List(selection: Binding(
                get: { ruleStore.selectedRuleID },
                set: { id in if let id { ruleStore.selectRule(id: id) } }
            )) {
                ForEach(ruleStore.rules) { rule in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rule.name)
                            .font(.body.weight(.medium))
                        Text(ExportPathRouter.describe(rule.components) {
                            tagStore.categoryName(id: $0)
                        })
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                    .tag(rule.id as UUID?)
                    .contextMenu {
                        Button("Delete", role: .destructive) {
                            ruleStore.deleteRule(id: rule.id)
                        }
                    }
                }
            }
            .listStyle(.sidebar)

            Divider()

            HStack {
                TextField("New rule", text: $newRuleName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(commitNewRule)
                Button(action: commitNewRule) {
                    Image(systemName: "plus")
                }
                .disabled(newRuleName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(10)
        }
    }

    private func commitNewRule() {
        let trimmed = newRuleName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        ruleStore.addRule(name: trimmed)
        newRuleName = ""
    }

    @ViewBuilder
    private func ruleEditor(_ rule: ExportPathRule) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                TextField("Rule name", text: Binding(
                    get: { rule.name },
                    set: { newName in
                        var updated = rule
                        updated.name = newName
                        ruleStore.updateRule(updated)
                    }
                ))
                .textFieldStyle(.roundedBorder)

                Spacer()

                Text("\(rule.components.count) folder level(s)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding()

            Divider()

            List {
                ForEach(Array(rule.components.enumerated()), id: \.offset) { index, component in
                    componentRow(component, index: index, rule: rule)
                }
                .onMove { from, to in
                    var updated = rule
                    updated.components.move(fromOffsets: from, toOffset: to)
                    ruleStore.updateRule(updated)
                }
            }
            .frame(minHeight: 220)

            Divider()

            HStack(spacing: 8) {
                Menu {
                    Menu("Date Tokens") {
                        Button("Year") { addComponent(.year, to: rule) }
                        Button("Month") { addComponent(.month, to: rule) }
                        Button("Day") { addComponent(.day, to: rule) }
                        Button("Full Date (YYYY-MM-DD)") { addComponent(.captureDate, to: rule) }
                    }
                    Menu("Equipment Tokens") {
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
                        Divider()
                        ForEach(tagStore.categories) { category in
                            Button("Tag Category: \(category.name)") {
                                addComponent(.tagCategory(category.id), to: rule)
                            }
                        }
                    }
                    Divider()
                    Button("Custom Text…") { addComponent(.customText("Custom"), to: rule) }
                } label: {
                    Label("Add Folder Level", systemImage: "plus")
                }
                .menuStyle(.borderlessButton)
                .frame(width: 200)

                Spacer()
            }
            .padding()

            Divider()

            // Originals & Sidecars Sorting Toggle
            HStack(spacing: 12) {
                Toggle("Sort originals into subfolders (RAWs, .duckdevelop, .xmp)", isOn: Binding(
                    get: { rule.sortOriginals },
                    set: { on in
                        var updated = rule
                        updated.sortOriginals = on
                        ruleStore.updateRule(updated)
                    }
                ))
                .font(.caption)

                if !rule.sortOriginals {
                    TextField("Suffix (e.g. RAWs)", text: Binding(
                        get: { rule.originalsFlatFolderSuffix },
                        set: { val in
                            var updated = rule
                            updated.originalsFlatFolderSuffix = val
                            ruleStore.updateRule(updated)
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 140)
                }

                Spacer()
            }
            .padding(.horizontal)
            .padding(.vertical, 8)

            Divider()

            // DuckDevelop Edited Companion Folder Settings
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: Binding(
                    get: { rule.exportDevelopedCompanion },
                    set: { on in
                        var updated = rule
                        updated.exportDevelopedCompanion = on
                        ruleStore.updateRule(updated)
                    }
                )) {
                    Label("Export developed photos via DuckDevelop (saved inside destination)", systemImage: "camera.aperture")
                        .font(.subheadline.weight(.medium))
                }

                if rule.exportDevelopedCompanion {
                    HStack(spacing: 8) {
                        Text("Edit folder subfolder:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Optional (e.g. Deliverables)", text: Binding(
                            get: { rule.developedBaseSubfolder },
                            set: { val in
                                var updated = rule
                                updated.developedBaseSubfolder = val
                                ruleStore.updateRule(updated)
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 210)
                    }

                    HStack(spacing: 16) {
                        Toggle("Sorted folders", isOn: Binding(
                            get: { rule.exportDevelopedSorted },
                            set: { on in
                                var updated = rule
                                updated.exportDevelopedSorted = on
                                ruleStore.updateRule(updated)
                            }
                        ))
                        .font(.caption)

                        if rule.exportDevelopedSorted {
                            Picker("Placement:", selection: Binding(
                                get: { rule.developedPlaceNextToOriginals },
                                set: { sameFolder in
                                    var updated = rule
                                    updated.developedPlaceNextToOriginals = sameFolder
                                    ruleStore.updateRule(updated)
                                }
                            )) {
                                Text("Dedicated Folder").tag(false)
                                Text("Next to Originals").tag(true)
                            }
                            .frame(width: 220)

                            if !rule.developedPlaceNextToOriginals {
                                TextField(" Edited Sorted", text: Binding(
                                    get: { rule.developedFolderSuffix },
                                    set: { val in
                                        var updated = rule
                                        updated.developedFolderSuffix = val
                                        ruleStore.updateRule(updated)
                                    }
                                ))
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 120)
                            }
                        }
                    }

                    HStack(spacing: 12) {
                        Toggle("Flat deduplicated folder (for Apple Photos)", isOn: Binding(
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
                        ))
                        .font(.caption)

                        if rule.exportDevelopedFlat {
                            TextField(" Edited", text: Binding(
                                get: { rule.developedFlatFolderSuffix },
                                set: { val in
                                    var updated = rule
                                    updated.developedFlatFolderSuffix = val
                                    ruleStore.updateRule(updated)
                                }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 120)
                        }
                    }

                    if rule.exportDevelopedSorted && rule.exportDevelopedFlat && !rule.developedPlaceNextToOriginals {
                        let s = rule.developedFolderSuffix.trimmingCharacters(in: .whitespacesAndNewlines)
                        let f = rule.developedFlatFolderSuffix.trimmingCharacters(in: .whitespacesAndNewlines)
                        let effectiveS = s.isEmpty ? "Edited" : s
                        let effectiveF = f.isEmpty ? "Edited" : f
                        if effectiveS.caseInsensitiveCompare(effectiveF) == .orderedSame {
                            Label("Sorted and Flat folders have the same name; use distinct names to avoid _1 renames.", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }

                    HStack(spacing: 14) {
                        HStack(spacing: 6) {
                            Text("Filename suffix:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("_edited", text: Binding(
                                get: { rule.developedFileSuffix },
                                set: { val in
                                    var updated = rule
                                    updated.developedFileSuffix = val
                                    ruleStore.updateRule(updated)
                                }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 110)
                        }

                        Picker("Format", selection: Binding(
                            get: { rule.developedFormat },
                            set: { val in
                                var updated = rule
                                updated.developedFormat = val
                                ruleStore.updateRule(updated)
                            }
                        )) {
                            Text("JPEG").tag("jpg")
                            Text("HEIF (.heic)").tag("heic")
                            Text("TIFF (16-bit)").tag("tif")
                            Text("JPEG XL").tag("jxl")
                        }
                        .frame(width: 160)

                        if rule.developedFormat == "jpg" || rule.developedFormat == "heic" || rule.developedFormat == "jxl" {
                            HStack(spacing: 4) {
                                Text("Quality: \(rule.developedQuality)%")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Slider(value: Binding(
                                    get: { Double(rule.developedQuality) },
                                    set: { val in
                                        var updated = rule
                                        updated.developedQuality = Int(val)
                                        ruleStore.updateRule(updated)
                                    }
                                ), in: 60...100, step: 1)
                                .frame(width: 90)
                            }
                        }
                    }

                    Toggle("Embed full XMP metadata (People, Tags, Rating, Caption, IPTC) into exported photos", isOn: Binding(
                        get: { rule.embedXMPInDeveloped },
                        set: { on in
                            var updated = rule
                            updated.embedXMPInDeveloped = on
                            ruleStore.updateRule(updated)
                        }
                    ))
                    .font(.caption)

                    let sampleName = ExportPathRouter.developedFilename(
                        baseName: "DSCF0189",
                        fileSuffix: rule.developedFileSuffix,
                        format: rule.developedFormat
                    )
                    Text("All developed exports (e.g. \(sampleName)) stay inside your chosen destination folder and are rendered once per photo.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding()
        }
    }

    @ViewBuilder
    private func componentRow(_ component: ExportPathComponent, index: Int, rule: ExportPathRule) -> some View {
        HStack {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.secondary)
            Image(systemName: component.systemImage)
                .frame(width: 22)
            switch component {
            case .cameraModel, .lensModel, .captureDate,
                 .year, .month, .day, .camera, .lens, .iso, .aperture, .shutterSpeed, .ratingStars, .flagStatus, .primaryTag:
                Text(component.displayName)
            case .tagCategory(let id):
                Picker("", selection: Binding(
                    get: {
                        if tagStore.categories.contains(where: { $0.id == id }) {
                            return id
                        } else {
                            return tagStore.categories.first?.id ?? id
                        }
                    },
                    set: { newID in
                        var updated = rule
                        updated.components[index] = .tagCategory(newID)
                        ruleStore.updateRule(updated)
                    }
                )) {
                    ForEach(tagStore.categories) { category in
                        Text(category.name).tag(category.id)
                    }
                }
                .labelsHidden()
                .frame(width: 200)
            case .customText(let text):
                TextField("Custom text", text: Binding(
                    get: { text },
                    set: { newText in
                        var updated = rule
                        updated.components[index] = .customText(newText)
                        ruleStore.updateRule(updated)
                    }
                ))
                .textFieldStyle(.roundedBorder)
            }

            Spacer()

            Button {
                var updated = rule
                updated.components.remove(at: index)
                ruleStore.updateRule(updated)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 2)
    }

    private func addComponent(_ component: ExportPathComponent, to rule: ExportPathRule) {
        var updated = rule
        updated.components.append(component)
        ruleStore.updateRule(updated)
    }
}
