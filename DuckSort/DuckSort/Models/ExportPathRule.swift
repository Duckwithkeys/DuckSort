//
//  ExportPathRule.swift
//  PhotomatorSort
//
//  Folder rules used to build the destination path for a photo during
//  copy, move, or JPEG export. Rules are an ordered list of components.
//  Each component contributes one folder level beneath the base destination.
//

import Foundation

enum ExportPathComponent: Codable, Hashable, Identifiable, Sendable {
    case cameraModel
    case lensModel
    case captureDate
    case tagCategory(UUID)        // category id
    case customText(String)
    case year
    case month
    case day
    case camera
    case lens
    case iso
    case aperture
    case shutterSpeed
    case ratingStars
    case flagStatus
    case primaryTag

    var id: String {
        switch self {
        case .cameraModel:            return "cameraModel"
        case .lensModel:              return "lensModel"
        case .captureDate:            return "captureDate"
        case .tagCategory(let id):    return "tagCategory:\(id.uuidString)"
        case .customText(let text):   return "customText:\(text)"
        case .year:                   return "year"
        case .month:                  return "month"
        case .day:                    return "day"
        case .camera:                 return "camera"
        case .lens:                   return "lens"
        case .iso:                    return "iso"
        case .aperture:               return "aperture"
        case .shutterSpeed:           return "shutterSpeed"
        case .ratingStars:            return "ratingStars"
        case .flagStatus:             return "flagStatus"
        case .primaryTag:             return "primaryTag"
        }
    }

    var displayName: String {
        switch self {
        case .cameraModel:            return "Camera"
        case .lensModel:              return "Lens"
        case .captureDate:            return "Full Date (YYYY-MM-DD)"
        case .tagCategory:            return "Tag Category"
        case .customText:             return "Custom Text"
        case .year:                   return "Year"
        case .month:                  return "Month"
        case .day:                    return "Day"
        case .camera:                 return "Camera"
        case .lens:                   return "Lens"
        case .iso:                    return "ISO"
        case .aperture:               return "Aperture"
        case .shutterSpeed:           return "Shutter Speed"
        case .ratingStars:            return "Rating"
        case .flagStatus:             return "Flag Status"
        case .primaryTag:             return "Primary Tag"
        }
    }

    var systemImage: String {
        switch self {
        case .cameraModel:            return "camera"
        case .lensModel:              return "camera.macro"
        case .captureDate:            return "calendar"
        case .tagCategory:            return "tag"
        case .customText:             return "textformat"
        case .year:                   return "calendar.badge.clock"
        case .month:                  return "calendar.badge.plus"
        case .day:                    return "calendar"
        case .camera:                 return "camera.fill"
        case .lens:                   return "camera.aperture"
        case .iso:                    return "slider.horizontal.3"
        case .aperture:               return "f.circle"
        case .shutterSpeed:           return "timer"
        case .ratingStars:            return "star"
        case .flagStatus:             return "flag"
        case .primaryTag:             return "tag.fill"
        }
    }
}

