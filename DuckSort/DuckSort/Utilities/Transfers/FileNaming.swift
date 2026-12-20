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

    mutating func plan(_ photo: PhotoSet, in folder: URL, skipIdentical: Bool = true,
                       embedMetadata: Bool = false) throws -> [PlannedFile] {
        var sources = photo.allFiles
        if photo.duckEditPath == nil,
           let candidate = EditSidecarStore.sidecarURL(for: photo),
           FileManager.default.fileExists(atPath: candidate.path),
           !sources.contains(where: { $0.standardizedFileURL == candidate.standardizedFileURL }) {
            sources.append(candidate)
        }
        guard let first = sources.first else { return [] }
        let directory = folder.standardizedFileURL.resolvingSymlinksInPath()
        let base = first.deletingPathExtension().lastPathComponent
        let fm = FileManager.default
        let sameLocation = sources.allSatisfy {
            $0.standardizedFileURL == folder.appendingPathComponent($0.lastPathComponent).standardizedFileURL
        }
        if occupied[directory] == nil {
            let entries = fm.fileExists(atPath: directory.path)
                ? try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) : []
            occupied[directory] = Set(entries.map { $0.deletingPathExtension().lastPathComponent.lowercased() })
        }
        let names = occupied[directory, default: []]
        func conflicts(_ stem: String) -> Bool {
            names.contains(stem.lowercased()) || photo.mediaFiles.contains {
                names.contains("\(stem).\($0.pathExtension)".lowercased())
            }
        }

        var stem = base
        var skip = sameLocation && skipIdentical
        if !sameLocation && conflicts(base) {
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
                } while conflicts(stem)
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
