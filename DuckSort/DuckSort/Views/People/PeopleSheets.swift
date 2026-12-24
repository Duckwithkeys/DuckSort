import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let faceExamples = UTType(filenameExtension: "zst") ?? .data
}

struct ConfirmedTagPreview {
    private let names: [UUID: Set<String>]
    let people: [String]
    private(set) var plan: [UUID: Set<String>]
    var excluded: Set<UUID> = []
    var selected: Set<UUID> { Set(plan.keys).subtracting(excluded) }
    var person: String? {
        didSet {
            if let person {
                plan = names.compactMapValues { $0.contains(person) ? [person] : nil }
            } else {
                plan = names
            }
        }
    }

    init(names: [UUID: Set<String>]) {
        self.names = names
        people = Set(names.values.joined()).sorted()
        plan = names
    }
}

struct ConfirmedTags: View {
    let library: PhotoLibraryViewModel
    @ObservedObject private var preferences = UserPreferences.shared
    @State private var preview: ConfirmedTagPreview
    @State private var photos: [PhotoSet]
    @State private var saving = false
    @State private var progressCompleted = 0
    @State private var progressTotal = 0
    @State private var result: PhotoLibraryViewModel.PeopleApplyResult?
    @Environment(\.dismiss) private var dismiss

    init(library: PhotoLibraryViewModel) {
        self.library = library
        let plan = library.confirmedTagPlan()
        _preview = State(initialValue: ConfirmedTagPreview(names: plan))
        _photos = State(initialValue: library.photoSets.filter { plan[$0.id] != nil })
    }

    var body: some View {
        let plan = preview.plan
        let selected = preview.selected
        let filteredPhotos = photos.filter { plan[$0.id] != nil }
        let accent = preferences.customAccent.color
        let showsCommitFooter = result == nil && !filteredPhotos.isEmpty

        PeopleSheetScaffold(showFooter: showsCommitFooter) {
            HStack(alignment: .center, spacing: Theme.Space.s12) {
                VStack(alignment: .leading, spacing: Theme.Space.s4) {
                    Text("Apply Confirmed Tags")
                        .font(Theme.Font.title)
                        .foregroundStyle(Theme.Color.textPrimary)
                    Text(headerSubtitle(photoCount: filteredPhotos.count))
                        .font(Theme.Font.body)
                        .foregroundStyle(Theme.Color.textSecondary)
                }
                Spacer()
                if saving {
                    ProgressView()
                        .controlSize(.small)
                }
                PeopleSheetCloseButton(
                    helpText: "Close Apply Confirmed Tags",
                    disabled: saving,
                    handlesCancelShortcut: !showsCommitFooter
                ) {
                    dismiss()
                }
            }
        } content: {
            if let result {
                resultView(result, photos: filteredPhotos)
            } else if filteredPhotos.isEmpty {
                ContentUnavailableView(
                    "No new confirmed names",
                    systemImage: "checkmark.circle",
                    description: Text("Confirmed faces already match the keywords on these photos.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: Theme.Space.s12) {
                    HStack(spacing: Theme.Space.s12) {
                        if !preview.people.isEmpty {
                            Picker("People", selection: $preview.person) {
                                Text("All confirmed people").tag(String?.none)
                                ForEach(preview.people, id: \.self) { name in
                                    Text(name).tag(Optional(name))
                                }
                            }
                            .frame(maxWidth: 260)
                        }
                        Spacer()
                        Text("\(selected.count) of \(filteredPhotos.count) selected")
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.Color.textSecondary)
                            .monospacedDigit()
                        Button("Select All") { preview.excluded.subtract(plan.keys) }
                        Button("Clear Selection") { preview.excluded.formUnion(plan.keys) }
                    }
                    .disabled(saving)
                    .padding(.horizontal, Theme.Space.s24)
                    .padding(.top, Theme.Space.s14)

                    List(filteredPhotos) { photo in
                        Toggle(isOn: Binding(
                            get: { selected.contains(photo.id) },
                            set: { checked in
                                if checked { preview.excluded.remove(photo.id) }
                                else { preview.excluded.insert(photo.id) }
                            }
                        )) {
                            HStack(spacing: Theme.Space.s12) {
                                ThumbnailView(
                                    url: photo.preferredPreviewURL,
                                    size: CGSize(width: 96, height: 72),
                                    cornerRadius: Theme.Radius.s,
                                    contentMode: .fill
                                )
                                .frame(width: 48, height: 36)

                                Text(photo.baseName)
                                    .font(Theme.Font.bodyBold)
                                    .foregroundStyle(Theme.Color.textPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)

                                Spacer()

                                let sortedNames = (plan[photo.id] ?? []).sorted()
                                let visibleNames = sortedNames.prefix(3)
                                let overflowCount = sortedNames.count - visibleNames.count

                                HStack(spacing: Theme.Space.s4) {
                                    ForEach(Array(visibleNames), id: \.self) { name in
                                        Text(name)
                                            .font(Theme.Font.caption2)
                                            .foregroundStyle(Theme.Color.textPrimary)
                                            .lineLimit(1)
                                            .padding(.horizontal, Theme.Space.s8)
                                            .padding(.vertical, 3)
                                            .background(accent.opacity(0.14), in: Capsule())
                                            .overlay(
                                                Capsule()
                                                    .stroke(accent.opacity(0.28), lineWidth: Theme.Stroke.hairline)
                                            )
                                    }
                                    if overflowCount > 0 {
                                        Text("+\(overflowCount)")
                                            .font(Theme.Font.caption2)
                                            .foregroundStyle(Theme.Color.textSecondary)
                                            .monospacedDigit()
                                            .padding(.horizontal, Theme.Space.s8)
                                            .padding(.vertical, 3)
                                            .background(Theme.Color.overlaySoft, in: Capsule())
                                            .help(sortedNames.joined(separator: ", "))
                                    }
                                }
                            }
                            .padding(.vertical, Theme.Space.s4)
                        }
                        .toggleStyle(.checkbox)
                        .listRowBackground(Color.clear)
                    }
                    .scrollContentBackground(.hidden)
                    .disabled(saving)
                }
            }
        } footer: {
            Button("Cancel") {
                dismiss()
            }
            .buttonStyle(.bordered)
            .keyboardShortcut(.cancelAction)
            .disabled(saving)

            if saving {
                HStack(spacing: Theme.Space.s8) {
                    ProgressView(
                        value: Double(progressCompleted),
                        total: Double(max(progressTotal, 1))
                    )
                    .progressViewStyle(.linear)
                    .frame(maxWidth: 200)

                    Text("\(progressCompleted) / \(progressTotal)")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textSecondary)
                        .monospacedDigit()
                }
            }

            Spacer()

            Button(saving ? "Applying…" : "Apply to \(selected.count) \(selected.count == 1 ? "Photo" : "Photos")") {
                saving = true
                progressCompleted = 0
                progressTotal = selected.count
                Task {
                    result = await library.applyConfirmedTags(plan, selected: selected) { completed, total in
                        progressCompleted = completed
                        progressTotal = total
                    }
                    saving = false
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(saving || selected.isEmpty)
        }
        .frame(minWidth: 580, idealWidth: 660, minHeight: 420, idealHeight: 520)
        .tint(accent)
        .interactiveDismissDisabled(saving)
    }

    private func headerSubtitle(photoCount: Int) -> String {
        if let result {
            return result.failures.isEmpty
                ? "Finished applying confirmed names."
                : "Review the photos that couldn’t be updated."
        }
        if photoCount == 0 {
            return "Nothing pending to write."
        }
        return "Add confirmed names to the checked photos’ XMP sidecars. Existing keywords stay in place. You can undo this batch."
    }

    @ViewBuilder
    private func resultView(_ result: PhotoLibraryViewModel.PeopleApplyResult, photos: [PhotoSet]) -> some View {
        if result.failures.isEmpty {
            VStack(spacing: Theme.Space.s12) {
                Spacer()
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(Theme.Color.success)
                Text("Updated \(result.changed.count) \(result.changed.count == 1 ? "Photo" : "Photos")")
                    .font(Theme.Font.headline)
                    .foregroundStyle(Theme.Color.textPrimary)
                Text("Confirmed names were added to XMP sidecars. You can undo this batch from Edit.")
                    .font(Theme.Font.body)
                    .foregroundStyle(Theme.Color.textSecondary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(Theme.Space.s24)
        } else {
            VStack(alignment: .leading, spacing: Theme.Space.s12) {
                HStack(spacing: Theme.Space.s8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.Color.warning)
                    Text("Updated \(result.changed.count) \(result.changed.count == 1 ? "photo" : "photos") · \(result.failures.count) failed")
                        .font(Theme.Font.bodyBold)
                        .foregroundStyle(Theme.Color.textPrimary)
                }
                .padding(.horizontal, Theme.Space.s24)
                .padding(.top, Theme.Space.s16)

                List(photos.filter { result.failures[$0.id] != nil }) { photo in
                    HStack {
                        Text(photo.baseName)
                            .font(Theme.Font.bodyBold)
                            .foregroundStyle(Theme.Color.textPrimary)
                        Spacer()
                        Text(result.failures[photo.id] ?? "")
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.Color.textSecondary)
                    }
                    .listRowBackground(Color.clear)
                }
                .scrollContentBackground(.hidden)
            }
        }
    }
}

enum FaceSetSelectionHelper {
    enum DragMode: Equatable {
        case exclude
        case include
    }

