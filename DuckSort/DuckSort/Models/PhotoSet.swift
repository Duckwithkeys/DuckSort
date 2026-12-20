//
//  PhotoSet.swift
//  PhotomatorSort
//
//  Core data model representing a physical photo grouped with its
//  matching sidecar files (RAW + HEIF + JPEG variants + .photo-edit).
//  All files in a set share the same base filename.
//
//  Future expansion: add `tags`, `cameraModel`, `lensModel` properties
//  when Tag Profiles and Metadata-Aware Smart Exporting modules land.

import Foundation

struct PhotoSetMediaFormats: Hashable, Sendable {
    let isRaw: Bool
    let isHeif: Bool
    let isJpeg: Bool
}

enum ActiveViewerSourceKind: String, Equatable, Sendable {
    case raw   = "RAW"
    case jpeg  = "JPEG"
    case heif  = "HEIF"
    case png   = "PNG"
    case tiff  = "TIFF"
    case other = "IMAGE"
}

/// Stable identifier for a photographed subject across multiple file formats.
struct PhotoSet: Identifiable, Hashable, Sendable {

    // MARK: - Identity

    let id: UUID
    let baseName: String                     // e.g. "DSCF0142" — the stable grouping key

    /// RAW/HEIF/JPEG source files for this photo set.
    var mediaFiles: [URL]

    /// Photomator `.photo-edit` sidecar bundle, if present.
    var editPath: URL?

    /// DuckSort non-destructive `.duckedit` sidecar file, if present.
    var duckEditPath: URL?

    var sidecarConflicts: [URL] = []

    // MARK: - User state

    /// Whether the user has selected this PhotoSet in the grid.
    var isSelected: Bool = false
    
    /// User's star rating (1-5, or 0/nil for unrated)
    var rating: Int? = nil
    
    /// User's flag/pick status (-1 = reject, 0 = unflagged, 1 = flagged)
    var pick: Int? = nil

    // MARK: - Cached stored properties
    let displayName: String
    let preferredPreviewURL: URL?
    /// Highest-fidelity source URL for non-destructive editing & export.
    /// Prefers RAW over TIFF/PNG/HEIF over JPEG so RAW+JPEG pairs always develop from RAW.
    let preferredEditMasterURL: URL?
    let mediaFormats: PhotoSetMediaFormats
    let formatLabel: String
    /// All files that would be transferred (media + sidecars). Computed once
    /// at init; `withDuckEditPath(_:)` rebuilds cleanly when a `.duckedit` is created/removed.
    let allFiles: [URL]
    /// Structured breakdown of every file the set owns, tagged with the
    /// role it plays. Used by the large image viewer's metadata sidebar.
    let fileBreakdown: [FileBreakdownEntry]
    /// Total file size in bytes captured during scanning, if available.
    let totalFileSize: Int64?
    /// Earliest/primary file modification date captured during scanning, if available.
    let modificationDate: Date?

    // MARK: - Computed properties

    /// Whether DuckSort has produced a `.duckedit` sidecar for this photo.
    var hasDuckEdit: Bool { duckEditPath != nil }

    /// Whether Photomator or DuckSort has produced an edit sidecar for this photo.
    var hasEdit: Bool { editPath != nil || duckEditPath != nil }

    /// Whether this set contains both a RAW file and a JPEG companion.
    var hasRAWAndJPEG: Bool { mediaFormats.isRaw && mediaFormats.isJpeg }

    /// Resolves which file the large image viewer is actively displaying and its color-coded kind.
    func activeViewerSource(
        isRenderingDevelopEdit: Bool,
        preferRAWPreview: Bool = false
    ) -> (kind: ActiveViewerSourceKind, url: URL?) {
        let targetURL: URL?
        if isRenderingDevelopEdit || (preferRAWPreview && hasRAWAndJPEG) {
            targetURL = preferredEditMasterURL ?? preferredPreviewURL
        } else {
            targetURL = preferredPreviewURL ?? preferredEditMasterURL
        }
        guard let url = targetURL else { return (.other, nil) }
        let ext = url.pathExtension.lowercased()
        if FileExtension.rawOnlyExtensions.contains(ext) {
            return (.raw, url)
        } else if ext == "jpg" || ext == "jpeg" {
            return (.jpeg, url)
        } else if ["heic", "heif", "hif", "heics", "heifs", "avif", "avifs"].contains(ext) {
            return (.heif, url)
        } else if ext == "png" {
            return (.png, url)
        } else if ext == "tif" || ext == "tiff" {
            return (.tiff, url)
        }
        return (.other, url)
    }

