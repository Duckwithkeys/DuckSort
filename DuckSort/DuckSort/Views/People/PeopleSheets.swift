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

struct SimilarFaces: View {
    @ObservedObject var review: PeopleReview
    let photos: [PhotoSet]
    @ObservedObject private var preferences = UserPreferences.shared
    @Environment(\.dismiss) private var dismiss
    @State private var sets: [PeopleReview.FaceSet]?
    @State private var sources: [UUID: (ReviewFace, URL)] = [:]
    @State private var refresh = UUID()

    var body: some View {
        PeopleSheetScaffold(showFooter: false) {
            HStack(alignment: .center, spacing: Theme.Space.s12) {
                VStack(alignment: .leading, spacing: Theme.Space.s4) {
                    Text("Similar Faces")
                        .font(Theme.Font.title)
                        .foregroundStyle(Theme.Color.textPrimary)
                    Text("Suggested names come from confirmed faces. Click mismatches to exclude them. Photo keywords stay unchanged.")
                        .font(Theme.Font.body)
                        .foregroundStyle(Theme.Color.textSecondary)
                }
                Spacer()
                Button("Refresh") { refresh = UUID() }
                    .help("Include newly detected faces and regroup the review sets")
                Button("Undo Last Set") {
                    review.undoLink()
                    refresh = UUID()
                }
                .disabled(!review.canUndoLink)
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
                        ScrollView {
                            LazyVStack(spacing: Theme.Space.s16) {
                                ForEach(sets) { set in
                                    FaceSetRow(set: set, sources: sources, review: review) { ids, name in
                                        if review.linkFaces(ids, name: name, person: set.person) != nil {
                                            refresh = UUID()
                                        }
                                    } separate: {
                                        review.separateFaces(Set(set.ids), person: set.person)
                                        refresh = UUID()
                                    }
                                    .id(set.ids)
                                }
                            }
                            .padding(.horizontal, Theme.Space.s24)
                            .padding(.vertical, Theme.Space.s16)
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
            minWidth: 740,
            idealWidth: 840,
            maxWidth: .infinity,
            minHeight: 520,
            idealHeight: 620,
            maxHeight: .infinity
        )
        .background(ResizableSheetWindowAccessor(minSize: NSSize(width: 740, height: 520)))
        .tint(preferences.customAccent.color)
        .task(id: refresh) {
            var lookup: [UUID: (ReviewFace, URL)] = [:]
            for photo in photos {
                guard let url = photo.preferredPreviewURL else { continue }
                for face in review.faces[photo.id] ?? [] { lookup[face.id] = (face, url) }
            }
            let results = await review.faceSets(in: photos.map(\.id))
            guard !Task.isCancelled else { return }
            sources = lookup
            sets = results
        }
    }
}

private struct FaceSetRow: View {
    let set: PeopleReview.FaceSet
    let sources: [UUID: (ReviewFace, URL)]
    @ObservedObject var review: PeopleReview
    let save: (Set<UUID>, String) -> Void
    let separate: () -> Void
    @ObservedObject private var preferences = UserPreferences.shared
    @State private var excluded = Set<UUID>()
    @State private var editedName: String?
    @State private var pickedSuggestion: String?

    var body: some View {
        let selected = Set(set.ids).subtracting(excluded)
        let name = editedName ?? set.suggestedName ?? ""
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let unnamed = trimmed.isEmpty
        let canSave = selected.count >= 2 && !(set.person != nil && unnamed && excluded.isEmpty)
        let suggestions: [String] = (editedName != nil && pickedSuggestion != name)
            ? review.autocompleteNames(matching: name).filter {
                $0.localizedCaseInsensitiveCompare(trimmed) != .orderedSame
            }
            : []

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

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: Theme.Space.s10)], spacing: Theme.Space.s10) {
                ForEach(set.ids, id: \.self) { id in
                    if let (face, url) = sources[id] {
                        let isExcluded = excluded.contains(id)
                        Button {
                            if !excluded.insert(id).inserted { excluded.remove(id) }
                        } label: {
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
                        }
                        .buttonStyle(.plain)
                        .help(url.lastPathComponent)
                    }
                }
            }
        }
        .padding(Theme.Space.s16)
        .background(Theme.Color.sidebarBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.xl)
                .stroke(Theme.Color.separator, lineWidth: Theme.Stroke.hairline)
        )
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
            do { image = try await FaceCropLoader.shared.crop(face.box, at: url) }
            catch is CancellationError { return }
            catch { failed = true }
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

private struct ResizableSheetWindowAccessor: NSViewRepresentable {
    let minSize: NSSize

    func makeNSView(context: Context) -> NSView {
        let view = WindowObservingView()
        view.minSize = minSize
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let view = nsView as? WindowObservingView {
            view.minSize = minSize
            view.configureWindow()
        }
    }

    private final class WindowObservingView: NSView {
        var minSize: NSSize = NSSize(width: 740, height: 520)
        private nonisolated(unsafe) var observers: [NSObjectProtocol] = []

        deinit {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeObservers()
            attachIfSheet()
            DispatchQueue.main.async { [weak self] in
                self?.attachIfSheet()
            }
        }

        private func isSheetWindow(_ window: NSWindow) -> Bool {
            window.isSheet || window.sheetParent != nil
        }

        private func attachIfSheet() {
            guard let window, isSheetWindow(window) else { return }
            configureWindow()
            guard observers.isEmpty else { return }
            let center = NotificationCenter.default
            observers = [
                center.addObserver(forName: NSWindow.willStartLiveResizeNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.configureWindow()
                    }
                },
                center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.configureWindow()
                    }
                },
                center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.enforceMinimumSize()
                    }
                }
            ]
        }

        private func removeObservers() {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers.removeAll()
        }

        func configureWindow() {
            guard let window, isSheetWindow(window) else { return }
            if !window.styleMask.contains(.resizable) {
                window.styleMask.insert(.resizable)
            }
            window.contentMinSize = minSize
            window.minSize = minSize
            window.maxSize = NSSize(
                width: CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )
            window.contentMaxSize = NSSize(
                width: CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )
        }

        private func enforceMinimumSize() {
            guard let window, isSheetWindow(window) else { return }
            configureWindow()
            var frame = window.frame
            var needsAdjust = false
            if frame.size.width < minSize.width {
                frame.size.width = minSize.width
                needsAdjust = true
            }
            if frame.size.height < minSize.height {
                frame.size.height = minSize.height
                needsAdjust = true
            }
            if needsAdjust {
                window.setFrame(frame, display: true)
            }
        }
    }
}