    static let tileSize: CGFloat = 108
    static let spacing: CGFloat = Theme.Space.s10

    static func columnCount(forWidth width: CGFloat, itemWidth: CGFloat = tileSize, spacing: CGFloat = spacing) -> Int {
        guard width.isFinite, width > 0 else { return 1 }
        let divisor = itemWidth + spacing
        guard divisor > 0 else { return 1 }
        return max(1, Int(floor((width + spacing) / divisor)))
    }

    static func tileIndex(
        at point: CGPoint,
        containerWidth: CGFloat,
        itemWidth: CGFloat = tileSize,
        itemHeight: CGFloat = tileSize,
        spacing: CGFloat = spacing,
        count: Int
    ) -> Int? {
        guard count > 0, containerWidth > 0, point.x >= 0, point.y >= 0 else { return nil }
        let cols = columnCount(forWidth: containerWidth, itemWidth: itemWidth, spacing: spacing)
        let colWidth = (containerWidth - spacing * CGFloat(max(0, cols - 1))) / CGFloat(cols)
        let strideX = colWidth + spacing
        let strideY = itemHeight + spacing
        guard strideX > 0, strideY > 0 else { return nil }

        let col = Int(floor(point.x / strideX))
        let row = Int(floor(point.y / strideY))
        guard col >= 0, col < cols, row >= 0 else { return nil }

        // Ignore drags strictly inside the horizontal/vertical gaps past the tile slot.
        let localX = point.x - CGFloat(col) * strideX
        let localY = point.y - CGFloat(row) * strideY
        guard localX <= colWidth, localY <= itemHeight else { return nil }

        let index = row * cols + col
        return index < count ? index : nil
    }

    static func applyRange(
        from anchorID: UUID,
        to targetID: UUID,
        in ids: [UUID],
        excluded: inout Set<UUID>,
        exclude: Bool
    ) {
        guard let start = ids.firstIndex(of: anchorID),
              let end = ids.firstIndex(of: targetID) else { return }
        let range = min(start, end)...max(start, end)
        if exclude {
            excluded.formUnion(ids[range])
        } else {
            excluded.subtract(ids[range])
        }
    }

    @discardableResult
    static func applyDragStep(
        to id: UUID,
        mode: DragMode,
        visited: inout Set<UUID>,
        excluded: inout Set<UUID>
    ) -> Bool {
        guard visited.insert(id).inserted else { return false }
        switch mode {
        case .exclude:
            excluded.insert(id)
        case .include:
            excluded.remove(id)
        }
        return true
    }
}

private struct SimilarFaceZoomContext: Identifiable {
    let id: UUID
    let url: URL
    let faces: [ReviewFace]
    let index: Int
}

struct SimilarFaces: View {
    @ObservedObject var review: PeopleReview
    let photos: [PhotoSet]
    @ObservedObject private var preferences = UserPreferences.shared
    @Environment(\.dismiss) private var dismiss
    @State private var sets: [PeopleReview.FaceSet]?
    @State private var sources: [UUID: (ReviewFace, URL)] = [:]
    @State private var refresh = UUID()
    @State private var shouldRebuildSources = true
    @State private var backgroundRegroupTask: Task<Void, Never>?
    @State private var liveRefreshTask: Task<Void, Never>?
    @State private var suppressLiveRefresh = false
    @State private var undoStack: [(original: PeopleReview.FaceSet, savedPerson: UUID?)] = []
    @State private var scrollToTopID: UUID?
    @State private var isRefreshing = false
    @State private var zoomedContext: SimilarFaceZoomContext?

    var body: some View {
        PeopleSheetScaffold(showFooter: false) {
            HStack(alignment: .center, spacing: Theme.Space.s12) {
                VStack(alignment: .leading, spacing: Theme.Space.s4) {
                    Text("Similar Faces")
                        .font(Theme.Font.title)
                        .foregroundStyle(Theme.Color.textPrimary)
                    Text("Click or drag to exclude. Shift-click for a range. Right-click a face to inspect larger.")
                        .font(Theme.Font.body)
                        .foregroundStyle(Theme.Color.textSecondary)
                }
                Spacer()
                Button {
                    backgroundRegroupTask?.cancel()
                    backgroundRegroupTask = nil
                    shouldRebuildSources = true
                    isRefreshing = true
                    refresh = UUID()
                } label: {
                    if isRefreshing {
                        HStack(spacing: Theme.Space.s6) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("Refresh")
                        }
                    } else {
                        Text("Refresh")
                    }
                }
                .disabled(isRefreshing)
                .help("Include newly detected faces and regroup the review sets")
                Button("Undo Last Set", action: performUndo)
                    .disabled(!review.canUndoLink)
                    .help("Undo last set (⌘Z / ⌃Z)")
                PeopleSheetCloseButton(helpText: "Close Similar Faces") {
                    dismiss()
                }
            }
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                if let message = review.message {
                    HStack(spacing: Theme.Space.s8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.Color.warning)
                        Text(message)
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.Color.textPrimary)
                    }
                    .padding(.horizontal, Theme.Space.s24)
                    .padding(.top, Theme.Space.s12)
                }

