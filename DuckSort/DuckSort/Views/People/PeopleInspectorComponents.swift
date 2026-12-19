import AppKit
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
    @ObservedObject private var preferences = UserPreferences.shared
    @AppStorage("people.modelDirectory") private var directory = ""
    @AppStorage("people.paused") private var paused = false

    var body: some View {
        if !directory.isEmpty, let photo = library.currentFocusedPhotoSet {
            let names = library.proposedPeople(for: photo.id).sorted()
            VStack(alignment: .leading, spacing: Theme.Space.s10) {
                Text("SUGGESTED PEOPLE")
                    .font(Theme.Font.subheadline)
                    .foregroundStyle(Theme.Color.textSecondary)

                if names.isEmpty {
                    Text(review.emptySuggestionMessage(for: photo.id, paused: paused))
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(alignment: .leading, spacing: Theme.Space.s6) {
                        ForEach(names, id: \.self) { name in
                            HStack(spacing: Theme.Space.s6) {
                                Image(systemName: "person.crop.circle")
                                    .font(Theme.Font.caption)
                                    .foregroundStyle(preferences.customAccent.color)
                                Text(name)
                                    .font(Theme.Font.caption)
                                    .foregroundStyle(Theme.Color.textPrimary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.horizontal, Theme.Space.s8)
                            .padding(.vertical, Theme.Space.s4)
                            .background(
                                RoundedRectangle(cornerRadius: Theme.Radius.m)
                                    .fill(Theme.Color.cellBackground)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: Theme.Radius.m)
                                    .stroke(preferences.customAccent.color.opacity(0.32), lineWidth: Theme.Stroke.hairline)
                            )
                        }
                    }
                }

                HStack(spacing: Theme.Space.s8) {
                    if !names.isEmpty {
                        Button("Apply People Tags") {
                            library.applyPeople(to: photo.id, advance: library.speedCullingEnabled)
                        }
                        .buttonStyle(.borderedProminent)
                        .help("Add these names to this photo only (P)")
                    }
                    Button("Review Faces") {
                        FloatingWindowManager.shared.showPeople(viewModel: library, photoID: photo.id)
                    }
                    .help("Review this photo in People (⇧P)")
                }
                .controlSize(.small)
            }
            Divider()
        }
    }
}

enum PeopleCanvasGeometry {
    static let fallbackAspectRatio: CGFloat = 1.5

    static func aspectRatio(imageSize: CGSize?, faceAspect: CGFloat?) -> CGFloat {
        if let imageSize,
           imageSize.width > 0, imageSize.height > 0,
           imageSize.width.isFinite, imageSize.height.isFinite {
            return imageSize.width / imageSize.height
        }
        if let faceAspect, faceAspect > 0, faceAspect.isFinite {
            return faceAspect
        }
        return fallbackAspectRatio
    }

    static func faceRect(for box: CGRect, in canvasSize: CGSize) -> CGRect {
        box.applying(.init(scaleX: canvasSize.width, y: canvasSize.height))
    }
}

enum PeopleCanvasPreviewState: Equatable {
    case image(isHighResolution: Bool)
    case unavailable(String)
    case loading

    static func resolve(
        previewURL: URL?,
        hasHighResImage: Bool,
        hasLowResImage: Bool,
        loadError: String?,
        failedURL: URL?
    ) -> Self {
        if hasHighResImage || hasLowResImage {
            return .image(isHighResolution: hasHighResImage)
        }
        guard let previewURL else {
            return .unavailable("No preview image is available for this photo.")
        }
        if failedURL == previewURL, let loadError {
            return .unavailable(loadError)
        }
        return .loading
    }
}

struct PeoplePhotoCanvas: View {
    let photo: PhotoSet
    let faces: [ReviewFace]
    let existingKeywords: [String]
    @ObservedObject var review: PeopleReview
    let onSelectFace: (ReviewFace) -> Void

    @StateObject private var imageLoader = LargeImageLoader()
    @State private var failedURL: URL?

