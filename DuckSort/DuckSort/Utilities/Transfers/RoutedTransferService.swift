//
//  RoutedTransferService.swift
//  PhotomatorSort
//
//  Executes copy and move using the same export routing rule.
//  For each photo in the plan it computes a destination folder via
//  ExportPathRouter, then performs the requested operation.
//

import Foundation

actor RoutedTransferService {

    private let sidecarService = XMPTaggingService()
    private let stampingRoot: URL?

    init(stampingRoot: URL? = nil) {
        self.stampingRoot = stampingRoot
    }

    struct RoutedJob: Sendable {
        let sourceURL: URL
        let file: PlannedFile
        let tagNames: Set<String>
        let metadata: MetadataSnapshot
        let isMedia: Bool
    }

    /// Per-file item produced by the routing pass. Used to drive both the
    /// size pre-pass and the progress multiplier calculation. Declared at
    /// type scope so the static `chunkedTotalBytes` helper can read it.
    struct FileWalkItem: Sendable {
        let url: URL
        let multiplier: Int
    }

    func execute(
        _ plan: RoutedPlan,
        categoryNameProvider: @Sendable (UUID) -> String?,
        progress: (@Sendable (FileOperationProgress) async -> Void)? = nil
    ) async throws -> RoutedSummary {
        let fm = FileManager.default
        guard fm.isDirectory(atPath: plan.baseDestination.path) else {
            throw TransferError.destinationUnavailable(plan.baseDestination.path)
        }
        if plan.photos.isEmpty {
            return RoutedSummary(
                operation: plan.operation,
                fileCount: 0,
                baseDestination: plan.baseDestination,
                foldersCreated: 0,
                sidecarFailures: 0,
                filesLeftInPlace: 0,
                cleanupFailures: []
            )
        }

        var totalFiles = 0
        var foldersCreated = 0
        var sidecarFailures = 0
        var firstSidecarFailureReason: String? = nil

        // 0. Compute `destinationFolders` ONCE per photo. Used by phases
        //    1, 3, and 5 below — computing it three times was the dominant
        //    overhead on large routed transfers. Standardized immediately:
        //    a routed folder built from an unsanitized rule component (e.g.
        //    camera model "..") or an empty rule can lexically resolve back
        //    onto the source directory, and `Sorted/..` must compare equal
        //    to its parent for the same-source-and-destination guard below
        //    to catch it (Finding 3).
        struct RoutingResult: Sendable {
            let routed: RoutedPhoto
            let folders: [URL]
        }
        let routingResults: [RoutingResult] = plan.photos.map { routed in
            let folders = ExportPathRouter.originalDestinationFolders(
                base: plan.baseDestination,
                rule: plan.rule,
                sortOriginals: plan.sortOriginals,
                originalsFlatFolderSuffix: plan.originalsFlatFolderSuffix,
                metadata: routed.metadata,
                assignedTags: routed.tags,
                categoryNameProvider: categoryNameProvider
            ).map { $0.standardizedFileURL }
            return RoutingResult(routed: routed, folders: folders)
        }

        // Containment guard (Finding 1, Finding 2): every routed folder must
        // stay under the base destination the user chose, checked before any
        // directory is created or byte touched. FilenameSanitizer neutralizes
        // "."/".."-only components and ExportPathRule sanitizes the
        // "No <category>" fallback, but this is the one point that must hold
        // regardless of what produced the folder. `executeJob` re-checks the
        // sidecar folder separately, since it's derived from CollisionResolver's
        // resolved `dest`, not directly from one of these folders.
        let uniqueRoutedFolders = Array(Set(routingResults.flatMap(\.folders)))
        try Self.verifyContained(uniqueRoutedFolders, under: plan.baseDestination)

        // 1. Pre-walk & compute multipliers
        var walkItems: [FileWalkItem] = []
        walkItems.reserveCapacity(routingResults.reduce(0) { $0 + $1.folders.count * $1.routed.photoSet.allFiles.count })
        for result in routingResults {
            let multiplier = result.folders.count
            for fileURL in result.routed.photoSet.allFiles {
                totalFiles += multiplier
                walkItems.append(FileWalkItem(url: fileURL, multiplier: multiplier))
            }
        }

        // 2. Chunked parallel size computation. Avoids the 1-task-per-file
        //    overhead for very large transfers (1,500+ files) by grouping
        //    stat() syscalls into chunks sized to activeProcessorCount.
        let totalBytes = await Self.chunkedTotalBytes(items: walkItems)

        try Self.verifyExistingAncestorContainment(uniqueRoutedFolders, under: plan.baseDestination, fileManager: fm)
        var resolver = CollisionResolver()
        var jobs: [RoutedJob] = []
        jobs.reserveCapacity(routingResults.reduce(0) { $0 + $1.folders.count * $1.routed.photoSet.allFiles.count })
        for result in routingResults {
            let routed = result.routed
            let tagNames = Set(routed.tags.map(\.name))

            for folder in result.folders {
                for file in try resolver.plan(routed.photoSet, in: folder, embedMetadata: plan.embedMetadata) {
                    jobs.append(RoutedJob(
                        sourceURL: file.source,
                        file: file,
                        tagNames: tagNames,
                        metadata: routed.metadata,
                        isMedia: routed.photoSet.mediaFiles.contains(file.source)
                    ))
                }
            }
        }

        if !jobs.isEmpty && jobs.allSatisfy({
            $0.file.destination.standardizedFileURL == $0.sourceURL.standardizedFileURL
        }) {
            throw TransferError.sameSourceAndDestination
        }

        var createdDirectories: [URL] = []
        for folder in uniqueRoutedFolders {
            // Walk up while directories don't exist yet (guaranteed to stop
            // at or below `plan.baseDestination`, which already exists).
            var pendingNew: [URL] = []
            var cursor = folder.standardizedFileURL
            while !fm.fileExists(atPath: cursor.path) && cursor.path != "/" {
                pendingNew.append(cursor)
                cursor = cursor.deletingLastPathComponent().standardizedFileURL
            }
            let existed = fm.fileExists(atPath: folder.path)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            if !existed { foldersCreated += 1 }
            // Now that they exist on disk, resolve symlinks uniformly so
            // `/var` vs `/private/var` matches `plan.baseDestination`.
            for dir in pendingNew {
                createdDirectories.append(dir.resolvingSymlinksInPath().standardizedFileURL)
            }
        }

        // 5b. Re-verify with symlinks resolved after creation as defense-in-depth.
        try Self.verifyResolvedContainment(uniqueRoutedFolders, under: plan.baseDestination)

        // 6. Execute jobs in bounded concurrent task group
        let limit = plan.embedMetadata ? 3 : min(8, ProcessInfo.processInfo.activeProcessorCount)
        let stampers = plan.embedMetadata ? (0..<min(limit, jobs.count)).map { _ in
            MetadataStamper(root: stampingRoot)
        } : []
        var stampWarnings: [String] = []
        let localSidecarService = self.sidecarService
        let iptc = XMPTaggingService.iptcFromPreferences()
        let startTime = Date()
        var completedBytes: Int64 = 0
        var processed = 0
        var copiedSources = Set<URL>()
        var retainedSources = Set<URL>()
        var sidecarFailedSources = Set<URL>()
        var filesLeftInPlace = 0

        try await withThrowingTaskGroup(of: (Int, JobResult).self) { group in
            var index = 0
            func run(_ job: RoutedJob, slot: Int) -> @Sendable () async throws -> (Int, JobResult) {
                {
                    let result = try await self.executeJob(
                        job, stamper: stampers.isEmpty ? nil : stampers[slot],
                        baseDestination: plan.baseDestination, iptc: iptc, sidecarService: localSidecarService
                    )
                    return (slot, result)
                }
            }
            while index < jobs.count && index < limit {
                group.addTask(operation: run(jobs[index], slot: index))
                index += 1
            }

            while let (slot, result) = try await group.next() {
                let (fileSize, sidecarFailureReason, sourceURL, dest, copied, warnings) = result
                stampWarnings += warnings
                processed += 1
                completedBytes += fileSize
                if let sidecarFailureReason {
                    sidecarFailures += 1
                    if firstSidecarFailureReason == nil { firstSidecarFailureReason = sidecarFailureReason }
                    sidecarFailedSources.insert(sourceURL.standardizedFileURL)
                }
                if copied {
                    copiedSources.insert(sourceURL.standardizedFileURL)
                } else {
                    retainedSources.insert(sourceURL.standardizedFileURL)
                    filesLeftInPlace += 1
                }

                let elapsed = Date().timeIntervalSince(startTime)
                let bps = elapsed > 0 ? Double(completedBytes) / elapsed : 0
                await progress?(FileOperationProgress(
                    completed: processed,
                    total: totalFiles,
                    currentName: dest.lastPathComponent,
                    completedBytes: completedBytes,
                    totalBytes: totalBytes,
                    bytesPerSecond: bps
                ))

                if index < jobs.count {
                    group.addTask(operation: run(jobs[index], slot: slot))
                    index += 1
                }
            }
        }

        var cleanupFailures: [URL] = []
        var undoRecord: TransferUndoRecord? = nil
        if plan.operation == .moveOriginals {
            var protectedSources = sidecarFailedSources.union(retainedSources)
            var removedMediaSources = Set<URL>()
            for source in copiedSources.subtracting(retainedSources) {
                do {
                    try fm.removeItem(at: source)
                    removedMediaSources.insert(source)
                } catch {
                    cleanupFailures.append(source)
                    filesLeftInPlace += 1
                    protectedSources.insert(source)
                }
            }
            // RAW and JPEG may share an XMP. Finish all media removals first.
            let protectedSidecars = Set(jobs.filter { protectedSources.contains($0.sourceURL.standardizedFileURL) }
                .compactMap { $0.file.sourceSidecar })
            let orphans = Set(jobs.filter { $0.file.writesSidecar }.compactMap { $0.file.sourceSidecar })
            var removedOrphans = Set<URL>()
            for orphan in orphans.subtracting(protectedSidecars) {
                do {
                    try fm.removeItem(at: orphan)
                    removedOrphans.insert(orphan.standardizedFileURL)
                } catch CocoaError.fileNoSuchFile {
                    continue
                } catch {
                    cleanupFailures.append(orphan)
                }
            }

            // Build undo record for successfully moved files (moves only).
            var movedEntries: [MovedFileEntry] = []
            var generatedSidecars: [URL] = []
            var recordedOriginals = Set<URL>()
            for job in jobs {
                let src = job.sourceURL.standardizedFileURL
                let dst = job.file.destination.standardizedFileURL
                if removedMediaSources.contains(src),
                   !recordedOriginals.contains(src),
                   fm.fileExists(atPath: dst.path) {
                    movedEntries.append(MovedFileEntry(originalURL: src, destinationURL: dst))
                    recordedOriginals.insert(src)
                }
                if job.file.writesSidecar, !sidecarFailedSources.contains(src) {
                    let dstSidecar = XMPTaggingService.exportSidecarURL(for: dst, usesFullFilename: job.file.usesFullFilename).standardizedFileURL
                    if let srcSidecar = job.file.sourceSidecar?.standardizedFileURL,
                       removedOrphans.contains(srcSidecar),
                       !recordedOriginals.contains(srcSidecar),
                       fm.fileExists(atPath: dstSidecar.path) {
                        movedEntries.append(MovedFileEntry(originalURL: srcSidecar, destinationURL: dstSidecar))
                        recordedOriginals.insert(srcSidecar)
                    } else if fm.fileExists(atPath: dstSidecar.path) {
                        generatedSidecars.append(dstSidecar)
                    }
                }
            }
            if !movedEntries.isEmpty {
                undoRecord = TransferUndoRecord(
                    operationDescription: "Routed Move to \(plan.baseDestination.lastPathComponent)",
                    destinationRoot: plan.baseDestination,
                    movedFiles: movedEntries,
                    generatedSidecars: generatedSidecars,
                    createdDirectories: createdDirectories
                )
            }
        }

        return RoutedSummary(
            operation: plan.operation,
            fileCount: processed,
            baseDestination: plan.baseDestination,
            foldersCreated: foldersCreated,
            sidecarFailures: sidecarFailures,
            filesLeftInPlace: filesLeftInPlace,
            cleanupFailures: cleanupFailures,
            stampWarnings: stampWarnings,
            firstSidecarFailureReason: firstSidecarFailureReason,
            undoRecord: undoRecord
        )
    }

    // MARK: - Sidecar writing

    private typealias JobResult = (Int64, String?, URL, URL, Bool, [String])

    nonisolated private func executeJob(
        _ job: RoutedJob,
        stamper: MetadataStamper?,
        baseDestination: URL,
        iptc: IPTCMetadata,
        sidecarService: XMPTaggingService
    ) async throws -> JobResult {
        try Task.checkCancellation()
        let fm = FileManager.default
        let dest = job.file.destination
        let fileSize = (try? fm.attributesOfItem(atPath: job.sourceURL.path)[.size] as? Int64) ?? 0
        guard job.file.resolution != .skip else {
            return (fileSize, nil, job.sourceURL, dest, false, [])
        }
        if let stamper, job.isMedia {
            try Self.verifyResolvedContainment([dest.deletingLastPathComponent()], under: baseDestination)
            let payload = SidecarPayload(tagNames: job.tagNames, capture: job.metadata, iptc: iptc)
            let warnings = try await stamper.export(job.file, payload: payload)
            return (fileSize, nil, job.sourceURL, dest, true, warnings)
        }
        try fm.copyItem(at: job.sourceURL, to: dest)
        var sidecarFailureReason: String? = nil
        if job.file.writesSidecar {
            let payload = SidecarPayload(
                tagNames: job.tagNames,
                capture: job.metadata,
                iptc: iptc
            )
            // The sidecar path is derived from `dest`, a CollisionResolver
            // result, not directly from one of the folders the phase-0
            // containment guard checked. Nothing else enforces that the
            // resolver stays inside the destination, so re-check before
            // writing the sidecar.
            let sidecarFolder = XMPTaggingService.exportSidecarURL(for: dest).deletingLastPathComponent()
            try Self.verifyContained([sidecarFolder], under: baseDestination)
            try Self.verifyResolvedContainment([sidecarFolder], under: baseDestination)
            do {
                try sidecarService.writeExportSidecar(
                    payload,
                    besideDestinationFile: dest,
                    mergingSourceSidecar: job.file.sourceSidecar,
                    usesFullFilename: job.file.usesFullFilename,
                    exclusive: true
                )
            } catch {
                sidecarFailureReason = error.localizedDescription
                AppLogger.transfer.error("Sidecar export failed for \(job.sourceURL.lastPathComponent): \(error.localizedDescription) [\(job.file.sourceSidecar?.path ?? dest.path)]")
            }
        }

        return (fileSize, sidecarFailureReason, job.sourceURL, dest, true, [])
    }



    // MARK: - Containment guard

    /// True when `path` is `basePath` itself or a descendant of it.
    /// Shared by `verifyContained`, `verifyResolvedContainment`, and
    /// `PreFlightVisualizerView`'s dry-run containment check so the two
    /// call sites can't drift. `basePath == "/"` needs special-casing:
    /// `"/" + "/"` is `"//"`, which no real path starts with, so a bare
    /// `hasPrefix(basePath + "/")` would reject every folder when the
    /// chosen destination is the filesystem root.
    static func isContained(_ path: String, under basePath: String) -> Bool {
        if path == basePath { return true }
        let prefix = basePath == "/" ? "/" : basePath + "/"
        return path.hasPrefix(prefix)
    }

    /// Every routed folder must be `base` itself or a descendant of it.
    /// Throws `TransferError.destinationEscapesBase` for the first folder
    /// that isn't, before `execute` creates any directory or touches any
    /// file. Purely lexical (`standardizedFileURL` does not resolve
    /// symlinks), so it catches `..`-style escapes before anything exists
    /// on disk, but cannot see a symlink planted inside the destination —
    /// see `verifyResolvedContainment` for that.
    static func verifyContained(_ folders: [URL], under base: URL) throws {
        let basePath = base.standardizedFileURL.path
        var seenURLs = Set<URL>()
        var seenPaths = Set<String>()
        for folder in folders {
            guard seenURLs.insert(folder).inserted else { continue }
            let folderPath = folder.standardizedFileURL.path
            guard seenPaths.insert(folderPath).inserted else { continue }
            guard Self.isContained(folderPath, under: basePath) else {
                throw TransferError.destinationEscapesBase(folder)
            }
        }
    }

    /// Same check as `verifyContained`, but with symlinks resolved on both
    /// sides. `resolvingSymlinksInPath()` only resolves path segments that
    /// already exist, so this can only run after the directories in
    /// question have been created — a symlink named to match a routed
    /// folder (e.g. an attacker's camera model) is otherwise invisible to a
    /// pre-creation lexical check, and `createDirectory`/`copyItem` would
    /// walk straight through it. Both `base` and `folder` are resolved the
    /// same way because macOS `/tmp` and `/var` are themselves symlinks —
    /// resolving only one side would reject every real destination under
    /// them.
    /// Walks each target folder up to its deepest existing ancestor on disk and
    /// verifies that resolving symlinks on that ancestor stays inside `base`.
    /// Prevents `createDirectory(withIntermediateDirectories: true)` from walking
    /// through a planted symlink inside `base` to create directories outside it,
    /// while still allowing `base` itself to be reached through a symlink.
    static func verifyExistingAncestorContainment(
        _ folders: [URL],
        under base: URL,
        fileManager fm: FileManager = .default
    ) throws {
        let basePath = base.resolvingSymlinksInPath().path
        var seenURLs = Set<URL>()
        var seenPaths = Set<String>()
        for folder in folders {
            guard seenURLs.insert(folder).inserted else { continue }
            let standardized = folder.standardizedFileURL
            guard seenPaths.insert(standardized.path).inserted else { continue }
            var probe = standardized
            while !fm.fileExists(atPath: probe.path) && probe.path != "/" {
                let parent = probe.deletingLastPathComponent()
                if parent.path == probe.path { break }
                probe = parent
            }
            let real = probe.resolvingSymlinksInPath().path
            guard Self.isContained(real, under: basePath) else {
                throw TransferError.destinationEscapesBase(folder)
            }
        }
    }

    static func verifyResolvedContainment(_ folders: [URL], under base: URL) throws {
        let basePath = base.resolvingSymlinksInPath().path
        var seenURLs = Set<URL>()
        var seenPaths = Set<String>()
        for folder in folders {
            guard seenURLs.insert(folder).inserted else { continue }
            let standardized = folder.standardizedFileURL
            guard seenPaths.insert(standardized.path).inserted else { continue }
            let real = standardized.resolvingSymlinksInPath().path
            guard Self.isContained(real, under: basePath) else {
                throw TransferError.destinationEscapesBase(folder)
            }
        }
    }

    // MARK: - Chunked file size computation

    /// Compute total bytes across every file in `items`, applying each
    /// item's multiplier. Groups stat() syscalls into chunks sized to
    /// the active CPU count so 1,500 files don't spawn 1,500 task objects
    /// for trivial work. Multiplier-aware so routed plans (one source →
    /// many destinations) count correctly.
    private static func chunkedTotalBytes(
        items: [FileWalkItem]
    ) async -> Int64 {
        guard !items.isEmpty else { return 0 }
        let cores = max(1, ProcessInfo.processInfo.activeProcessorCount)
        let chunkSize = max(50, items.count / cores)

        return await withTaskGroup(of: Int64.self) { group in
            for chunkStart in stride(from: 0, to: items.count, by: chunkSize) {
                let upper = min(chunkStart + chunkSize, items.count)
                let slice = Array(items[chunkStart..<upper])
                group.addTask {
                    let fm = FileManager.default
                    var sum: Int64 = 0
                    for item in slice {
                        let size = (try? fm.attributesOfItem(atPath: item.url.path)[.size] as? Int64) ?? 0
                        sum += size * Int64(item.multiplier)
                    }
                    return sum
                }
            }
            var total: Int64 = 0
            for await partial in group { total += partial }
            return total
        }
    }
}