                if let sets {
                    if sets.isEmpty {
                        ContentUnavailableView(
                            "No matching sets",
                            systemImage: "person.2",
                            description: Text("Individual faces are still available in People.")
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(spacing: Theme.Space.s16) {
                                    ForEach(sets) { set in
                                        FaceSetRow(set: set, sources: sources, review: review) { ids, name in
                                            handleSave(set: set, selectedIDs: ids, name: name)
                                        } ignore: { ids in
                                            handleIgnore(set: set, selectedIDs: ids)
                                        } separate: {
                                            handleSeparate(set: set)
                                        } inspect: { face, url in
                                            openCloseUp(for: face, at: url)
                                        }
                                        .id("\(set.id.uuidString)-\(set.person != nil)-\(set.suggestedName ?? "")-\(set.ids.count)")
                                    }
                                }
                                .padding(.horizontal, Theme.Space.s24)
                                .padding(.vertical, Theme.Space.s16)
                            }
                            .onChange(of: scrollToTopID) { _, targetID in
                                guard let targetID,
                                      let targetSet = self.sets?.first(where: { $0.id == targetID }) else { return }
                                let rowID = "\(targetSet.id.uuidString)-\(targetSet.person != nil)-\(targetSet.suggestedName ?? "")-\(targetSet.ids.count)"
                                withAnimation(Theme.Motion.snappy) {
                                    proxy.scrollTo(rowID, anchor: .top)
                                }
                                scrollToTopID = nil
                            }
                        }
                    }
                } else {
                    ProgressView("Finding similar faces…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        } footer: {
            EmptyView()
        }
        .frame(
            minWidth: 520,
            idealWidth: 860,
            maxWidth: .infinity,
            minHeight: 380,
            idealHeight: 640,
            maxHeight: .infinity
        )
        .background(
            SimilarFacesUndoKeyMonitor(isEnabled: review.canUndoLink) {
                performUndo()
            }
        )
        .tint(preferences.customAccent.color)
        .sheet(item: $zoomedContext) { context in
            FaceCloseUp(
                url: context.url,
                faces: context.faces,
                index: context.index,
                review: review
            )
        }
        .onChange(of: review.canUndoLink) { _, canUndo in
            if !canUndo {
                undoStack.removeAll()
            }
        }
        .onChange(of: review.faces.count) { _, _ in
            scheduleLiveRefresh()
        }
        .onChange(of: review.confirmed.count) { _, _ in
            scheduleLiveRefresh()
        }
        .onChange(of: review.ignored.count) { _, _ in
            scheduleLiveRefresh()
        }
        .onChange(of: photos.count) { _, _ in
            scheduleLiveRefresh()
        }
        .onDisappear {
            backgroundRegroupTask?.cancel()
            backgroundRegroupTask = nil
            liveRefreshTask?.cancel()
            liveRefreshTask = nil
        }
        .task(id: refresh) {
            isRefreshing = true
            defer { isRefreshing = false }
            guard !review.faces.isEmpty else {
                sets = []
                return
            }
            if shouldRebuildSources || sources.isEmpty {
                sources = buildSources()
                shouldRebuildSources = false
            }
            let results = await review.faceSets(in: photos.map(\.id))
            guard !Task.isCancelled else { return }
            let sorted = sortSets(results)
            sets = sorted
            if let firstID = sorted.first?.id {
                scrollToTopID = firstID
            }
        }
    }

    private func buildSources() -> [UUID: (ReviewFace, URL)] {
        var lookup: [UUID: (ReviewFace, URL)] = [:]
        for photo in photos {
            guard let url = photo.preferredPreviewURL else { continue }
            for face in review.faces[photo.id] ?? [] { lookup[face.id] = (face, url) }
        }
        return lookup
    }

    private func handleSave(set: PeopleReview.FaceSet, selectedIDs: Set<UUID>, name: String) {
        backgroundRegroupTask?.cancel()
        liveRefreshTask?.cancel()
        guard let personKey = review.linkFaces(selectedIDs, name: name, person: set.person) else {
            review.message = "Couldn’t save this set because one or more faces were already changed. Press Refresh and try again."
            return
        }
        review.message = nil
        undoStack.append((original: set, savedPerson: personKey))
        let isUnnamed = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if isUnnamed {
            let orderedIDs = set.ids.filter { selectedIDs.contains($0) }
            let updatedSet = PeopleReview.FaceSet(person: personKey, ids: orderedIDs)
            if var current = sets {
                current.removeAll { $0.id == set.id }
                current.append(updatedSet)
                sets = current
            }
        } else {
            removeSet(matching: set)
            scheduleSilentRegroup()
        }
    }

    private func handleIgnore(set: PeopleReview.FaceSet, selectedIDs: Set<UUID>) {
        suppressLiveRefresh = true
        backgroundRegroupTask?.cancel()
        liveRefreshTask?.cancel()
        guard review.ignoreFaces(selectedIDs, person: set.person) else {
            review.message = "Couldn’t ignore this set because one or more faces were already confirmed. Press Refresh and try again."
            return
        }
        review.message = nil
        undoStack.append((original: set, savedPerson: set.person))
        removeSet(matching: set)
    }

    private func handleSeparate(set: PeopleReview.FaceSet) {
        backgroundRegroupTask?.cancel()
        liveRefreshTask?.cancel()
        review.separateFaces(Set(set.ids), person: set.person)
        undoStack.append((original: set, savedPerson: nil))
        removeSet(matching: set)
    }

    private func performUndo() {
        guard review.canUndoLink else { return }
        suppressLiveRefresh = true
        backgroundRegroupTask?.cancel()
        backgroundRegroupTask = nil
        liveRefreshTask?.cancel()
        liveRefreshTask = nil
        review.undoLink()
        if let entry = undoStack.popLast() {
            let restored = entry.original
            var current = sets ?? []
            let restoredIDSet = Set(restored.ids)
            current.removeAll { existing in
                existing.id == restored.id
                    || (entry.savedPerson != nil && existing.person == entry.savedPerson)
                    || (restored.person != nil && existing.person == restored.person)
                    || Set(existing.ids) == restoredIDSet
            }
            current.insert(restored, at: 0)
            sets = current
            scrollToTopID = restored.id
        } else {
            scheduleSilentRegroup()
        }
    }

    private func removeSet(matching set: PeopleReview.FaceSet) {
        guard var current = sets else { return }
        current.removeAll { $0.id == set.id }
        sets = current
    }

    private func openCloseUp(for face: ReviewFace, at url: URL) {
        if let photoEntry = review.faces.first(where: { $0.value.contains(where: { $0.id == face.id }) }),
           let index = photoEntry.value.firstIndex(where: { $0.id == face.id }) {
            zoomedContext = SimilarFaceZoomContext(
                id: face.id,
                url: url,
                faces: photoEntry.value,
                index: index
            )
        } else {
            zoomedContext = SimilarFaceZoomContext(
                id: face.id,
                url: url,
                faces: [face],
                index: 0
            )
        }
    }

    private func scheduleSilentRegroup() {
        backgroundRegroupTask?.cancel()
        liveRefreshTask?.cancel()
        let photoIDs = photos.map(\.id)
        backgroundRegroupTask = Task {
            let latestSources = buildSources()
            let results = await review.faceSets(in: photoIDs)
            guard !Task.isCancelled else { return }
            sources = latestSources
            sets = sortSets(results)
        }
    }

    private func scheduleLiveRefresh() {
        guard sets != nil else { return }
        if suppressLiveRefresh {
            suppressLiveRefresh = false
            return
        }
        liveRefreshTask?.cancel()
        let photoIDs = photos.map(\.id)
        liveRefreshTask = Task {
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            let latestSources = buildSources()
            let results = await review.faceSets(in: photoIDs)
            guard !Task.isCancelled else { return }
            sources = latestSources
            sets = sortSets(results)
        }
    }

    private func sortSets(_ results: [PeopleReview.FaceSet]) -> [PeopleReview.FaceSet] {
        func tier(_ set: PeopleReview.FaceSet) -> Int {
            if set.person != nil { return 2 }          // Saved unnamed at the bottom
            if set.suggestedName != nil { return 0 }   // Suggested names at the top
            return 1                                   // Unreviewed unnamed in the middle
        }
        return results.sorted { lhs, rhs in
            let lhsTier = tier(lhs)
            let rhsTier = tier(rhs)
            if lhsTier != rhsTier { return lhsTier < rhsTier }
            if lhs.ids.count != rhs.ids.count {
                return lhs.ids.count > rhs.ids.count
            }
            return (lhs.suggestedName ?? "") < (rhs.suggestedName ?? "")
        }
    }
}