struct ExportPathRule: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var components: [ExportPathComponent]
    var sortOriginals: Bool
    var originalsFlatFolderSuffix: String
    var exportDevelopedCompanion: Bool
    var exportDevelopedSorted: Bool
    var exportDevelopedFlat: Bool
    var developedFolderSuffix: String
    var developedFlatFolderSuffix: String
    var developedBaseSubfolder: String
    var developedFileSuffix: String
    var developedPlaceNextToOriginals: Bool
    var developedFormat: String
    var developedQuality: Int
    var embedXMPInDeveloped: Bool

    init(
        id: UUID = UUID(),
        name: String = "Untitled Rule",
        components: [ExportPathComponent] = [],
        sortOriginals: Bool = true,
        originalsFlatFolderSuffix: String = "",
        exportDevelopedCompanion: Bool = false,
        exportDevelopedSorted: Bool = true,
        exportDevelopedFlat: Bool = false,
        developedFolderSuffix: String = " Edited",
        developedFlatFolderSuffix: String = " Edited",
        developedBaseSubfolder: String = "",
        developedFileSuffix: String = "",
        developedPlaceNextToOriginals: Bool = false,
        developedFormat: String = "jpg",
        developedQuality: Int = 92,
        embedXMPInDeveloped: Bool = true
    ) {
        self.id = id
        self.name = name
        self.components = components
        self.sortOriginals = sortOriginals
        self.originalsFlatFolderSuffix = originalsFlatFolderSuffix
        self.exportDevelopedCompanion = exportDevelopedCompanion
        self.exportDevelopedSorted = exportDevelopedSorted
        self.exportDevelopedFlat = exportDevelopedFlat
        self.developedFolderSuffix = developedFolderSuffix
        self.developedFlatFolderSuffix = developedFlatFolderSuffix
        self.developedBaseSubfolder = developedBaseSubfolder
        self.developedFileSuffix = developedFileSuffix
        self.developedPlaceNextToOriginals = developedPlaceNextToOriginals
        self.developedFormat = developedFormat
        self.developedQuality = developedQuality
        self.embedXMPInDeveloped = embedXMPInDeveloped
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, components, sortOriginals, originalsFlatFolderSuffix
        case exportDevelopedCompanion, exportDevelopedSorted, exportDevelopedFlat
        case developedFolderSuffix, developedFlatFolderSuffix, developedBaseSubfolder
        case developedFileSuffix, developedPlaceNextToOriginals, developedFormat, developedQuality, embedXMPInDeveloped
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        components = try c.decode([ExportPathComponent].self, forKey: .components)
        sortOriginals = try c.decodeIfPresent(Bool.self, forKey: .sortOriginals) ?? true
        originalsFlatFolderSuffix = try c.decodeIfPresent(String.self, forKey: .originalsFlatFolderSuffix) ?? ""
        exportDevelopedCompanion = try c.decodeIfPresent(Bool.self, forKey: .exportDevelopedCompanion) ?? false
        exportDevelopedSorted = try c.decodeIfPresent(Bool.self, forKey: .exportDevelopedSorted) ?? true
        exportDevelopedFlat = try c.decodeIfPresent(Bool.self, forKey: .exportDevelopedFlat) ?? false
        developedFolderSuffix = try c.decodeIfPresent(String.self, forKey: .developedFolderSuffix) ?? " Edited"
        developedFlatFolderSuffix = try c.decodeIfPresent(String.self, forKey: .developedFlatFolderSuffix) ?? " Edited"
        developedBaseSubfolder = try c.decodeIfPresent(String.self, forKey: .developedBaseSubfolder) ?? ""
        developedFileSuffix = try c.decodeIfPresent(String.self, forKey: .developedFileSuffix) ?? ""
        developedPlaceNextToOriginals = try c.decodeIfPresent(Bool.self, forKey: .developedPlaceNextToOriginals) ?? false
        developedFormat = try c.decodeIfPresent(String.self, forKey: .developedFormat) ?? "jpg"
        developedQuality = try c.decodeIfPresent(Int.self, forKey: .developedQuality) ?? 92
        embedXMPInDeveloped = try c.decodeIfPresent(Bool.self, forKey: .embedXMPInDeveloped) ?? true
    }

    var hasDevelopedExports: Bool {
        exportDevelopedCompanion && (exportDevelopedSorted || exportDevelopedFlat)
    }

    static let defaultRule: ExportPathRule = ExportPathRule(
        name: "Camera / People / Scene / Action",
        components: [.cameraModel, .tagCategory(UUID()), .tagCategory(UUID()), .tagCategory(UUID())]
    )
}

// MARK: - Router

