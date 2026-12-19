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

        PeopleSheetScaffold {
            HStack(alignment: .firstTextBaseline) {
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
            Button(result == nil && !filteredPhotos.isEmpty ? "Cancel" : "Done") {
                dismiss()
            }
            .buttonStyle(.bordered)
            .keyboardShortcut(.cancelAction)
            .disabled(saving)

            Spacer()

            if result == nil && !filteredPhotos.isEmpty {
                Button(saving ? "Applying…" : "Apply to \(selected.count) \(selected.count == 1 ? "Photo" : "Photos")") {
                    saving = true
                    Task {
                        result = await library.applyConfirmedTags(plan, selected: selected)
                        saving = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(saving || selected.isEmpty)
            }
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
        PeopleSheetScaffold {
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
                                    FaceSetRow(set: set, sources: sources) { ids, name in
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
            Button("Done") { dismiss() }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
            Spacer()
        }
        .frame(minWidth: 740, idealWidth: 840, minHeight: 520, idealHeight: 620)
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
    let save: (Set<UUID>, String) -> Void
    let separate: () -> Void
    @State private var excluded = Set<UUID>()
    @State private var editedName: String?

    var body: some View {
        let selected = Set(set.ids).subtracting(excluded)
        let name = editedName ?? set.suggestedName ?? ""
        let unnamed = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let canSave = selected.count >= 2 && !(set.person != nil && unnamed && excluded.isEmpty)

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

                TextField("Name", text: Binding(get: { name }, set: { editedName = $0 }))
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

final class FaceZoomView: NSView {
    static let limits = 1.0...4.0
    var zoom: Binding<Double> = .constant(1)

    override func scrollWheel(with event: NSEvent) {
        let step = event.hasPreciseScrollingDeltas ? 0.01 : 0.2
        let value = zoom.wrappedValue + event.scrollingDeltaY * step
        zoom.wrappedValue = min(Self.limits.upperBound, max(Self.limits.lowerBound, value))
    }
}

private struct FaceZoomScroll: NSViewRepresentable {
    @Binding var zoom: Double

    func makeNSView(context: Context) -> FaceZoomView { FaceZoomView() }

    func updateNSView(_ view: FaceZoomView, context: Context) {
        view.zoom = $zoom
    }
}

struct FaceCloseUp: View {
    let url: URL
    let faces: [ReviewFace]
    @State var index: Int
    @ObservedObject var review: PeopleReview
    @ObservedObject var tags: TagStore
    let existing: [String]
    @ObservedObject private var preferences = UserPreferences.shared
    @Environment(\.dismiss) private var dismiss
    @State private var source: CGImage?
    @State private var error: String?
    @State private var zoom = 2.4

    var body: some View {
        let face = faces[index]

        PeopleSheetScaffold {
            HStack(spacing: Theme.Space.s8) {
                Button { index -= 1 } label: { Image(systemName: "chevron.left") }
                    .disabled(index == 0)
                    .help("Previous face")
                Text("Face \(index + 1) of \(faces.count)")
                    .font(Theme.Font.headline)
                    .foregroundStyle(Theme.Color.textPrimary)
                    .monospacedDigit()
                Button { index += 1 } label: { Image(systemName: "chevron.right") }
                    .disabled(index + 1 == faces.count)
                    .help("Next face")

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
                .overlay { FaceZoomScroll(zoom: $zoom) }

                FaceNameEditor(
                    face: face,
                    number: index + 1,
                    review: review,
                    tags: tags,
                    existing: existing
                )
                .id(face.id)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.Space.s24)
            .padding(.vertical, Theme.Space.s16)
        } footer: {
            Button("Done") { dismiss() }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
            Spacer()
        }
        .frame(minWidth: 540, idealWidth: 560, minHeight: 735)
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

struct FaceExampleTransfer: View {
    let review: PeopleReview
    let pack: FaceExamples
    let importing: Bool
    @ObservedObject private var preferences = UserPreferences.shared
    @Environment(\.dismiss) private var dismiss
    @State private var errorMessage: String?
    @State private var receipt: String?

    var body: some View {
        let counts = pack.counts

        PeopleSheetScaffold {
            VStack(alignment: .leading, spacing: Theme.Space.s4) {
                Text(importing ? "Import Face Examples" : "Export Confirmed Faces")
                    .font(Theme.Font.title)
                    .foregroundStyle(Theme.Color.textPrimary)
                Text("\(pack.examples.count) examples · \(counts.count) distinct names")
                    .font(Theme.Font.body)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .monospacedDigit()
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
                    Text(importing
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
            Button(receipt == nil ? "Cancel" : "Done") { dismiss() }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)

            Spacer()

            if receipt == nil {
                Button(importing ? "Import" : "Save As…", action: transfer)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(minWidth: 560, idealWidth: 600, minHeight: 500, idealHeight: 560)
        .tint(preferences.customAccent.color)
    }

    private func transfer() {
        errorMessage = nil
        do {
            if importing {
                let count = try review.importExamples(pack)
                receipt = "Added \(count) new examples. Skipped \(pack.examples.count - count) already present."
            } else {
                let panel = NSSavePanel()
                panel.allowedContentTypes = [.faceExamples]
                panel.nameFieldStringValue = "DuckSort Face Examples.json.zst"
                guard panel.runModal() == .OK, let url = panel.url else { return }
                try pack.write(to: url)
                receipt = "Saved \(pack.examples.count) examples to \(url.path)"
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct PeopleSheetScaffold<Header: View, Content: View, Footer: View>: View {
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

            Divider()
                .background(Theme.Color.separator)

            HStack(spacing: Theme.Space.s10) {
                footer()
            }
            .padding(.horizontal, Theme.Space.s24)
            .padding(.vertical, Theme.Space.s14)
            .background(Theme.Color.footerBackground)
        }
        .background(Theme.Color.background)
    }
}
