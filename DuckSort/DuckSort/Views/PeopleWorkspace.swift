import SwiftUI
import UniformTypeIdentifiers

struct PhotoPeopleActions: View {
    @EnvironmentObject var library: PhotoLibraryViewModel
    let photoID: UUID

    var body: some View {
        Button("Review Faces in People") {
            FloatingWindowManager.shared.showPeople(viewModel: library, photoID: photoID)
        }
        Button("Apply People Tags") { library.applyPeople(to: photoID) }
            .disabled(library.proposedPeople(for: photoID).isEmpty)
    }
}

struct PeopleSuggestionsSection: View {
    @ObservedObject var library: PhotoLibraryViewModel
    @ObservedObject var review: PeopleReview
    @AppStorage("people.modelDirectory") private var directory = ""
    @AppStorage("people.paused") private var paused = false

    var body: some View {
        if !directory.isEmpty, let photo = library.currentFocusedPhotoSet {
            let names = library.proposedPeople(for: photo.id).sorted()
            VStack(alignment: .leading, spacing: Theme.Space.s8) {
                Text("SUGGESTED PEOPLE")
                    .font(Theme.Font.caption.bold())
                    .foregroundStyle(Theme.Color.textTertiary)
                if names.isEmpty {
                    Text(review.emptySuggestionMessage(for: photo.id, paused: paused))
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(names, id: \.self) { name in
                    Label(name, systemImage: "person.crop.circle")
                        .font(Theme.Font.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if !names.isEmpty {
                        Button("Apply People Tags") {
                            library.applyPeople(to: photo.id, advance: library.speedCullingEnabled)
                        }.help("Add these names to this photo only (P)")
                    }
                    Button("Review Faces") {
                        FloatingWindowManager.shared.showPeople(viewModel: library, photoID: photo.id)
                    }.help("Review this photo in People (⇧P)")
                }.controlSize(.small)
            }
            Divider()
        }
    }
}

struct PeopleWorkspace: View {
    @ObservedObject var library: PhotoLibraryViewModel
    @ObservedObject var review: PeopleReview
    @ObservedObject var tags: TagStore
    @State private var zoomedFace: ReviewFace?
    @State private var showingSets = false
    @AppStorage("people.modelDirectory") private var directory = ""
    @AppStorage("people.paused") private var paused = false

    var body: some View {
        let groups = review.people(in: library.photoSets, tags: tags)
        let filter = review.person.map { groups[$0] ?? [] }
        let photos = library.photoSets.filter { filter?.contains($0.id) ?? true }
        VStack(spacing: 0) {
            header
            if let message = review.message {
                Text(message).foregroundStyle(.secondary).padding(.horizontal).padding(.bottom, 8)
            }
            Divider()
            HSplitView {
                VStack(spacing: 0) {
                    Button("Review Similar Faces…") { showingSets = true }
                        .disabled(review.faces.isEmpty)
                        .padding(.top, 12)
                        .sheet(isPresented: $showingSets) {
                            SimilarFaces(review: review, photos: library.photoSets)
                        }
                    FaceExampleMenu(review: review).padding(.horizontal, 12).padding(.top, 6)
                    PeopleGroupPicker(review: review)
                    Divider()
                    peopleList(groups)
                }.frame(minWidth: 185, idealWidth: 215, maxWidth: 280)
                photoList(photos).frame(minWidth: 220, idealWidth: 280, maxWidth: 380)
                inspector.frame(minWidth: 410, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 860, minHeight: 580)
        .onChange(of: review.person) {
            if !photos.contains(where: { $0.id == review.focused }) { review.focused = photos.first?.id }
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            Image(systemName: "person.2.fill").font(.title2).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("People").font(.title2.bold())
                    if let status = review.scanStatus(total: library.photoSets.count) {
                        Text(status).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Text("\(review.faces.count) of \(library.photoSets.count) photos checked · \(review.confirmed.count) faces confirmed")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer()
            if directory.isEmpty {
                Text("Choose a model folder in Settings → Mode Switching.").foregroundStyle(.secondary)
            } else {
                if review.running { ProgressView().controlSize(.small) }
                Button(paused ? "Resume" : "Pause") { paused.toggle() }
                    .disabled(!paused && !review.running)
            }
            Button("Model Settings…") {
                FloatingWindowManager.shared.showSettings(viewModel: library, initialTab: .autoTagging)
            }
            Button("Back to DuckSort") { NSApp.keyWindow?.performClose(nil) }
        }.padding()
    }


    private func peopleList(_ groups: [String: Set<UUID>]) -> some View {
        List {
            Button {
                review.person = nil
            } label: {
                Label("All Photos", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .listRowBackground(review.person == nil ? Color.accentColor.opacity(0.18) : Color.clear)
            Section("People") {
                ForEach(groups.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }, id: \.self) { name in
                    Button {
                        review.person = name
                    } label: {
                        HStack {
                            Label(name, systemImage: "person.crop.circle")
                            Spacer()
                            Text("\(groups[name]?.count ?? 0)").foregroundStyle(.secondary).monospacedDigit()
                        }.padding(.vertical, 4).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .listRowBackground(review.person == name ? Color.accentColor.opacity(0.18) : Color.clear)
                }
                if groups.isEmpty {
                    Text("Confirm a face to start your list.").foregroundStyle(.secondary)
                }
            }
        }.listStyle(.sidebar)
    }

    private func photoList(_ photos: [PhotoSet]) -> some View {
        ScrollViewReader { proxy in
            List(selection: $review.focused) {
                Section("\(review.person ?? "Photos") · \(photos.count)") {
                    ForEach(photos) { photo in
                        HStack(spacing: 10) {
                            ThumbnailView(url: photo.preferredPreviewURL, size: CGSize(width: 180, height: 150),
                                          cornerRadius: 5, contentMode: .fit)
                                .frame(width: 76, height: 58)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(photo.baseName).font(.headline).lineLimit(1).truncationMode(.middle)
                                if let faces = review.faces[photo.id] {
                                    Text("\(faces.count) face\(faces.count == 1 ? "" : "s")").foregroundStyle(.secondary)
                                } else {
                                    Text(review.failures[photo.id] == nil ? "Waiting" : "Scan failed").foregroundStyle(.secondary)
                                }
                            }
                        }.padding(.vertical, 3).tag(photo.id).id(photo.id)
                    }
                }
            }.listStyle(.inset)
            .onChange(of: review.focused, initial: true) {
                if let id = review.focused { proxy.scrollTo(id) }
            }
        }
    }

    @ViewBuilder private var inspector: some View {
        if let photo = library.photoSets.first(where: { $0.id == review.focused }) {
            let faces = review.faces[photo.id] ?? []
            let existing = tags.assignedTags(for: photo.id).map(\.name).sorted()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(photo.baseName).font(.headline)
                    ThumbnailView(url: photo.preferredPreviewURL, size: CGSize(width: 1200, height: 1200),
                                  cornerRadius: 6, contentMode: .fit)
                        .overlay { boxes(faces) }
                        .aspectRatio(faces.first?.aspect ?? 1.5, contentMode: .fit)
                        .frame(maxHeight: 420)
                    if !existing.isEmpty {
                        Text("Existing keywords · " + existing.joined(separator: ", ")).foregroundStyle(.secondary)
                    }
                    if let failure = review.failures[photo.id] { Text(failure).foregroundStyle(.orange) }
                    else if review.faces[photo.id]?.isEmpty == true {
                        Text(review.noFacesMessage(for: photo.id, paused: paused))
                    }
                    ForEach(Array(faces.enumerated()), id: \.element.id) { index, face in
                        Divider()
                        FaceNameEditor(face: face, number: index + 1, review: review,
                                       existing: existing.filter { $0.lowercased() != "team" }) {
                            zoomedFace = face
                        }
                    }
                }.padding()
                .sheet(item: $zoomedFace) { face in
                    if let url = photo.preferredPreviewURL, let index = faces.firstIndex(where: { $0.id == face.id }) {
                        FaceCloseUp(url: url, faces: faces, index: index, review: review,
                                    existing: existing.filter { $0.lowercased() != "team" })
                    }
                }
            }
        } else {
            ContentUnavailableView("Inspect a photo", systemImage: "person.crop.rectangle",
                                   description: Text("Choose a photo from the list to review faces."))
        }
    }

    private func boxes(_ faces: [ReviewFace]) -> some View {
        GeometryReader { geometry in
            ForEach(Array(faces.enumerated()), id: \.element.id) { index, face in
                let rect = face.box.applying(.init(scaleX: geometry.size.width, y: geometry.size.height))
                let color = review.confirmed[face.id] == nil ? Color.yellow : Color.green
                Rectangle().stroke(color, lineWidth: 2)
                    .frame(width: rect.width, height: rect.height)
                    .overlay(alignment: .topLeading) {
                        Text("\(index + 1)").font(.caption.bold()).foregroundStyle(.black).padding(2).background(color)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { zoomedFace = face }
                    .help("Zoom in on face \(index + 1)")
                    .position(x: rect.midX, y: rect.midY)
            }
        }
    }


}

private struct PeopleGroupPicker: View {
    @ObservedObject var review: PeopleReview
    @State private var showingGroups = false
    @State private var newGroup = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recognition").font(.headline)
            Picker("Recognition", selection: Binding(
                get: { review.scope },
                set: { review.setContext($0, active: review.activeGroups) }
            )) {
                ForEach(PeopleScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden()
            Button("Choose Groups…") { showingGroups = true }
                .popover(isPresented: $showingGroups, arrowEdge: .trailing) { groupEditor }
            if review.scope != .global {
                Text(review.activeGroups.isEmpty ? "No groups selected" : review.activeGroups.sorted().joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
    }

    private var groupEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recognition groups").font(.headline)
            Text("Select one or more groups for Group Only or Prefer Groups. Global searches everyone.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("New group name", text: $newGroup)
                Button("Create") {
                    review.addGroup(newGroup)
                    newGroup = ""
                }.disabled(newGroup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if !review.groups.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(review.groups.keys.sorted(), id: \.self) { group in
                            HStack {
                                Toggle(group, isOn: Binding(get: { review.activeGroups.contains(group) }, set: { enabled in
                                    var active = review.activeGroups
                                    if enabled { active.insert(group) } else { active.remove(group) }
                                    review.setContext(review.scope, active: active)
                                }))
                                Spacer()
                                Text("\(review.groups[group]?.count ?? 0) faces").foregroundStyle(.secondary)
                                Menu("Add") {
                                    Button("All confirmed faces in this library (\(review.confirmed.count))") {
                                        review.setMembers(Set(review.confirmed.keys), in: group, included: true)
                                    }.disabled(review.confirmed.isEmpty)
                                    if let person = review.person {
                                        let ids = Set(review.confirmed.filter { $0.value == person }.keys)
                                        Button("Confirmed faces of \(person) (\(ids.count))") {
                                            review.setMembers(ids, in: group, included: true)
                                        }.disabled(ids.isEmpty)
                                    }
                                }.fixedSize()
                            }
                        }
                    }
                }.frame(maxHeight: 220)
            }
            Text("Use Groups beside a confirmed face to edit its membership. Groups never add photo keywords.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding().frame(width: 370)
    }
}

// Serialize source decodes and keep only the small crop alive in the grid.
actor FaceCropLoader {
    static let shared = FaceCropLoader()

    func crop(_ box: CGRect, at url: URL) throws -> CGImage {
        try Task.checkCancellation()
        let image = try FacePipeline.orientedImage(at: url)
        guard let crop = FacePipeline.closeUp(box, in: image, padding: 1.8),
              let context = CGContext(data: nil, width: 224, height: 224, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw FaceModelError.unreadable }
        context.interpolationQuality = .high
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 224, height: 224))
        guard let result = context.makeImage() else { throw FaceModelError.unreadable }
        return result
    }
}

private extension UTType {
    static let faceExamples = UTType(filenameExtension: "zst") ?? .data
}

private struct FaceExampleMenu: View {
    @ObservedObject var review: PeopleReview
    @State private var pack: FaceExamples?
    @State private var importing = false
    @State private var errorMessage: String?

    var body: some View {
        Menu("Face Examples") {
            Button("Export Confirmed Faces…") {
                importing = false
                pack = review.exportExamples()
            }.disabled(review.confirmed.isEmpty)
            Button("Import Face Examples…") {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.faceExamples]
                panel.allowsMultipleSelection = false
                guard panel.runModal() == .OK, let url = panel.url else { return }
                importing = true
                do { pack = try FaceExamples.read(url) }
                catch { errorMessage = error.localizedDescription }
            }
        }
        .sheet(item: $pack) { examples in
            FaceExampleTransfer(review: review, pack: examples, importing: importing)
        }
        .alert("Couldn’t read face examples", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("OK") {} } message: { Text(errorMessage ?? "") }
    }
}

private struct FaceExampleTransfer: View {
    let review: PeopleReview
    let pack: FaceExamples
    let importing: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var errorMessage: String?
    @State private var receipt: String?

    var body: some View {
        let counts = pack.counts
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(importing ? "Import Face Examples" : "Export Confirmed Faces").font(.title2.bold())
                Spacer()
                Button(receipt == nil ? "Cancel" : "Done") { dismiss() }.keyboardShortcut(.cancelAction)
                if receipt == nil {
                    Button(importing ? "Import" : "Save As…", action: transfer)
                }
            }
            Label("Unencrypted biometric data", systemImage: "lock.open").font(.headline)
            Text("Each entry contains a name, a random face ID and a numerical description of that face (an embedding). The Zstandard-compressed JSON file (.json.zst) also records the file format and model version.")
            Text("No photos, crops, file paths, photo keywords, group memberships or model weights are included.")
            if importing {
                Text("Only import files you trust. Examples are saved locally for suggestions with matching models. Use Global or Prefer Groups. Importing leaves photo tags and confirmations unchanged.")
            } else {
                Text("Includes all confirmed faces in the open library, across all filters. Imported examples and predictions are excluded. DuckSort saves a file locally. Share it only with a trusted recipient who has the same models.")
            }
            Text(pack.model).font(.caption.monospaced()).textSelection(.enabled)
            Text("\(pack.examples.count) examples · \(counts.count) distinct names").font(.headline)
            List(counts.keys.sorted(), id: \.self) { name in
                HStack { Text(name); Spacer(); Text("\(counts[name] ?? 0)").monospacedDigit() }
            }
            if let errorMessage { Text(errorMessage).foregroundStyle(.orange) }
            if let receipt { Text(receipt).textSelection(.enabled) }
        }.padding(20).frame(width: 570, height: 560)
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
        } catch { errorMessage = error.localizedDescription }
    }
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
        let photos = self.photos.filter { plan[$0.id] != nil }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Apply Confirmed Tags").font(.title2.bold())
                Spacer()
                Button(result == nil && !photos.isEmpty ? "Cancel" : "Done") { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(saving)
                if result == nil && !photos.isEmpty {
                    Button(saving ? "Applying…" : "Apply to \(selected.count) Photos") {
                        saving = true
                        Task {
                            result = await library.applyConfirmedTags(plan, selected: selected)
                            saving = false
                        }
                    }.disabled(saving || selected.isEmpty)
                }
            }
            if result == nil && !preview.people.isEmpty {
                Picker("People", selection: $preview.person) {
                    Text("All confirmed people").tag(String?.none)
                    ForEach(preview.people, id: \.self) { name in
                        Text(name).tag(Optional(name))
                    }
                }
                .disabled(saving)
            }
            if let result {
                Text("Updated \(result.changed.count) photos · \(result.failures.count) failed")
                List(photos.filter { result.failures[$0.id] != nil }) { photo in
                    Text("\(photo.baseName) · \(result.failures[photo.id] ?? "")")
                }
            } else if photos.isEmpty {
                ContentUnavailableView("No new confirmed names", systemImage: "checkmark.circle")
            } else {
                Text("Add confirmed names to the checked photos’ XMP sidecars. Existing keywords stay in place. You can undo this batch.")
                HStack {
                    Text("\(selected.count) of \(photos.count) selected")
                    Spacer()
                    Button("Select All") { preview.excluded.subtract(plan.keys) }
                    Button("Clear Selection") { preview.excluded.formUnion(plan.keys) }
                }.disabled(saving)
                List(photos) { photo in
                    Toggle(isOn: Binding(get: { selected.contains(photo.id) }, set: { checked in
                        if checked { preview.excluded.remove(photo.id) } else { preview.excluded.insert(photo.id) }
                    })) {
                        HStack {
                            Text(photo.baseName).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text((plan[photo.id] ?? []).sorted().joined(separator: ", "))
                        }
                    }.toggleStyle(.checkbox)
                }.disabled(saving)
            }
        }.padding(20).frame(width: 610, height: 440).interactiveDismissDisabled(saving)
    }
}

