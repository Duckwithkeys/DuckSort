//
//  XMPTaggingService.swift
//  PhotomatorSort
//
//  Reads and writes custom user tag keywords into XMP sidecar files
//  (one .xmp per media file in a PhotoSet). Writes dc:subject keywords
//  using the human-readable tag names so they appear in any DAM / editor
//  that reads standard XMP.
//
//  Performance notes (applied optimizations):
//  - All NSRegularExpression patterns are pre-compiled once as static
//    `lets` on the type (was 19 inline `try? NSRegularExpression(...)`
//    calls before). See `XMPSchema.Regex`.
//  - This type is a stateless `Sendable struct` (was an `actor`) so the
//    call sites can drop the `await` and sidecar writes run truly in
//    parallel during transfers. PhotoLibraryViewModel.commitTagChange
//    chains tasks sequentially for ordering, so the actor lock was
//    redundant.
//  - `xmpSidecarURLs(for:)` now dedupes incrementally (Set insert) and
//    returns one sorted array, avoiding the old 6-allocation
//    `Array(Set(...))` round-trip.
//  - `escape` and `unescape` are single-pass character scanners
//    (were 4–5 chained `replacingOccurrences` calls each).
//

import CryptoKit
import Foundation
import ImageIO

struct XMPTaggingService: Sendable {

    /// Sidecar paths are derived from media filenames and never pass through
    /// FileScanner, so an attacker-controlled folder can plant a symlink named
    /// IMG_0001.xmp pointing anywhere on disk. attributesOfItem uses lstat and
    /// does not follow links, so this rejects the link itself.
    nonisolated private static func requireRegularSidecar(_ url: URL) throws {
        let type = try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
        guard type == .typeRegular else { throw SidecarError.notRegularFile(url) }
    }

    /// Reads extended attribute metadata digest from file to validate sidecar freshness without full XML parse.
    static func validateFreshness(for url: URL, expectedHash: String) -> Bool {
        let name = "com.ducksort.metadata.hash"
        let path = url.path
        let length = getxattr(path, name, nil, 0, 0, 0)
        guard length > 0 else { return false }
        var data = Data(count: length)
        let result = data.withUnsafeMutableBytes {
            getxattr(path, name, $0.baseAddress, length, 0, 0)
        }
        guard result >= 0, let hashStr = String(data: data, encoding: .utf8) else { return false }
        return hashStr == expectedHash
    }

    static func stampExtendedAttributeHash(_ hashStr: String, to url: URL) {
        let name = "com.ducksort.metadata.hash"
        guard let data = hashStr.data(using: .utf8) else { return }
        let path = url.path
        _ = data.withUnsafeBytes {
            setxattr(path, name, $0.baseAddress, data.count, 0, 0)
        }
    }

