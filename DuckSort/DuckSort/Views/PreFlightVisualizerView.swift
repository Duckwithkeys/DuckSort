//
//  PreFlightVisualizerView.swift
//  DuckSort
//
//  A native split-pane dry-run visualizer displaying the simulated folder structures
//  and destination path collision auto-resolutions before executing the transfer.
//

import SwiftUI

struct PreFlightVisualizerView: View {
    let plan: RoutedPlan
    @ObservedObject var viewModel: PhotoLibraryViewModel
    let onConfirm: (RoutedPlan) -> Void
    let onCancel: () -> Void

    @State private var rootNode = SimulatedFolderTree.Node(name: "", url: URL(fileURLWithPath: "/"))
    @State private var simulationError: String?
    @State private var isSimulating = true
    @State private var embedMetadata = false

    private var confirmedPlan: RoutedPlan {
        RoutedPlan(
            operation: plan.operation,
            baseDestination: plan.baseDestination,
            rule: plan.rule,
            photos: plan.photos,
            embedMetadata: embedMetadata,
            sortOriginals: plan.sortOriginals,
            originalsFlatFolderSuffix: plan.originalsFlatFolderSuffix,
            exportDevelopedCompanion: plan.exportDevelopedCompanion,
            exportDevelopedSorted: plan.exportDevelopedSorted,
            exportDevelopedFlat: plan.exportDevelopedFlat,
            developedFolderSuffix: plan.developedFolderSuffix,
            developedFlatFolderSuffix: plan.developedFlatFolderSuffix,
            developedBaseSubfolder: plan.developedBaseSubfolder,
            developedFileSuffix: plan.developedFileSuffix,
            developedPlaceNextToOriginals: plan.developedPlaceNextToOriginals,
            developedFormat: plan.developedFormat,
            developedQuality: plan.developedQuality,
            embedXMPInDeveloped: plan.embedXMPInDeveloped
        )
    }
    @State private var summaryStats = SummaryStats()
    @State private var collapsedFolders: Set<URL> = []
    @State private var hasInitializedCollapse = false

    struct SummaryStats {
        var totalFiles = 0
        var foldersCreated = 0
        var newFilesCount = 0
        var skipsCount = 0
        var renamesCount = 0
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header Bar
            headerView
                .padding(.horizontal, Theme.Space.s24)
                .padding(.top, Theme.Space.s24)
                .padding(.bottom, Theme.Space.s16)

            Divider()
                .background(Theme.Color.separator)

            if let simulationError {
                Text(simulationError)
            } else if isSimulating {
                simulatingView
            } else {
                splitPaneView
            }

            Divider()
                .background(Theme.Color.separator)