enum ExportPathRouter {
    /// Resolves an optional user-configured relative subfolder inside `baseDestination`.
    /// Every path segment is sanitized so the result always stays inside `baseDestination`.
    static func developedRoot(
        baseDestination: URL,
        baseSubfolder: String
    ) -> URL {
        let trimmed = baseSubfolder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return baseDestination }
        var url = baseDestination
        for rawSeg in trimmed.split(separator: "/") {
            let clean = FilenameSanitizer.clean(String(rawSeg), fallback: "")
            guard !clean.isEmpty, clean != ".", clean != ".." else { continue }
            url = url.appendingPathComponent(clean, isDirectory: true)
        }
        return url
    }

    static func developedDestinationFolder(
        for originalFolder: URL,
        relativeTo baseDestination: URL,
        suffix: String,
        placeNextToOriginals: Bool,
        baseSubfolder: String = ""
    ) -> URL {
        if placeNextToOriginals {
            return originalFolder
        }
        return developedCompanionFolder(
            for: originalFolder,
            relativeTo: baseDestination,
            suffix: suffix,
            baseSubfolder: baseSubfolder
        )
    }

    static func developedFilename(baseName: String, fileSuffix: String, format: String) -> String {
        let cleanSuffix = fileSuffix
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        return "\(baseName)\(cleanSuffix).\(format)"
    }

    private static func relativeComponents(
        of originalFolder: URL,
        under baseDestination: URL
    ) -> [String] {
        let baseComps = baseDestination.standardizedFileURL.pathComponents
        let origComps = originalFolder.standardizedFileURL.pathComponents
        if origComps.count >= baseComps.count, Array(origComps.prefix(baseComps.count)) == baseComps {
            return Array(origComps.dropFirst(baseComps.count))
        }
        return []
    }

    /// Combines a folder name and user-entered suffix cleanly. Automatically
    /// inserts a single space when the suffix begins with a word character
    /// (e.g. `"Test export"` + `"RAW's"` -> `"Test export RAW's"`), while
    /// preserving explicit separators like `"_edited"` or `"-edited"` and
    /// avoiding double spaces if the user typed a leading space.
    static func appendFolderSuffix(_ base: String, suffix: String) -> String {
        let trimmed = suffix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }
        if let first = trimmed.first, first.isLetter || first.isNumber {
            return "\(base) \(trimmed)"
        }
        return "\(base)\(trimmed)"
    }

    /// Computes the sorted developed folder for a routed original folder, ALWAYS
    /// staying inside `baseDestination`:
    /// - If `originalFolder` has 2+ levels beneath `baseDestination` (e.g. `Soccer 2026/Game One/Cash`),
    ///   appends `suffix` to the top subfolder (`Soccer 2026/Game One Edited/Cash`).
    /// - If `originalFolder` has 0 or 1 level beneath `baseDestination` (e.g. `Game One/Cash`),
    ///   creates a subfolder inside `baseDestination` (`Game One/Edited/Cash`) so exports never escape
    ///   the destination the user chose.
    static func developedCompanionFolder(
        for originalFolder: URL,
        relativeTo baseDestination: URL,
        suffix: String,
        baseSubfolder: String = ""
    ) -> URL {
        let cleanSuffix = suffix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Edited" : suffix
        let root = developedRoot(baseDestination: baseDestination, baseSubfolder: baseSubfolder)
        let relComps = relativeComponents(of: originalFolder, under: baseDestination)

        if relComps.count >= 2 {
            let combined = appendFolderSuffix(relComps[0], suffix: cleanSuffix)
            let topFolder = FilenameSanitizer.clean(combined, fallback: relComps[0] + " Edited")
            var url = root.appendingPathComponent(topFolder, isDirectory: true)
            for seg in relComps.dropFirst() {
                url = url.appendingPathComponent(seg, isDirectory: true)
            }
            return url
        } else {
            let folderName = FilenameSanitizer.clean(
                cleanSuffix.trimmingCharacters(in: .whitespacesAndNewlines),
                fallback: "Edited"
            )
            var url = root.appendingPathComponent(folderName, isDirectory: true)
            for seg in relComps {
                url = url.appendingPathComponent(seg, isDirectory: true)
            }
            return url
        }
    }

    /// Computes the flat, deduplicated developed folder (1 copy per photo, ideal for
    /// Apple Photos import), ALWAYS staying inside `baseDestination`:
    /// - If `originalFolder` has 2+ levels beneath `baseDestination` (e.g. `Soccer 2026/Game One/Cash`),
    ///   resolves to `Soccer 2026/Game One<suffix>` (dropping inner per-person folders).
    /// - If `originalFolder` has 0 or 1 level beneath `baseDestination` (e.g. `Game One/Cash`),
    ///   resolves to `Game One/<trimmed suffix>` inside `baseDestination`.
    static func developedFlatFolder(
        for originalFolder: URL,
        relativeTo baseDestination: URL,
        suffix: String,
        baseSubfolder: String = ""
    ) -> URL {
        let cleanSuffix = suffix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Edited" : suffix
        let root = developedRoot(baseDestination: baseDestination, baseSubfolder: baseSubfolder)
        let relComps = relativeComponents(of: originalFolder, under: baseDestination)

        if relComps.count >= 2 {
            let combined = appendFolderSuffix(relComps[0], suffix: cleanSuffix)
            let topFolder = FilenameSanitizer.clean(combined, fallback: relComps[0] + " Edited")
            return root.appendingPathComponent(topFolder, isDirectory: true)
        } else {
            let folderName = FilenameSanitizer.clean(
                cleanSuffix.trimmingCharacters(in: .whitespacesAndNewlines),
                fallback: "Edited"
            )
            return root.appendingPathComponent(folderName, isDirectory: true)
        }
    }

    /// Computes the flat originals folder when `sortOriginals == false`, keeping
    /// one copy of each original family (RAW, JPEG, .duckdevelop, .photo-edit, .xmp)
    /// inside `baseDestination` with zero multi-person duplicates.
    static func originalsFlatFolder(
        for firstRoutedFolder: URL,
        relativeTo baseDestination: URL,
        suffix: String
    ) -> URL {
        let relComps = relativeComponents(of: firstRoutedFolder, under: baseDestination)
        let trimmedSuffix = suffix.trimmingCharacters(in: .whitespacesAndNewlines)

        if relComps.count >= 2 {
            let rawName = trimmedSuffix.isEmpty ? relComps[0] : appendFolderSuffix(relComps[0], suffix: suffix)
            let topFolder = FilenameSanitizer.clean(rawName, fallback: relComps[0])
            return baseDestination.appendingPathComponent(topFolder, isDirectory: true)
        } else {
            let folderName = FilenameSanitizer.clean(
                trimmedSuffix.isEmpty ? "Originals" : trimmedSuffix,
                fallback: "Originals"
            )
            return baseDestination.appendingPathComponent(folderName, isDirectory: true)
        }
    }

    /// Computes destination folder(s) for originals (RAW, JPEG, sidecars).
    /// When `sortOriginals` is `false`, collapses into a single flat folder per
    /// photo so large RAWs and edit sidecars are never duplicated across people.
    static func originalDestinationFolders(
        base: URL,
        rule: [ExportPathComponent],
        sortOriginals: Bool,
        originalsFlatFolderSuffix: String = "",
        metadata: MetadataSnapshot,
        assignedTags: [CustomTag],
        categoryNameProvider: (UUID) -> String?,
        dateFolderFormatter: (Date) -> String = defaultDateFolderFormatter
    ) -> [URL] {
        let routed = destinationFolders(
            base: base,
            rule: rule,
            metadata: metadata,
            assignedTags: assignedTags,
            categoryNameProvider: categoryNameProvider,
            dateFolderFormatter: dateFolderFormatter
        )
        guard !sortOriginals, let first = routed.first else {
            return routed
        }
        return [originalsFlatFolder(for: first, relativeTo: base, suffix: originalsFlatFolderSuffix)]
    }

    /// Build a destination folder for a single photo by walking the rule's components.
    /// Tag categories are resolved using `categoryNameProvider` (category id -> name).
    static func destinationFolders(
        base: URL,
        rule: [ExportPathComponent],
        metadata: MetadataSnapshot,
        assignedTags: [CustomTag],
        categoryNameProvider: (UUID) -> String?,
        dateFolderFormatter: (Date) -> String = defaultDateFolderFormatter
    ) -> [URL] {
        var currentFolders: [URL] = [base]

        for component in rule {
            var nextFolders: [URL] = []
            for folder in currentFolders {
                switch component {
                case .cameraModel:
                    let name = FilenameSanitizer.clean(
                        metadata.cameraModel ?? "",
                        fallback: "Unknown Camera"
                    )
                    nextFolders.append(folder.appendingPathComponent(name))

                case .lensModel:
                    let name = FilenameSanitizer.clean(
                        metadata.lensModel ?? "",
                        fallback: "Unknown Lens"
                    )
                    nextFolders.append(folder.appendingPathComponent(name))

                case .captureDate:
                    let name: String
                    if let date = metadata.captureDate {
                        name = dateFolderFormatter(date)
                    } else {
                        name = "Unknown Date"
                    }
                    nextFolders.append(folder.appendingPathComponent(name))

                case .tagCategory(let categoryID):
                    // The category name comes from an imported tag pack or
                    // user-typed text with no other sanitizer in the chain
                    // (Finding 2); unlike the sibling cases above, this is
                    // the only unsanitized attacker-influenced component
                    // builder in this switch.
                    let categoryName = FilenameSanitizer.clean(
                        categoryNameProvider(categoryID) ?? "",
                        fallback: "Uncategorized"
                    )
                    let matching = assignedTags
                        .filter { $0.categoryID == categoryID }
                        .map { FilenameSanitizer.clean($0.name, fallback: "Unnamed") }

                    if matching.isEmpty {
                        nextFolders.append(folder.appendingPathComponent("No \(categoryName)"))
                    } else {
                        for tag in matching {
                            nextFolders.append(folder.appendingPathComponent(tag))
                        }
                    }

                case .customText(let text):
                    let cleaned = FilenameSanitizer.clean(text, fallback: "")
                    if !cleaned.isEmpty {
                        nextFolders.append(folder.appendingPathComponent(cleaned))
                    } else {
                        nextFolders.append(folder)
                    }

                case .year:
                    let name: String
                    if let date = metadata.captureDate {
                        name = String(format: "%04d", Calendar.current.component(.year, from: date))
                    } else {
                        name = "Unknown Year"
                    }
                    nextFolders.append(folder.appendingPathComponent(name))

                case .month:
                    let name: String
                    if let date = metadata.captureDate {
                        name = String(format: "%02d", Calendar.current.component(.month, from: date))
                    } else {
                        name = "Unknown Month"
                    }
                    nextFolders.append(folder.appendingPathComponent(name))

                case .day:
                    let name: String
                    if let date = metadata.captureDate {
                        name = String(format: "%02d", Calendar.current.component(.day, from: date))
                    } else {
                        name = "Unknown Day"
                    }
                    nextFolders.append(folder.appendingPathComponent(name))

                case .camera:
                    let name = FilenameSanitizer.clean(
                        metadata.cameraModel ?? "",
                        fallback: "Unknown Camera"
                    )
                    nextFolders.append(folder.appendingPathComponent(name))

                case .lens:
                    let name = FilenameSanitizer.clean(
                        metadata.lensModel ?? "",
                        fallback: "Unknown Lens"
                    )
                    nextFolders.append(folder.appendingPathComponent(name))

                case .iso:
                    let name: String
                    if let iso = metadata.iso {
                        name = "ISO \(iso)"
                    } else {
                        name = "Unknown ISO"
                    }
                    nextFolders.append(folder.appendingPathComponent(name))

                case .aperture:
                    let name: String
                    if let aperture = metadata.aperture {
                        let valStr = aperture.truncatingRemainder(dividingBy: 1) == 0
                            ? String(format: "%.0f", aperture)
                            : String(format: "%.1f", aperture)
                        name = "f\(valStr)"
                    } else {
                        name = "Unknown Aperture"
                    }
                    nextFolders.append(folder.appendingPathComponent(name))

                case .shutterSpeed:
                    let name: String
                    if let value = metadata.shutterSpeed, value > 0, value.isFinite {
                        if value >= 1 {
                            name = String(format: "%.1fs", value)
                        } else if value >= 1e-6 {
                            name = "1-\(Int(round(1.0 / value)))s"
                        } else {
                            name = "Unknown Shutter Speed"
                        }
                    } else {
                        name = "Unknown Shutter Speed"
                    }
                    nextFolders.append(folder.appendingPathComponent(name))

                case .ratingStars:
                    let rating = metadata.rating ?? 0
                    nextFolders.append(folder.appendingPathComponent("\(rating)_stars"))

                case .flagStatus:
                    let flag = metadata.pick ?? 0
                    let name: String
                    if flag == 1 {
                        name = "Flagged"
                    } else if flag == -1 {
                        name = "Rejected"
                    } else {
                        name = "Unflagged"
                    }
                    nextFolders.append(folder.appendingPathComponent(name))

                case .primaryTag:
                    let name = FilenameSanitizer.clean(
                        assignedTags.first?.name ?? "",
                        fallback: "Untagged"
                    )
                    nextFolders.append(folder.appendingPathComponent(name))
                }
            }
            currentFolders = nextFolders
        }

        return currentFolders
    }

    /// Pretty-print a rule for the configuration UI.
    static func describe(
        _ rule: [ExportPathComponent],
        categoryNameProvider: (UUID) -> String?
    ) -> String {
        rule.map { component in
            switch component {
            case .cameraModel:            return "Camera"
            case .lensModel:              return "Lens"
            case .captureDate:            return "Date (YYYY-MM-DD)"
            case .tagCategory(let id):
                return categoryNameProvider(id) ?? "Tag"
            case .customText(let text):   return text
            case .year:                   return "Year"
            case .month:                  return "Month"
            case .day:                    return "Day"
            case .camera:                 return "Camera"
            case .lens:                   return "Lens"
            case .iso:                    return "ISO"
            case .aperture:               return "Aperture"
            case .shutterSpeed:           return "Shutter"
            case .ratingStars:            return "Rating"
            case .flagStatus:             return "Flag"
            case .primaryTag:             return "Primary Tag"
            }
        }.joined(separator: " / ")
    }

    /// Cached DateFormatter shared across every routed photo. DateFormatter
    /// creation is ~50–100µs per call; allocating one per photo on a 5,000
    /// photo transfer would cost ~0.25–0.5s for no good reason.
    private static let cachedDateFolderFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func defaultDateFolderFormatter(_ date: Date) -> String {
        cachedDateFolderFormatter.string(from: date)
    }
}
