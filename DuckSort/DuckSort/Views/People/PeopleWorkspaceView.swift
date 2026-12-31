import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct PeopleWorkspace: View {
    @ObservedObject var library: PhotoLibraryViewModel
    @ObservedObject var review: PeopleReview
    @ObservedObject private var preferences = UserPreferences.shared
    @ObservedObject private var download = PeopleModelDownload.shared

    @State private var zoomedFace: ReviewFace?
    @State private var showingGroups = false
    @State private var transferRequest: FaceTransferRequest?
    @State private var renameRequest: PersonRenameRequest?
    @State private var importError: String?
    @State private var hoveredFilter: PeoplePhotoFilter?
    @State private var prefetchTask: Task<Void, Never>?

    @AppStorage("people.modelDirectory") private var directory = ""
    @AppStorage("people.paused") private var paused = false

    private static let listThumbnailSize = CGSize(width: 72, height: 54)

    private var navigationSubtitle: String {
        if directory.isEmpty {
            return "Model folder not configured"
        }
        return "\(review.faces.count) of \(library.photoSets.count) checked · \(review.confirmed.count) confirmed"
    }

    var body: some View {
        let photosWithFaces = library.photoSets.filter { review.hasDetectedFaces(for: $0.id) }
        let groups = review.people(in: photosWithFaces)
        let sortedPeople = groups.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        let photos = review.reviewablePhotos(in: library.photoSets, groups: groups)

        let activeZoomedFace = Binding<ReviewFace?>(
            get: { zoomedFaceTargetValid ? zoomedFace : nil },
            set: { zoomedFace = $0 }
        )

        NavigationSplitView {
            peopleList(groups, sortedNames: sortedPeople, photosWithFaces: photosWithFaces)
                .navigationSplitViewColumnWidth(min: 185, ideal: 215, max: 280)
        } content: {
            photoList(photos)
                .navigationSplitViewColumnWidth(min: 220, ideal: 270, max: 360)
        } detail: {
            VStack(spacing: 0) {
                topBanners
                inspector
            }
            .navigationSplitViewColumnWidth(min: 420, ideal: 640)
        }
        .frame(minWidth: 880, minHeight: 580)
        .tint(preferences.customAccent.color)
        .navigationTitle("People")
        .navigationSubtitle(navigationSubtitle)
        .toolbar { peopleToolbar(hasDetectedFaces: !photosWithFaces.isEmpty, sortedPeople: sortedPeople) }
        .onChange(of: photos.first?.id, initial: true) { _, firstID in
            if review.focused == nil, let firstID {
                review.focused = firstID
            }
        }
        .onChange(of: zoomedFaceTargetValid) { _, isValid in
            if !isValid {
                zoomedFace = nil
            }
        }
        .onDisappear {
            prefetchTask?.cancel()
            prefetchTask = nil
        }
        .sheet(item: activeZoomedFace) { face in
            if let context = resolvedZoomedFaceContext(for: face) {
                FaceCloseUp(
                    url: context.url,
                    faces: context.faces,
                    index: context.index,
                    review: review
                )
            }
        }
        .sheet(item: $transferRequest) { request in
            FaceExampleTransfer(review: review, request: request)
        }
        .sheet(item: $renameRequest) { request in
            RenamePersonSheet(
                oldName: request.oldName,
                initialNewName: request.initialNewName,
                review: review
            )
        }
        .alert("Couldn’t read face examples", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(importError ?? "")
        }
    }

    // MARK: - Top Banners (auto-collapsing; zero bottom bar)

    @ViewBuilder
    private var topBanners: some View {
        let total = library.photoSets.count
        let remaining = review.remainingPhotos(total: total)

        if directory.isEmpty {
            bannerContainer(background: AnyShapeStyle(.bar)) {
                Image(systemName: "folder.badge.questionmark")
                    .foregroundStyle(Theme.Color.warning)
                VStack(alignment: .leading, spacing: Theme.Space.s4) {
                    Text("Enable face recognition on this Mac").font(Theme.Font.caption)
                    PeopleModelInstallControls()
                }
                Spacer(minLength: Theme.Space.s8)
                Button("Choose Model Folder…", action: chooseModelFolder)
                    .controlSize(.small)
                    .disabled(download.task != nil)
            }
        }

        if review.running || (!directory.isEmpty && paused && remaining > 0) {
            scanProgressBanner(total: total, remaining: remaining)
        }

        if let message = review.message {
            bannerContainer(background: AnyShapeStyle(Theme.Color.warning.opacity(0.10))) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.Color.warning)
                Text(message)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textPrimary)
                    .lineLimit(2)
                    .help(message)
                Spacer(minLength: Theme.Space.s8)
                Button {
                    review.message = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(Theme.Font.caption2)
                        .foregroundStyle(Theme.Color.textSecondary)
                }
                .buttonStyle(.plain)
                .help("Dismiss message")
                .accessibilityLabel("Dismiss message")
            }
        }
    }

    @ViewBuilder
    private func scanProgressBanner(total: Int, remaining: Int) -> some View {
        bannerContainer(background: AnyShapeStyle(.bar)) {
            if review.running {
                if let progress = review.passProgress(total: total) {
                    ProgressView(value: Double(progress.completed), total: Double(progress.total))
                        .progressViewStyle(.linear)
                        .frame(minWidth: 80, maxWidth: 220)
                        .help(
                            review.pass.map { "\(progress.completed) of \(progress.total) in \($0.rawValue) pass" }
                                ?? "\(progress.completed) of \(progress.total)"
                        )
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .frame(minWidth: 80, maxWidth: 220)
                }

                Text("\(review.faces.count) of \(total) checked")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .monospacedDigit()
                    .lineLimit(1)

                Spacer(minLength: Theme.Space.s8)

                if let status = review.scanStatus(total: total) {
                    Text(status)
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textPrimary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Text("Preparing face scan…")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textSecondary)
                        .lineLimit(1)
                }
            } else {
                Image(systemName: "pause.circle.fill")
                    .foregroundStyle(Theme.Color.warning)
                Text("Scan paused · \(remaining) \(remaining == 1 ? "photo" : "photos") remaining")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textPrimary)
                    .monospacedDigit()
                Spacer(minLength: Theme.Space.s8)
                Button("Resume") { paused = false }
                    .controlSize(.small)
            }
        }
    }

    private func bannerContainer<Content: View>(
        background: AnyShapeStyle,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: Theme.Space.s10) {
            content()
        }
        .padding(.horizontal, Theme.Space.s16)
        .padding(.vertical, Theme.Space.s8)
        .background(background)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private func peopleToolbar(hasDetectedFaces: Bool, sortedPeople: [String]) -> some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button {
                FloatingWindowManager.shared.showSimilarFaces(viewModel: library)
            } label: {
                Label("Similar Faces", systemImage: "person.2.crop.square.stack")
            }
            .disabled(!hasDetectedFaces)
            .help("Review similar faces across this library")
        }

        ToolbarItem(placement: .primaryAction) {
            Button {
                showingGroups.toggle()
            } label: {
                Label("Groups", systemImage: "person.3")
                    .foregroundStyle(review.scope != .global ? Theme.Color.accent : Color.primary)
            }
            .popover(isPresented: $showingGroups, arrowEdge: .bottom) {
                PeopleGroupsPopover(review: review)
            }
            .help("Configure recognition groups and scope")
        }

        ToolbarItemGroup(placement: .primaryAction) {
            if review.running {
                ProgressView()
                    .controlSize(.small)
                    .help("Scanning faces")
            }
            Button {
                paused.toggle()
            } label: {
                Label(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill")
            }
            .disabled(directory.isEmpty || (!paused && !review.running))
            .help(paused ? "Resume face analysis" : "Pause face analysis")
        }

        ToolbarItem(placement: .primaryAction) {
            Menu {
                if let selectedPerson = review.person {
                    personManagementMenuItems(for: selectedPerson, sortedNames: sortedPeople)
                    Divider()
                }

                Button("Export Confirmed Faces…") {
                    if let pack = review.exportExamples() {
                        transferRequest = FaceTransferRequest(exporting: pack)
                    }
                }
                .disabled(review.confirmed.isEmpty)

                Button("Import Face Examples…") {
                    importFaceExamples()
                }

                Divider()

                Button("Model Settings…") {
                    FloatingWindowManager.shared.showSettings(viewModel: library, initialTab: .autoTagging)
                }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .help("Manage people, face examples and model settings")
        }
    }

    // MARK: - Sidebar

    @ViewBuilder
    private func personManagementMenuItems(for name: String, sortedNames: [String]) -> some View {
        let mergeTargets = sortedNames.filter { $0 != name }

        Button("Rename “\(name)”…") {
            renameRequest = PersonRenameRequest(oldName: name, initialNewName: name)
        }

        if !mergeTargets.isEmpty {
            Menu("Merge “\(name)” into") {
                ForEach(mergeTargets, id: \.self) { target in
                    Button(target) {
                        renameRequest = PersonRenameRequest(oldName: name, initialNewName: target)
                    }
                }
            }
        }
    }

    private func peopleList(
        _ groups: [String: Set<UUID>],
        sortedNames: [String],
        photosWithFaces: [PhotoSet]
    ) -> some View {
        let noneConfirmedCount = photosWithFaces.reduce(into: 0) { count, photo in
            if case .unreviewed = review.photoProgress(for: photo.id) { count += 1 }
        }
        let hasUnconfirmedCount = photosWithFaces.reduce(into: 0) { count, photo in
            switch review.photoProgress(for: photo.id) {
            case .unreviewed, .partial: count += 1
            default: break
            }
        }
        return List {
            Section("Photos") {
                filterRow(
                    .allWithFaces,
                    title: "With Faces",
                    systemImage: "person.crop.rectangle.stack",
                    count: photosWithFaces.count,
                    groups: groups
                )
                filterRow(
                    .noneConfirmed,
                    title: "No Confirmed Faces",
                    systemImage: "person.crop.circle.badge.questionmark",
                    count: noneConfirmedCount,
                    groups: groups
                )
                filterRow(
                    .hasUnconfirmed,
                    title: "Has Unconfirmed",
                    systemImage: "person.crop.circle.badge.exclamationmark",
                    count: hasUnconfirmedCount,
                    groups: groups
                )
            }

            Section("People") {
                ForEach(sortedNames, id: \.self) { name in
                    filterRow(
                        .person(name),
                        title: name,
                        systemImage: "person.crop.circle",
                        count: groups[name]?.count ?? 0,
                        groups: groups
                    )
                    .contextMenu {
                        personManagementMenuItems(for: name, sortedNames: sortedNames)
                    }
                }

                if groups.isEmpty {
                    Text("Confirm a face to start your list.")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textTertiary)
                        .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func filterRow(
        _ filter: PeoplePhotoFilter,
        title: String,
        systemImage: String,
        count: Int,
        groups: [String: Set<UUID>]
    ) -> some View {
        let isSelected = review.photoFilter == filter
        return Button {
            review.selectFilter(filter, in: library.photoSets, groups: groups)
        } label: {
            sidebarRow(
                title: title,
                systemImage: systemImage,
                count: count,
                isSelected: isSelected
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(Theme.Motion.snappy) {
                hoveredFilter = hovering ? filter : (hoveredFilter == filter ? nil : hoveredFilter)
            }
        }
        .listRowBackground(
            LiquidGlassRowBackground(
                isSelected: isSelected,
                isHovered: hoveredFilter == filter
            )
        )
    }

    private func sidebarRow(
        title: String,
        systemImage: String,
        count: Int,
        isSelected: Bool
    ) -> some View {
        HStack(spacing: Theme.Space.s8) {
            Image(systemName: systemImage)
                .foregroundStyle(isSelected ? preferences.customAccent.color : Theme.Color.textSecondary)
                .frame(width: 16)
            Text(title)
                .font(Theme.Font.subheadline)
                .foregroundStyle(Theme.Color.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: Theme.Space.s4)
            if count > 0 {
                Text("\(count)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? preferences.customAccent.color : Theme.Color.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule().fill(
                            isSelected
                                ? preferences.customAccent.color.opacity(0.18)
                                : Theme.Color.overlaySoft
                        )
                    )
            }
        }
        .padding(.vertical, Theme.Space.s4)
        .contentShape(Rectangle())
    }

    // MARK: - Content Column

    private var activeFilterTitle: String {
        switch review.photoFilter {
        case .allWithFaces: return "With Faces"
        case .noneConfirmed: return "No Confirmed Faces"
        case .hasUnconfirmed: return "Has Unconfirmed"
        case .person(let name): return name
        }
    }

    @ViewBuilder
    private func photoList(_ photos: [PhotoSet]) -> some View {
        if photos.isEmpty {
            let emptyTitle: String = {
                if review.running { return "Scanning for faces…" }
                switch review.photoFilter {
                case .noneConfirmed: return "No unconfirmed-only photos"
                case .hasUnconfirmed: return "All faces reviewed"
                case .allWithFaces, .person: return "No photos with faces"
                }
            }()
            let emptyDescription: String = {
                if review.running { return "Photos appear here as soon as faces are detected." }
                switch review.photoFilter {
                case .noneConfirmed: return "Every photo with faces has at least one confirmed or all faces ignored."
                case .hasUnconfirmed: return "Every detected face has been confirmed or ignored."
                case .allWithFaces, .person: return "Only photos with detected faces appear in People."
                }
            }()
            ContentUnavailableView(
                emptyTitle,
                systemImage: review.photoFilter == .hasUnconfirmed && !review.running ? "checkmark.circle" : "person.crop.rectangle",
                description: Text(emptyDescription)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                HStack(spacing: Theme.Space.s8) {
                    Text("\(activeFilterTitle) · \(photos.count)")
                        .font(Theme.Font.caption.weight(.semibold))
                        .foregroundStyle(Theme.Color.textSecondary)
                        .monospacedDigit()
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if case .person(let personName) = review.photoFilter {
                        Button {
                            FloatingWindowManager.shared.showPersonFacesReview(
                                viewModel: library,
                                person: personName
                            )
                        } label: {
                            Label("Review Faces", systemImage: "square.grid.3x3")
                                .font(Theme.Font.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .help("Open large face grid to spot and remove misassigned faces for \(personName)")
                    }
                }
                .padding(.horizontal, Theme.Space.s16)
                .padding(.vertical, Theme.Space.s8)
                .background(Theme.Color.sidebarBackground)

                Divider()

                ScrollViewReader { proxy in
                    List(selection: $review.focused) {
                        ForEach(photos) { photo in
                            HStack(spacing: Theme.Space.s10) {
                                ThumbnailView(
                                    url: photo.preferredPreviewURL,
                                    size: Self.listThumbnailSize,
                                    cornerRadius: Theme.Radius.s,
                                    contentMode: .fit
                                )
                                .frame(width: Self.listThumbnailSize.width, height: Self.listThumbnailSize.height)
                                .overlay(
                                    RoundedRectangle(cornerRadius: Theme.Radius.s)
                                        .stroke(Theme.Color.separator, lineWidth: Theme.Stroke.hairline)
                                )

                                VStack(alignment: .leading, spacing: Theme.Space.s4) {
                                    Text(photo.baseName)
                                        .font(Theme.Font.callout)
                                        .foregroundStyle(Theme.Color.textPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    progressStatusLine(for: photo.id)
                                        .lineLimit(1)
                                }
                            }
                            .padding(.vertical, 3)
                            .tag(photo.id)
                            .id(photo.id)
                            .contextMenu {
                                if case .person(let personName) = review.photoFilter {
                                    let matchingFaceIDs = Set(
                                        (review.faces[photo.id] ?? [])
                                            .filter { review.confirmed[$0.id] == personName }
                                            .map(\.id)
                                    )
                                    if !matchingFaceIDs.isEmpty {
                                        Button("Not \(personName)", role: .destructive) {
                                            review.unassignFaces(matchingFaceIDs, from: personName)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.inset)
                    .clipped()
                    .onChange(of: review.focused, initial: true) { _, newID in
                        if let newID { proxy.scrollTo(newID) }
                        if !zoomedFaceTargetValid {
                            zoomedFace = nil
                        }
                        prefetchNeighbors(around: newID, in: photos)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func progressStatusLine(for photoID: UUID) -> some View {
        switch review.photoProgress(for: photoID) {
        case .failed:
            Label("Scan failed", systemImage: "exclamationmark.triangle.fill")
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.warning)
        case .waiting:
            Text("Waiting")
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textTertiary)
        case .noFaces:
            Text("No faces")
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textTertiary)
        case .resolved(let confirmed, let ignored):
            if confirmed > 0 {
                let suffix = ignored > 0 ? " · \(ignored) ignored" : ""
                Label("\(confirmed) confirmed\(suffix)", systemImage: "checkmark.circle.fill")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.success)
                    .monospacedDigit()
            } else {
                Text("\(ignored) ignored")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .monospacedDigit()
            }
        case .partial(let confirmed, let total):
            Text("\(confirmed) of \(total) confirmed")
                .font(Theme.Font.caption)
                .foregroundStyle(preferences.customAccent.color)
                .monospacedDigit()
        case .unreviewed(let total):
            Text("\(total) face\(total == 1 ? "" : "s")")
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
                .monospacedDigit()
        }
    }

    // MARK: - Detail Column

    @ViewBuilder
    private var inspector: some View {
        if let photo = library.photoSet(id: review.focused) {
            let faces = review.faces[photo.id] ?? []

            VSplitView {
                PeoplePhotoCanvas(
                    photo: photo,
                    faces: faces,
                    review: review
                ) {
                    if resolvedZoomedFaceContext(for: $0) != nil {
                        zoomedFace = $0
                    }
                }
                .padding(Theme.Space.s16)
                .frame(maxWidth: .infinity, minHeight: 220, maxHeight: .infinity, alignment: .top)

                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Space.s10) {
                        if let failure = review.failures[photo.id] {
                            Label(failure, systemImage: "exclamationmark.triangle.fill")
                                .font(Theme.Font.callout)
                                .foregroundStyle(Theme.Color.warning)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if review.faces[photo.id]?.isEmpty == true {
                            Text(review.noFacesMessage(for: photo.id, paused: paused))
                                .font(Theme.Font.callout)
                                .foregroundStyle(Theme.Color.textSecondary)
                        } else if review.faces[photo.id] == nil {
                            Text(paused ? "Face analysis paused." : "Waiting for face analysis.")
                                .font(Theme.Font.callout)
                                .foregroundStyle(Theme.Color.textSecondary)
                        }

                        ForEach(Array(faces.enumerated()), id: \.element.id) { index, face in
                            FaceNameEditor(
                                face: face,
                                number: index + 1,
                                review: review
                            ) {
                                if resolvedZoomedFaceContext(for: face) != nil {
                                    zoomedFace = face
                                }
                            }
                        }
                    }
                    .padding(Theme.Space.s16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, minHeight: 160, maxHeight: .infinity)
            }
            .background(Theme.Color.background)
        } else {
            ContentUnavailableView(
                "Inspect a photo",
                systemImage: "person.crop.rectangle",
                description: Text("Choose a photo from the list to review faces.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.Color.background)
        }
    }

    // MARK: - Actions

    private var zoomedFaceTargetValid: Bool {
        guard let face = zoomedFace else { return true }
        guard let photo = library.photoSet(id: review.focused),
              photo.preferredPreviewURL != nil else {
            return false
        }
        return (review.faces[photo.id] ?? []).contains(where: { $0.id == face.id })
    }

    private func resolvedZoomedFaceContext(for face: ReviewFace) -> (url: URL, faces: [ReviewFace], index: Int)? {
        guard let photo = library.photoSet(id: review.focused),
              let url = photo.preferredPreviewURL else {
            return nil
        }
        let faces = review.faces[photo.id] ?? []
        guard let index = faces.firstIndex(where: { $0.id == face.id }) else {
            return nil
        }
        return (url: url, faces: faces, index: index)
    }

    private func chooseModelFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose the folder containing the compiled .mlmodelc models."
        if panel.runModal() == .OK, let url = panel.url {
            directory = url.path
        }
    }

    private func importFaceExamples() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.faceExamples]
        panel.title = "Import Face Examples"
        panel.prompt = "Review"
        panel.message = "Choose a DuckSort face examples file (.json.zst)."
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            transferRequest = try FaceTransferRequest(importing: url)
        } catch {
            importError = error.localizedDescription
        }
    }

    private func prefetchNeighbors(around id: UUID?, in photos: [PhotoSet]) {
        prefetchTask?.cancel()
        prefetchTask = nil
        guard let id, let index = photos.firstIndex(where: { $0.id == id }) else { return }
        let start = max(0, index - 6)
        let end = min(photos.count, index + 19)
        let urls = (start..<end).compactMap { offset -> URL? in
            guard offset != index else { return nil }
            return photos[offset].preferredPreviewURL
        }
        guard !urls.isEmpty else { return }
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        prefetchTask = ThumbnailService.prefetch(urls: urls, size: Self.listThumbnailSize, scale: scale)
    }
}

struct PeopleGroupsPopover: View {
    @ObservedObject var review: PeopleReview
    @State private var newGroup = ""

    private var trimmedNewGroup: String {
        newGroup.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var scopeSummary: String {
        guard review.scope != .global else { return "Global" }
        if review.activeGroups.isEmpty {
            return "\(review.scope.rawValue) · None"
        }
        return "\(review.scope.rawValue) · \(review.activeGroups.count)"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Recognition Groups")
                    .font(.headline)
                    .foregroundStyle(.primary)

                Spacer()

                Text(scopeSummary)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(review.scope != .global ? Theme.Color.accent : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule().fill(
                            review.scope != .global
                                ? Theme.Color.accent.opacity(0.14)
                                : Theme.Color.overlaySoft
                        )
                    )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "scope")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: 16)

                    Text("Scope")
                        .font(.body)
                        .foregroundStyle(.primary)

                    Spacer()

                    Picker("Scope", selection: Binding(
                        get: { review.scope },
                        set: { review.setContext($0, active: review.activeGroups) }
                    )) {
                        ForEach(PeopleScope.allCases, id: \.self) {
                            Text($0.rawValue).tag($0)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 140)
                }

                Text("Select one or more groups for Group Only or Prefer Groups. Global searches everyone.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Divider()

                HStack(spacing: 8) {
                    TextField("New group name", text: $newGroup)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .onSubmit(createGroup)
                    Button("Create", action: createGroup)
                        .controlSize(.small)
                        .disabled(trimmedNewGroup.isEmpty)
                }

                if !review.groups.isEmpty {
                    Divider()

                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(review.groups.keys.sorted(), id: \.self) { group in
                                let count = review.groups[group]?.count ?? 0
                                HStack(spacing: 8) {
                                    Toggle(group, isOn: Binding(
                                        get: { review.activeGroups.contains(group) },
                                        set: { enabled in
                                            var active = review.activeGroups
                                            if enabled { active.insert(group) } else { active.remove(group) }
                                            review.setContext(review.scope, active: active)
                                        }
                                    ))
                                    .toggleStyle(.checkbox)

                                    Spacer()

                                    Text("\(count) face\(count == 1 ? "" : "s")")
                                        .font(Theme.Font.caption2)
                                        .foregroundStyle(Theme.Color.textSecondary)
                                        .monospacedDigit()
                                        .padding(.horizontal, Theme.Space.s8)
                                        .padding(.vertical, 3)
                                        .background(Theme.Color.overlaySoft, in: Capsule())

                                    Menu("Add") {
                                        Button("All confirmed faces in this library (\(review.confirmed.count))") {
                                            review.setMembers(Set(review.confirmed.keys), in: group, included: true)
                                        }
                                        .disabled(review.confirmed.isEmpty)

                                        if let person = review.person {
                                            let ids = Set(review.confirmed.filter { $0.value == person }.keys)
                                            Button("Confirmed faces of \(person) (\(ids.count))") {
                                                review.setMembers(ids, in: group, included: true)
                                            }
                                            .disabled(ids.isEmpty)
                                        }
                                    }
                                    .controlSize(.small)
                                    .fixedSize()
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 220)
                }

                Text("Use Groups beside a confirmed face to edit its membership. Groups never add photo keywords.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 360)
    }

    private func createGroup() {
        guard !trimmedNewGroup.isEmpty else { return }
        review.addGroup(trimmedNewGroup)
        newGroup = ""
    }
}

// Keep scanning independent of the editor window and its person filter.
struct PeopleAnalysis: View {
    @ObservedObject var library: PhotoLibraryViewModel
    @ObservedObject private var download = PeopleModelDownload.shared
    @AppStorage("people.detector") private var detector = FaceModelSelection.Detector.yuNet1280
    @AppStorage("people.recognizer") private var recognizer = FaceModelSelection.Recognizer.sFace
    @AppStorage("people.modelDirectory") private var directory = ""
    @AppStorage("people.paused") private var paused = false

    private struct Scan: Equatable {
        let activation: UUID
        let membershipRevision: UInt64
        let isEmpty: Bool
        let model: FaceModelSelection
        let directory: String
        let paused: Bool
        let libraryBusy: Bool
    }

    private var scan: Scan {
        let selection = FaceModelSelection(detector: detector, recognizer: recognizer)
        guard !directory.isEmpty else {
            return Scan(
                activation: download.activation,
                membershipRevision: 0,
                isEmpty: true,
                model: selection,
                directory: "",
                paused: paused,
                libraryBusy: false
            )
        }
        return Scan(
            activation: download.activation,
            membershipRevision: library.photoSetMembershipRevision,
            isEmpty: library.photoSets.isEmpty,
            model: selection,
            directory: directory,
            paused: paused,
            libraryBusy: library.isScanning || library.isTransferring
        )
    }

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .task(id: scan, priority: .background) {
                let input = scan
                guard !input.libraryBusy, !input.directory.isEmpty, !input.isEmpty else { return }
                await library.peopleReview.scan(library.photoSets, selection: input.model,
                    directory: URL(fileURLWithPath: input.directory), paused: input.paused)
            }
    }
}