            // Footer Action Bar
            footerView
                .padding(.horizontal, Theme.Space.s24)
                .padding(.vertical, Theme.Space.s16)
                .background(Theme.Color.footerBackground)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.Color.background)
        .task(id: embedMetadata) {
            await runSimulation()
        }
    }

    // MARK: - Subviews

    private var headerView: some View {
        HStack {
            VStack(alignment: .leading, spacing: Theme.Space.s4) {
                Text("Pre-Flight Smart Routing Visualizer")
                    .font(Theme.Font.title)
                    .foregroundStyle(Theme.Color.textPrimary)
                Text("Dry-run preview for \(plan.operation.displayName.lowercased()) to \(plan.baseDestination.lastPathComponent)")
                    .font(Theme.Font.body)
                    .foregroundStyle(Theme.Color.textSecondary)
            }
            Spacer()

            if !isSimulating {
                HStack(spacing: Theme.Space.s12) {
                    statBadge(label: "New", count: summaryStats.newFilesCount, color: Theme.Color.success)
                    statBadge(label: "Rename", count: summaryStats.renamesCount, color: Theme.Color.accent)
                    statBadge(label: "Skip", count: summaryStats.skipsCount, color: Theme.Color.textTertiary)
                }
            }
        }
    }

    private func statBadge(label: String, count: Int, color: Color) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(Theme.Font.monoCaption)
                .foregroundStyle(Theme.Color.textSecondary)
            Text("\(count)")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.Color.textPrimary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.12), in: Capsule())
    }

    private var simulatingView: some View {
        VStack(spacing: Theme.Space.s16) {
            Spacer()
            ProgressView("Simulating directory operations...")
                .tint(.white)
            Text("Evaluating path routing rules and validating target checksums...")
                .font(Theme.Font.body)
                .foregroundStyle(Theme.Color.textSecondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var splitPaneView: some View {
        HSplitView {
            // Left Pane: Source Selection List
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("SOURCE PHOTO SETS (\(plan.photos.count))")
                        .font(Theme.Font.caption2)
                        .foregroundStyle(Theme.Color.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, Theme.Space.s16)
                .padding(.vertical, Theme.Space.s12)
                .background(Theme.Color.sidebarBackground)

                List(plan.photos, id: \.photoSet.id) { photo in
                    HStack {
                        Image(systemName: "photo.stack")
                            .foregroundStyle(Theme.Color.textSecondary)
                        Text(photo.photoSet.baseName)
                            .font(Theme.Font.bodyBold)
                            .foregroundStyle(Theme.Color.textPrimary)
                        Spacer()
                        Text("\(photo.photoSet.allFiles.count) \(photo.photoSet.allFiles.count == 1 ? "file" : "files")")
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.Color.textTertiary)
                    }
                    .listRowBackground(Color.clear)
                }
                .scrollContentBackground(.hidden)
            }
            .frame(minWidth: 250, idealWidth: 300, maxWidth: 350)

            // Right Pane: Target Structural Tree View
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("SIMULATED TARGET DIRECTORY HIERARCHY")
                        .font(Theme.Font.caption2)
                        .foregroundStyle(Theme.Color.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, Theme.Space.s16)
                .padding(.vertical, Theme.Space.s12)
                .background(Theme.Color.sidebarBackground)

                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Space.s12) {
                        SimulatedFolderNodeView(node: rootNode, collapsedFolders: $collapsedFolders)
                    }
                    .padding(Theme.Space.s16)
                }
                .scrollContentBackground(.hidden)
            }
            .frame(minWidth: 450, idealWidth: 500, maxWidth: .infinity)
        }
    }

    private var footerView: some View {
        HStack {
            Button(action: onCancel) {
                Text("Cancel")
                    .padding(.horizontal, Theme.Space.s16)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)

            Spacer()

            if plan.operation == .copyOriginals {
                Toggle("Embed metadata in copies", isOn: $embedMetadata)
                    .toggleStyle(.checkbox)
                    .disabled(isSimulating)
                    .help("Embed ratings, flags, keywords and captions for import. Keep XMP sidecars and leave originals unchanged.")
            }

            Button(action: { onConfirm(confirmedPlan) }) {
                HStack(spacing: Theme.Space.s6) {
                    Image(systemName: plan.operation.systemImage)
                    Text(plan.operation.displayName)
                }
                .padding(.horizontal, Theme.Space.s16)
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isSimulating || simulationError != nil)
            .tint(Theme.Color.accent)
        }
    }

    // MARK: - Simulation Engine

    private func runSimulation() async {
        let categoryNames = Dictionary(
            uniqueKeysWithValues: viewModel.tagStore.categories.map { ($0.id, $0.name) }
        )
        let planCopy = confirmedPlan
        isSimulating = true
        simulationError = nil

        // Run disk stat + collision resolution off @MainActor so the UI stays responsive.
        let simulation = Task.detached(priority: .userInitiated) {
            let categoryNameProvider: (UUID) -> String? = { id in
                categoryNames[id]
            }
            let tree = SimulatedFolderTree(baseDestination: planCopy.baseDestination)
            var stats = SummaryStats()
            var resolver = CollisionResolver()

            for routed in planCopy.photos {
                let originalFolders = ExportPathRouter.originalDestinationFolders(
                    base: planCopy.baseDestination,
                    rule: planCopy.rule,
                    sortOriginals: planCopy.sortOriginals,
                    originalsFlatFolderSuffix: planCopy.originalsFlatFolderSuffix,
                    metadata: routed.metadata,
                    assignedTags: routed.tags,
                    categoryNameProvider: categoryNameProvider
                )

                for folder in originalFolders {
                    for item in try resolver.plan(routed.photoSet, in: folder, embedMetadata: planCopy.embedMetadata) {
                        switch item.resolution {
                        case .skip:
                            stats.skipsCount += 1
                        case .rename:
                            stats.renamesCount += 1
                        case .normal:
                            stats.newFilesCount += 1
                        }

                        stats.totalFiles += 1

                        let file = SimulatedFile(
                            sourceURL: item.source,
                            destinationURL: item.destination,
                            resolution: item.resolution
                        )
                        tree.insert(file: file, relativeTo: planCopy.baseDestination)

                        if item.writesSidecar {
                            let sidecarDest = item.destinationSidecarURL
                            let hasExistingSource = item.sourceSidecar.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
                            let sidecarResolution: CollisionResolution
                            if case .rename = item.resolution {
                                sidecarResolution = .rename(sidecarDest)
                                stats.renamesCount += 1
                            } else {
                                sidecarResolution = .normal(sidecarDest)
                                stats.newFilesCount += 1
                            }
                            stats.totalFiles += 1

                            let sidecarFile = SimulatedFile(
                                sourceURL: item.sourceSidecar ?? sidecarDest,
                                destinationURL: sidecarDest,
                                resolution: sidecarResolution,
                                isSidecar: true,
                                isGeneratedSidecar: !hasExistingSource
                            )
                            tree.insert(file: sidecarFile, relativeTo: planCopy.baseDestination)
                        }
                    }
                }

                if planCopy.hasDevelopedExports {
                    let ruleFolders = ExportPathRouter.destinationFolders(
                        base: planCopy.baseDestination,
                        rule: planCopy.rule,
                        metadata: routed.metadata,
                        assignedTags: routed.tags,
                        categoryNameProvider: categoryNameProvider
                    )
                    let editedName = ExportPathRouter.developedFilename(
                        baseName: routed.photoSet.baseName,
                        fileSuffix: planCopy.developedFileSuffix,
                        format: planCopy.developedFormat
                    )

                    if planCopy.exportDevelopedSorted {
                        let sortedBaseFolders = planCopy.developedPlaceNextToOriginals ? originalFolders : ruleFolders
                        var seenSortedFolders = Set<URL>()
                        for folder in sortedBaseFolders {
                            let editedFolder = ExportPathRouter.developedDestinationFolder(
                                for: folder,
                                relativeTo: planCopy.baseDestination,
                                suffix: planCopy.developedFolderSuffix,
                                placeNextToOriginals: planCopy.developedPlaceNextToOriginals,
                                baseSubfolder: planCopy.developedBaseSubfolder
                            ).standardizedFileURL
                            guard seenSortedFolders.insert(editedFolder).inserted else { continue }
                            let editedDest = editedFolder.appendingPathComponent(editedName)
                            let srcMedia = routed.photoSet.preferredPreviewURL ?? editedDest
                            let devFile = SimulatedFile(
                                sourceURL: srcMedia,
                                destinationURL: editedDest,
                                resolution: .normal(editedDest)
                            )
                            tree.insert(file: devFile, relativeTo: planCopy.baseDestination)
                            stats.totalFiles += 1
                            stats.newFilesCount += 1
                        }
                    }

                    if planCopy.exportDevelopedFlat, let firstFolder = ruleFolders.first {
                        let flatFolder = ExportPathRouter.developedFlatFolder(
                            for: firstFolder,
                            relativeTo: planCopy.baseDestination,
                            suffix: planCopy.developedFlatFolderSuffix,
                            baseSubfolder: planCopy.developedBaseSubfolder
                        )
                        let flatDest = flatFolder.appendingPathComponent(editedName)
                        let srcMedia = routed.photoSet.preferredPreviewURL ?? flatDest
                        let flatFile = SimulatedFile(
                            sourceURL: srcMedia,
                            destinationURL: flatDest,
                            resolution: .normal(flatDest)
                        )
                        tree.insert(file: flatFile, relativeTo: planCopy.baseDestination)
                        stats.totalFiles += 1
                        stats.newFilesCount += 1
                    }
                }
            }

            tree.sortTree()
            stats.foldersCreated = tree.countFolders()
            return (tree.root, stats)
        }

        do {
            let (root, stats) = try await simulation.value
            rootNode = root
            summaryStats = stats
            if !hasInitializedCollapse {
                collapsedFolders = Self.allFolderURLs(in: root)
                hasInitializedCollapse = true
            }
        } catch {
            simulationError = error.localizedDescription
        }
        self.isSimulating = false
    }

    private static func allFolderURLs(in node: SimulatedFolderTree.Node) -> Set<URL> {
        var result: Set<URL> = [node.url]
        for child in node.childFolders {
            result.formUnion(allFolderURLs(in: child))
        }
        return result
    }
}

