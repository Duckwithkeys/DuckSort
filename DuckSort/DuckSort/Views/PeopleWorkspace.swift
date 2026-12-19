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
                peopleList(groups).frame(minWidth: 170, idealWidth: 200, maxWidth: 280)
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
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(photo.baseName).font(.headline)
                    ThumbnailView(url: photo.preferredPreviewURL, size: CGSize(width: 1200, height: 1200),
                                  cornerRadius: 6, contentMode: .fit)
                        .overlay { boxes(faces) }
                        .aspectRatio(faces.first?.aspect ?? 1.5, contentMode: .fit)
                        .frame(maxHeight: 420)
                    let existing = tags.assignedTags(for: photo.id).map(\.name).sorted()
                    if !existing.isEmpty {
                        Text("Existing keywords · " + existing.joined(separator: ", ")).foregroundStyle(.secondary)
                    }
                    if let failure = review.failures[photo.id] { Text(failure).foregroundStyle(.orange) }
                    else if review.faces[photo.id]?.isEmpty == true { Text("No faces detected") }
                    ForEach(Array(faces.enumerated()), id: \.element.id) { index, face in
                        Divider()
                        FaceNameEditor(face: face, number: index + 1, review: review, existing: existing.filter { $0.lowercased() != "team" })
                    }
                }.padding()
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
                    .position(x: rect.midX, y: rect.midY)
            }
        }.allowsHitTesting(false)
    }


}

private struct FaceNameEditor: View {
    let face: ReviewFace
    let number: Int
    @ObservedObject var review: PeopleReview
    let existing: [String]
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("\(number)").bold().frame(width: 22)
                if review.ignored.contains(face.id) {
                    Text("Ignored").foregroundStyle(.secondary)
                    Button("Restore") { review.confirm("", for: face) }
                } else if let confirmed = review.confirmed[face.id] {
                    Label(confirmed, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Spacer()
                    Button("Change") { name = confirmed; review.confirm("", for: face) }
                } else {
                    TextField("Name", text: $name).textFieldStyle(.roundedBorder)
                    if !existing.isEmpty {
                        Menu("Keywords") {
                            ForEach(existing, id: \.self) { text in Button(text) { name = text } }
                        }.fixedSize()
                    }
                    Button("Ignore") { review.ignore(face) }
                    Button("Confirm") { review.confirm(name, for: face) }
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
    }

    private var scan: Scan {
        Scan(ids: library.photoSets.map(\.id), model: .init(detector: detector, recognizer: recognizer),
             directory: directory, paused: paused || library.isScanning || library.isTransferring)
    }


    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .task(id: scan, priority: .background) {
                let input = scan
                guard !input.paused, !input.directory.isEmpty else { return }
                await library.peopleReview.scan(library.photoSets, selection: input.model,
                    directory: URL(fileURLWithPath: input.directory))
            }
    }
}
