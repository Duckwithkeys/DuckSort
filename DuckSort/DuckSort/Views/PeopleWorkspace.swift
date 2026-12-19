import SwiftUI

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
                Text("People").font(.title2.bold())
                Text("\(review.faces.count) of \(library.photoSets.count) photos analyzed · \(review.confirmed.count) faces confirmed")
                    .foregroundStyle(.secondary)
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
                    else if review.faces[photo.id]?.isEmpty == true { Text("No faces detected") }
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
                Slider(value: $zoom, in: 1...4).frame(width: 125).accessibilityLabel("Face zoom")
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
