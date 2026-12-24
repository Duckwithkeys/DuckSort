//
//  TransferUndoJournal.swift
//  DuckSort
//
//  Records completed Move and Routed Move operations so an accidental folder
//  transfer can be reversed safely—restoring files and sidecars to their exact
//  original locations without overwriting newer files or deleting non-empty folders.
//

import Foundation

struct MovedFileEntry: Sendable, Equatable {
    let originalURL: URL
    let destinationURL: URL
}

struct TransferUndoRecord: Identifiable, Sendable, Equatable {
    let id: UUID
    let timestamp: Date
    let operationDescription: String
    let destinationRoot: URL
    /// Files moved from `originalURL` -> `destinationURL` that can be moved back.
    let movedFiles: [MovedFileEntry]
    /// Export sidecars newly created at the destination when no source sidecar existed.
    let generatedSidecars: [URL]
    /// Directories created during the transfer (deepest-first pruning on undo).
    let createdDirectories: [URL]

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        operationDescription: String,
        destinationRoot: URL,
        movedFiles: [MovedFileEntry],
        generatedSidecars: [URL] = [],
        createdDirectories: [URL] = []
    ) {
        self.id = id
        self.timestamp = timestamp
        self.operationDescription = operationDescription
        self.destinationRoot = destinationRoot.standardizedFileURL
        self.movedFiles = movedFiles
        self.generatedSidecars = generatedSidecars
        self.createdDirectories = createdDirectories
    }

    var fileCount: Int { movedFiles.count }
    var isEmpty: Bool { movedFiles.isEmpty }
}

struct TransferUndoSummary: Sendable, Equatable {
    let restoredCount: Int
    let skippedConflicts: [URL]
    let missingDestinations: [URL]
    let failedRestores: [URL]
    let removedDirectories: Int

    var hadIssues: Bool {
        !skippedConflicts.isEmpty || !missingDestinations.isEmpty || !failedRestores.isEmpty
    }
}

/// Bounded in-memory stack of recent Move transfers.
struct TransferUndoJournal: Sendable {
    private(set) var records: [TransferUndoRecord] = []
    let maxDepth: Int

    init(maxDepth: Int = 5) {
        self.maxDepth = max(1, maxDepth)
    }

    var latest: TransferUndoRecord? { records.last }
    var isEmpty: Bool { records.isEmpty }

    mutating func push(_ record: TransferUndoRecord) {
        guard !record.isEmpty else { return }
        records.append(record)
        if records.count > maxDepth {
            records.removeFirst(records.count - maxDepth)
        }
    }

    @discardableResult
    mutating func popLatest() -> TransferUndoRecord? {
        records.popLast()
    }

    mutating func clear() {
        records.removeAll()
    }
}

actor TransferUndoService {
    func undo(_ record: TransferUndoRecord) async -> TransferUndoSummary {
        let fm = FileManager.default
        var restoredCount = 0
        var skippedConflicts: [URL] = []
        var missingDestinations: [URL] = []
        var failedRestores: [URL] = []
        var restoredDestinations = Set<URL>()

        // Deduplicate by destinationURL in case multiple jobs referenced the same sidecar.
        var seenDestinations = Set<URL>()
        let uniqueMoves = record.movedFiles.filter { entry in
            seenDestinations.insert(entry.destinationURL.standardizedFileURL).inserted
        }

        for entry in uniqueMoves {
            let dest = entry.destinationURL.standardizedFileURL
            let orig = entry.originalURL.standardizedFileURL

            guard fm.fileExists(atPath: dest.path) else {
                missingDestinations.append(dest)
                continue
            }
            // Never overwrite a file that now occupies the original path.
            if fm.fileExists(atPath: orig.path) {
                skippedConflicts.append(orig)
                continue
            }

            let origParent = orig.deletingLastPathComponent()
            if !fm.fileExists(atPath: origParent.path) {
                do {
                    try fm.createDirectory(at: origParent, withIntermediateDirectories: true)
                } catch {
                    failedRestores.append(orig)
                    continue
                }
            }

            do {
                try fm.moveItem(at: dest, to: orig)
                restoredCount += 1
                restoredDestinations.insert(dest)
            } catch {
                AppLogger.transfer.error("TransferUndoService: failed to restore \(dest.lastPathComponent): \(error.localizedDescription)")
                failedRestores.append(dest)
            }
        }

        // Remove newly generated export sidecars only if we restored files cleanly
        // (and never if the sidecar is no longer present).
        if restoredCount > 0 {
            for sidecar in Set(record.generatedSidecars.map(\.standardizedFileURL)) {
                guard fm.fileExists(atPath: sidecar.path) else { continue }
                try? fm.removeItem(at: sidecar)
            }
        }

        // Prune created directories deepest-first, and ONLY if completely empty
        // and strictly inside `destinationRoot`.
        let rootPath = record.destinationRoot.resolvingSymlinksInPath().standardizedFileURL.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let sortedDirs = Array(Set(record.createdDirectories.map { $0.resolvingSymlinksInPath().standardizedFileURL }))
            .sorted { $0.path.count > $1.path.count }

        var removedDirectories = 0
        for dir in sortedDirs {
            let dirPath = dir.path
            guard dirPath != rootPath, dirPath.hasPrefix(rootPrefix) else { continue }
            guard let contents = try? fm.contentsOfDirectory(atPath: dirPath),
                  contents.isEmpty else {
                continue
            }
            if (try? fm.removeItem(at: dir)) != nil {
                removedDirectories += 1
            }
        }

        return TransferUndoSummary(
            restoredCount: restoredCount,
            skippedConflicts: skippedConflicts,
            missingDestinations: missingDestinations,
            failedRestores: failedRestores,
            removedDirectories: removedDirectories
        )
    }
}