    private static func role(for url: URL) -> FileBreakdownEntry.Role {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg":                       return .jpeg
        case "heic", "heif", "hif", "heics", "heifs", "avif", "avifs":
                                                   return .heif
        case "raf":                                return .raw(.fuji)
        case "arw":                                return .raw(.sony)
        case "cr2":                                return .raw(.canonCR2)
        case "cr3":                                return .raw(.canonCR3)
        case "nef", "nrw":                         return .raw(.nikon)
        case "dng":                                return .raw(.adobe)
        case "orf":                                return .raw(.olympus)
        case "rw2":                                return .raw(.panasonic)
        case "pef":                                return .raw(.pentax)
        case "raw", "srw":                         return .raw(.generic)
        default:                                   return .other
        }
    }

    /// The count of media files (RAW/HEIF/JPEG/PNG/TIFF/WebP) in this set.
    var mediaCount: Int { mediaFiles.count }

    // MARK: - Init

    init(
        id: UUID = UUID(),
        baseName: String,
        mediaFiles: [URL],
        editPath: URL?,
        duckEditPath: URL? = nil,
        totalFileSize: Int64? = nil,
        modificationDate: Date? = nil
    ) {
        self.id = id
        self.baseName = baseName
        let sortedFiles = mediaFiles.sorted { Self.previewRank(for: $0) < Self.previewRank(for: $1) }
        self.mediaFiles = sortedFiles
        self.editPath = editPath
        self.duckEditPath = duckEditPath
        self.totalFileSize = totalFileSize
        self.modificationDate = modificationDate

        self.displayName = baseName.replacingOccurrences(of: "_", with: " ")
                                   .replacingOccurrences(of: "-", with: " ")

        self.preferredPreviewURL = sortedFiles.first
        self.preferredEditMasterURL = sortedFiles.min { Self.editMasterRank(for: $0) < Self.editMasterRank(for: $1) }

        var extensions = Set<String>(minimumCapacity: sortedFiles.count)
        for url in sortedFiles {
            extensions.insert(url.pathExtension.lowercased())
        }
        var hasRaw = false
        var hasJpeg = false
        var hasHeif = false
        for ext in extensions {
            // Order matters: HEIF/JPEG/PDF must be checked before
            // `rawLikeExtensions` because `.heic`/`.heif`/`.hif` are
            // listed in `rawLikeExtensions` for thumbnail decode purposes
            // (they need the full-decode path). For *format classification*
            // we want HEIF to be its own bucket so a RAW + HEIF set
            // reports `formatLabel = "RAW + HEIF"`, not "RAW".
            if ["jpg", "jpeg"].contains(ext) {
                hasJpeg = true
            } else if ["heic", "heif", "hif", "heics", "heifs", "avif", "avifs"].contains(ext) {
                hasHeif = true
            } else if ext == "raw" || FileExtension.rawLikeExtensions.contains(ext) {
                hasRaw = true
            }
        }
        self.mediaFormats = PhotoSetMediaFormats(isRaw: hasRaw, isHeif: hasHeif, isJpeg: hasJpeg)

        var parts: [String] = []
        if hasRaw { parts.append("RAW") }
        if hasHeif { parts.append("HEIF") }
        if hasJpeg { parts.append("JPEG") }
        if parts.isEmpty {
            if extensions.contains("png") {
                self.formatLabel = "PNG"
            } else if extensions.contains("tiff") || extensions.contains("tif") {
                self.formatLabel = "TIFF"
            } else if extensions.contains("webp") {
                self.formatLabel = "WEBP"
            } else {
                self.formatLabel = "MEDIA"
            }
        } else {
            self.formatLabel = parts.joined(separator: " + ")
        }

        // Cache allFiles (media + edit sidecars) once.
        var all = sortedFiles
        if let editPath { all.append(editPath) }
        if let duckEditPath { all.append(duckEditPath) }
        self.allFiles = all

        // Cache fileBreakdown once. The role lookup is cheap but called
        // from the large viewer's metadata sidebar on every focused-photo
        // change, so storing it avoids the per-render array allocation.
        var entries: [FileBreakdownEntry] = []
        entries.reserveCapacity(sortedFiles.count + (editPath == nil ? 0 : 1) + (duckEditPath == nil ? 0 : 1))
        for url in sortedFiles {
            entries.append(FileBreakdownEntry(url: url, role: Self.role(for: url)))
        }
        if let editPath {
            entries.append(FileBreakdownEntry(url: editPath, role: .edit))
        }
        if let duckEditPath {
            entries.append(FileBreakdownEntry(url: duckEditPath, role: .duckEdit))
        }
        self.fileBreakdown = entries
    }

    /// Returns a copy of this PhotoSet with an updated `.duckedit` sidecar path,
    /// preserving identity, selection, rating, pick, and sidecar conflict state.
    func withDuckEditPath(_ newPath: URL?) -> PhotoSet {
        var copy = PhotoSet(
            id: id,
            baseName: baseName,
            mediaFiles: mediaFiles,
            editPath: editPath,
            duckEditPath: newPath,
            totalFileSize: totalFileSize,
            modificationDate: modificationDate
        )
        copy.sidecarConflicts = sidecarConflicts
        copy.isSelected = isSelected
        copy.rating = rating
        copy.pick = pick
        return copy
    }

    // MARK: - Hashable / Equatable

    nonisolated static func == (lhs: PhotoSet, rhs: PhotoSet) -> Bool {
        lhs.id == rhs.id &&
        lhs.duckEditPath == rhs.duckEditPath &&
        lhs.sidecarConflicts == rhs.sidecarConflicts &&
        lhs.isSelected == rhs.isSelected &&
        lhs.rating == rhs.rating &&
        lhs.pick == rhs.pick
    }

    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(duckEditPath)
        hasher.combine(sidecarConflicts)
        hasher.combine(isSelected)
        hasher.combine(rating)
        hasher.combine(pick)
    }

    private static func previewRank(for url: URL) -> Int {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg":
            return 0
        case "heic", "heif", "hif":
            // HEIF carries a usable embedded preview so it can stand in for
            // the RAW when no JPEG sibling is present.
            return 1
        case "png", "webp":
            return 2
        case "tif", "tiff":
            return 3
        case "raf", "raw":
            return 4
        default:
            return 5
        }
    }

    private static func editMasterRank(for url: URL) -> Int {
        let ext = url.pathExtension.lowercased()
        if FileExtension.rawOnlyExtensions.contains(ext) { return 0 }
        if ext == "tif" || ext == "tiff" { return 1 }
        if ext == "png" { return 2 }
        if FileExtension.heifLikeExtensions.contains(ext) { return 3 }
        if ext == "jpg" || ext == "jpeg" { return 4 }
        return 5
    }
}