private struct SimilarFacesUndoKeyMonitor: NSViewRepresentable {
    let isEnabled: Bool
    let onUndo: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.isEnabled = isEnabled
        view.onUndo = onUndo
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.isEnabled = isEnabled
        view.onUndo = onUndo
    }

    final class MonitorView: NSView {
        var isEnabled = false
        var onUndo: (() -> Void)?
        nonisolated(unsafe) private var keyMonitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                installKeyMonitor()
            } else {
                removeKeyMonitor()
            }
        }

        deinit {
            if let monitor = keyMonitor {
                NSEvent.removeMonitor(monitor)
            }
        }

        private func installKeyMonitor() {
            guard keyMonitor == nil else { return }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self,
                      self.isEnabled,
                      let window = self.window,
                      event.window === window,
                      event.charactersIgnoringModifiers?.lowercased() == "z" else {
                    return event
                }
                let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
                guard modifiers == .command || modifiers == .control else {
                    return event
                }
                if Self.isEditingText(window.firstResponder) {
                    return event
                }
                self.onUndo?()
                return nil
            }
        }

        private func removeKeyMonitor() {
            if let monitor = keyMonitor {
                NSEvent.removeMonitor(monitor)
                keyMonitor = nil
            }
        }

        private static func isEditingText(_ firstResponder: NSResponder?) -> Bool {
            if let textView = firstResponder as? NSTextView {
                return textView.isEditable
            }
            if let textField = firstResponder as? NSTextField {
                return textField.isEditable
            }
            return false
        }
    }
}

private struct FaceSetRow: View {
    let set: PeopleReview.FaceSet
    let sources: [UUID: (ReviewFace, URL)]
    @ObservedObject var review: PeopleReview
    let save: (Set<UUID>, String) -> Void
    let ignore: (Set<UUID>) -> Void
    let separate: () -> Void
    let inspect: (ReviewFace, URL) -> Void
    @ObservedObject private var preferences = UserPreferences.shared
    @State private var excluded = Set<UUID>()
    @State private var editedName: String?
    @State private var pickedSuggestion: String?
    @State private var gridWidth: CGFloat = 0
    @State private var lastAnchorID: UUID?
    @State private var lastAnchorExcluded = true
    @State private var dragActive = false
    @State private var shiftHandled = false
    @State private var dragMode: FaceSetSelectionHelper.DragMode?
    @State private var dragVisited = Set<UUID>()

    private var gridCoordinateSpace: String {
        "faceGrid-\(set.id.uuidString)"
    }

    var body: some View {
        let selected = Set(set.ids).subtracting(excluded)
        let name = editedName ?? set.suggestedName ?? ""
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let unnamed = trimmed.isEmpty
        let canSave = selected.count >= 2
        let suggestions: [String] = (editedName != nil && pickedSuggestion != name)
            ? review.autocompleteNames(matching: name).filter {
                $0.localizedCaseInsensitiveCompare(trimmed) != .orderedSame
            }
            : []
        let displayIDs = set.ids.filter { sources[$0] != nil }

        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            HStack(spacing: Theme.Space.s10) {
                Text(set.suggestedName.map { "Possible \($0)" } ?? (set.person == nil ? "Possible match" : "Saved unnamed"))
                    .font(Theme.Font.headline)
                    .foregroundStyle(Theme.Color.textPrimary)
                    .lineLimit(1)

                Text("\(selected.count) faces")
                    .font(Theme.Font.caption2)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .monospacedDigit()
                    .padding(.horizontal, Theme.Space.s8)
                    .padding(.vertical, 3)
                    .background(Theme.Color.overlaySoft, in: Capsule())

                if set.ids.count == 2 {
                    Button("Different People", action: separate)
                        .controlSize(.small)
                }

                Spacer()

                TextField("Name", text: Binding(
                    get: { name },
                    set: {
                        editedName = $0
                        pickedSuggestion = nil
                    }
                ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                    .onSubmit {
                        if canSave { save(selected, name) }
                    }

                Button("Ignore") {
                    ignore(selected)
                }
                .disabled(selected.isEmpty)
                .help("Ignore the selected faces so they no longer appear in Similar Faces")

                Button(unnamed ? "Save Unnamed" : "Confirm Name") {
                    save(selected, name)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSave)
            }

            if !suggestions.isEmpty {
                PeopleNameAutocompleteList(
                    suggestions: suggestions,
                    accent: preferences.customAccent.color,
                    actionSymbol: "checkmark"
                ) { candidate in
                    editedName = candidate
                    pickedSuggestion = candidate
                }
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: FaceSetSelectionHelper.tileSize), spacing: FaceSetSelectionHelper.spacing)],
                spacing: FaceSetSelectionHelper.spacing
            ) {
                ForEach(displayIDs, id: \.self) { id in
                    if let (face, url) = sources[id] {
                        let isExcluded = excluded.contains(id)
                        FacePortrait(face: face, url: url)
                            .opacity(isExcluded ? 0.35 : 1)
                            .overlay(alignment: .topTrailing) {
                                if isExcluded {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 20))
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, Theme.Color.danger)
                                        .shadow(color: Color.black.opacity(0.35), radius: 2, x: 0, y: 1)
                                        .padding(5)
                                }
                            }
                            .help(url.lastPathComponent)
                    }
                }
            }
            .coordinateSpace(name: gridCoordinateSpace)
            .contentShape(Rectangle())
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { gridWidth = proxy.size.width }
                        .onChange(of: proxy.size.width) { _, newWidth in
                            gridWidth = newWidth
                        }
                }
            )
            .overlay {
                FaceSetSecondaryClickOverlay { point in
                    guard let idx = FaceSetSelectionHelper.tileIndex(
                        at: point,
                        containerWidth: gridWidth,
                        count: displayIDs.count
                    ),
                    let (face, url) = sources[displayIDs[idx]] else { return }
                    inspect(face, url)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(gridCoordinateSpace))
                    .onChanged { value in
                        if !dragActive {
                            guard let startIdx = FaceSetSelectionHelper.tileIndex(
                                at: value.startLocation,
                                containerWidth: gridWidth,
                                count: displayIDs.count
                            ) else {
                                dragActive = true
                                shiftHandled = true
                                return
                            }
                            let startID = displayIDs[startIdx]
                            dragActive = true
                            if NSEvent.modifierFlags.contains(.shift), let anchorID = lastAnchorID {
                                FaceSetSelectionHelper.applyRange(
                                    from: anchorID,
                                    to: startID,
                                    in: displayIDs,
                                    excluded: &excluded,
                                    exclude: lastAnchorExcluded
                                )
                                shiftHandled = true
                                return
                            }
                            let mode: FaceSetSelectionHelper.DragMode = excluded.contains(startID) ? .include : .exclude
                            dragMode = mode
                            FaceSetSelectionHelper.applyDragStep(
                                to: startID,
                                mode: mode,
                                visited: &dragVisited,
                                excluded: &excluded
                            )
                            lastAnchorID = startID
                            lastAnchorExcluded = (mode == .exclude)
                        } else if !shiftHandled, let mode = dragMode {
                            guard let idx = FaceSetSelectionHelper.tileIndex(
                                at: value.location,
                                containerWidth: gridWidth,
                                count: displayIDs.count
                            ) else { return }
                            let id = displayIDs[idx]
                            FaceSetSelectionHelper.applyDragStep(
                                to: id,
                                mode: mode,
                                visited: &dragVisited,
                                excluded: &excluded
                            )
                        }
                    }
                    .onEnded { _ in
                        dragActive = false
                        shiftHandled = false
                        dragMode = nil
                        dragVisited.removeAll()
                    }
            )
        }
        .padding(Theme.Space.s16)
        .background(Theme.Color.sidebarBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.xl)
                .stroke(Theme.Color.separator, lineWidth: Theme.Stroke.hairline)
        )
    }
}