private struct SimilarFaces: View {
    @ObservedObject var review: PeopleReview
    let photos: [PhotoSet]
    @Environment(\.dismiss) private var dismiss
    @State private var sets: [PeopleReview.FaceSet]?
    @State private var sources: [UUID: (ReviewFace, URL)] = [:]
    @State private var refresh = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Similar Faces").font(.title2.bold())
                Spacer()
                Button("Refresh") { refresh = UUID() }
                    .help("Include newly detected faces and regroup the review sets")
                Button("Undo Last Set") {
                    review.undoLink()
                    refresh = UUID()
                }.disabled(!review.canUndoLink)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Suggested names come from confirmed faces. Click mismatches to exclude them. Photo keywords stay unchanged.")
                .foregroundStyle(.secondary)
            if let message = review.message { Text(message).foregroundStyle(.orange) }
            Divider()
            if let sets {
                if sets.isEmpty {
                    ContentUnavailableView("No matching sets", systemImage: "person.2",
                                           description: Text("Individual faces are still available in People."))
                } else {
                    ScrollView {
                        LazyVStack(spacing: 18) {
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
                                Divider()
                            }
                        }
                    }
                }
            } else {
                ProgressView("Finding similar faces…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(20).frame(width: 790, height: 550)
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
        VStack(alignment: .leading) {
            HStack {
                Text(set.suggestedName.map { "Possible \($0)" } ?? (set.person == nil ? "Possible match" : "Saved unnamed"))
                    .font(.headline).lineLimit(1)
                Text("\(selected.count) faces").foregroundStyle(.secondary)
                if set.ids.count == 2 {
                    Button("Different People", action: separate)
                }
                Spacer()
                TextField("Name", text: Binding(get: { name }, set: { editedName = $0 })).frame(width: 180)
                Button(unnamed ? "Save Unnamed" : "Confirm Name") {
                    save(selected, name)
                }.disabled(selected.count < 2 || (set.person != nil && unnamed && excluded.isEmpty))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 108))]) {
                ForEach(set.ids, id: \.self) { id in
                    if let (face, url) = sources[id] {
                        Button {
                            if !excluded.insert(id).inserted { excluded.remove(id) }
                        } label: {
                            FacePortrait(face: face, url: url)
                                .opacity(excluded.contains(id) ? 0.35 : 1)
                                .overlay(alignment: .topTrailing) {
                                    if excluded.contains(id) { Image(systemName: "xmark.circle.fill").padding(5) }
                                }
                        }.buttonStyle(.plain)
                            .help(url.lastPathComponent)
                    }
                }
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
        Group {
            if let image { Image(decorative: image, scale: 2).resizable() }
            else if failed { Text("Unavailable") }
            else { ProgressView().controlSize(.small) }
        }
        .frame(width: 108, height: 108).clipShape(RoundedRectangle(cornerRadius: 8))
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

private struct FaceCloseUp: View {
    let url: URL
    let faces: [ReviewFace]
    @State var index: Int
    @ObservedObject var review: PeopleReview
    let existing: [String]
    @Environment(\.dismiss) private var dismiss
    @State private var source: CGImage?
    @State private var error: String?
    @State private var zoom = 2.4

    var body: some View {
        let face = faces[index]
        VStack(spacing: 14) {
            HStack {
                Button { index -= 1 } label: { Image(systemName: "chevron.left") }
                    .disabled(index == 0).help("Previous face")
                Text("Face \(index + 1) of \(faces.count)").monospacedDigit()
                Button { index += 1 } label: { Image(systemName: "chevron.right") }
                    .disabled(index + 1 == faces.count).help("Next face")
                Spacer()
                Image(systemName: "minus.magnifyingglass")
                Slider(value: $zoom, in: FaceZoomView.limits).frame(width: 125).accessibilityLabel("Face zoom")
                Image(systemName: "plus.magnifyingglass")
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Group {
                if let source, let crop = FacePipeline.closeUp(face.box, in: source, padding: 4 / zoom) {
                    Image(decorative: crop, scale: 1).resizable().scaledToFit()
                } else if let error {
                    Text(error)
                } else {
                    ProgressView()
                }
            }.frame(width: 470, height: 405)
                .overlay { FaceZoomScroll(zoom: $zoom) }
            FaceNameEditor(face: face, number: index + 1, review: review, existing: existing)
                .id(face.id)
        }
        .padding(20)
        .frame(width: 540)
        .task {
            do {
                source = try await Task.detached(priority: .userInitiated) { [url] in
                    try FacePipeline.orientedImage(at: url)
                }.value
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct FaceNameEditor: View {
    let face: ReviewFace
    let number: Int
    @ObservedObject var review: PeopleReview
    let existing: [String]
    var zoom: (() -> Void)? = nil
    @State private var name = ""
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                if let zoom {
                    Button(action: zoom) {
                        Label("\(number)", systemImage: "plus.magnifyingglass")
                    }.buttonStyle(.borderless).help("Zoom in on face \(number)")
                } else {
                    Text("\(number)").bold().frame(width: 22)
                }
                if review.ignored.contains(face.id) {
                    Text("Ignored").foregroundStyle(.secondary)
                    Button("Restore") { review.confirm("", for: face) }
                } else if let confirmed = review.confirmed[face.id], !editing {
                    Label(confirmed, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Spacer()
                    if !review.groups.isEmpty {
                        Menu("Groups") {
                            ForEach(review.groups.keys.sorted(), id: \.self) { group in
                                Toggle(group, isOn: Binding(
                                    get: { review.groups[group]?.contains(face.id) == true },
                                    set: { review.setMembers([face.id], in: group, included: $0) }
                                ))
                            }
                        }.fixedSize()
                    }
                    Button("Change") { name = confirmed; editing = true }
                } else {
                    TextField("Name", text: $name).textFieldStyle(.roundedBorder)
                    if !existing.isEmpty {
                        Menu("Keywords") {
                            ForEach(existing, id: \.self) { text in Button(text) { name = text } }
                        }.fixedSize()
                    }
                    if editing {
                        Button("Cancel") { editing = false }
                        Button("Clear") { review.confirm("", for: face); editing = false }
                    } else {
                        Button("Ignore") { review.ignore(face) }
                    }
                    Button("Confirm") { review.confirm(name, for: face); editing = false }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            if let match = review.suggestion(for: face) {
                Button("Use closest match · \(match.name) (\(match.score.formatted(.number.precision(.fractionLength(2)))))") {
                    review.confirm(match.name, for: face)
                }.buttonStyle(.link)
            }
        }
    }
}


// Keep scanning independent of the editor window and its person filter.
struct PeopleAnalysis: View {
    @ObservedObject var library: PhotoLibraryViewModel
    @AppStorage("people.detector") private var detector = FaceModelSelection.Detector.yuNet1280
    @AppStorage("people.recognizer") private var recognizer = FaceModelSelection.Recognizer.sFace
    @AppStorage("people.modelDirectory") private var directory = ""
    @AppStorage("people.paused") private var paused = false

    private struct Scan: Equatable {
        let ids: [UUID]
        let model: FaceModelSelection
        let directory: String
        let paused: Bool
        let libraryBusy: Bool
    }

    private var scan: Scan {
        Scan(ids: library.photoSets.map(\.id), model: .init(detector: detector, recognizer: recognizer),
             directory: directory, paused: paused, libraryBusy: library.isScanning || library.isTransferring)
    }


    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .task(id: scan, priority: .background) {
                let input = scan
                guard !input.libraryBusy, !input.directory.isEmpty else { return }
                await library.peopleReview.scan(library.photoSets, selection: input.model,
                    directory: URL(fileURLWithPath: input.directory), paused: input.paused)
            }
    }
}