// MARK: - File breakdown

/// One row in the large-viewer "Files in Set" panel. Each entry pairs the
/// actual file URL with the role that file plays in the set so the UI can
/// render a coloured chip (RAW / JPEG / HEIF / .photo-edit / other).
struct FileBreakdownEntry: Identifiable, Hashable {
    enum RawVendor: String, Hashable {
        case fuji, sony, canonCR2, canonCR3, nikon
        case adobe, olympus, panasonic, pentax, generic
    }

    enum Role: Hashable {
        case jpeg
        case heif
        case raw(RawVendor)
        case edit
        case duckEdit
        case other
    }

    let url: URL
    let role: Role

    var id: URL { url }

    /// Filename only, used by the sidebar so the user can scan file types
    /// at a glance (e.g. "DSCF0142.RAW", "DSCF0142.JPG").
    var displayName: String { url.lastPathComponent }

    /// Short, uppercase label for the role chip.
    var roleLabel: String {
        switch role {
        case .jpeg:        return "JPEG"
        case .heif:        return "HEIF"
        case .raw(let v):  return v.shortLabel
        case .edit:        return "EDIT"
        case .duckEdit:    return "DUCKEDIT"
        case .other:       return "FILE"
        }
    }
}

extension FileBreakdownEntry.RawVendor {
    var shortLabel: String {
        switch self {
        case .fuji:        return "RAW · FUJI"
        case .sony:        return "RAW · SONY"
        case .canonCR2:    return "RAW · CANON"
        case .canonCR3:    return "RAW · CANON"
        case .nikon:       return "RAW · NIKON"
        case .adobe:       return "RAW · DNG"
        case .olympus:     return "RAW · OLYMPUS"
        case .panasonic:   return "RAW · PANASONIC"
        case .pentax:      return "RAW · PENTAX"
        case .generic:     return "RAW"
        }
    }
}