private struct FaceSetSecondaryClickOverlay: NSViewRepresentable {
    let onSecondaryClick: (CGPoint) -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.onSecondaryClick = onSecondaryClick
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.onSecondaryClick = onSecondaryClick
    }

    final class MonitorView: NSView {
        var onSecondaryClick: ((CGPoint) -> Void)?
        nonisolated(unsafe) private var monitor: Any?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                installMonitor()
            } else {
                removeMonitor()
            }
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }

        private func installMonitor() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window else {
                    return event
                }
                let local = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(local) else { return event }
                self.onSecondaryClick?(local)
                return nil
            }
        }

        private func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }
}

private struct FacePortrait: View {
    let face: ReviewFace
    let url: URL
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Theme.Radius.l)
                .fill(Theme.Color.cellBackground)
            if let image {
                Image(decorative: image, scale: 2)
                    .resizable()
                    .scaledToFill()
            } else if failed {
                VStack(spacing: Theme.Space.s4) {
                    Image(systemName: "person.crop.square")
                        .foregroundStyle(Theme.Color.textTertiary)
                    Text("Unavailable")
                        .font(Theme.Font.caption2)
                        .foregroundStyle(Theme.Color.textSecondary)
                }
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(width: 108, height: 108)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.l))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.l)
                .stroke(Theme.Color.separator, lineWidth: Theme.Stroke.hairline)
        )
        .task(id: face.id) {
            if let cached = await FaceCropLoader.shared.cachedCrop(face.box, at: url) {
                image = cached
                return
            }
            if let fast = await FaceCropLoader.fastCrop(face.box, at: url), !Task.isCancelled {
                image = fast
            }
            do {
                let hq = try await FaceCropLoader.shared.crop(face.box, at: url)
                guard !Task.isCancelled else { return }
                image = hq
            } catch is CancellationError {
                return
            } catch {
                if image == nil { failed = true }
            }
        }
    }
}

enum FaceCloseUpKeyNavigation {
    static func isArrowKey(_ keyCode: UInt16) -> Bool {
        keyCode == 123 || keyCode == 124
    }

    static func targetIndex(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        isEditingText: Bool,
        index: Int,
        count: Int
    ) -> Int? {
        guard !isEditingText, count > 1 else { return nil }
        let relevant = modifiers.intersection([.command, .control, .option, .shift])
        guard relevant.isEmpty else { return nil }
        switch keyCode {
        case 123:
            return index > 0 ? index - 1 : nil
        case 124:
            return index + 1 < count ? index + 1 : nil
        default:
            return nil
        }
    }
}

final class FaceZoomView: NSView {
    static let limits = 1.0...4.0
    var zoom: Binding<Double> = .constant(1)
    var index: Binding<Int>?
    var faceCount: Int = 0
    nonisolated(unsafe) private var keyMonitor: Any?

    override func scrollWheel(with event: NSEvent) {
        let step = event.hasPreciseScrollingDeltas ? 0.01 : 0.2
        let value = zoom.wrappedValue + event.scrollingDeltaY * step
        zoom.wrappedValue = min(Self.limits.upperBound, max(Self.limits.lowerBound, value))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installKeyMonitor()
        } else {
            removeKeyMonitor()
        }
    }

    deinit {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window else {
                return event
            }
            guard FaceCloseUpKeyNavigation.isArrowKey(event.keyCode) else {
                return event
            }
            let relevant = event.modifierFlags.intersection([.command, .control, .option, .shift])
            guard relevant.isEmpty, !Self.isEditingText(window.firstResponder) else {
                return event
            }
            guard let indexBinding = self.index else {
                return event
            }
            if let next = FaceCloseUpKeyNavigation.targetIndex(
                keyCode: event.keyCode,
                modifiers: event.modifierFlags,
                isEditingText: false,
                index: indexBinding.wrappedValue,
                count: self.faceCount
            ) {
                indexBinding.wrappedValue = next
            }
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private static func isEditingText(_ firstResponder: NSResponder?) -> Bool {
        if let textView = firstResponder as? NSTextView {
            return textView.isEditable
        }
        if let textField = firstResponder as? NSTextField {
            return textField.isEditable
        }
        return false
    }
}

private struct FaceZoomScroll: NSViewRepresentable {
    @Binding var zoom: Double
    @Binding var index: Int
    let faceCount: Int

    func makeNSView(context: Context) -> FaceZoomView { FaceZoomView() }

    func updateNSView(_ view: FaceZoomView, context: Context) {
        view.zoom = $zoom
        view.index = $index
        view.faceCount = faceCount
    }
}

struct FaceCloseUp: View {
    let url: URL
    let faces: [ReviewFace]
    @State var index: Int
    @ObservedObject var review: PeopleReview
    @ObservedObject private var preferences = UserPreferences.shared
    @Environment(\.dismiss) private var dismiss
    @State private var source: CGImage?
    @State private var error: String?
    @State private var zoom = 2.4

