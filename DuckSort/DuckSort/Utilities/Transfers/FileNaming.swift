import CryptoKit
import Foundation

enum CollisionResolution: Sendable, Equatable {
    case skip
    case rename(URL)
    case normal(URL)

    var label: String {
        switch self {
        case .skip: return "Skip (already present)"
        case .rename: return "Rename (sequential suffix)"
        case .normal: return "New file"
        }
    }
}

struct PlannedFile: Sendable {
    let source: URL
    let destination: URL
    let resolution: CollisionResolution
    let sourceSidecar: URL?
    let writesSidecar: Bool

    var usesFullFilename: Bool {
        sourceSidecar == source.appendingPathExtension("xmp")
    }

    var destinationSidecarURL: URL {
        usesFullFilename
            ? destination.appendingPathExtension("xmp")
            : XMPTaggingService.exportSidecarURL(for: destination)
    }
}

/// Reserve one stem per photo set before concurrent transfers begin.
/// Each distinct sidecar gets one writer, even when siblings share it.
struct CollisionResolver {
    private var occupied: [URL: Set<String>] = [:]
    private var resolvedFolders: [URL: (standardizedPath: String, resolved: URL)] = [:]

    mutating func plan(_ photo: PhotoSet, in folder: URL, skipIdentical: Bool = true,
                       embedMetadata: Bool = false) throws -> [PlannedFile] {
        let sources = photo.allFiles
        guard let first = sources.first else { return [] }
        let folderPath: String
        let directory: URL
        if let cached = resolvedFolders[folder] {
            folderPath = cached.standardizedPath
            directory = cached.resolved
        } else {
            let standardized = folder.standardizedFileURL
            let resolved = standardized.resolvingSymlinksInPath()
            folderPath = standardized.path
            directory = resolved
            resolvedFolders[folder] = (folderPath, resolved)
        }
        let base = first.deletingPathExtension().lastPathComponent
        let fm = FileManager.default
        let sameLocation: Bool
        if let parentPath = photo.parentDirectoryPath, sources.count == 1 {
            sameLocation = (parentPath == folderPath)
        } else {
            sameLocation = sources.allSatisfy {
                $0.deletingLastPathComponent().standardizedFileURL.path == folderPath
            }
        }
        if occupied[directory] == nil {
            let entries = fm.fileExists(atPath: directory.path)
                ? try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) : []
            occupied[directory] = Set(entries.map { $0.deletingPathExtension().lastPathComponent.lowercased() })
        }

        // Check against `occupied[directory]` without holding a separate local
        // copy of the Set across the `.insert` below — holding a copy raises
        // refcount to 2 and forces Swift CoW to clone the entire Set on every
        // photo (O(N²) for large single-folder transfers).
        func conflicts(_ stem: String, in names: Set<String>) -> Bool {
            names.contains(stem.lowercased()) || photo.mediaFiles.contains {
                names.contains("\(stem).\($0.pathExtension)".lowercased())
            }
        }

        var stem = base
        var skip = sameLocation && skipIdentical
        let baseConflicts = occupied[directory].map { conflicts(base, in: $0) } ?? false
        if !sameLocation && baseConflicts {
            // A byte-identical destination still lacks the requested edits.
            if skipIdentical && !embedMetadata {
                skip = try sources.allSatisfy { source in
                    try Self.identical(source, folder.appendingPathComponent(source.lastPathComponent))
                }
            }
            if !skip {
                var suffix = 1
                repeat {
                    stem = "\(base)-\(suffix)"
                    suffix += 1
                } while occupied[directory].map { conflicts(stem, in: $0) } ?? false
            }
        }
        occupied[directory, default: []].insert(stem.lowercased())
        let sidecars = try XMPTaggingService.mediaSidecars(for: photo)
        var writers = Set<URL>()
        return sources.map { source in
            let name = stem == base ? source.lastPathComponent : "\(stem).\(source.pathExtension)"
            let dest = folder.appendingPathComponent(name)
            return PlannedFile(
                source: source, destination: dest,
                resolution: skip ? .skip : (stem == base ? .normal(dest) : .rename(dest)),
                sourceSidecar: sidecars[source],
                writesSidecar: !skip && sidecars[source].map { writers.insert($0).inserted } == true
            )
        }
    }

    private static func identical(_ source: URL, _ destination: URL) throws -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: destination.path) else { return false }
        let lhs = try fm.attributesOfItem(atPath: source.path)
        let rhs = try fm.attributesOfItem(atPath: destination.path)
        guard lhs[.type] as? FileAttributeType == .typeRegular,
              rhs[.type] as? FileAttributeType == .typeRegular,
              let size = lhs[.size] as? Int64, size == rhs[.size] as? Int64 else { return false }
        return try digest(source) == digest(destination)
    }

    private static func digest(_ url: URL) throws -> SHA256.Digest {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hasher = SHA256()
        while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize()
    }
}