    var body: some View {
        let previewURL = photo.preferredPreviewURL
        let highResImage = (imageLoader.loadedURL == previewURL ? imageLoader.image : nil)
            ?? LargeImageLoader.cachedImage(for: previewURL)
        let lowResImage = previewURL.flatMap { ThumbnailCache.global.anyCachedImage(for: $0) }
        let displayedImage = highResImage ?? lowResImage
        let previewState = PeopleCanvasPreviewState.resolve(
            previewURL: previewURL,
            hasHighResImage: highResImage != nil,
            hasLowResImage: lowResImage != nil,
            loadError: imageLoader.loadError,
            failedURL: failedURL
        )
        let aspect = PeopleCanvasGeometry.aspectRatio(
            imageSize: displayedImage?.size,
            faceAspect: faces.first?.aspect
        )

        VStack(alignment: .leading, spacing: Theme.Space.s10) {
            header

            ZStack {
                switch previewState {
                case .image(let isHighResolution):
                    if let displayedImage {
                        Image(nsImage: displayedImage)
                            .resizable()
                            .interpolation(isHighResolution ? .high : .medium)
                            .aspectRatio(aspect, contentMode: .fit)
                            .overlay { faceBoxes }
                    }
                case .unavailable(let message):
                    ContentUnavailableView(
                        "Preview Unavailable",
                        systemImage: "photo",
                        description: Text(message)
                    )
                    .aspectRatio(aspect, contentMode: .fit)
                case .loading:
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .aspectRatio(aspect, contentMode: .fit)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: 420)
            .background(Theme.Color.scrim)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.m))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.m)
                    .stroke(Theme.Color.separator, lineWidth: Theme.Stroke.hairline)
            )
        }
        .task(id: photo.id) {
            let targetURL = photo.preferredPreviewURL
            if imageLoader.loadedURL != targetURL || imageLoader.loadError != nil {
                imageLoader.image = nil
                imageLoader.loadedURL = nil
                imageLoader.loadError = nil
            }
            if failedURL != targetURL {
                failedURL = nil
            }
            guard let targetURL else { return }
            await imageLoader.load(url: targetURL)
            guard !Task.isCancelled else { return }
            failedURL = imageLoader.loadError == nil ? nil : targetURL
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s6) {
            HStack(spacing: Theme.Space.s8) {
                Text(photo.baseName)
                    .font(Theme.Font.headline)
                    .foregroundStyle(Theme.Color.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                formatBadge(photo.formatLabel)
                Spacer(minLength: 0)
            }

            if !existingKeywords.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Theme.Space.s6) {
                        ForEach(existingKeywords, id: \.self) { keyword in
                            HStack(spacing: Theme.Space.s4) {
                                Image(systemName: "tag")
                                    .font(Theme.Font.badgeTiny)
                                    .foregroundStyle(Theme.Color.textTertiary)
                                Text(keyword)
                                    .font(Theme.Font.caption2)
                                    .foregroundStyle(Theme.Color.textSecondary)
                            }
                            .padding(.horizontal, Theme.Space.s8)
                            .padding(.vertical, 3)
                            .background(Theme.Color.cellBackground, in: Capsule())
                            .overlay(
                                Capsule()
                                    .stroke(Theme.Color.separator, lineWidth: Theme.Stroke.hairline)
                            )
                        }
                    }
                }
            }
        }
    }

    private func formatBadge(_ label: String) -> some View {
        let upper = label.uppercased()
        let dotColor: Color
        if upper.contains("JPEG") { dotColor = Theme.Color.FileColor.jpeg }
        else if upper.contains("HEIF") { dotColor = Theme.Color.FileColor.heif }
        else if upper.contains("RAW") { dotColor = Theme.Color.FileColor.raw }
        else { dotColor = Theme.Color.FileColor.other }

        return HStack(spacing: Theme.Space.s4) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
            Text(upper)
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .tracking(0.4)
                .foregroundStyle(Theme.Color.textSecondary)
        }
        .padding(.horizontal, Theme.Space.s8)
        .padding(.vertical, 3)
        .background(Theme.Color.cellBackground, in: Capsule())
        .overlay(
            Capsule()
                .stroke(Theme.Color.separator, lineWidth: Theme.Stroke.hairline)
        )
        .fixedSize()
    }

    private var faceBoxes: some View {
        GeometryReader { geometry in
            ForEach(Array(faces.enumerated()), id: \.element.id) { index, face in
                let rect = PeopleCanvasGeometry.faceRect(for: face.box, in: geometry.size)
                let isIgnored = review.ignored.contains(face.id)
                let isConfirmed = !isIgnored && review.confirmed[face.id] != nil
                let strokeColor: Color = isIgnored
                    ? Theme.Color.textTertiary.opacity(0.65)
                    : (isConfirmed ? Theme.Color.success : Theme.Color.rating)
                let strokeStyle = isIgnored
                    ? StrokeStyle(lineWidth: Theme.Stroke.border, dash: [5, 3])
                    : StrokeStyle(lineWidth: Theme.Stroke.border)

                RoundedRectangle(cornerRadius: Theme.Radius.s)
                    .stroke(strokeColor, style: strokeStyle)
                    .shadow(color: Color.black.opacity(0.45), radius: 2, x: 0, y: 1)
                    .frame(width: rect.width, height: rect.height)
                    .overlay(alignment: .topLeading) {
                        Text("\(index + 1)")
                            .font(Theme.Font.caption2.bold())
                            .monospacedDigit()
                            .foregroundStyle(isIgnored ? Theme.Color.textPrimary : Color.black)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(
                                RoundedRectangle(cornerRadius: Theme.Radius.s)
                                    .fill(isIgnored ? Theme.Color.overlayDim : strokeColor)
                            )
                            .padding(2)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.s))
                    .onTapGesture { onSelectFace(face) }
                    .help("Zoom in on face \(index + 1)")
                    .position(x: rect.midX, y: rect.midY)
            }
        }
    }
}