    var body: some View {
        let face = faces[index]

        PeopleSheetScaffold(showFooter: false) {
            HStack(spacing: Theme.Space.s8) {
                Button { index -= 1 } label: { Image(systemName: "chevron.left") }
                    .disabled(index == 0)
                    .help("Previous face (←)")
                Text("Face \(index + 1) of \(faces.count)")
                    .font(Theme.Font.headline)
                    .foregroundStyle(Theme.Color.textPrimary)
                    .monospacedDigit()
                Button { index += 1 } label: { Image(systemName: "chevron.right") }
                    .disabled(index + 1 == faces.count)
                    .help("Next face (→)")

                Spacer()

                Image(systemName: "minus.magnifyingglass")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
                Slider(value: $zoom, in: FaceZoomView.limits)
                    .controlSize(.small)
                    .frame(width: 125)
                    .accessibilityLabel("Face zoom")
                Image(systemName: "plus.magnifyingglass")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)

                PeopleSheetCloseButton(helpText: "Close Face Close-Up") {
                    dismiss()
                }
                .padding(.leading, Theme.Space.s6)
            }
        } content: {
            VStack(spacing: Theme.Space.s14) {
                // Keep FaceZoomScroll directly over the crop canvas outside any ScrollView so wheel events are never stolen.
                ZStack {
                    if let source, let crop = FacePipeline.closeUp(face.box, in: source, padding: 4 / zoom) {
                        Image(decorative: crop, scale: 1)
                            .resizable()
                            .scaledToFit()
                    } else if let error {
                        ContentUnavailableView(
                            "Preview Unavailable",
                            systemImage: "photo",
                            description: Text(error)
                        )
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 370)
                .background(Theme.Color.scrim)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.m))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.m)
                        .stroke(Theme.Color.separator, lineWidth: Theme.Stroke.hairline)
                )
                .overlay { FaceZoomScroll(zoom: $zoom, index: $index, faceCount: faces.count) }

                FaceNameEditor(
                    face: face,
                    number: index + 1,
                    review: review
                )
                .id(face.id)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.Space.s24)
            .padding(.vertical, Theme.Space.s16)
        } footer: {
            EmptyView()
        }
        .frame(minWidth: 540, idealWidth: 560, minHeight: 620)
        .tint(preferences.customAccent.color)
        .task(id: url) {
            source = nil
            error = nil
            do {
                source = try await FaceCropLoader.shared.orientedSource(for: url)
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

// The sheet must receive the operation and file together, even when two
// consecutive transfers use the same model.
struct FaceTransferRequest: Identifiable {
    let id = UUID()
    let pack: FaceExamples
    let importing: Bool
    var title: String { importing ? "Import Face Examples" : "Export Confirmed Faces" }
    var actionTitle: String { importing ? "Import" : "Save As…" }

    init(importing url: URL) throws {
        pack = try FaceExamples.read(url)
        importing = true
    }

    init(exporting pack: FaceExamples) {
        self.pack = pack
        importing = false
    }

    @MainActor func perform(in review: PeopleReview) throws -> String? {
        if importing {
            let count = try review.importExamples(pack)
            return "Added \(count) new \(count == 1 ? "example" : "examples"). Skipped \(pack.examples.count - count) already present."
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.faceExamples]
        panel.nameFieldStringValue = "DuckSort Face Examples.json.zst"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        try pack.write(to: url)
        return "Saved \(pack.examples.count) examples to \(url.path)"
    }
}

struct FaceExampleTransfer: View {
    let review: PeopleReview
    let request: FaceTransferRequest
    @ObservedObject private var preferences = UserPreferences.shared
    @Environment(\.dismiss) private var dismiss
    @State private var errorMessage: String?
    @State private var receipt: String?

    var body: some View {
        let pack = request.pack
        let counts = pack.counts
        let showsCommitFooter = receipt == nil

        PeopleSheetScaffold(showFooter: showsCommitFooter) {
            HStack(alignment: .center, spacing: Theme.Space.s12) {
                VStack(alignment: .leading, spacing: Theme.Space.s4) {
                    Text(request.title)
                        .font(Theme.Font.title)
                        .foregroundStyle(Theme.Color.textPrimary)
                    Text("\(pack.examples.count) examples · \(counts.count) distinct names")
                        .font(Theme.Font.body)
                        .foregroundStyle(Theme.Color.textSecondary)
                        .monospacedDigit()
                }
                Spacer()
                PeopleSheetCloseButton(
                    helpText: "Close",
                    handlesCancelShortcut: !showsCommitFooter
                ) {
                    dismiss()
                }
            }
        } content: {
            VStack(alignment: .leading, spacing: Theme.Space.s12) {
                VStack(alignment: .leading, spacing: Theme.Space.s6) {
                    Label("Unencrypted biometric data", systemImage: "lock.open.fill")
                        .font(Theme.Font.bodyBold)
                        .foregroundStyle(Theme.Color.textPrimary)
                    Text("Each entry contains a name, random face ID, and embedding inside a Zstandard-compressed JSON file (.json.zst) recording format and model version. No photos, crops, paths, keywords, groups, or weights are included.")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(request.importing
                         ? "Only import files you trust. Examples save locally for matching models and leave photo tags and confirmations unchanged."
                         : "Includes all confirmed faces in this library across filters, excluding imported examples and predictions. Share only with a trusted recipient using the same models.")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(Theme.Space.s12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.Color.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: Theme.Radius.m))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.m)
                        .stroke(Theme.Color.warning.opacity(0.32), lineWidth: Theme.Stroke.hairline)
                )

                HStack(spacing: Theme.Space.s8) {
                    Text("Model")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textSecondary)
                    Text(pack.model)
                        .font(Theme.Font.monoCaption)
                        .foregroundStyle(Theme.Color.textPrimary)
                        .textSelection(.enabled)
                    Spacer()
                }
                .padding(.horizontal, Theme.Space.s10)
                .padding(.vertical, Theme.Space.s8)
                .background(Theme.Color.cellBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.m))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.m)
                        .stroke(Theme.Color.separator, lineWidth: Theme.Stroke.hairline)
                )

                List(counts.keys.sorted(), id: \.self) { name in
                    HStack {
                        Label(name, systemImage: "person.crop.circle")
                            .font(Theme.Font.body)
                            .foregroundStyle(Theme.Color.textPrimary)
                        Spacer()
                        Text("\(counts[name] ?? 0)")
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.Color.textSecondary)
                            .monospacedDigit()
                    }
                    .listRowBackground(Color.clear)
                }
                .scrollContentBackground(.hidden)
                .background(Theme.Color.cellBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.m))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.m)
                        .stroke(Theme.Color.separator, lineWidth: Theme.Stroke.hairline)
                )

                if let errorMessage {
                    HStack(spacing: Theme.Space.s6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.Color.warning)
                        Text(errorMessage)
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.Color.textPrimary)
                    }
                }

                if let receipt {
                    HStack(spacing: Theme.Space.s6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Theme.Color.success)
                        Text(receipt)
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.Color.textPrimary)
                            .textSelection(.enabled)
                    }
                }
            }
            .padding(.horizontal, Theme.Space.s24)
            .padding(.vertical, Theme.Space.s16)
        } footer: {
            Button("Cancel") { dismiss() }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)

            Spacer()

            Button(request.actionTitle, action: transfer)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
        .frame(minWidth: 560, idealWidth: 600, minHeight: 500, idealHeight: 560)
        .tint(preferences.customAccent.color)
    }

    private func transfer() {
        errorMessage = nil
        do {
            receipt = try request.perform(in: review)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct PersonRenameRequest: Identifiable, Equatable {
    let oldName: String
    let initialNewName: String
    var id: String { "\(oldName)\0\(initialNewName)" }
}

struct RenamePersonSheet: View {
    let oldName: String
    @ObservedObject var review: PeopleReview
    @ObservedObject private var preferences = UserPreferences.shared
    @Environment(\.dismiss) private var dismiss

    @State private var newName: String
    @State private var hasEdited = false
    @State private var pickedSuggestion: String?
    @FocusState private var nameFieldFocused: Bool

    init(oldName: String, initialNewName: String, review: PeopleReview) {
        self.oldName = oldName
        self.review = review
        _newName = State(initialValue: initialNewName)
    }

    var body: some View {
        let trimmed = review.renameDestination(from: oldName, to: newName)
        let sourceCounts = review.confirmedFaceCount(for: oldName)
        let canSubmit = sourceCounts.faces > 0 && !trimmed.isEmpty && trimmed != oldName
        let isMerge = canSubmit && review.confirmed.values.contains(trimmed)
        let suggestions: [String] = (hasEdited && pickedSuggestion != newName)
            ? review.autocompleteNames(matching: newName).filter {
                $0 != oldName && $0 != trimmed
            }
            : []

        PeopleSheetScaffold(showFooter: true) {
            HStack(alignment: .center, spacing: Theme.Space.s12) {
                VStack(alignment: .leading, spacing: Theme.Space.s4) {
                    Text(isMerge ? "Merge People" : "Rename Person")
                        .font(Theme.Font.title)
                        .foregroundStyle(Theme.Color.textPrimary)
                    Text(
                        isMerge
                            ? "Combine “\(oldName)” into “\(trimmed)”"
                            : "Fix spelling or type an existing person to merge “\(oldName)”"
                    )
                    .font(Theme.Font.body)
                    .foregroundStyle(Theme.Color.textSecondary)
                }
                Spacer()
                PeopleSheetCloseButton(helpText: "Close", handlesCancelShortcut: false) {
                    dismiss()
                }
            }
        } content: {
            VStack(alignment: .leading, spacing: Theme.Space.s14) {
                VStack(alignment: .leading, spacing: Theme.Space.s6) {
                    Text("Name")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textSecondary)

                    TextField("Person name", text: Binding(
                        get: { newName },
                        set: {
                            newName = $0
                            hasEdited = true
                            pickedSuggestion = nil
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .focused($nameFieldFocused)
                    .onSubmit {
                        if canSubmit { commit() }
                    }

                    if !suggestions.isEmpty {
                        PeopleNameAutocompleteList(
                            suggestions: suggestions,
                            accent: preferences.customAccent.color,
                            actionSymbol: "checkmark"
                        ) { candidate in
                            newName = candidate
                            hasEdited = true
                            pickedSuggestion = candidate
                        }
                    }
                }

                HStack(alignment: .top, spacing: Theme.Space.s10) {
                    Image(systemName: isMerge ? "arrow.triangle.merge" : "person.crop.circle")
                        .font(Theme.Font.callout)
                        .foregroundStyle(preferences.customAccent.color)
                        .padding(.top, 1)

                    Text(impactSummary(sourceCounts: sourceCounts, mergeTarget: isMerge ? trimmed : nil))
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(Theme.Space.s12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.Color.cellBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.m))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.m)
                        .stroke(Theme.Color.separator, lineWidth: Theme.Stroke.hairline)
                )

                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.Space.s24)
            .padding(.vertical, Theme.Space.s16)
        } footer: {
            Button("Cancel") { dismiss() }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)

            Spacer()

            Button(isMerge ? "Merge" : "Rename", action: commit)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
        }
        .frame(minWidth: 460, idealWidth: 500, minHeight: 300, idealHeight: 460)
        .tint(preferences.customAccent.color)
        .onAppear {
            nameFieldFocused = true
        }
    }

    private func impactSummary(
        sourceCounts: (faces: Int, photos: Int),
        mergeTarget: String?
    ) -> String {
        guard sourceCounts.faces > 0 else {
            return "“\(oldName)” has no confirmed faces in People."
        }
        let facesText = "\(sourceCounts.faces) confirmed \(sourceCounts.faces == 1 ? "face" : "faces")"
        let photosText = "\(sourceCounts.photos) \(sourceCounts.photos == 1 ? "photo" : "photos")"
        if let mergeTarget {
            let combined = review.confirmedFaceCount(for: oldName, including: mergeTarget)
            let totalPhotos = "\(combined.photos) \(combined.photos == 1 ? "photo" : "photos")"
            return "Move \(facesText) to “\(mergeTarget)”. The merged person will have \(combined.faces) confirmed faces across \(totalPhotos) in this library. Photo tags stay unchanged."
        }
        return "Updates \(facesText) across \(photosText) in this library. Photo tags and XMP sidecars stay unchanged."
    }

    private func commit() {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != oldName else { return }
        review.renamePerson(from: oldName, to: trimmed)
        dismiss()
    }
}

private struct PeopleSheetCloseButton: View {
    let helpText: String
    var disabled: Bool = false
    var handlesCancelShortcut: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(Theme.Color.overlaySoft)
                    .frame(width: 28, height: 28)
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.Color.textSecondary)
            }
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(helpText)
        .accessibilityLabel(helpText)
        .ifTrue(handlesCancelShortcut) { view in
            view.keyboardShortcut(.cancelAction)
        }
    }
}