    static func deterministicTagHash(_ tagNames: Set<String>) -> String {
        let joined = tagNames.sorted().joined(separator: "\u{1F}")
        let digest = SHA256.hash(data: Data(joined.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Apply the given tag names to every XMP sidecar belonging to the photo set.
    /// Tag names are written as <dc:subject> <rdf:li> entries so apps like
    /// Photomator, Lightroom, and Bridge can read them.
    func applyTagNames(_ tagNames: Set<String>, to photoSet: PhotoSet, metadata: MetadataSnapshot? = nil) throws {
        let urls = try Self.writableSidecars(for: photoSet)
        guard !urls.isEmpty else { return }
        let tagHash = Self.deterministicTagHash(tagNames)
        for url in urls {
            try writeSidecar(tagNames: tagNames, to: url, metadata: metadata)
            Self.stampExtendedAttributeHash(tagHash, to: url)
        }
    }

    /// Remove tag keywords (<dc:subject>) from the XMP sidecars without unlinking sidecars containing other metadata.
    func clear(for photoSet: PhotoSet) throws {
        let urls = try Self.writableSidecars(for: photoSet)
        for url in urls {
            guard let content = try Self.readExistingSidecar(url) else { continue }
            if let updated = Self.tryRemoveSubject(from: content) {
                try updated.write(to: url, atomically: true, encoding: .utf8)
            }
        }
    }

    /// Update rating + pick values on every sidecar without touching tags.
    /// If a sidecar does not exist yet and a non-nil rating or pick is set, creates a new sidecar seeded with the photo's existing metadata.
    func updatePermanentTags(
        rating: Int?,
        pick: Int?,
        for photoSet: PhotoSet,
        tagNames: Set<String> = [],
        metadata: MetadataSnapshot? = nil
    ) throws {
        let urls = try Self.writableSidecars(for: photoSet)
        guard !urls.isEmpty else { return }

        for url in urls {
            try updateSidecarRatingPick(url: url, rating: rating, pick: pick, tagNames: tagNames, metadata: metadata)
        }
    }

    /// Set the caption (dc:description) on every sidecar belonging to the set.
    /// Pass nil to clear the caption from every sidecar.
    /// If a sidecar does not exist yet and a non-empty caption is set, creates a new sidecar seeded with the photo's existing metadata.
    func updateCaption(
        _ caption: String?,
        for photoSet: PhotoSet,
        tagNames: Set<String> = [],
        metadata: MetadataSnapshot? = nil
    ) throws {
        let urls = try Self.writableSidecars(for: photoSet)
        guard !urls.isEmpty else { return }
        for url in urls {
            try updateSidecarCaption(url: url, caption: caption, tagNames: tagNames, metadata: metadata)
        }
    }

    /// Read tags, rating, pick, and description from a sidecar if it exists.
    func readSidecarData(from photoSet: PhotoSet) -> (tags: Set<String>, rating: Int?, pick: Int?, description: String?) {
        for url in Self.xmpSidecarURLs(for: photoSet) {
            if let data = readDataFromXMP(at: url) {
                return data
            }
        }
        return ([], nil, nil, nil)
    }

    // MARK: - Sidecar URLs

    nonisolated static func hasConflictingSidecars(_ file: URL) -> Bool {
        sidecarExists(file.appendingPathExtension("xmp")) && sidecarExists(exportSidecarURL(for: file))
    }

    nonisolated static func mediaSidecars(for photoSet: PhotoSet) throws -> [URL: URL] {
        var matches: [URL: URL] = [:]
        let groups = Dictionary(grouping: photoSet.mediaFiles, by: exportSidecarURL(for:))
        for (shared, files) in groups {
            let specific = files.filter { sidecarExists($0.appendingPathExtension("xmp")) }
            if let first = specific.first {
                guard !sidecarExists(shared) else { throw SidecarError.conflict(first) }
                for file in specific { matches[file] = file.appendingPathExtension("xmp") }
            } else {
                for file in files { matches[file] = shared }
            }
        }
        return matches
    }

    // Only a missing path allows fallback. Let the reader/writer reject unsafe
    // or inaccessible entries, including dangling symbolic links.
    nonisolated private static func sidecarExists(_ url: URL) -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            return true
        } catch CocoaError.fileReadNoSuchFile {
            return false
        } catch {
            return true
        }
    }

    nonisolated static func xmpSidecarURLs(for photoSet: PhotoSet) -> [URL] {
        // Ambiguous packets contribute no metadata until the user resolves them.
        (try? writableSidecars(for: photoSet)) ?? []
    }

    nonisolated private static func writableSidecars(for photoSet: PhotoSet) throws -> [URL] {
        var result = Set(try mediaSidecars(for: photoSet).values)
        if let editPath = photoSet.editPath {
            let editSidecar = editPath.deletingLastPathComponent()
                .appendingPathComponent(photoSet.baseName)
                .appendingPathExtension("xmp")
            if !photoSet.mediaFiles.contains(where: { exportSidecarURL(for: $0) == editSidecar }) {
                result.insert(editSidecar)
            }
        }
        return result.sorted { $0.path < $1.path }
    }

    // MARK: - Write

    private func writeSidecar(tagNames: Set<String>, to url: URL, metadata: MetadataSnapshot? = nil) throws {
        let sortedNames = tagNames.sorted()
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        let existingContent = try Self.readExistingSidecar(url)

        if sortedNames.isEmpty {
            if let existingContent, let updated = Self.tryRemoveSubject(from: existingContent) {
                try updated.write(to: url, atomically: true, encoding: .utf8)
            }
            return
        }

        let keywords = sortedNames
            .map { "<rdf:li>\(Self.escape($0))</rdf:li>" }
            .joined(separator: "\n                  ")

        let subjectBlock = """
        <dc:subject>
                <rdf:Bag>
                  \(keywords)
                </rdf:Bag>
              </dc:subject>
        """

        if let existingContent, let mergedXMP = Self.tryMergeSubject(subjectBlock, into: existingContent) {
            try mergedXMP.write(to: url, atomically: true, encoding: .utf8)
            return
        }

        let payload = SidecarPayload(
            tagNames: tagNames,
            capture: metadata ?? MetadataSnapshot(),
            iptc: IPTCMetadata()
        )
        let xmp = Self.exportXMP(payload)
        try xmp.write(to: url, atomically: true, encoding: .utf8)
    }

    nonisolated private static func tryMergeSubject(_ subjectBlock: String, into content: String) -> String? {
        let range = NSRange(content.startIndex..., in: content)
        if Regex.subjectFull.firstMatch(in: content, options: [], range: range) != nil {
            let escapedTemplate = NSRegularExpression.escapedTemplate(for: subjectBlock)
            return Regex.subjectFull.stringByReplacingMatches(
                in: content, options: [], range: range, withTemplate: escapedTemplate
            )
        }

        if let match = Regex.descriptionTag.firstMatch(in: content, options: [], range: range),
           let matchRange = Range(match.range(at: 1), in: content) {

            let matchedTag = String(content[matchRange])
            if matchedTag.hasSuffix("/>") {
                let openTag = String(matchedTag.dropLast(2)).trimmingCharacters(in: .whitespaces)
                let replacement = "\(openTag)>\n      \(subjectBlock)\n    </rdf:Description>"
                return content.replacingCharacters(in: matchRange, with: replacement)
            } else {
                let replacement = "\(matchedTag)\n      \(subjectBlock)"
                return content.replacingCharacters(in: matchRange, with: replacement)
            }
        }

        return nil
    }

    nonisolated private static func tryRemoveSubject(from content: String) -> String? {
        let range = NSRange(content.startIndex..., in: content)
        guard Regex.subjectRemove.firstMatch(in: content, options: [], range: range) != nil else {
            return nil
        }
        return Regex.subjectRemove.stringByReplacingMatches(in: content, options: [], range: range, withTemplate: "")
    }

    private func updateSidecarRatingPick(
        url: URL,
        rating: Int?,
        pick: Int?,
        tagNames: Set<String>,
        metadata: MetadataSnapshot?
    ) throws {
        let fm = FileManager.default
        guard let content = try Self.readExistingSidecar(url) else {
            guard rating != nil || pick != nil else { return }
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var capture = metadata ?? MetadataSnapshot()
            capture.rating = rating
            capture.pick = pick
            let resolvedTags = tagNames.isEmpty ? capture.keywords : tagNames
            let payload = SidecarPayload(
                tagNames: resolvedTags,
                capture: capture,
                iptc: IPTCMetadata()
            )
            let xmp = Self.exportXMP(payload)
            try xmp.write(to: url, atomically: true, encoding: .utf8)
            return
        }

        var attrs: [String: String] = [:]
        if let rating { attrs["xmp:Rating"] = String(rating) }
        if let pick { attrs["xmpDM:pick"] = String(pick) }
        // The caller supplies both current values. Remove both representations
        // first so a cleared value cannot reappear from a duplicate field.
        func removing(_ patterns: [NSRegularExpression], from xml: String) -> String {
            patterns.reduce(xml) { text, pattern in
                let range = NSRange(text.startIndex..., in: text)
                return pattern.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            }
        }
        var packet = removing([Regex.ratingTag, Regex.pickTag], from: content)
        let range = NSRange(packet.startIndex..., in: packet)
        for match in Regex.descriptionTag.matches(in: packet, range: range).reversed() {
            guard let tagRange = Range(match.range, in: packet) else { continue }
            let tag = removing([Regex.ratingAttr, Regex.pickAttr], from: String(packet[tagRange]))
            packet.replaceSubrange(tagRange, with: tag)
        }
        let updated = Self.mergeAttributes(attrs, into: packet)
        try updated.write(to: url, atomically: true, encoding: .utf8)
    }

    private func updateSidecarCaption(
        url: URL,
        caption: String?,
        tagNames: Set<String>,
        metadata: MetadataSnapshot?
    ) throws {
        let fm = FileManager.default
        guard let content = try Self.readExistingSidecar(url) else {
            let trimmed = caption?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty else { return }
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var capture = metadata ?? MetadataSnapshot()
            capture.caption = trimmed
            let resolvedTags = tagNames.isEmpty ? capture.keywords : tagNames
            let payload = SidecarPayload(
                tagNames: resolvedTags,
                capture: capture,
                iptc: IPTCMetadata()
            )
            let xmp = Self.exportXMP(payload)
            try xmp.write(to: url, atomically: true, encoding: .utf8)
            return
        }
        let updated = Self.mergeDescription(caption, into: content)
        try updated.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Only a missing file permits creating fresh metadata. Existing packets need
    /// a description element for the merge to preserve their other fields.
    nonisolated private static func readExistingSidecar(_ url: URL) throws -> String? {
        do {
            try requireRegularSidecar(url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        let content = try String(contentsOf: url, encoding: .utf8)
        let range = NSRange(content.startIndex..., in: content)
        guard Regex.descriptionTag.firstMatch(in: content, range: range) != nil else {
            throw SidecarError.notXMP(url)
        }
        return content
    }

    // MARK: - Read

    private func readDataFromXMP(at url: URL) -> (tags: Set<String>, rating: Int?, pick: Int?, description: String?)? {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            // Scan-time reads must not follow a symlinked sidecar into an
            // attacker-chosen file.
            do {
                try Self.requireRegularSidecar(url)
            } catch {
                return nil
            }
        }
        guard let content = try? String(contentsOf: url, encoding: .utf8) else { return nil }

        let names = Self.extractKeywords(from: content)
        let rating = Self.extractRating(from: content)
        let pick = Self.extractPick(from: content)
        let description = Self.extractDescription(from: content)

        return (names, rating, pick, description)
    }

    nonisolated static func extractKeywords(from content: String) -> Set<String> {
        var keywords = Set<String>()
        let xmlRange = NSRange(content.startIndex..., in: content)

        // 1. dc:subject
        if let subjectMatch = Regex.subjectContent.firstMatch(in: content, options: [], range: xmlRange),
           let subjectRange = Range(subjectMatch.range(at: 1), in: content) {
            let block = String(content[subjectRange])
            let blockRange = NSRange(block.startIndex..., in: block)
            var count = 0
            Regex.liItem.enumerateMatches(in: block, options: [], range: blockRange) { match, _, _ in
                guard let match, let r = Range(match.range(at: 1), in: block) else { return }
                let cleaned = unescape(String(block[r]))
                if !cleaned.isEmpty {
                    keywords.insert(cleaned)
                    count += 1
                }
            }
            // Fallback for simple string in <dc:subject> (e.g., <dc:subject>Team, Soccer</dc:subject>)
            if count == 0 {
                let cleanedBlock = unescape(block.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
                if !cleanedBlock.isEmpty {
                    let parts = cleanedBlock.components(separatedBy: CharacterSet(charactersIn: ",;"))
                    for part in parts {
                        let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { keywords.insert(trimmed) }
                    }
                }
            }
        }

        // 2. lr:hierarchicalSubject (Lightroom hierarchical tags e.g. "Places|Europe|Paris")
        if let lrMatch = Regex.lrHierarchical.firstMatch(in: content, options: [], range: xmlRange),
           let lrRange = Range(lrMatch.range(at: 1), in: content) {
            let block = String(content[lrRange])
            let blockRange = NSRange(block.startIndex..., in: block)
            Regex.liItem.enumerateMatches(in: block, options: [], range: blockRange) { match, _, _ in
                guard let match, let r = Range(match.range(at: 1), in: block) else { return }
                let cleaned = unescape(String(block[r]))
                if !cleaned.isEmpty {
                    keywords.insert(cleaned)
                    if let leaf = cleaned.split(separator: "|").last {
                        let trimmedLeaf = leaf.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmedLeaf.isEmpty {
                            keywords.insert(trimmedLeaf)
                        }
                    }
                }
            }
        }

        return keywords
    }

    nonisolated static func extractRating(from content: String) -> Int? {
        let range = NSRange(content.startIndex..., in: content)
        if let match = Regex.ratingAttr.firstMatch(in: content, options: [], range: range),
           let r = Range(match.range(at: 1), in: content),
           let val = Int(content[r]) {
            return val
        }
        if let match = Regex.ratingTag.firstMatch(in: content, options: [], range: range),
           let r = Range(match.range(at: 1), in: content),
           let val = Int(content[r]) {
            return val
        }
        return nil
    }

    nonisolated static func extractPick(from content: String) -> Int? {
        let range = NSRange(content.startIndex..., in: content)
        if let match = Regex.pickAttr.firstMatch(in: content, options: [], range: range),
           let r = Range(match.range(at: 1), in: content),
           let val = Int(content[r]) {
            return val
        }
        if let match = Regex.pickTag.firstMatch(in: content, options: [], range: range),
           let r = Range(match.range(at: 1), in: content),
           let val = Int(content[r]) {
            return val
        }
        return nil
    }

    nonisolated static func extractDescription(from content: String) -> String? {
        let range = NSRange(content.startIndex..., in: content)
        if Regex.descriptionSelfClosing.firstMatch(in: content, options: [], range: range) != nil {
            return ""
        }
        if let match = Regex.descriptionBody.firstMatch(in: content, options: [], range: range),
           match.numberOfRanges >= 2,
           let captureRange = Range(match.range(at: 1), in: content) {
            var raw = String(content[captureRange])
            let rawRange = NSRange(raw.startIndex..., in: raw)
            if let liMatch = Regex.liItem.firstMatch(in: raw, options: [], range: rawRange),
               let liRange = Range(liMatch.range(at: 1), in: raw) {
                raw = String(raw[liRange])
            }
            let cleaned = unescape(raw)
            return cleaned.isEmpty ? nil : cleaned
        }
        return nil
    }

    // MARK: - Export sidecars

    /// Destination sidecar URL for a media file (BASENAME.xmp).
    nonisolated static func exportSidecarURL(for fileURL: URL) -> URL {
        fileURL.deletingPathExtension().appendingPathExtension("xmp")
    }

    /// Write an export sidecar beside a destination media file, recording both
    /// custom tag keywords and capture metadata. If a source sidecar exists, we
    /// load it and merge the new metadata, preserving all other existing tags (like ratings).
    func writeExportSidecar(
        _ payload: SidecarPayload,
        besideDestinationFile fileURL: URL,
        mergingSourceSidecar sourceSidecarURL: URL? = nil,
        usesFullFilename: Bool = false,
        exclusive: Bool = false
    ) throws {
        let url = usesFullFilename ? fileURL.appendingPathExtension("xmp") : Self.exportSidecarURL(for: fileURL)
        let fm = FileManager.default
        try fm.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )

        let originalXMP = try sourceSidecarURL.flatMap(Self.readExistingSidecar)

        if fm.fileExists(atPath: url.path) {
            // The destination sidecar path could itself already be a
            // symlink (e.g. re-exporting into a previously planted folder);
            // refuse to clobber it via rename-over.
            try Self.requireRegularSidecar(url)
        }

        let finalXMP: String
        if let originalXMP {
            finalXMP = Self.mergePayload(payload, into: originalXMP)
        } else {
            finalXMP = Self.exportXMP(payload)
        }

        try Data(finalXMP.utf8).write(to: url, options: exclusive ? .withoutOverwriting : .atomic)
    }

    /// Merge custom tag keywords into a CGImage properties dictionary as IPTC
    /// Keywords, for embedding in a re-encoded JPEG. Returns the dictionary
    /// unchanged when there are no tags.
    nonisolated static func mergingKeywords(
        _ tagNames: Set<String>,
        into properties: [CFString: Any]
    ) -> [CFString: Any] {
        guard !tagNames.isEmpty else { return properties }
        var result = properties
        var iptc = (result[kCGImagePropertyIPTCDictionary] as? [CFString: Any]) ?? [:]
        iptc[kCGImagePropertyIPTCKeywords] = tagNames.sorted()
        result[kCGImagePropertyIPTCDictionary] = iptc
        return result
    }

    nonisolated static func mergePayload(_ payload: SidecarPayload, into content: String) -> String {
        var updated = content
        let sortedNames = payload.tagNames.sorted()
        if !sortedNames.isEmpty {
            let keywords = sortedNames
                .map { "<rdf:li>\(escape($0))</rdf:li>" }
                .joined(separator: "\n                ")
            let subjectBlock = """
            <dc:subject>
                    <rdf:Bag>
                      \(keywords)
                    </rdf:Bag>
                  </dc:subject>
            """

            if let merged = tryMergeSubjectStatic(subjectBlock, into: updated) {
                updated = merged
            }
        }

        var attrs: [String: String] = [:]
        if let v = payload.capture.cameraModel { attrs["tiff:Model"] = v }
        if let v = payload.capture.lensModel { attrs["exif:LensModel"] = v }
        if let v = payload.capture.aperture { attrs["exif:FNumber"] = formatNumber(v) }
        if let v = payload.capture.shutterSpeed { attrs["exif:ExposureTime"] = formatNumber(v) }
        if let v = payload.capture.iso { attrs["exif:ISOSpeedRatings"] = String(v) }
        if let date = payload.capture.captureDate { attrs["exif:DateTimeOriginal"] = iso8601.string(from: date) }
        if let rating = payload.capture.rating { attrs["xmp:Rating"] = String(rating) }
        if let pick = payload.capture.pick { attrs["xmpDM:pick"] = String(pick) }

        updated = mergeAttributes(attrs, into: updated)

        if let caption = payload.capture.caption {
            updated = mergeDescription(caption, into: updated)
        }

        if payload.iptc != IPTCMetadata() {
            updated = mergeIPTC(payload.iptc, into: updated)
        }

        return updated
    }

    /// Insert, replace, or remove the <dc:description> element in existing XMP content.
    /// Pass nil to remove the description entirely.
    nonisolated static func mergeDescription(_ description: String?, into content: String) -> String {
        var updated = content
        let bodyRange = NSRange(updated.startIndex..., in: updated)
        if Regex.descriptionBody.firstMatch(in: updated, options: [], range: bodyRange) != nil {
            updated = Regex.descriptionBody.stringByReplacingMatches(
                in: updated, options: [], range: bodyRange, withTemplate: ""
            )
        }
        let selfClosingRange = NSRange(updated.startIndex..., in: updated)
        if Regex.descriptionSelfClosing.firstMatch(in: updated, options: [], range: selfClosingRange) != nil {
            updated = Regex.descriptionSelfClosing.stringByReplacingMatches(
                in: updated, options: [], range: selfClosingRange, withTemplate: ""
            )
        }

        guard let description, !description.isEmpty else { return updated }

        let cleaned = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return updated }

        let escaped = escape(cleaned)
        let descriptionBlock = "<dc:description>\n        \(escaped)\n      </dc:description>"

        let closeRange = NSRange(updated.startIndex..., in: updated)
        if let match = Regex.rdfDescriptionClose.firstMatch(in: updated, options: [], range: closeRange),
           let r = Range(match.range, in: updated) {
            updated.replaceSubrange(r, with: "  \(descriptionBlock)\n    </rdf:Description>")
            return updated
        }

        updated += "\n\(descriptionBlock)\n"
        return updated
    }

    /// Insert / replace / remove the IPTC creator, rights, contact, and
    /// usage-terms elements inside an existing XMP packet. Empty fields
    /// are skipped; existing matching elements are replaced so the user's
    /// current settings always win on a re-export.
    nonisolated static func mergeIPTC(_ iptc: IPTCMetadata, into content: String) -> String {
        var updated = content

        let namespacesToDeclare: [(String, String)] = [
            ("xmlns:Iptc4xmpCore", "http://iptc.org/std/Iptc4xmpCore/2008-02-29/"),
            ("xmlns:xmpRights", "http://ns.adobe.com/xap/1.0/rights/")
        ]
        let range = NSRange(updated.startIndex..., in: updated)
        if let match = Regex.descriptionTag.firstMatch(in: updated, options: [], range: range),
           let r = Range(match.range(at: 1), in: updated) {
            var openingTag = String(updated[r])
            for (prefix, uri) in namespacesToDeclare where !openingTag.contains(prefix) {
                if openingTag.hasSuffix("/>") {
                    openingTag = openingTag.replacingOccurrences(of: "/>", with: " \(prefix)=\"\(uri)\"/>")
                } else if openingTag.hasSuffix(">") {
                    openingTag = openingTag.replacingOccurrences(of: ">", with: " \(prefix)=\"\(uri)\">")
                }
            }
            updated.replaceSubrange(r, with: openingTag)
        }

        func upsert(replacingPattern: NSRegularExpression, element: String) {
            let r = NSRange(updated.startIndex..., in: updated)
            if replacingPattern.firstMatch(in: updated, options: [], range: r) != nil {
                let escapedTemplate = NSRegularExpression.escapedTemplate(for: element)
                updated = replacingPattern.stringByReplacingMatches(
                    in: updated, options: [], range: r, withTemplate: escapedTemplate
                )
                return
            }
            if let match = Regex.rdfDescriptionClose.firstMatch(in: updated, options: [], range: r),
               let rr = Range(match.range, in: updated) {
                updated.replaceSubrange(rr, with: "\n    \(element)\n  </rdf:Description>")
            }
        }

        if let name = iptc.creatorName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            let creatorBlock = """
            <dc:creator>
              <rdf:Seq>
                <rdf:li>\(escape(name))</rdf:li>
              </rdf:Seq>
            </dc:creator>
            """
            upsert(replacingPattern: Regex.dcCreator, element: creatorBlock)
        }

        if let rights = iptc.copyrightNotice?.trimmingCharacters(in: .whitespacesAndNewlines), !rights.isEmpty {
            let rightsBlock = """
            <dc:rights>
              <rdf:Alt>
                <rdf:li xml:lang="x-default">\(escape(rights))</rdf:li>
              </rdf:Alt>
            </dc:rights>
            """
            upsert(replacingPattern: Regex.dcRights, element: rightsBlock)
        }

        if let email = iptc.contactEmail?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty {
            upsert(
                replacingPattern: Regex.iptcEmail,
                element: "<Iptc4xmpCore:CiEmailWork>\(escape(email))</Iptc4xmpCore:CiEmailWork>"
            )
        }

        if let phone = iptc.contactPhone?.trimmingCharacters(in: .whitespacesAndNewlines), !phone.isEmpty {
            upsert(
                replacingPattern: Regex.iptcPhone,
                element: "<Iptc4xmpCore:CiTelWork>\(escape(phone))</Iptc4xmpCore:CiTelWork>"
            )
        }

        if let website = iptc.contactWebsite?.trimmingCharacters(in: .whitespacesAndNewlines), !website.isEmpty {
            upsert(
                replacingPattern: Regex.iptcWebsite,
                element: "<Iptc4xmpCore:CiUrlWork>\(escape(website))</Iptc4xmpCore:CiUrlWork>"
            )
        }

        if let usage = iptc.rightsUsageTerms?.trimmingCharacters(in: .whitespacesAndNewlines), !usage.isEmpty {
            let usageBlock = """
            <xmpRights:UsageTerms>
              <rdf:Alt>
                <rdf:li xml:lang="x-default">\(escape(usage))</rdf:li>
              </rdf:Alt>
            </xmpRights:UsageTerms>
            """
            upsert(replacingPattern: Regex.usageTerms, element: usageBlock)
        }

        return updated
    }

    nonisolated static func iptcFromPreferences() -> IPTCMetadata {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "embedIPTCInExports") else { return IPTCMetadata() }
        return IPTCMetadata(
            creatorName: defaults.string(forKey: "iptcCreatorName")?.nonEmpty,
            copyrightNotice: defaults.string(forKey: "iptcCopyrightNotice")?.nonEmpty,
            contactEmail: defaults.string(forKey: "iptcContactEmail")?.nonEmpty,
            contactPhone: defaults.string(forKey: "iptcContactPhone")?.nonEmpty,
            contactWebsite: defaults.string(forKey: "iptcContactWebsite")?.nonEmpty,
            rightsUsageTerms: defaults.string(forKey: "iptcRightsUsageTerms")?.nonEmpty
        )
    }

