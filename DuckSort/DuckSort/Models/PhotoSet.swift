//
//  PhotoSet.swift
//  PhotomatorSort
//
//  Core data model representing a physical photo grouped with its
//  matching sidecar files (RAW + HEIF + JPEG variants + .duckdevelop / .duckdevelop-fx / .photo-edit).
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

/// Stable identifier for a photographed subject across multiple file formats.
struct PhotoSet: Identifiable, Hashable, Sendable {

    // MARK: - Identity

    let id: UUID
    let baseName: String                     // e.g. "DSCF0142" — the stable grouping key

    /// RAW/HEIF/JPEG source files for this photo set.
    var mediaFiles: [URL]

    /// Photomator `.photo-edit` or DuckDevelop `.duckdevelop` sidecar, if present.
    var editPath: URL?

    /// DuckDevelop `.duckdevelop-fx` companion sidecar (LUT / AI FX), if present.
    var fxEditPath: URL? = nil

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
    let lowercasedBaseName: String
    let parentDirectoryPath: String?
    let preferredPreviewURL: URL?
    let mediaFormats: PhotoSetMediaFormats
    let formatLabel: String
    /// All files that would be transferred (media + live edit sidecars).
    var allFiles: [URL] {
        var all = mediaFiles
        if let editPath { all.append(editPath) }
        if let fxEditPath { all.append(fxEditPath) }
        return all
    }
    /// Structured breakdown of every file the set owns, tagged with the
    /// role it plays. Used by the large image viewer's metadata sidebar.
    var fileBreakdown: [FileBreakdownEntry] {
        var entries: [FileBreakdownEntry] = []
        entries.reserveCapacity(mediaFiles.count + (editPath == nil ? 0 : 1) + (fxEditPath == nil ? 0 : 1))
        for url in mediaFiles {
            entries.append(FileBreakdownEntry(url: url, role: Self.role(for: url)))
        }
        if let editPath {
            entries.append(FileBreakdownEntry(url: editPath, role: .edit))
        }
        if let fxEditPath {
            entries.append(FileBreakdownEntry(url: fxEditPath, role: .edit))
        }
        return entries
    }
    /// Total file size in bytes captured during scanning, if available.
    let totalFileSize: Int64?
    /// Earliest/primary file modification date captured during scanning, if available.
    let modificationDate: Date?

    // MARK: - Computed properties

    /// Whether Photomator or DuckDevelop has produced an edit sidecar for this photo.
    var hasEdit: Bool { editPath != nil || fxEditPath != nil }