private struct PeopleSheetScaffold<Header: View, Content: View, Footer: View>: View {
    var showFooter: Bool = true
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        VStack(spacing: 0) {
            header()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Space.s24)
                .padding(.top, Theme.Space.s20)
                .padding(.bottom, Theme.Space.s14)

            Divider()
                .background(Theme.Color.separator)

            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if showFooter {
                Divider()
                    .background(Theme.Color.separator)

                HStack(spacing: Theme.Space.s10) {
                    footer()
                }
                .padding(.horizontal, Theme.Space.s24)
                .padding(.vertical, Theme.Space.s14)
                .background(Theme.Color.footerBackground)
            }
        }
        .background(Theme.Color.background)
    }
}

// MARK: - Person Faces Review Window (Large Face-Crop Grid)

struct PersonFacesReviewWindowRoot: View {
    @ObservedObject var library: PhotoLibraryViewModel
    let person: String

    var body: some View {
        PersonFacesReviewView(
            library: library,
            review: library.peopleReview,
            person: person
        )
    }
}

struct PersonFacesReviewView: View {
    @ObservedObject var library: PhotoLibraryViewModel
    @ObservedObject var review: PeopleReview
    let person: String

    @State private var markedForRemoval = Set<UUID>()
    @State private var gridWidth: CGFloat = 0
    @State private var lastAnchorID: UUID?
    @State private var lastAnchorMarked = true
    @State private var dragActive = false
    @State private var shiftHandled = false
    @State private var dragMode: FaceSetSelectionHelper.DragMode?
    @State private var dragVisited = Set<UUID>()
    @State private var undoStack: [PeopleReview.UnassignRecord] = []
    @State private var zoomedFaceContext: ZoomedPersonFace?
    @Environment(\.dismiss) private var dismiss

    private struct ZoomedPersonFace: Identifiable {
        let id: UUID
        let url: URL
        let faces: [ReviewFace]
        let index: Int
    }

    private var gridCoordinateSpace: String {
        "personReviewGrid-\(person)"
    }

