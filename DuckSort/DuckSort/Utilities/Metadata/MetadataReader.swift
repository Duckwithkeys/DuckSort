//
//  MetadataReader.swift
//  PhotomatorSort
//

import Foundation
import ImageIO

struct MetadataReader: Sendable {
    func metadata(for url: URL) -> MetadataSnapshot {
        AppLogger.metadata.debug("Reading metadata: \(url.lastPathComponent)")

        if url.pathExtension.lowercased() == "xmp" {
            if let data = try? Data(contentsOf: url), let xmlString = String(data: data, encoding: .utf8) {
                return parseXMPText(xmlString)
            }
        }

        // Wrap in autoreleasepool to bound the lifetime of transient ObjC
        // bridge objects (CGImageSource, NSDictionary) during batch loads.
        // Without this, rapid serial calls to metadata(for:) can cause
        // a temporary memory spike before ARC can drain the pool.
        return autoreleasepool {
            let ext = url.pathExtension.lowercased()

            // Fujifilm .RAF fast path (X-H2S, X-T5, X100VI, etc.):
            // Read the 96 KB embedded-JPEG APP1 EXIF slice + CFA sensor dimension tag
            // directly via `pread()` (~0.2 ms) instead of waking up Apple's heavy
            // `RawCamera.bundle` X-Trans 5 plugin on an 85 MB file.
            var properties: NSDictionary? = nil
            var imageSource: CGImageSource? = nil
            var fujiSensorSize: (width: Int, height: Int)? = nil
            if ext == "raf",
               let rafHeader = FastRAWPreviewExtractor.extractFujiRAFMetadataProperties(from: url) {
                properties = rafHeader.properties
                imageSource = rafHeader.imageSource
                fujiSensorSize = rafHeader.sensorSize
            }

            if properties == nil {
                let shouldCache = FileExtension.heifLikeExtensions.contains(ext)
                var options: [CFString: Any] = [kCGImageSourceShouldCache: shouldCache]
                if let typeHint = FileExtension.typeIdentifierHint(for: ext) {
                    options[kCGImageSourceTypeIdentifierHint] = typeHint
                }
                if let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary) {
                    imageSource = source
                    properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as NSDictionary?
                }
            }

            guard let properties else {
                let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
                let fileSize = (attrs?[.size] as? Int64) ?? Int64.max
                if fileSize <= 1_048_576,
                   let data = try? Data(contentsOf: url),
                   let xmlString = String(data: data, encoding: .utf8) {
                    AppLogger.metadata.info("Falling back to XMP text parse for \(url.lastPathComponent)")
                    return parseXMPText(xmlString)
                }
                // File system fallback for missing source
                AppLogger.metadata.info("Falling back to file attributes for \(url.lastPathComponent)")
                var snapshot = MetadataSnapshot()
                if let fileCreationDate = attrs?[.creationDate] as? Date {
                    snapshot.captureDate = fileCreationDate
                }
                return snapshot
            }

            let tiff = properties[kCGImagePropertyTIFFDictionary] as? NSDictionary
            let exif = properties[kCGImagePropertyExifDictionary] as? NSDictionary
            let gps = properties[kCGImagePropertyGPSDictionary] as? NSDictionary
            let iptc = properties[kCGImagePropertyIPTCDictionary] as? NSDictionary
            let png = properties[kCGImagePropertyPNGDictionary] as? NSDictionary

            let cameraModel = tiff?[kCGImagePropertyTIFFModel] as? String
            let lensModel = exif?[kCGImagePropertyExifLensModel] as? String

            // Exif datetime -> TIFF datetime -> IPTC datetime
            var captureDateString = exif?[kCGImagePropertyExifDateTimeOriginal] as? String
                ?? tiff?[kCGImagePropertyTIFFDateTime] as? String

            if captureDateString == nil, let iptc = iptc {
                if let dateStr = iptc[kCGImagePropertyIPTCDateCreated] as? String {
                    if let timeStr = iptc[kCGImagePropertyIPTCTimeCreated] as? String {
                        captureDateString = "\(dateStr) \(timeStr)"
                    } else {
                        captureDateString = dateStr
                    }
                }
            }

            var captureDate = captureDateString.flatMap(Self.parseExifDate)

            let aperture = exif?[kCGImagePropertyExifFNumber] as? Double
            let shutterSpeed = exif?[kCGImagePropertyExifExposureTime] as? Double
            let isoArray = exif?[kCGImagePropertyExifISOSpeedRatings] as? [Int]

            // Advanced fields
            let focalLength = exif?[kCGImagePropertyExifFocalLength] as? Double
            let focalLengthIn35mm = exif?[kCGImagePropertyExifFocalLenIn35mmFilm] as? Double
            let whiteBalanceRaw = exif?[kCGImagePropertyExifWhiteBalance] as? Int
            let flashRaw = exif?[kCGImagePropertyExifFlash] as? Int
            let exposureProgramRaw = exif?[kCGImagePropertyExifExposureProgram] as? Int
            let meteringModeRaw = exif?[kCGImagePropertyExifMeteringMode] as? Int
            let exposureBias = exif?[kCGImagePropertyExifExposureBiasValue] as? Double

            var pixelWidth = properties[kCGImagePropertyPixelWidth] as? Int
            var pixelHeight = properties[kCGImagePropertyPixelHeight] as? Int
            if let sensor = fujiSensorSize {
                if sensor.width > (pixelWidth ?? 0) { pixelWidth = sensor.width }
                if sensor.height > (pixelHeight ?? 0) { pixelHeight = sensor.height }
            }
            let orientation = properties[kCGImagePropertyOrientation] as? Int
            let colorSpaceRaw = properties[kCGImagePropertyColorModel] as? String
            let profileName = properties[kCGImagePropertyProfileName] as? String

            var gpsLatitude = gps?[kCGImagePropertyGPSLatitude] as? Double
            if let lat = gpsLatitude,
               let latRef = (gps?[kCGImagePropertyGPSLatitudeRef] as? String)?.uppercased(),
               latRef == "S" {
                gpsLatitude = -abs(lat)
            }
            var gpsLongitude = gps?[kCGImagePropertyGPSLongitude] as? Double
            if let lon = gpsLongitude,
               let lonRef = (gps?[kCGImagePropertyGPSLongitudeRef] as? String)?.uppercased(),
               lonRef == "W" {
                gpsLongitude = -abs(lon)
            }
            var gpsAltitude = gps?[kCGImagePropertyGPSAltitude] as? Double
            if let alt = gpsAltitude,
               let altRef = gps?[kCGImagePropertyGPSAltitudeRef] as? Int,
               altRef == 1 {
                gpsAltitude = -abs(alt)
            }

            var rating: Int? = nil
            var pick: Int? = nil
            var keywords = Set<String>()
            var caption: String? = nil

            if let iptc = iptc {
                rating = iptc[kCGImagePropertyIPTCStarRating] as? Int

                if let kwList = iptc[kCGImagePropertyIPTCKeywords] as? [String] {
                    for kw in kwList {
                        let trimmed = kw.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { keywords.insert(trimmed) }
                    }
                } else if let kwList = iptc[kCGImagePropertyIPTCKeywords] as? [Any] {
                    for kw in kwList {
                        if let s = kw as? String {
                            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty { keywords.insert(trimmed) }
                        }
                    }
                } else if let kwStr = iptc[kCGImagePropertyIPTCKeywords] as? String {
                    let parts = kwStr.components(separatedBy: CharacterSet(charactersIn: ",;"))
                    for p in parts {
                        let trimmed = p.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { keywords.insert(trimmed) }
                    }
                }

                if let iptcCaption = iptc[kCGImagePropertyIPTCCaptionAbstract] as? String
                    ?? iptc[kCGImagePropertyIPTCHeadline] as? String
                    ?? iptc[kCGImagePropertyIPTCObjectName] as? String {
                    let trimmed = iptcCaption.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { caption = trimmed }
                }
            }

            if caption == nil, let tiffDesc = tiff?[kCGImagePropertyTIFFImageDescription] as? String {
                let trimmed = tiffDesc.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { caption = trimmed }
            }

            if caption == nil, let exifComment = exif?[kCGImagePropertyExifUserComment] as? String {
                let trimmed = exifComment.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { caption = trimmed }
            }

            if let png = png {
                if let pngDesc = png["Description"] as? String ?? png["Comment"] as? String {
                    let trimmed = pngDesc.trimmingCharacters(in: .whitespacesAndNewlines)
                    if caption == nil, !trimmed.isEmpty { caption = trimmed }
                }
                if let pngKw = png["Keywords"] as? [String] {
                    for kw in pngKw {
                        let trimmed = kw.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { keywords.insert(trimmed) }
                    }
                }
            }

            if let imageSource, let metadata = CGImageSourceCopyMetadataAtIndex(imageSource, 0, nil) {
                let embedded = Self.extractEmbeddedXMP(
                    from: metadata,
                    needsRating: rating == nil,
                    needsPick: pick == nil,
                    needsCaption: caption == nil,
                    needsCaptureDate: captureDate == nil
                )
                rating = rating ?? embedded.rating
                pick = pick ?? embedded.pick
                keywords.formUnion(embedded.keywords)
                caption = caption ?? embedded.caption
                if captureDate == nil { captureDate = embedded.captureDate }
            }

            // Also check Finder tags and Finder keywords stored in macOS extended attributes
            let finderTags = Self.readFinderTags(from: url)
            keywords.formUnion(finderTags)

            // Final File System Fallback
            if captureDate == nil {
                if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                   let fileCreationDate = attrs[.creationDate] as? Date {
                    captureDate = fileCreationDate
                }
            }

            return MetadataSnapshot(
                cameraModel: cameraModel,
                lensModel: lensModel,
                captureDate: captureDate,
                aperture: aperture,
                shutterSpeed: shutterSpeed,
                iso: isoArray?.first,
                rating: rating,
                pick: pick,
                focalLength: focalLength,
                focalLengthIn35mm: focalLengthIn35mm,
                whiteBalance: Self.whiteBalanceLabel(whiteBalanceRaw),
                flashFired: Self.flashFired(flashRaw),
                flashMode: Self.flashModeLabel(flashRaw),
                pixelWidth: pixelWidth,
                pixelHeight: pixelHeight,
                orientation: orientation,
                colorSpace: Self.colorSpaceLabel(colorSpaceRaw),
                colorProfile: profileName,
                gpsLatitude: gpsLatitude,
                gpsLongitude: gpsLongitude,
                gpsAltitude: gpsAltitude,
                exposureProgram: Self.exposureProgramLabel(exposureProgramRaw),
                meteringMode: Self.meteringModeLabel(meteringModeRaw),
                exposureBias: exposureBias,
                caption: caption,
                keywords: keywords
            )
        } // end autoreleasepool
    }
    private static func whiteBalanceLabel(_ raw: Int?) -> String? {
        guard let raw else { return nil }
        switch raw {
        case 0: return "Auto"
        case 1: return "Manual"
        default: return "Unknown (\(raw))"
        }
    }

    private static func flashFired(_ raw: Int?) -> Bool? {
        guard let raw else { return nil }
        // Bit 0 indicates whether the flash fired.
        return (raw & 0x1) == 0x1
    }

    private static func flashModeLabel(_ raw: Int?) -> String? {
        guard let raw else { return nil }
        switch raw & 0x18 {
        case 0x08: return "On"
        case 0x10: return "Off"
        case 0x18: return "Auto"
        default:   return "Unknown"
        }
    }

    private static func exposureProgramLabel(_ raw: Int?) -> String? {
        guard let raw else { return nil }
        switch raw {
        case 0: return "Not defined"
        case 1: return "Manual"
        case 2: return "Program AE"
        case 3: return "Aperture-priority AE"
        case 4: return "Shutter speed priority AE"
        case 5: return "Creative (Slow speed)"
        case 6: return "Action (High speed)"
        case 7: return "Portrait"
        case 8: return "Landscape"
        default: return "Unknown (\(raw))"
        }
    }

    private static func meteringModeLabel(_ raw: Int?) -> String? {
        guard let raw else { return nil }
        switch raw {
        case 0: return "Unknown"
        case 1: return "Average"
        case 2: return "Center-weighted average"
        case 3: return "Spot"
        case 4: return "Multi-spot"
        case 5: return "Pattern"
        case 6: return "Partial"
        default: return "Other (\(raw))"
        }
    }

    private static func colorSpaceLabel(_ raw: String?) -> String? {
        guard let raw else { return nil }
        switch raw {
        case String(kCGImagePropertyColorModelRGB): return "sRGB / RGB"
        case String(kCGImagePropertyColorModelGray): return "Grayscale"
        case String(kCGImagePropertyColorModelCMYK): return "CMYK"
        case String(kCGImagePropertyColorModelLab): return "Lab"
        default: return raw
        }
    }

    private static let isoStyleFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let isoStylePlain = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    private static let gregorianCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        return cal
    }()

    static func parseExifDate(_ string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 10 else { return nil }

        // Only invoke ISO8601FormatStyle when the string actually looks like
        // an ISO8601 timestamp (contains 'T' or a trailing timezone 'Z'/'+'/'-').
        // Standard camera EXIF timestamps ("YYYY:MM:DD HH:MM:SS") bypass
        // throwing 2 Swift Errors per photo, making date parsing ~20-50x faster.
        let utf8 = Array(trimmed.utf8)
        let isISO8601Like = utf8.count >= 19 && (
            utf8[10] == 84 /* 'T' */ || utf8[10] == 116 /* 't' */
            || utf8.last == 90 /* 'Z' */ || utf8.last == 122 /* 'z' */
        )
        if isISO8601Like {
            if let date = try? isoStyleFractional.parse(trimmed) {
                return date
            }
            if let date = try? isoStylePlain.parse(trimmed) {
                return date
            }
        }

        // Fast-path: Direct numeric separator scanning (safely handles YYYY:MM:DD, YYYY-MM-DD, YYYY/MM/DD)
        
        func parseSlice(start: Int, len: Int) -> Int? {
            guard start + len <= utf8.count else { return nil }
            var val = 0
            for i in 0..<len {
                let char = utf8[start + i]
                guard char >= 48 && char <= 57 else { return nil }
                val = val * 10 + Int(char - 48)
            }
            return val
        }

        guard let year = parseSlice(start: 0, len: 4),
              let month = parseSlice(start: 5, len: 2),
              let day = parseSlice(start: 8, len: 2)
        else {
            return nil
        }

        var hour = 0
        var minute = 0
        var second = 0

        if utf8.count >= 19 {
            if let h = parseSlice(start: 11, len: 2),
               let m = parseSlice(start: 14, len: 2),
               let s = parseSlice(start: 17, len: 2) {
                hour = h
                minute = m
                second = s
            }
        }

        var dateComponents = DateComponents()
        dateComponents.year = year
        dateComponents.month = month
        dateComponents.day = day
        dateComponents.hour = hour
        dateComponents.minute = minute
        dateComponents.second = second

        return gregorianCalendar.date(from: dateComponents)
    }

    private struct EmbeddedXMPFields {
        var rating: Int?
        var pick: Int?
        var keywords = Set<String>()
        var caption: String?
        var captureDate: Date?
    }

    /// Reads the specific XMP properties DuckSort needs directly from `CGImageMetadata`
    /// without serializing the full EXIF/TIFF/IPTC tree to XML and invoking `XMLParser`.
    private static func extractEmbeddedXMP(
        from metadata: CGImageMetadata,
        needsRating: Bool,
        needsPick: Bool,
        needsCaption: Bool,
        needsCaptureDate: Bool
    ) -> EmbeddedXMPFields {
        var out = EmbeddedXMPFields()

        func stringValue(of tag: CGImageMetadataTag) -> String? {
            guard let raw = CGImageMetadataTagCopyValue(tag) else { return nil }
            if let s = raw as? String {
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            if let n = raw as? NSNumber {
                return n.stringValue
            }
            return nil
        }

        func firstScalar(paths: [String]) -> String? {
            for path in paths {
                guard let tag = CGImageMetadataCopyTagWithPath(metadata, nil, path as CFString) else { continue }
                if let s = stringValue(of: tag) {
                    return s
                }
                if let items = CGImageMetadataTagCopyValue(tag) as? [Any], let first = items.first {
                    if let s = first as? String {
                        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { return trimmed }
                    } else if CFGetTypeID(first as CFTypeRef) == CGImageMetadataTagGetTypeID(),
                              let s = stringValue(of: first as! CGImageMetadataTag) {
                        return s
                    }
                }
            }
            return nil
        }

        if needsRating, let ratingStr = firstScalar(paths: ["xmp:Rating", "Rating"]) {
            out.rating = Int(ratingStr)
        }
        if needsPick, let pickStr = firstScalar(paths: ["xmpDM:pick"]) {
            out.pick = Int(pickStr)
        }

        for path in ["dc:subject", "lr:hierarchicalSubject"] {
            guard let tag = CGImageMetadataCopyTagWithPath(metadata, nil, path as CFString),
                  let raw = CGImageMetadataTagCopyValue(tag) else { continue }
            let isHierarchical = (path == "lr:hierarchicalSubject")
            func insertKeyword(_ value: String, splitIfScalar: Bool) {
                if splitIfScalar {
                    for part in value.split(whereSeparator: { $0 == "," || $0 == ";" }) {
                        let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { out.keywords.insert(trimmed) }
                    }
                } else {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        out.keywords.insert(trimmed)
                        if isHierarchical, let leaf = trimmed.split(separator: "|").last {
                            let leafTrimmed = leaf.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !leafTrimmed.isEmpty { out.keywords.insert(leafTrimmed) }
                        }
                    }
                }
            }
            if let s = raw as? String {
                insertKeyword(s, splitIfScalar: true)
            } else if let items = raw as? [Any] {
                for item in items {
                    if let s = item as? String {
                        insertKeyword(s, splitIfScalar: false)
                    } else if CFGetTypeID(item as CFTypeRef) == CGImageMetadataTagGetTypeID(),
                              let s = stringValue(of: item as! CGImageMetadataTag) {
                        insertKeyword(s, splitIfScalar: false)
                    }
                }
            }
        }

        if needsCaption, let tag = CGImageMetadataCopyTagWithPath(metadata, nil, "dc:description" as CFString) {
            if let raw = CGImageMetadataTagCopyValue(tag) {
                if let s = raw as? String {
                    let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { out.caption = trimmed }
                } else if let items = raw as? [Any] {
                    var fallback: String?
                    for item in items {
                        if CFGetTypeID(item as CFTypeRef) == CGImageMetadataTagGetTypeID() {
                            let childTag = item as! CGImageMetadataTag
                            guard let val = stringValue(of: childTag) else { continue }
                            if fallback == nil { fallback = val }
                            if let qualifiers = CGImageMetadataTagCopyQualifiers(childTag) as? [CGImageMetadataTag],
                               qualifiers.contains(where: { q in
                                   let prefix = CGImageMetadataTagCopyPrefix(q) as String? ?? ""
                                   let name = CGImageMetadataTagCopyName(q) as String? ?? ""
                                   let qVal = CGImageMetadataTagCopyValue(q) as? String
                                   return prefix == "xml" && name == "lang" && qVal == "x-default"
                               }) {
                                out.caption = val
                                break
                            }
                        } else if let s = item as? String {
                            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty, fallback == nil { fallback = trimmed }
                        }
                    }
                    if out.caption == nil { out.caption = fallback }
                }
            }
        }

        if needsCaptureDate {
            let datePaths = ["exif:DateTimeOriginal", "xmp:CreateDate", "photoshop:DateCreated", "CreateDate", "DateTimeOriginal"]
            if let dateStr = firstScalar(paths: datePaths) {
                out.captureDate = Self.parseExifDate(dateStr)
            }
        }

        return out
    }

    private static func captureDate(in document: XMPDocument) -> Date? {
        let keys = ["exif:DateTimeOriginal", "xmp:CreateDate", "photoshop:DateCreated", "CreateDate", "DateTimeOriginal"]
        return keys.lazy.compactMap(document.value).first.flatMap { Self.parseExifDate($0) }
    }

    private func parseXMPText(_ xml: String) -> MetadataSnapshot {
        guard let document = XMPDocument(xml) else { return MetadataSnapshot() }
        func extractValue(forKeys keys: [String]) -> String? {
            keys.lazy.compactMap(document.value).first
        }

        // 1. Camera Model
        let make = extractValue(forKeys: ["tiff:Make", "Make"])
        let model = extractValue(forKeys: ["tiff:Model", "Model"])
        var cameraModel: String? = nil
        if let make, let model {
            cameraModel = model.range(of: make, options: .caseInsensitive) != nil ? model : "\(make) \(model)"
        } else {
            cameraModel = model ?? make
        }

        // 2. Lens Model
        let lensModel = extractValue(forKeys: ["exifEX:LensModel", "exif:LensModel", "aux:Lens", "LensModel", "Lens"])

        // 3. Focal Length & 35mm Equivalent
        func parseRational(_ str: String) -> Double? {
            if str.contains("/") {
                let parts = str.components(separatedBy: "/")
                if parts.count == 2, let num = Double(parts[0]), let den = Double(parts[1]), den > 0 {
                    return num / den
                }
                return nil
            }
            return Double(str)
        }

        let focalLength = extractValue(forKeys: ["exif:FocalLength", "FocalLength"]).flatMap(parseRational)
        let focalLengthIn35mm = extractValue(forKeys: ["exif:FocalLengthIn35mmFilm", "exifEX:FocalLengthIn35mmFilm", "FocalLengthIn35mmFilm"]).flatMap(parseRational)

        // 4. ISO
        var iso: Int? = nil
        if let isoStr = extractValue(forKeys: ["exif:ISOSpeedRatings", "exif:RecommendedExposureIndex", "exifEX:RecommendedExposureIndex", "ISOSpeedRatings"]) {
            iso = Int(isoStr)
        }

        // 5. Aperture (prefer FNumber; convert APEX ApertureValue via 2^(Av/2))
        var aperture: Double? = nil
        if let fnStr = extractValue(forKeys: ["exif:FNumber", "FNumber"]) {
            aperture = parseRational(fnStr)
        } else if let avStr = extractValue(forKeys: ["exif:ApertureValue"]),
                  let av = parseRational(avStr) {
            aperture = pow(2.0, av / 2.0)
        }

        // 6. Flash Fired
        var flashFired: Bool? = nil
        if let flashStr = document.flashFired {
            flashFired = flashStr.lowercased() == "true" || flashStr == "1"
        } else if let flashRawStr = extractValue(forKeys: ["exif:Flash", "Flash"]) {
            if let rawInt = Int(flashRawStr) {
                flashFired = (rawInt & 0x1) == 0x1
            } else {
                flashFired = flashRawStr.lowercased().contains("true") || flashRawStr.lowercased().contains("fired")
            }
        }

        // 7. Width and Height
        var width: Int? = nil
        var height: Int? = nil
        if let wStr = extractValue(forKeys: ["tiff:ImageWidth", "exif:PixelXDimension", "ImageWidth"]) { width = Int(wStr) }
        if let hStr = extractValue(forKeys: ["tiff:ImageLength", "exif:PixelYDimension", "ImageLength"]) { height = Int(hStr) }

        let captureDate = Self.captureDate(in: document)
        let rating = document.rating
        let pick = document.pick
        let keywords = document.keywords
        let caption = document.caption

        return MetadataSnapshot(
            cameraModel: cameraModel,
            lensModel: lensModel,
            captureDate: captureDate,
            aperture: aperture,
            shutterSpeed: nil,
            iso: iso,
            rating: rating,
            pick: pick,
            focalLength: focalLength,
            focalLengthIn35mm: focalLengthIn35mm,
            whiteBalance: nil,
            flashFired: flashFired,
            flashMode: nil,
            pixelWidth: width,
            pixelHeight: height,
            orientation: nil,
            colorSpace: nil,
            colorProfile: nil,
            gpsLatitude: nil,
            gpsLongitude: nil,
            gpsAltitude: nil,
            exposureProgram: nil,
            meteringMode: nil,
            exposureBias: nil,
            caption: caption,
            keywords: keywords
        )
    }

    static func extractKeywords(from xml: String) -> Set<String> {
        XMPDocument(xml)?.keywords ?? []
    }

    /// Reads macOS Finder tags and Finder keywords stored in file extended attributes (`xattr`).
    static func readFinderTags(from url: URL) -> Set<String> {
        var result = Set<String>()
        let path = url.path
        let length = getxattr(path, "com.apple.metadata:kMDItemUserTags", nil, 0, 0, 0)
        if length > 0 {
            var data = Data(count: length)
            let bytesRead = data.withUnsafeMutableBytes {
                getxattr(path, "com.apple.metadata:kMDItemUserTags", $0.baseAddress, length, 0, 0)
            }
            if bytesRead > 0,
               let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String] {
                for tag in plist {
                    let name = tag.components(separatedBy: "\n").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !name.isEmpty {
                        result.insert(name)
                    }
                }
            }
        }
        let kwLength = getxattr(path, "com.apple.metadata:kMDItemKeywords", nil, 0, 0, 0)
        if kwLength > 0 {
            var data = Data(count: kwLength)
            let bytesRead = data.withUnsafeMutableBytes {
                getxattr(path, "com.apple.metadata:kMDItemKeywords", $0.baseAddress, kwLength, 0, 0)
            }
            if bytesRead > 0,
               let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String] {
                for kw in plist {
                    let trimmed = kw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        result.insert(trimmed)
                    }
                }
            }
        }
        return result
    }

    static func extractDescription(from xml: String) -> String? {
        XMPDocument(xml)?.caption
    }
}


