//
//  FileScanner.swift
//  PhotomatorSort
//
//  Background scanner that discovers media files under a source directory and
//  groups them by shared base name within the same containing folder.
//

import Foundation

/// Recognized file extensions for photoshoot sorting.
enum FileExtension: String, CaseIterable, Sendable {
    case rawFuji     = "raf"
    case rawGeneric  = "raw"
    case rawSony     = "arw"
    case rawCanon2   = "cr2"
    case rawCanon3   = "cr3"
    case rawNikon    = "nef"
    case rawAdobe    = "dng"
    case rawOlympus  = "orf"
    case rawPanasonic = "rw2"
    case rawPentax   = "pef"
    
    case hif         = "hif"
    case heic        = "heic"
    case heif        = "heif"
    case heics       = "heics"
    case heifs       = "heifs"
    case avif        = "avif"
    case avifs       = "avifs"
    
    case jpeg        = "jpg"
    case jpegExtended = "jpeg"
    
    case photoEdit     = "photo-edit"
    case duckDevelop   = "duckdevelop"
    case duckDevelopFX = "duckdevelop-fx"

    static let editSidecarExtensions: Set<FileExtension> = [.photoEdit, .duckDevelop, .duckDevelopFX]

    static let imageExtensions: Set<FileExtension> = [
        .rawFuji, .rawGeneric, .rawSony, .rawCanon2, .rawCanon3, .rawNikon, .rawAdobe, .rawOlympus, .rawPanasonic, .rawPentax,
        .hif, .heic, .heif, .heics, .heifs, .avif, .avifs, .jpeg, .jpegExtended
    ]

    static let rawExtensions: Set<String> = [
        "raf", "raw", "arw", "cr2", "cr3", "nef", "dng", "orf", "rw2", "pef"
    ]

    static let rawLikeExtensions: Set<String> = [
        "heic", "heif", "hif", "heics", "heifs", "avif", "avifs", "raf", "arw", "cr2", "cr3", "nef", "dng", "orf", "rw2", "pef"
    ]

    /// Extensions that should be treated as HEIF-family image containers.
    /// Used to pick the right decode path (NSImage native vs. ImageIO
    /// embedded thumbnail).
    static let heifLikeExtensions: Set<String> = ["heic", "heif", "hif", "heics", "heifs", "avif", "avifs"]

    /// Returns a direct UTType / ImageIO hint to bypass container sniffing and unlock hardware decoders.
    static func typeIdentifierHint(for ext: String) -> CFString? {
        switch ext.lowercased() {
        case "heic", "heics":
            return "public.heic" as CFString
        case "heif", "heifs", "hif":
            return "public.heif" as CFString
        case "avif", "avifs":
            return "public.avif" as CFString
        case "jpg", "jpeg":
            return "public.jpeg" as CFString
        case "png":
            return "public.png" as CFString
        default:
            return nil
        }
    }
}

// MARK: - Scanner

/// O(1) extension → enum case dictionary. Replaces the old two-step lookup
/// (`Set.contains` + `FileExtension(rawValue:)` which internally scans every
/// case). Built once at type-init.
private let extensionLookup: [String: FileExtension] = {
    var d: [String: FileExtension] = [:]
    d.reserveCapacity(FileExtension.allCases.count)
    for ext in FileExtension.allCases {
        d[ext.rawValue] = ext
    }
    return d
}()

struct FileScanner: Sendable {

    struct ScanResult: Sendable {
        let sourceDirectories: [URL]
        let photoSets: [PhotoSet]
        let scannedFileCount: Int
        let ignoredFileCount: Int
        let failedDirectories: [URL]
        /// Lowercased standardized paths of `.xmp` files discovered during directory
        /// enumeration, or `nil` for individual-file imports where full directory
        /// contents weren't enumerated.
        let xmpPaths: Set<String>?

        init(
            sourceDirectories: [URL],
            photoSets: [PhotoSet],
            scannedFileCount: Int,
            ignoredFileCount: Int,
            failedDirectories: [URL] = [],
            xmpPaths: Set<String>? = nil
        ) {
            self.sourceDirectories = sourceDirectories
            self.photoSets = photoSets
            self.scannedFileCount = scannedFileCount
            self.ignoredFileCount = ignoredFileCount
            self.failedDirectories = failedDirectories
            self.xmpPaths = xmpPaths
        }
    }

