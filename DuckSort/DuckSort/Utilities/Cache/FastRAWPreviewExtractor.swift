//
//  FastRAWPreviewExtractor.swift
//  DuckSort
//
//  Photo Mechanic–style zero-copy embedded JPEG preview extractor for RAW files.
//  Reads only the container header (typically < 64 KB) to locate the embedded
//  JPEG preview bytes and decodes them directly via hardware libjpeg-turbo,
//  completely bypassing Apple's heavy RawCamera.bundle demosaic pipeline.
//
//  Supported containers:
//  - Fujifilm .RAF  (header magic "FUJIFILMCCD-RAW ", JPEG offset @ 0x54, length @ 0x58)
//  - TIFF-based RAW (.ARW, .NEF, .CR2, .DNG, .ORF, .RW2, .PEF) via IFD/SubIFD
//    tags 0x0201 (JPEGInterchangeFormat) & 0x0202 (JPEGInterchangeFormatLength).
//

import CoreGraphics
import Foundation
import ImageIO

enum FastRAWPreviewExtractor {

    /// Extracts the embedded JPEG preview bytes from a RAW file without touching
    /// RawCamera.bundle. Returns `nil` if the format isn't supported or has no
    /// embedded JPEG (caller falls back seamlessly to ImageIO).
    nonisolated static func extractEmbeddedJPEGData(from url: URL) -> Data? {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "raf":
            return extractFujiRAFJPEG(from: url)
        case "arw", "nef", "cr2", "dng", "orf", "rw2", "pef":
            return extractTIFFEmbeddedJPEG(from: url)
        default:
            return nil
        }
    }

    /// Extracts and hardware-decodes the embedded JPEG preview to a pre-decompressed
    /// upright `CGImage` scaled to `maxPixels` on the long edge.
    /// If `minLongEdge` is specified and the decoded preview is smaller than
    /// `minLongEdge`, returns `nil` so the caller can fall back to full RAW decode.
    nonisolated static func decodePreviewCGImage(
        from url: URL,
        maxPixels: CGFloat,
        minLongEdge: Int = 0
    ) -> CGImage? {
        guard let jpegData = extractEmbeddedJPEGData(from: url),
              let source = CGImageSourceCreateWithData(jpegData as CFData, [
                  kCGImageSourceTypeIdentifierHint: "public.jpeg" as CFString,
                  kCGImageSourceShouldCache: false
              ] as CFDictionary) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        if minLongEdge > 0 && max(cgImage.width, cgImage.height) < minLongEdge {
            return nil
        }
        return cgImage
    }

    // MARK: - Fujifilm .RAF

    /// Fujifilm RAF binary header layout (big-endian):
    ///   0x00 ..< 0x10 : "FUJIFILMCCD-RAW " (16 bytes)
    ///   0x54 ..< 0x58 : UInt32 JPEG preview offset
    ///   0x58 ..< 0x5C : UInt32 JPEG preview length
    nonisolated private static func extractFujiRAFJPEG(from url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        guard let header = try? handle.read(upToCount: 0x60), header.count >= 0x5C else {
            return nil
        }
        let magic = Data("FUJIFILMCCD-RAW ".utf8)
        guard header.prefix(16) == magic else { return nil }

        let jpegOffset = readUInt32BE(header, at: 0x54)
        let jpegLength = readUInt32BE(header, at: 0x58)

        // Sanity bounds: at least 4 KB, at most 32 MB.
        guard jpegOffset >= 0x5C, jpegLength >= 4_096, jpegLength <= 32 * 1024 * 1024 else {
            return nil
        }

        do {
            try handle.seek(toOffset: UInt64(jpegOffset))
            guard let jpeg = try handle.read(upToCount: Int(jpegLength)),
                  jpeg.count >= 4,
                  jpeg[0] == 0xFF, jpeg[1] == 0xD8 else {
                return nil
            }
            return jpeg
        } catch {
            return nil
        }
    }

    // MARK: - TIFF-based RAW (.ARW, .NEF, .CR2, .DNG, .ORF, .RW2, .PEF)

    /// Walks IFD0, chained IFDs, and SubIFDs (tag 0x014A) within the first 128 KB
    /// of a TIFF-structured RAW file and returns the largest embedded JPEG preview.
    nonisolated private static func extractTIFFEmbeddedJPEG(from url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        guard let headerBuf = try? handle.read(upToCount: 131_072), headerBuf.count >= 16 else {
            return nil
        }

        let isLittleEndian: Bool
        if headerBuf[0] == 0x49 && headerBuf[1] == 0x49 {       // "II"
            isLittleEndian = true
        } else if headerBuf[0] == 0x4D && headerBuf[1] == 0x4D { // "MM"
            isLittleEndian = false
        } else {
            return nil
        }

        let magic = readUInt16(headerBuf, at: 2, littleEndian: isLittleEndian)
        guard magic == 42 || magic == 0x4F52 || magic == 0x5352 else { return nil } // Standard TIFF / ORF

        let firstIFDOffset = Int(readUInt32(headerBuf, at: 4, littleEndian: isLittleEndian))
        var pendingIFDs: [Int] = [firstIFDOffset]
        var visitedIFDs = Set<Int>()
        var bestOffset: UInt32 = 0
        var bestLength: UInt32 = 0

        while let ifdOffset = pendingIFDs.popLast() {
            guard ifdOffset > 0,
                  !visitedIFDs.contains(ifdOffset),
                  visitedIFDs.count < 16,
                  ifdOffset + 2 <= headerBuf.count else { continue }
            visitedIFDs.insert(ifdOffset)

            let entryCount = Int(readUInt16(headerBuf, at: ifdOffset, littleEndian: isLittleEndian))
            guard entryCount > 0, entryCount < 256 else { continue }

            var jpegOffset: UInt32 = 0
            var jpegLength: UInt32 = 0

            let entriesStart = ifdOffset + 2
            for i in 0..<entryCount {
                let entryPos = entriesStart + i * 12
                guard entryPos + 12 <= headerBuf.count else { break }

                let tag = readUInt16(headerBuf, at: entryPos, littleEndian: isLittleEndian)
                let type = readUInt16(headerBuf, at: entryPos + 2, littleEndian: isLittleEndian)
                let count = Int(readUInt32(headerBuf, at: entryPos + 4, littleEndian: isLittleEndian))
                let valueOrOffset = readUInt32(headerBuf, at: entryPos + 8, littleEndian: isLittleEndian)

                switch tag {
                case 0x0201: // JPEGInterchangeFormat
                    jpegOffset = valueOrOffset
                case 0x0202: // JPEGInterchangeFormatLength
                    jpegLength = valueOrOffset
                case 0x014A: // SubIFDs
                    if type == 4 || type == 13 {
                        if count == 1 {
                            pendingIFDs.append(Int(valueOrOffset))
                        } else if count > 1 && count <= 8 {
                            let arrOff = Int(valueOrOffset)
                            for s in 0..<count {
                                let p = arrOff + s * 4
                                if p + 4 <= headerBuf.count {
                                    pendingIFDs.append(Int(readUInt32(headerBuf, at: p, littleEndian: isLittleEndian)))
                                }
                            }
                        }
                    }
                default:
                    break
                }
            }

            if jpegOffset > 0 && jpegLength >= 8_192 && jpegLength <= 32 * 1024 * 1024 {
                if jpegLength > bestLength {
                    bestOffset = jpegOffset
                    bestLength = jpegLength
                }
            }

            let nextIFDPos = entriesStart + entryCount * 12
            if nextIFDPos + 4 <= headerBuf.count {
                let nextIFD = Int(readUInt32(headerBuf, at: nextIFDPos, littleEndian: isLittleEndian))
                if nextIFD > 0 {
                    pendingIFDs.append(nextIFD)
                }
            }
        }

        guard bestOffset > 0, bestLength >= 8_192 else { return nil }

        do {
            try handle.seek(toOffset: UInt64(bestOffset))
            guard let jpeg = try handle.read(upToCount: Int(bestLength)),
                  jpeg.count >= 4,
                  jpeg[0] == 0xFF, jpeg[1] == 0xD8 else {
                return nil
            }
            return jpeg
        } catch {
            return nil
        }
    }

    // MARK: - Endian helpers

    nonisolated private static func readUInt16(_ data: Data, at offset: Int, littleEndian: Bool) -> UInt16 {
        let b0 = UInt16(data[offset])
        let b1 = UInt16(data[offset + 1])
        return littleEndian ? (b0 | (b1 << 8)) : ((b0 << 8) | b1)
    }

    nonisolated private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        (UInt32(data[offset]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
    }

    nonisolated private static func readUInt32(_ data: Data, at offset: Int, littleEndian: Bool) -> UInt32 {
        if littleEndian {
            return UInt32(data[offset])
                | (UInt32(data[offset + 1]) << 8)
                | (UInt32(data[offset + 2]) << 16)
                | (UInt32(data[offset + 3]) << 24)
        }
        return readUInt32BE(data, at: offset)
    }
}