    private static func role(for url: URL) -> FileBreakdownEntry.Role {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg":                       return .jpeg
        case "heic", "heif", "hif", "heics", "heifs", "avif", "avifs":
                                                   return .heif
        case "raf":                                return .raw(.fuji)
        case "arw":                                return .raw(.sony)
        case "cr2":                                return .raw(.canonCR2)
        case "cr3":                                return .raw(.canonCR3)
        case "nef":                                return .raw(.nikon)
        case "dng":                                return .raw(.adobe)
        case "orf":                                return .raw(.olympus)
        case "rw2":                                return .raw(.panasonic)
        case "pef":                                return .raw(.pentax)
        case "raw":                                return .raw(.generic)
        default:                                   return .other
        }
    }

    /// The count of media files (RAW/HEIF/JPEG) in this set.
    var mediaCount: Int { mediaFiles.count }

    // MARK: - Init

    init(
        id: UUID = UUID(),
        baseName: String,
        mediaFiles: [URL],
        editPath: URL?,
        fxEditPath: URL? = nil,
        totalFileSize: Int64? = nil,
        modificationDate: Date? = nil
    ) {
        self.id = id
        self.baseName = baseName
        let sortedFiles = mediaFiles.sorted { Self.previewRank(for: $0) < Self.previewRank(for: $1) }
        self.mediaFiles = sortedFiles
        self.editPath = editPath
        self.fxEditPath = fxEditPath
        self.totalFileSize = totalFileSize
        self.modificationDate = modificationDate

        self.displayName = baseName.replacingOccurrences(of: "_", with: " ")
                                   .replacingOccurrences(of: "-", with: " ")
        self.lowercasedBaseName = baseName.lowercased()
        self.parentDirectoryPath = sortedFiles.first?.deletingLastPathComponent().standardizedFileURL.path

        self.preferredPreviewURL = sortedFiles.first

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
        self.formatLabel = parts.isEmpty ? "MEDIA" : parts.joined(separator: " + ")
    }

    // MARK: - Fast Natural Filename Comparator

    /// Zero-allocation ASCII natural comparator matching Finder / `localizedStandardCompare`
    /// for typical camera filenames (`DSCF0142`, `IMG_1024`, `Photo2` < `Photo10`),
    /// delegating to `localizedStandardCompare` only on non-ASCII bytes or exact primary ties.
    nonisolated static func compareBaseNames(_ lhs: PhotoSet, _ rhs: PhotoSet) -> ComparisonResult {
        compareNaturalStrings(lhs.baseName, rhs.baseName)
    }

    nonisolated static func compareNaturalStrings(_ a: String, _ b: String) -> ComparisonResult {
        if a == b { return .orderedSame }
        let ua = Array(a.utf8)
        let ub = Array(b.utf8)
        var i = 0
        var j = 0
        let na = ua.count
        let nb = ub.count
        var hadSubtleTie = false

        @inline(__always) func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }
        @inline(__always) func isAlpha(_ c: UInt8) -> Bool { (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) }
        @inline(__always) func toLower(_ c: UInt8) -> UInt8 { (c >= 0x41 && c <= 0x5A) ? (c &+ 32) : c }

        while i < na && j < nb {
            let ca = ua[i]
            let cb = ub[j]
            if ca >= 0x80 || cb >= 0x80 {
                return a.localizedStandardCompare(b)
            }
            if isDigit(ca) && isDigit(cb) {
                let startA = i
                while i < na && ua[i] == 0x30 { i &+= 1 }
                let sigStartA = i
                while i < na && isDigit(ua[i]) { i &+= 1 }
                let sigLenA = i &- sigStartA

                let startB = j
                while j < nb && ub[j] == 0x30 { j &+= 1 }
                let sigStartB = j
                while j < nb && isDigit(ub[j]) { j &+= 1 }
                let sigLenB = j &- sigStartB

                if sigLenA != sigLenB {
                    return sigLenA < sigLenB ? .orderedAscending : .orderedDescending
                }
                for k in 0..<sigLenA {
                    let da = ua[sigStartA &+ k]
                    let db = ub[sigStartB &+ k]
                    if da != db {
                        return da < db ? .orderedAscending : .orderedDescending
                    }
                }
                if (i &- startA) != (j &- startB) {
                    hadSubtleTie = true
                }
                continue
            }
            // Equal ASCII punctuation/space separator ('_' == '_', '-' == '-'): advance directly.
            if ca == cb && !isAlpha(ca) {
                i &+= 1
                j &+= 1
                continue
            }
            // Differing punctuation (e.g. '-' vs '_', where ICU sorts '_' before '-') or
            // punctuation vs alphanumeric: delegate to ICU so collation matches Finder 100%.
            if (!isAlpha(ca) && !isDigit(ca)) || (!isAlpha(cb) && !isDigit(cb)) {
                return a.localizedStandardCompare(b)
            }
            if isDigit(ca) || isDigit(cb) {
                return ca < cb ? .orderedAscending : .orderedDescending
            }
            let la = toLower(ca)
            let lb = toLower(cb)
            if la != lb {
                return la < lb ? .orderedAscending : .orderedDescending
            }
            if ca != cb {
                hadSubtleTie = true
            }
            i &+= 1
            j &+= 1
        }
        if i == na && j == nb {
            return hadSubtleTie ? a.localizedStandardCompare(b) : .orderedSame
        }
        if hadSubtleTie {
            return a.localizedStandardCompare(b)
        }
        return i == na ? .orderedAscending : .orderedDescending
    }

    // MARK: - Hashable / Equatable

    nonisolated static func == (lhs: PhotoSet, rhs: PhotoSet) -> Bool {
        lhs.id == rhs.id &&
        lhs.editPath == rhs.editPath &&
        lhs.fxEditPath == rhs.fxEditPath &&
        lhs.sidecarConflicts == rhs.sidecarConflicts &&
        lhs.isSelected == rhs.isSelected &&
        lhs.rating == rhs.rating &&
        lhs.pick == rhs.pick
    }

    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(editPath)
        hasher.combine(fxEditPath)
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
        case "raf", "raw":
            return 2
        default:
            return 3
        }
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