    var body: some View {
        let entries = review.confirmedFaces(for: person, in: library.photoSets)
        let displayEntries = entries.filter { $0.photo.preferredPreviewURL != nil }
        let displayIDs = displayEntries.map { $0.face.id }
        let validIDs = Set(displayIDs)
        let activeMarked = markedForRemoval.intersection(validIDs)

        PeopleSheetScaffold(showFooter: false) {
            HStack(alignment: .center, spacing: Theme.Space.s12) {
                VStack(alignment: .leading, spacing: Theme.Space.s4) {
                    Text("Review Faces")
                        .font(Theme.Font.title)
                        .foregroundStyle(Theme.Color.textPrimary)
                    Text("Click or drag to mark misassigned faces. Shift-click for a range. Right-click a face to inspect larger.")
                        .font(Theme.Font.body)
                        .foregroundStyle(Theme.Color.textSecondary)
                }

                Spacer()

                Button("Undo Last") {
                    performUndo()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(undoStack.isEmpty)
                .help("Undo last removal (⌘Z)")

                PeopleSheetCloseButton(
                    helpText: "Close Review Faces",
                    disabled: false,
                    handlesCancelShortcut: true
                ) {
                    dismiss()
                }
            }
        } content: {
            if displayEntries.isEmpty {
                ContentUnavailableView(
                    "No confirmed faces for \(person)",
                    systemImage: "person.crop.circle",
                    description: Text("All faces have been removed from \(person)’s embeddings.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Space.s12) {
                        HStack(spacing: Theme.Space.s10) {
                            Text(person)
                                .font(Theme.Font.headline)
                                .foregroundStyle(Theme.Color.textPrimary)
                                .lineLimit(1)

                            Text("\(displayEntries.count) \(displayEntries.count == 1 ? "face" : "faces")")
                                .font(Theme.Font.caption2)
                                .foregroundStyle(Theme.Color.textSecondary)
                                .monospacedDigit()
                                .padding(.horizontal, Theme.Space.s8)
                                .padding(.vertical, 3)
                                .background(Theme.Color.overlaySoft, in: Capsule())

                            if !activeMarked.isEmpty {
                                Text("\(activeMarked.count) marked")
                                    .font(Theme.Font.caption2)
                                    .foregroundStyle(Theme.Color.danger)
                                    .monospacedDigit()
                                    .padding(.horizontal, Theme.Space.s8)
                                    .padding(.vertical, 3)
                                    .background(Theme.Color.danger.opacity(0.14), in: Capsule())

                                Button("Clear") {
                                    markedForRemoval.removeAll()
                                }
                                .controlSize(.small)
                            }

                            Spacer()

                            Button("Remove & Ignore") {
                                removeFaces(activeMarked, ignoring: true)
                            }
                            .disabled(activeMarked.isEmpty)
                            .help("Remove the marked faces from \(person)’s embeddings and ignore them")

                            Button("Remove from \(person)") {
                                removeFaces(activeMarked, ignoring: false)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.Color.danger)
                            .disabled(activeMarked.isEmpty)
                            .help("Remove the marked faces from \(person)’s embeddings")
                        }

                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: FaceSetSelectionHelper.tileSize), spacing: FaceSetSelectionHelper.spacing)],
                            spacing: FaceSetSelectionHelper.spacing
                        ) {
                            ForEach(displayEntries, id: \.face.id) { entry in
                                if let url = entry.photo.preferredPreviewURL {
                                    let isMarked = activeMarked.contains(entry.face.id)
                                    FacePortrait(face: entry.face, url: url)
                                        .opacity(isMarked ? 0.35 : 1)
                                        .overlay(alignment: .topTrailing) {
                                            if isMarked {
                                                Image(systemName: "xmark.circle.fill")
                                                    .font(.system(size: 20))
                                                    .symbolRenderingMode(.palette)
                                                    .foregroundStyle(.white, Theme.Color.danger)
                                                    .shadow(color: Color.black.opacity(0.35), radius: 2, x: 0, y: 1)
                                                    .padding(5)
                                            }
                                        }
                                        .help(url.lastPathComponent)
                                }
                            }
                        }
                        .coordinateSpace(name: gridCoordinateSpace)
                        .contentShape(Rectangle())
                        .background(
                            GeometryReader { proxy in
                                Color.clear
                                    .onAppear { gridWidth = proxy.size.width }
                                    .onChange(of: proxy.size.width) { _, newWidth in
                                        gridWidth = newWidth
                                    }
                            }
                        )
                        .overlay {
                            FaceSetSecondaryClickOverlay { point in
                                guard let idx = FaceSetSelectionHelper.tileIndex(
                                    at: point,
                                    containerWidth: gridWidth,
                                    count: displayEntries.count
                                ) else { return }
                                openCloseUp(for: displayEntries[idx])
                            }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .named(gridCoordinateSpace))
                                .onChanged { value in
                                    if !dragActive {
                                        guard let startIdx = FaceSetSelectionHelper.tileIndex(
                                            at: value.startLocation,
                                            containerWidth: gridWidth,
                                            count: displayIDs.count
                                        ) else {
                                            dragActive = true
                                            shiftHandled = true
                                            return
                                        }
                                        let startID = displayIDs[startIdx]
                                        dragActive = true
                                        if NSEvent.modifierFlags.contains(.shift), let anchorID = lastAnchorID {
                                            FaceSetSelectionHelper.applyRange(
                                                from: anchorID,
                                                to: startID,
                                                in: displayIDs,
                                                excluded: &markedForRemoval,
                                                exclude: lastAnchorMarked
                                            )
                                            shiftHandled = true
                                            return
                                        }
                                        let mode: FaceSetSelectionHelper.DragMode = markedForRemoval.contains(startID) ? .include : .exclude
                                        dragMode = mode
                                        FaceSetSelectionHelper.applyDragStep(
                                            to: startID,
                                            mode: mode,
                                            visited: &dragVisited,
                                            excluded: &markedForRemoval
                                        )
                                        lastAnchorID = startID
                                        lastAnchorMarked = (mode == .exclude)
                                    } else if !shiftHandled, let mode = dragMode {
                                        guard let idx = FaceSetSelectionHelper.tileIndex(
                                            at: value.location,
                                            containerWidth: gridWidth,
                                            count: displayIDs.count
                                        ) else { return }
                                        let id = displayIDs[idx]
                                        FaceSetSelectionHelper.applyDragStep(
                                            to: id,
                                            mode: mode,
                                            visited: &dragVisited,
                                            excluded: &markedForRemoval
                                        )
                                    }
                                }
                                .onEnded { _ in
                                    dragActive = false
                                    shiftHandled = false
                                    dragMode = nil
                                    dragVisited.removeAll()
                                }
                        )
                    }
                    .padding(Theme.Space.s16)
                    .background(Theme.Color.sidebarBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.xl)
                            .stroke(Theme.Color.separator, lineWidth: Theme.Stroke.hairline)
                    )
                    .padding(Theme.Space.s24)
                }
            }
        } footer: {
            EmptyView()
        }
        .background(
            SimilarFacesUndoKeyMonitor(isEnabled: !undoStack.isEmpty) {
                performUndo()
            }
        )
        .sheet(item: $zoomedFaceContext) { ctx in
            FaceCloseUp(
                url: ctx.url,
                faces: ctx.faces,
                index: ctx.index,
                review: review
            )
        }
    }

    private func removeFaces(_ ids: Set<UUID>, ignoring: Bool) {
        guard !ids.isEmpty else { return }
        if let record = review.unassignFaces(ids, from: person, ignoring: ignoring) {
            undoStack.append(record)
            markedForRemoval.subtract(ids)
        }
    }

    private func performUndo() {
        guard let last = undoStack.popLast() else { return }
        review.undoUnassign(last)
    }

    private func openCloseUp(for entry: (photo: PhotoSet, face: ReviewFace)) {
        guard let url = entry.photo.preferredPreviewURL else { return }
        let allFaces = review.faces[entry.photo.id] ?? [entry.face]
        let idx = allFaces.firstIndex(where: { $0.id == entry.face.id }) ?? 0
        zoomedFaceContext = ZoomedPersonFace(
            id: entry.face.id,
            url: url,
            faces: allFaces,
            index: idx
        )
    }
}