    func scanDirectory(_ url: URL) async throws -> ScanResult {
        AppLogger.scanner.info("Starting scan of directory: \(url.path)")
        return try await Task(priority: .userInitiated) {
            let fm = FileManager.default
            guard fm.isReadableFile(atPath: url.path),
                  fm.isDirectory(atPath: url.path)
            else {
                AppLogger.scanner.error("Scan failed: path is not a directory or not readable: \(url.path)")
                throw ScanError.notADirectory(url.path)
            }

            let keys: Set<URLResourceKey> = [
                .isDirectoryKey, .isPackageKey, .isRegularFileKey,
                .fileSizeKey, .contentModificationDateKey
            ]
            guard let enumerator = fm.enumerator(
                at: url,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else {
                AppLogger.scanner.error("Scan failed: unable to create enumerator for \(url.path)")
                throw ScanError.notADirectory(url.path)
            }

            var mediaURLsByBaseName: [String: [URL]] = [:]
            var sidecars: [String: URL] = [:]
            var fxSidecars: [String: URL] = [:]
            var fileSizesByGroup: [String: Int64] = [:]
            var modDatesByGroup: [String: Date] = [:]
            var ignoredFileCount = 0

            var xmpPaths = Set<String>()
            while let itemURL = enumerator.nextObject() as? URL {
                try Task.checkCancellation()

                let ext = itemURL.pathExtension.lowercased()
                if ext == "xmp" { xmpPaths.insert(itemURL.standardizedFileURL.path.lowercased()) }
                guard let extensionKind = extensionLookup[ext] else {
                    if itemURL.hasDirectoryPath {
                        continue
                    }
                    ignoredFileCount += 1
                    continue
                }

                // Read prefetched resourceValues from itemURL BEFORE standardizing
                // (standardizing discards DirectoryEnumerator's stat cache), and catch
                // per-file errors so one unreadable file/broken symlink doesn't abort the scan.
                let values: URLResourceValues
                do {
                    values = try itemURL.resourceValues(forKeys: keys)
                } catch {
                    ignoredFileCount += 1
                    continue
                }
                let standardizedURL = itemURL.standardizedFileURL
                let baseName = standardizedURL.deletingPathExtension().lastPathComponent
                let groupingKey = Self.groupingKey(for: standardizedURL)

                if FileExtension.imageExtensions.contains(extensionKind),
                   values.isRegularFile == true,
                   !baseName.isEmpty {
                    mediaURLsByBaseName[groupingKey, default: []].append(standardizedURL)
                    if let size = values.fileSize {
                        fileSizesByGroup[groupingKey, default: 0] += Int64(size)
                    }
                    if let modDate = values.contentModificationDate, modDatesByGroup[groupingKey] == nil {
                        modDatesByGroup[groupingKey] = modDate
                    }
                } else if FileExtension.editSidecarExtensions.contains(extensionKind),
                          (values.isRegularFile == true || values.isDirectory == true || values.isPackage == true),
                          !baseName.isEmpty {
                    if extensionKind == .duckDevelopFX {
                        fxSidecars[groupingKey] = standardizedURL
                    } else {
                        sidecars[groupingKey] = standardizedURL
                    }
                    if let size = values.fileSize {
                        fileSizesByGroup[groupingKey, default: 0] += Int64(size)
                    }

                    if values.isDirectory == true || values.isPackage == true {
                        enumerator.skipDescendants()
                    }
                } else {
                    ignoredFileCount += 1
                }
            }

            let photoSets = Self.assemble(
                media: mediaURLsByBaseName,
                sidecars: sidecars,
                fxSidecars: fxSidecars,
                xmpPaths: xmpPaths,
                fileSizes: fileSizesByGroup,
                modDates: modDatesByGroup
            )
            let total = photoSets.reduce(0) { $0 + $1.allFiles.count }
            AppLogger.scanner.info("Scan completed for \(url.lastPathComponent): found \(photoSets.count) photo sets, \(total) files. Ignored \(ignoredFileCount) items.")

            return ScanResult(
                sourceDirectories: [url],
                photoSets: photoSets,
                scannedFileCount: total,
                ignoredFileCount: ignoredFileCount,
                xmpPaths: xmpPaths
            )
        }.value
    }

    /// Group a flat list of individual files (e.g. dropped or imported via the
    /// open panel) into PhotoSets using the same base-name + sidecar logic as a
    /// recursive directory scan.
    func scanFiles(_ urls: [URL]) async -> ScanResult {
        AppLogger.scanner.info("Starting scan of \(urls.count) individual files")
        return await Task(priority: .userInitiated) {
            let keys: Set<URLResourceKey> = [
                .isDirectoryKey, .isPackageKey, .isRegularFileKey,
                .fileSizeKey, .contentModificationDateKey
            ]

            var mediaURLsByBaseName: [String: [URL]] = [:]
            var sidecars: [String: URL] = [:]
            var fxSidecars: [String: URL] = [:]
            var fileSizesByGroup: [String: Int64] = [:]
            var modDatesByGroup: [String: Date] = [:]
            var ignoredFileCount = 0
            var failedFiles: [URL] = []

            for itemURL in urls {
                do {
                    try Task.checkCancellation()

                    let ext = itemURL.pathExtension.lowercased()
                    guard let extensionKind = extensionLookup[ext] else {
                        ignoredFileCount += 1
                        continue
                    }

                    let standardizedURL = itemURL.standardizedFileURL
                    let values = try standardizedURL.resourceValues(forKeys: keys)
                    let baseName = standardizedURL.deletingPathExtension().lastPathComponent
                    let groupingKey = Self.groupingKey(for: standardizedURL)

                    if FileExtension.imageExtensions.contains(extensionKind),
                       values.isRegularFile == true,
                       !baseName.isEmpty {
                        mediaURLsByBaseName[groupingKey, default: []].append(standardizedURL)
                        if let size = values.fileSize {
                            fileSizesByGroup[groupingKey, default: 0] += Int64(size)
                        }
                        if let modDate = values.contentModificationDate, modDatesByGroup[groupingKey] == nil {
                            modDatesByGroup[groupingKey] = modDate
                        }
                    } else if FileExtension.editSidecarExtensions.contains(extensionKind),
                              (values.isRegularFile == true || values.isDirectory == true || values.isPackage == true),
                              !baseName.isEmpty {
                        if extensionKind == .duckDevelopFX {
                            fxSidecars[groupingKey] = standardizedURL
                        } else {
                            sidecars[groupingKey] = standardizedURL
                        }
                        if let size = values.fileSize {
                            fileSizesByGroup[groupingKey, default: 0] += Int64(size)
                        }
                    } else {
                        ignoredFileCount += 1
                    }
                } catch {
                    AppLogger.scanner.warning("Skipped unreadable file during import: \(itemURL.path)")
                    failedFiles.append(itemURL)
                }
            }

            let photoSets = Self.assemble(
                media: mediaURLsByBaseName,
                sidecars: sidecars,
                fxSidecars: fxSidecars,
                fileSizes: fileSizesByGroup,
                modDates: modDatesByGroup
            )
            let total = photoSets.reduce(0) { $0 + $1.allFiles.count }
            AppLogger.scanner.info("Import scan completed: grouped \(urls.count) items into \(photoSets.count) photo sets.")

            return ScanResult(
                sourceDirectories: [],
                photoSets: photoSets,
                scannedFileCount: total,
                ignoredFileCount: ignoredFileCount,
                failedDirectories: failedFiles
            )
        }.value
    }

    /// Build sorted PhotoSets by merging sidecars into matching base names.
    private static func assemble(
        media: [String: [URL]],
        sidecars: [String: URL],
        fxSidecars: [String: URL] = [:],
        xmpPaths: Set<String>? = nil,
        fileSizes: [String: Int64] = [:],
        modDates: [String: Date] = [:]
    ) -> [PhotoSet] {
        var photoSets: [PhotoSet] = []
        var processed: Set<String> = []

        for (groupingKey, mediaURLs) in media {
            processed.insert(groupingKey)
            var photo = PhotoSet(
                baseName: displayBaseName(for: groupingKey),
                mediaFiles: mediaURLs,
                editPath: sidecars[groupingKey],
                fxEditPath: fxSidecars[groupingKey],
                totalFileSize: fileSizes[groupingKey],
                modificationDate: modDates[groupingKey]
            )
            photo.sidecarConflicts = mediaURLs.filter { file in
                // Directory scans already saw every filename. Avoid network stats
                // except for possible conflicts and individually imported files.
                if let xmpPaths {
                    guard xmpPaths.contains(file.appendingPathExtension("xmp").path.lowercased()),
                          xmpPaths.contains(XMPTaggingService.exportSidecarURL(for: file).path.lowercased())
                    else { return false }
                }
                return XMPTaggingService.hasConflictingSidecars(file)
            }
            photoSets.append(photo)
        }

        // Handle sidecar-only entries (rare edge case).
        for (groupingKey, path) in sidecars where !processed.contains(groupingKey) {
            processed.insert(groupingKey)
            photoSets.append(PhotoSet(
                baseName: displayBaseName(for: groupingKey),
                mediaFiles: [],
                editPath: path,
                fxEditPath: fxSidecars[groupingKey],
                totalFileSize: fileSizes[groupingKey],
                modificationDate: modDates[groupingKey]
            ))
        }
        for (groupingKey, fxPath) in fxSidecars where !processed.contains(groupingKey) {
            processed.insert(groupingKey)
            photoSets.append(PhotoSet(
                baseName: displayBaseName(for: groupingKey),
                mediaFiles: [],
                editPath: nil,
                fxEditPath: fxPath,
                totalFileSize: fileSizes[groupingKey],
                modificationDate: modDates[groupingKey]
            ))
        }

        // Sorting moved to the ViewModel (scanSourceDirectories) so the data
        // crosses the actor boundary in a single order instead of being
        // sorted three times across the pipeline.

        return photoSets
    }

    /// Scan multiple directories recursively and concurrently, combining the results.
    func scanDirectories(_ urls: [URL]) async -> ScanResult {
        if urls.isEmpty {
            return ScanResult(sourceDirectories: [], photoSets: [], scannedFileCount: 0, ignoredFileCount: 0, failedDirectories: [])
        }

        return await withTaskGroup(of: ScanResult.self) { group in
            for url in urls {
                group.addTask {
                    do {
                        return try await self.scanDirectory(url)
                    } catch {
                        return ScanResult(
                            sourceDirectories: [url],
                            photoSets: [],
                            scannedFileCount: 0,
                            ignoredFileCount: 0,
                            failedDirectories: [url]
                        )
                    }
                }
            }

            var allPhotoSets: [PhotoSet] = []
            var totalScanned = 0
            var totalIgnored = 0
            var failedDirs: [URL] = []
            var combinedXmpPaths = Set<String>()
            var allHaveXmpPaths = true

            for await result in group {
                allPhotoSets.append(contentsOf: result.photoSets)
                totalScanned += result.scannedFileCount
                totalIgnored += result.ignoredFileCount
                failedDirs.append(contentsOf: result.failedDirectories)
                if let xmpPaths = result.xmpPaths {
                    combinedXmpPaths.formUnion(xmpPaths)
                } else {
                    allHaveXmpPaths = false
                }
            }

            // Sorting moved to the ViewModel (scanSourceDirectories) so the
            // data crosses the actor boundary in a single order instead of
            // being sorted three times across the pipeline.

            return ScanResult(
                sourceDirectories: urls,
                photoSets: allPhotoSets,
                scannedFileCount: totalScanned,
                ignoredFileCount: totalIgnored,
                failedDirectories: failedDirs,
                xmpPaths: allHaveXmpPaths ? combinedXmpPaths : nil
            )
        }
    }

    private static func groupingKey(for url: URL) -> String {
        let parent = url.deletingLastPathComponent().path
        let baseName = url.deletingPathExtension().lastPathComponent
        return parent + "/" + baseName
    }

    private static func displayBaseName(for groupingKey: String) -> String {
        if let slash = groupingKey.lastIndex(of: "/") {
            return String(groupingKey[groupingKey.index(after: slash)...])
        }
        return groupingKey
    }
}

// MARK: - Errors

enum ScanError: LocalizedError {
    case notADirectory(String)

    var errorDescription: String? {
        switch self {
        case .notADirectory(let path):
            return "The selected path is not a valid directory: \(path)"
        }
    }
}