    nonisolated static func mergeAttributes(_ attrs: [String: String], into content: String) -> String {
        var updated = content
        let namespaces = [
            "xmlns:tiff": "http://ns.adobe.com/tiff/1.0/",
            "xmlns:exif": "http://ns.adobe.com/exif/1.0/",
            "xmlns:xmp": "http://ns.adobe.com/xap/1.0/",
            "xmlns:xmpDM": "http://ns.adobe.com/xmp/1.0/DynamicMedia/"
        ]

        let range = NSRange(updated.startIndex..., in: updated)
        guard let match = Regex.descriptionTag.firstMatch(in: updated, options: [], range: range),
              let matchRange = Range(match.range(at: 1), in: updated) else {
            return updated
        }

        var tagContent = String(updated[matchRange])

        for (prefix, uri) in namespaces {
            // "xmlns:xmp" is a literal substring of "xmlns:xmpDM", so a bare
            // `contains(prefix)` check gives a false positive whenever
            // xmpDM's declaration lands first — order that depends on
            // Swift's per-process Dictionary iteration, making the bug
            // non-deterministic across runs. Check for the attribute
            // assignment (`prefix=`), not just the prefix.
            if !tagContent.contains("\(prefix)=") {
                if tagContent.hasSuffix("/>") {
                    tagContent = tagContent.replacingOccurrences(of: "/>", with: " \(prefix)=\"\(uri)\"/>")
                } else if tagContent.hasSuffix(">") {
                    tagContent = tagContent.replacingOccurrences(of: ">", with: " \(prefix)=\"\(uri)\">")
                }
            }
        }

        for (attrName, attrValue) in attrs {
            let escapedVal = escape(attrValue)
            tagContent = upsertAttribute(name: attrName, value: escapedVal, in: tagContent)
        }

        updated.replaceSubrange(matchRange, with: tagContent)
        return updated
    }

