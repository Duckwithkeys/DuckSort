//
//  XMPTaggingService.swift
//  PhotomatorSort
//
//  Reads and writes custom user tag keywords into XMP sidecar files
//  (one .xmp per media file in a PhotoSet). Writes dc:subject keywords
//  using the human-readable tag names so they appear in any DAM / editor
//  that reads standard XMP.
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

    /// Review may span a whole shoot. Check every variant before writing so an
    /// external keyword edit cannot be silently replaced by an old selection.
    func addPeopleKeywords(_ names: Set<String>, existing: Set<String>, to photo: PhotoSet,
                           metadata: MetadataSnapshot) throws {
        let urls = try Self.writableSidecars(for: photo)
        guard !urls.isEmpty, photo.mediaFiles.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) })
        else { throw CocoaError(.fileNoSuchFile) }
        for url in urls {
            if let packet = try Self.readExistingSidecar(url), !packet.keywords.isSubset(of: existing) {
                throw SidecarError.unsupportedXMP(url, reason: "has new keywords. Rescan before applying names")
            }
        }
        try applyTagNames(existing.union(names), to: photo, metadata: metadata)
    }

    /// Remove tag keywords (<dc:subject>) from the XMP sidecars without unlinking sidecars containing other metadata.
    func clear(for photoSet: PhotoSet) throws {
        let urls = try Self.writableSidecars(for: photoSet)
        for url in urls {
            guard let content = try Self.readExistingSidecar(url) else { continue }
            try Self.edit(content, at: url) { try $0.keywords([]) }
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
        if let existing = try Self.readExistingSidecar(url) {
            try Self.edit(existing, at: url) { try $0.keywords(tagNames) }
            return
        }
        guard !tagNames.isEmpty else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload = SidecarPayload(
            tagNames: tagNames,
            capture: metadata ?? MetadataSnapshot(),
            iptc: IPTCMetadata()
        )
        try Self.writeNewSidecar(payload, to: url)
    }

    private static func writeNewSidecar(_ payload: SidecarPayload, to url: URL) throws {
        let xmp = exportXMP(payload)
        try XMPDocument.validateOutput(xmp, at: url)
        try xmp.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func edit(_ document: XMPDocument, at url: URL, change: (inout XMPEditor) throws -> Void) throws {
        do {
            var editor = try XMPEditor(document, at: url)
            try change(&editor)
            if let updated = try editor.result() {
                try updated.write(to: url, atomically: true, encoding: .utf8)
            }
        } catch {
            AppLogger.metadata.error("\(error.localizedDescription) [\(url.path)]")
            throw error
        }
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
            try Self.writeNewSidecar(payload, to: url)
            return
        }

        try Self.edit(content, at: url) { editor in
            try editor.scalar("xmp:Rating", rating.map(String.init))
            try editor.scalar("xmpDM:pick", pick.map(String.init))
        }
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
            try Self.writeNewSidecar(payload, to: url)
            return
        }
        try Self.edit(content, at: url) { try $0.caption(caption) }
    }

    /// Only a missing file permits creating fresh metadata. Existing packets need
    /// a description element for the merge to preserve their other fields.
    nonisolated private static func readExistingSidecar(_ url: URL) throws -> XMPDocument? {
        do {
            try requireRegularSidecar(url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        // The file-based String initializer strips a leading UTF-8 BOM.
        let bytes = try Data(contentsOf: url)
        guard let content = String(validating: bytes, as: UTF8.self) else {
            throw CocoaError(.fileReadInapplicableStringEncoding, userInfo: [NSURLErrorKey: url])
        }
        guard let document = XMPDocument(content) else {
            let error = SidecarError.notXMP(url)
            AppLogger.metadata.error("\(error.localizedDescription) [\(url.path)]")
            throw error
        }
        return document
    }

    private func readDataFromXMP(at url: URL) -> (tags: Set<String>, rating: Int?, pick: Int?, description: String?)? {
        guard let document = try? Self.readExistingSidecar(url) else { return nil }
        return (document.keywords, document.rating, document.pick, document.caption)
    }

    // MARK: - Export sidecars

    /// Destination sidecar URL for a media file (BASENAME.xmp).
    nonisolated static func exportSidecarURL(for fileURL: URL) -> URL {
        fileURL.deletingPathExtension().appendingPathExtension("xmp")
    }

    nonisolated static func exportSidecarURL(for fileURL: URL, usesFullFilename: Bool) -> URL {
        usesFullFilename ? fileURL.appendingPathExtension("xmp") : exportSidecarURL(for: fileURL)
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
            var editor = try XMPEditor(originalXMP, at: sourceSidecarURL ?? url)
            try editor.mergeExport(payload)
            finalXMP = try editor.result() ?? String(decoding: originalXMP.bytes, as: UTF8.self)
        } else {
            finalXMP = Self.exportXMP(payload)
            try XMPDocument.validateOutput(finalXMP, at: url)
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
                <rdf:Alt><rdf:li xml:lang="x-default">\(escape(caption))</rdf:li></rdf:Alt>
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
        for char in value.unicodeScalars {
            switch char {
            case "&":  result += "&amp;"
            case "<":  result += "&lt;"
            case ">":  result += "&gt;"
            case "\"": result += "&quot;"
            default:   result.unicodeScalars.append(char)
            }
        }
        return result
    }

}

enum SidecarError: LocalizedError {
    case conflict(URL)
    /// The path exists but is a symlink or other special file, not a
    /// regular file — refused rather than read/written through.
    case notRegularFile(URL)
    /// The path is a regular file but its content doesn't parse as XMP,
    /// so a rating/pick/caption update won't echo its bytes back out.
    case notXMP(URL)
    /// The file parsed as XML/XMP, but contains duplicate or unsupported
    /// structures that DuckSort refuses to modify safely.
    case unsupportedXMP(URL, reason: String)

    var errorDescription: String? {
        switch self {
        case .conflict(let file):
            return "Two XMP sidecars match \(file.lastPathComponent). Keep one and rescan to edit or transfer this photo."
        case .notRegularFile(let url):
            return "\(url.lastPathComponent) is a symlink or special file, not a sidecar, and was not touched."
        case .notXMP(let url):
            return "\(url.lastPathComponent) isn't a valid XMP sidecar and was left untouched."
        case .unsupportedXMP(let url, let reason):
            return "\(url.lastPathComponent) was left untouched because it \(reason)."
        }
    }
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