struct FaceNameEditor: View {
    let face: ReviewFace
    let number: Int
    @ObservedObject var review: PeopleReview
    @ObservedObject var tags: TagStore
    let existing: [String]
    var zoom: (() -> Void)? = nil

    @ObservedObject private var preferences = UserPreferences.shared
    @State private var name = ""
    @State private var editing = false

    private var isIgnored: Bool {
        review.ignored.contains(face.id)
    }

    private var confirmedName: String? {
        isIgnored ? nil : review.confirmed[face.id]
    }

    private var isEditingInput: Bool {
        !isIgnored && (confirmedName == nil || editing)
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s8) {
            HStack(spacing: Theme.Space.s8) {
                faceBadge

                if isIgnored {
                    Text("Ignored")
                        .font(Theme.Font.callout)
                        .foregroundStyle(Theme.Color.textSecondary)
                    Spacer()
                    Button("Restore") { review.confirm("", for: face) }
                } else if let confirmed = confirmedName, !editing {
                    Label(confirmed, systemImage: "checkmark.circle.fill")
                        .font(Theme.Font.callout)
                        .foregroundStyle(Theme.Color.success)
                    Spacer()
                    if !review.groups.isEmpty {
                        Menu("Groups") {
                            ForEach(review.groups.keys.sorted(), id: \.self) { group in
                                Toggle(group, isOn: Binding(
                                    get: { review.groups[group]?.contains(face.id) == true },
                                    set: { review.setMembers([face.id], in: group, included: $0) }
                                ))
                            }
                        }
                        .fixedSize()
                    }
                    Button("Change") {
                        name = confirmed
                        editing = true
                    }
                } else {
                    TextField("Name", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(submitName)
                    if !existing.isEmpty {
                        Menu("Keywords") {
                            ForEach(existing, id: \.self) { text in
                                Button(text) { name = text }
                            }
                        }
                        .fixedSize()
                    }
                    if editing {
                        Button("Cancel") { editing = false }
                        Button("Clear") {
                            review.confirm("", for: face)
                            name = ""
                            editing = false
                        }
                    } else {
                        Button("Ignore") { review.ignore(face) }
                    }
                    Button("Confirm", action: submitName)
                        .buttonStyle(.borderedProminent)
                        .disabled(trimmedName.isEmpty)
                }
            }

            if isEditingInput {
                let suggestions = review.autocompleteNames(matching: name, tags: tags)
                if !suggestions.isEmpty {
                    PeopleNameAutocompleteList(
                        suggestions: suggestions,
                        accent: preferences.customAccent.color
                    ) { candidate in
                        confirm(candidate)
                    }
                }
            }

            if let match = review.suggestion(for: face) {
                Button {
                    confirm(match.name)
                } label: {
                    HStack(spacing: Theme.Space.s6) {
                        Image(systemName: "person.crop.circle.badge.checkmark")
                            .font(Theme.Font.caption)
                            .foregroundStyle(preferences.customAccent.color)
                        Text(match.name)
                            .font(Theme.Font.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(Theme.Color.textPrimary)
                        Text(match.score.formatted(.number.precision(.fractionLength(2))))
                            .font(Theme.Font.monoCaption)
                            .foregroundStyle(Theme.Color.textSecondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Theme.Color.overlaySoft, in: Capsule())
                    }
                    .padding(.horizontal, Theme.Space.s8)
                    .padding(.vertical, Theme.Space.s4)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.Radius.m)
                            .fill(preferences.customAccent.color.opacity(0.10))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.m)
                            .stroke(preferences.customAccent.color.opacity(0.28), lineWidth: Theme.Stroke.hairline)
                    )
                }
                .buttonStyle(.responsive)
                .help("Use closest match \(match.name)")
            }
        }
        .padding(Theme.Space.s10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Color.cellBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.m))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.m)
                .stroke(Theme.Color.separator, lineWidth: Theme.Stroke.hairline)
        )
    }

    @ViewBuilder
    private var faceBadge: some View {
        let isConfirmed = confirmedName != nil
        let fill: Color = isIgnored
            ? Theme.Color.overlayDim
            : (isConfirmed ? Theme.Color.success : Theme.Color.rating)
        let foreground: Color = isIgnored ? Theme.Color.textSecondary : Color.black
        let strokeColor: Color = isIgnored
            ? Theme.Color.textTertiary.opacity(0.65)
            : Color.clear

        let pill = HStack(spacing: 3) {
            Text("\(number)")
                .font(Theme.Font.caption.bold())
                .monospacedDigit()
            if zoom != nil {
                Image(systemName: "plus.magnifyingglass")
                    .font(.system(size: 8, weight: .bold))
            }
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, Theme.Space.s6)
        .padding(.vertical, 3)
        .frame(minWidth: 24)
        .background(fill, in: RoundedRectangle(cornerRadius: Theme.Radius.s))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.s)
                .stroke(strokeColor, lineWidth: isIgnored ? Theme.Stroke.hairline : 0)
        )

        if let zoom {
            Button(action: zoom) { pill }
                .buttonStyle(.plain)
                .help("Zoom in on face \(number)")
        } else {
            pill
        }
    }

    private func submitName() {
        guard !trimmedName.isEmpty else { return }
        confirm(trimmedName)
    }

    private func confirm(_ value: String) {
        review.confirm(value, for: face)
        name = ""
        editing = false
    }
}

struct PeopleNameAutocompleteList: View {
    let suggestions: [String]
    let accent: Color
    var actionSymbol: String = "return"
    let onSelect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s4) {
            ForEach(suggestions, id: \.self) { candidate in
                Button {
                    onSelect(candidate)
                } label: {
                    HStack(spacing: Theme.Space.s6) {
                        Image(systemName: "person.crop.circle")
                            .font(Theme.Font.caption2)
                            .foregroundStyle(accent)
                        Text(candidate)
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.Color.textPrimary)
                        Spacer()
                        Image(systemName: actionSymbol)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Theme.Color.textTertiary)
                    }
                    .padding(.horizontal, Theme.Space.s8)
                    .padding(.vertical, Theme.Space.s4)
                    .background(Theme.Color.rowHoverFill, in: RoundedRectangle(cornerRadius: Theme.Radius.s))
                }
                .buttonStyle(.responsive)
            }
        }
    }
}