// MARK: - Recursive Folder Node View

struct SimulatedFolderNodeView: View {
    let node: SimulatedFolderTree.Node
    @Binding var collapsedFolders: Set<URL>

    private var isExpanded: Binding<Bool> {
        Binding(
            get: { !collapsedFolders.contains(node.url) },
            set: { expand in
                withAnimation(.smooth(duration: 0.15)) {
                    if expand {
                        collapsedFolders.remove(node.url)
                    } else {
                        collapsedFolders.insert(node.url)
                    }
                }
            }
        )
    }

    var body: some View {
        DisclosureGroup(isExpanded: isExpanded) {
            LazyVStack(alignment: .leading, spacing: Theme.Space.s6) {
                // Subfolders first
                ForEach(node.childFolders) { child in
                    SimulatedFolderNodeView(node: child, collapsedFolders: $collapsedFolders)
                }

                // Subfiles next
                ForEach(node.files) { file in
                    HStack(spacing: Theme.Space.s10) {
                        Image(systemName: file.isSidecar ? "doc.text" : "doc")
                            .font(Theme.Font.caption)
                            .foregroundStyle(file.isSidecar ? Theme.Color.accent : Theme.Color.textSecondary)

                        Text(file.destinationURL.lastPathComponent)
                            .font(Theme.Font.monoCaption)
                            .foregroundStyle(Theme.Color.textPrimary)

                        Spacer()

                        if case .rename(let uniqueURL) = file.resolution {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.right")
                                    .font(Theme.Font.caption2)
                                    .foregroundStyle(Theme.Color.textTertiary)
                                Text(uniqueURL.lastPathComponent)
                                    .font(Theme.Font.monoCaption)
                                    .foregroundStyle(Theme.Color.accent)
                            }
                        }

                        if file.isOutsideDestination {
                            outsideDestinationBadge
                        }

                        resolutionPill(for: file)
                    }
                    .padding(.vertical, 3)
                    .padding(.leading, 6)
                }
            }
            .padding(.leading, 12)
            .padding(.vertical, Theme.Space.s6)
        } label: {
            HStack(spacing: Theme.Space.s6) {
                Image(systemName: "folder")
                    .foregroundStyle(Theme.Color.accent)
                    .font(.system(size: 11))

                Text(node.name)
                    .font(Theme.Font.bodyBold)
                    .foregroundStyle(Theme.Color.textPrimary)

                Spacer()

                Text("\(node.totalFilesCount) \(node.totalFilesCount == 1 ? "file" : "files")")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.Color.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule().fill(Theme.Color.overlaySoft)
                    )
            }
            .padding(.vertical, 4)
        }
        .tint(Theme.Color.textSecondary)
    }

    /// Flags a file whose routed destination resolved outside
    /// `baseDestination` (Finding 1, Finding 2). `RoutedTransferService`
    /// refuses to write such a folder at all, but this preview runs before
    /// that guard, so the escape must be visible here rather than silently
    /// folded into the root listing.
    private var outsideDestinationBadge: some View {
        Text("Outside Destination")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(Theme.Color.textInverse)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Theme.Color.danger, in: RoundedRectangle(cornerRadius: Theme.Radius.s))
    }

    private func resolutionPill(for file: SimulatedFile) -> some View {
        let text: String
        let color: Color
        if file.isSidecar {
            switch file.resolution {
            case .normal:
                text = file.isGeneratedSidecar ? "Generated XMP" : "XMP sidecar"
                color = Theme.Color.success
            case .rename:
                text = file.isGeneratedSidecar ? "Generated XMP" : "Rename XMP"
                color = Theme.Color.accent
            case .skip:
                text = file.resolution.label
                color = Theme.Color.textTertiary
            }
        } else {
            text = file.resolution.label
            switch file.resolution {
            case .normal:    color = Theme.Color.success
            case .rename:    color = Theme.Color.accent
            case .skip:      color = Theme.Color.textTertiary
            }
        }

        return Text(text)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(Theme.Color.textInverse)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color, in: RoundedRectangle(cornerRadius: Theme.Radius.s))
    }
}

