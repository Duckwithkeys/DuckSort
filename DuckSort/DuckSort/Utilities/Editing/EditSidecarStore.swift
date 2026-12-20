//
//  EditSidecarStore.swift
//  DuckSort
//
//  Atomic reader/writer for `.duckedit` non-destructive photo edit sidecars.
//

import Foundation

enum EditSidecarStore {
    static let fileExtension = "duckedit"

    /// Canonical `.duckedit` sidecar URL for a photo set, placed in the same
    /// directory as its media files with the shared `baseName`.
    static func sidecarURL(for photoSet: PhotoSet) -> URL? {
        if let existing = photoSet.duckEditPath {
            return existing
        }
        guard let anchor = photoSet.preferredEditMasterURL ?? photoSet.preferredPreviewURL ?? photoSet.mediaFiles.first else {
            return nil
        }
        return sidecarURL(forMediaURL: anchor, baseName: photoSet.baseName)
    }

    static func sidecarURL(forMediaURL url: URL, baseName: String? = nil) -> URL {
        let dir = url.deletingLastPathComponent()
        let stem = baseName ?? url.deletingPathExtension().lastPathComponent
        return dir.appendingPathComponent(stem).appendingPathExtension(fileExtension)
    }

    static func exists(for photoSet: PhotoSet) -> Bool {
        guard let url = sidecarURL(for: photoSet) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// Loads the `.duckedit` recipe for a photo set, or returns `.identity` if none exists.
    static func load(for photoSet: PhotoSet) -> PhotoEditRecipe {
        guard let url = sidecarURL(for: photoSet) else { return .identity }
        return load(from: url) ?? .identity
    }

    static func load(from url: URL) -> PhotoEditRecipe? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            let data = try Data(contentsOf: url)
            var recipe = try JSONDecoder().decode(PhotoEditRecipe.self, from: data)
            recipe.clampAll()
            return recipe
        } catch {
            AppLogger.metadata.warning("Failed to decode .duckedit at \(url.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
    }

    /// Atomically writes `recipe` to disk as a `.duckedit` file. If `recipe.isIdentity`,
    /// removes any existing `.duckedit` sidecar so clean photos don't leave empty files behind.
    @discardableResult
    static func save(_ recipe: PhotoEditRecipe, for photoSet: PhotoSet) throws -> URL? {
        guard let url = sidecarURL(for: photoSet) else { return nil }
        try save(recipe, to: url)
        return recipe.clamped().isIdentity ? nil : url
    }

    static func save(_ recipe: PhotoEditRecipe, to url: URL) throws {
        let clamped = recipe.clamped()
        let fm = FileManager.default
        if clamped.isIdentity {
            if fm.fileExists(atPath: url.path) {
                try fm.removeItem(at: url)
            }
            return
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(clamped)

        // Atomic write via temporary sibling file so a crash or power loss
        // can never corrupt an existing sidecar.
        let tempURL = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
        try data.write(to: tempURL, options: .atomic)
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: url)
        }
    }

    /// Immediately removes any `.duckedit` sidecar file associated with `photoSet`.
    static func delete(for photoSet: PhotoSet) throws {
        let fm = FileManager.default
        var targets = Set<URL>()
        if let existing = photoSet.duckEditPath {
            targets.insert(existing.standardizedFileURL)
        }
        if let canonical = sidecarURL(for: photoSet) {
            targets.insert(canonical.standardizedFileURL)
        }
        for url in targets where fm.fileExists(atPath: url.path) {
            try fm.removeItem(at: url)
        }
    }
}