    /// Insert or replace an attribute like `xmp:Rating="5"` inside the
    /// `<rdf:Description>` opening tag's attribute list.
    nonisolated private static func upsertAttribute(name: String, value: String, in content: String) -> String {
        let escaped = "\(name)=\"\(value)\""
        let pattern = "\(name)\\s*=\\s*\"[^\"]*\"|\(name)\\s*=\\s*'[^']*'"
        guard let attrRegex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return content
        }
        let range = NSRange(content.startIndex..., in: content)
        if attrRegex.firstMatch(in: content, options: [], range: range) != nil {
            let escapedTemplate = NSRegularExpression.escapedTemplate(for: escaped)
            return attrRegex.stringByReplacingMatches(
                in: content, options: [], range: range, withTemplate: escapedTemplate
            )
        }
        if content.hasSuffix("/>") {
            return content.replacingOccurrences(of: "/>", with: " \(escaped)/>")
        }
        if content.hasSuffix(">") {
            return content.replacingOccurrences(of: ">", with: " \(escaped)>")
        }
        return content
    }

    nonisolated private static func tryMergeSubjectStatic(_ subjectBlock: String, into content: String) -> String? {
        tryMergeSubject(subjectBlock, into: content)
    }

    nonisolated static func exportXMP(_ payload: SidecarPayload) -> String {
        var attrs: [String] = []
        if let v = payload.capture.cameraModel { attrs.append("tiff:Model=\"\(escape(v))\"") }
        if let v = payload.capture.lensModel { attrs.append("exif:LensModel=\"\(escape(v))\"") }
        if let v = payload.capture.aperture { attrs.append("exif:FNumber=\"\(formatNumber(v))\"") }
        if let v = payload.capture.shutterSpeed { attrs.append("exif:ExposureTime=\"\(formatNumber(v))\"") }
        if let v = payload.capture.iso { attrs.append("exif:ISOSpeedRatings=\"\(v)\"") }
        if let date = payload.capture.captureDate {
            attrs.append("exif:DateTimeOriginal=\"\(iso8601.string(from: date))\"")
        }
        if let v = payload.capture.rating { attrs.append("xmp:Rating=\"\(v)\"") }
        if let v = payload.capture.pick { attrs.append("xmpDM:pick=\"\(v)\"") }
        let captureAttrs = attrs.isEmpty ? "" : "\n          " + attrs.joined(separator: "\n          ")

        let subjectBlock: String
        let sortedNames = payload.tagNames.sorted()
        if sortedNames.isEmpty {
            subjectBlock = ""
        } else {
            let keywords = sortedNames
                .map { "<rdf:li>\(escape($0))</rdf:li>" }
                .joined(separator: "\n                ")
            subjectBlock = """

              <dc:subject>
                <rdf:Bag>
                  \(keywords)
                </rdf:Bag>
              </dc:subject>
            """
        }

        let descriptionBlock: String
        if let caption = payload.capture.caption?.trimmingCharacters(in: .whitespacesAndNewlines), !caption.isEmpty {
            descriptionBlock = """

              <dc:description>
                \(escape(caption))
              </dc:description>
            """
        } else {
            descriptionBlock = ""
        }

        let iptcBlock: String
        let iptc = payload.iptc
        let hasIPTC = iptc != IPTCMetadata()
        if hasIPTC {
            var iptcElements: [String] = []
            if let name = iptc.creatorName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty {
                iptcElements.append("""
                  <dc:creator>
                    <rdf:Seq>
                      <rdf:li>\(escape(name))</rdf:li>
                    </rdf:Seq>
                  </dc:creator>
                """)
            }
            if let rights = iptc.copyrightNotice?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rights.isEmpty {
                iptcElements.append("""
                  <dc:rights>
                    <rdf:Alt>
                      <rdf:li xml:lang="x-default">\(escape(rights))</rdf:li>
                    </rdf:Alt>
                  </dc:rights>
                """)
            }
            if let email = iptc.contactEmail?.trimmingCharacters(in: .whitespacesAndNewlines),
               !email.isEmpty {
                iptcElements.append("<Iptc4xmpCore:CiEmailWork>\(escape(email))</Iptc4xmpCore:CiEmailWork>")
            }
            if let phone = iptc.contactPhone?.trimmingCharacters(in: .whitespacesAndNewlines),
               !phone.isEmpty {
                iptcElements.append("<Iptc4xmpCore:CiTelWork>\(escape(phone))</Iptc4xmpCore:CiTelWork>")
            }
            if let website = iptc.contactWebsite?.trimmingCharacters(in: .whitespacesAndNewlines),
               !website.isEmpty {
                iptcElements.append("<Iptc4xmpCore:CiUrlWork>\(escape(website))</Iptc4xmpCore:CiUrlWork>")
            }
            if let usage = iptc.rightsUsageTerms?.trimmingCharacters(in: .whitespacesAndNewlines),
               !usage.isEmpty {
                iptcElements.append("""
                  <xmpRights:UsageTerms>
                    <rdf:Alt>
                      <rdf:li xml:lang="x-default">\(escape(usage))</rdf:li>
                    </rdf:Alt>
                  </xmpRights:UsageTerms>
                """)
            }
            iptcBlock = iptcElements.isEmpty ? "" : "\n          " + iptcElements.joined(separator: "\n          ")
        } else {
            iptcBlock = ""
        }

        let iptcNamespaceDecl = hasIPTC
            ? "\n              xmlns:Iptc4xmpCore=\"http://iptc.org/std/Iptc4xmpCore/2008-02-29/\"\n              xmlns:xmpRights=\"http://ns.adobe.com/xap/1.0/rights/\""
            : ""

        return """
        <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="DuckSort">
          <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description
              xmlns:dc="http://purl.org/dc/elements/1.1/"
              xmlns:tiff="http://ns.adobe.com/tiff/1.0/"
              xmlns:exif="http://ns.adobe.com/exif/1.0/"
              xmlns:xmp="http://ns.adobe.com/xap/1.0/"
              xmlns:xmpDM="http://ns.adobe.com/xmp/1.0/DynamicMedia/"\(iptcNamespaceDecl)\(captureAttrs)>\(subjectBlock)\(descriptionBlock)\(iptcBlock)
            </rdf:Description>
          </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="r"?>
        """
    }

    nonisolated static func formatNumber(_ value: Double) -> String {
        if value == value.rounded() { return String(Int(value)) }
        return String(format: "%.4g", value)
    }

    /// ISO8601DateFormatter is documented as thread-safe but isn't marked
    /// `Sendable` in the Foundation overlay, so we wrap it in an unchecked
    /// Sendable box. It's used only from `exportXMP` which is itself
    /// `nonisolated static`.
    nonisolated(unsafe) private static let iso8601Storage: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    nonisolated static var iso8601: ISO8601DateFormatter { iso8601Storage }

    // MARK: - XML escaping (single-pass character scanner)

    nonisolated static func escape(_ value: String) -> String {
        var result = ""
        result.reserveCapacity(value.count + value.count / 10)
        for char in value {
            switch char {
            case "&":  result += "&amp;"
            case "<":  result += "&lt;"
            case ">":  result += "&gt;"
            case "\"": result += "&quot;"
            default:   result.append(char)
            }
        }
        return result
    }

    nonisolated static func unescape(_ value: String) -> String {
        var s = value
        s = s.replacingOccurrences(of: "&lt;",   with: "<")
        s = s.replacingOccurrences(of: "&gt;",   with: ">")
        s = s.replacingOccurrences(of: "&quot;", with: "\"")
        s = s.replacingOccurrences(of: "&apos;", with: "'")
        s = s.replacingOccurrences(of: "&amp;",  with: "&")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum SidecarError: LocalizedError {
    case conflict(URL)
    /// The path exists but is a symlink or other special file, not a
    /// regular file — refused rather than read/written through.
    case notRegularFile(URL)
    /// The path is a regular file but its content doesn't look like XMP,
    /// so a rating/pick/caption update won't echo its bytes back out.
    case notXMP(URL)

    var errorDescription: String? {
        switch self {
        case .conflict(let file):
            return "Two XMP sidecars match \(file.lastPathComponent). Keep one and rescan to edit or transfer this photo."
        case .notRegularFile(let url):
            return "\(url.lastPathComponent) is a symlink or special file, not a sidecar, and was not touched."
        case .notXMP(let url):
            return "\(url.lastPathComponent) exists but isn't an XMP sidecar, and was not overwritten."
        }
    }
}

// MARK: - Pre-compiled XMP regexes
//
// Every pattern used by `XMPTaggingService` lives here so the regex engine
// is invoked once at type-init instead of on every sidecar read/write.
// Mirrors the pattern already in use by `MetadataReader`.

private enum XMPSchema {
    enum Regex {
        // dc:subject — three flavors depending on whether we want the inner
        // content, the whole element, or the element plus trailing newline.
        static let subjectContent = try! NSRegularExpression(
            pattern: #"(?i)<dc:subject[^>]*>(.*?)</dc:subject>"#,
            options: [.dotMatchesLineSeparators]
        )
        static let subjectFull = try! NSRegularExpression(
            pattern: #"(?i)<dc:subject[^>]*>.*?</dc:subject>"#,
            options: [.dotMatchesLineSeparators]
        )
        static let subjectRemove = try! NSRegularExpression(
            pattern: #"(?i)<dc:subject[^>]*>.*?</dc:subject>\n?"#,
            options: [.dotMatchesLineSeparators]
        )
        static let lrHierarchical = try! NSRegularExpression(
            pattern: #"(?i)<lr:hierarchicalSubject[^>]*>(.*?)</lr:hierarchicalSubject>"#,
            options: [.dotMatchesLineSeparators]
        )

        // rdf:li items inside a dc:subject block.
        static let liItem = try! NSRegularExpression(
            pattern: #"<rdf:li[^>]*>(.*?)</rdf:li>"#,
            options: [.dotMatchesLineSeparators]
        )

        // <rdf:Description ...> opening tag (capture group 1).
        static let descriptionTag = try! NSRegularExpression(
            pattern: #"(?i)(<rdf:Description\b[^>]*>)"#,
            options: []
        )
        // </rdf:Description> closing tag.
        static let rdfDescriptionClose = try! NSRegularExpression(
            pattern: #"(?i)</rdf:Description>"#,
            options: []
        )

        // dc:description — both the body form and self-closing.
        static let descriptionBody = try! NSRegularExpression(
            pattern: #"(?is)<dc:description\b[^>]*>(.*?)</dc:description>"#,
            options: []
        )
        static let descriptionSelfClosing = try! NSRegularExpression(
            pattern: #"(?is)<dc:description\b[^>]*\s*/>"#,
            options: []
        )

        // Rating and pick — attribute form (xmp:Rating="5") and tag form
        // (<xmp:Rating>5</xmp:Rating>).
        static let ratingAttr = try! NSRegularExpression(
            pattern: #"(?:^|\s)(?:xmp:)?Rating\s*=\s*["']([0-5])["']"#,
            options: []
        )
        static let ratingTag = try! NSRegularExpression(
            pattern: #"<(?:xmp:)?Rating\b[^>]*>([0-5])</(?:xmp:)?Rating>"#,
            options: []
        )
        static let pickAttr = try! NSRegularExpression(
            pattern: #"(?:^|\s)xmpDM:pick\s*=\s*["'](-?[0-1])["']"#,
            options: []
        )
        static let pickTag = try! NSRegularExpression(
            pattern: #"<xmpDM:pick\b[^>]*>(-?[0-1])</xmpDM:pick>"#,
            options: []
        )

        // IPTC element blocks for upsert.
        static let dcCreator = try! NSRegularExpression(
            pattern: #"(?is)<dc:creator\b[^>]*>.*?</dc:creator>"#,
            options: [.dotMatchesLineSeparators]
        )
        static let dcRights = try! NSRegularExpression(
            pattern: #"(?is)<dc:rights\b[^>]*>.*?</dc:rights>"#,
            options: [.dotMatchesLineSeparators]
        )
        static let iptcEmail = try! NSRegularExpression(
            pattern: #"(?is)<Iptc4xmpCore:CiEmailWork\b[^>]*>.*?</Iptc4xmpCore:CiEmailWork>"#,
            options: [.dotMatchesLineSeparators]
        )
        static let iptcPhone = try! NSRegularExpression(
            pattern: #"(?is)<Iptc4xmpCore:CiTelWork\b[^>]*>.*?</Iptc4xmpCore:CiTelWork>"#,
            options: [.dotMatchesLineSeparators]
        )
        static let iptcWebsite = try! NSRegularExpression(
            pattern: #"(?is)<Iptc4xmpCore:CiUrlWork\b[^>]*>.*?</Iptc4xmpCore:CiUrlWork>"#,
            options: [.dotMatchesLineSeparators]
        )
        static let usageTerms = try! NSRegularExpression(
            pattern: #"(?is)<xmpRights:UsageTerms\b[^>]*>.*?</xmpRights:UsageTerms>"#,
            options: [.dotMatchesLineSeparators]
        )
    }
}

// Re-export the pre-compiled regexes at the XMPTaggingService namespace so
// the static helpers can use them without depending on the private `XMPSchema`
// enum directly.
extension XMPTaggingService {
    fileprivate typealias Regex = XMPSchema.Regex
}

private extension String {
    /// Returns nil when the string is empty after trimming, otherwise
    /// returns the trimmed value. Used to drop blank IPTC preference
    /// fields when building an `IPTCMetadata` for export.
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