// MARK: - Simulation Structures

class SimulatedFolderTree {
    final class Node: Identifiable, @unchecked Sendable {
        let id = UUID()
        let name: String
        let url: URL
        var childFolders: [Node] = []
        fileprivate var childMap: [String: Node] = [:]
        var files: [SimulatedFile] = []
        fileprivate(set) var totalFilesCount: Int = 0

        init(name: String, url: URL) {
            self.name = name
            self.url = url
        }
    }

    let root: Node

    init(baseDestination: URL) {
        self.root = Node(name: baseDestination.lastPathComponent, url: baseDestination.standardizedFileURL)
    }

    func insert(file: SimulatedFile, relativeTo base: URL) {
        let basePath = base.standardizedFileURL.path
        let destPath = file.destinationURL.deletingLastPathComponent().standardizedFileURL.path

        // A routed folder built from attacker-controlled metadata can
        // resolve outside `base` (Finding 1, Finding 2). The containment
        // guard in RoutedTransferService refuses to write such a folder at
        // all, but this dry-run preview ran before that guard and must not
        // fold an escaped path into the root as if it belonged there — doing
        // so hid the escape from the user instead of warning them.
        guard RoutedTransferService.isContained(destPath, under: basePath) else {
            var escaped = file
            escaped.isOutsideDestination = true
            root.files.append(escaped)
            root.totalFilesCount += 1
            return
        }

        let relativeString = String(destPath.dropFirst(basePath.count))
        let components = relativeString.components(separatedBy: "/").filter { !$0.isEmpty }

        var current = root
        current.totalFilesCount += 1
        var currentURL = base.standardizedFileURL

        for comp in components {
            currentURL = currentURL.appendingPathComponent(comp)
            if let existing = current.childMap[comp] {
                current = existing
            } else {
                let newNode = Node(name: comp, url: currentURL)
                current.childMap[comp] = newNode
                current.childFolders.append(newNode)
                current = newNode
            }
            current.totalFilesCount += 1
        }

        current.files.append(file)
    }

    func sortTree() {
        func sortNode(_ node: Node) {
            node.childFolders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            node.files.sort { $0.destinationURL.lastPathComponent.localizedStandardCompare($1.destinationURL.lastPathComponent) == .orderedAscending }
            for child in node.childFolders {
                sortNode(child)
            }
        }
        sortNode(root)
    }

    func countFolders() -> Int {
        func count(node: Node) -> Int {
            return node.childFolders.count + node.childFolders.reduce(0) { $0 + count(node: $1) }
        }
        return count(node: root)
    }
}

struct SimulatedFile: Identifiable {
    let id = UUID()
    let sourceURL: URL
    let destinationURL: URL
    let resolution: CollisionResolution
    /// Set when this file's routed destination fell outside `baseDestination`
    /// (Finding 1, Finding 2). Drives a visible warning badge instead of
    /// silently drawing the file as if it belonged under the root.
    var isOutsideDestination: Bool = false
    var isSidecar: Bool = false
    var isGeneratedSidecar: Bool = false
}
