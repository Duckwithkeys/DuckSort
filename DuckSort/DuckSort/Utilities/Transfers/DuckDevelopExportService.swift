//
//  DuckDevelopExportService.swift
//  DuckSort
//
//  Off-main-actor service for rendering developed companion copies via
//  DuckDevelop. Renders and XMP-stamps each unique photo ONCE, then
//  distributes collision-safe copies into sorted per-rule folders and/or
//  a flat deduplicated folder (ideal for Apple Photos import).
//

import Foundation

struct DuckDevelopExportResult: Sendable {
    var sortedCount: Int = 0
    var flatCount: Int = 0
    var failedFiles: [String] = []
    var warnings: [String] = []
    var launchError: String? = nil
    var exitCode: Int32 = 0
    var stderr: String = ""
    var wasCancelled: Bool = false

    var totalExported: Int { sortedCount + flatCount }
}

actor DuckDevelopExportService {
    struct ManifestJob: Codable, Sendable {
        let sourcePath: String
        let recipePath: String?
        let outputPath: String
    }

    struct Manifest: Codable, Sendable {
        let quality: UInt8
        let jobs: [ManifestJob]
    }

    struct RenderResult: Sendable {
        let exitCode: Int32
        let stderr: String
        let launchError: String?
    }

    typealias RenderRunner = @Sendable (_ executableURL: URL, _ manifestURL: URL) async -> RenderResult

    private let stampingRoot: URL?
    private let renderRunner: RenderRunner

    init(
        stampingRoot: URL? = nil,
        renderRunner: @escaping RenderRunner = DuckDevelopExportService.defaultRenderRunner
    ) {
        self.stampingRoot = stampingRoot
        self.renderRunner = renderRunner
    }

    static func defaultRenderRunner(executableURL: URL, manifestURL: URL) async -> RenderResult {
        final class ProcessBox: @unchecked Sendable {
            private let lock = NSLock()
            private var process: Process?
            private var cancelled = false

            /// Atomically checks cancellation, records `proc`, and starts it so
            /// `terminate()` can never miss a process that hasn't started yet.
            func runIfNotCancelled(_ proc: Process) throws -> Bool {
                lock.lock()
                if cancelled {
                    lock.unlock()
                    return false
                }
                process = proc
                do {
                    try proc.run()
                } catch {
                    process = nil
                    lock.unlock()
                    throw error
                }
                lock.unlock()
                return true
            }

            func terminate() {
                lock.lock()
                cancelled = true
                let p = process
                lock.unlock()
                if let p, p.isRunning { p.terminate() }
            }
        }
        let box = ProcessBox()
        return await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                let proc = Process()
                let errPipe = Pipe()
                proc.executableURL = executableURL
                proc.arguments = ["--export-job=\(manifestURL.path)"]
                proc.standardError = errPipe
                do {
                    let started = try box.runIfNotCancelled(proc)
                    guard started else {
                        return RenderResult(exitCode: -1, stderr: "", launchError: nil)
                    }
                } catch {
                    return RenderResult(exitCode: -1, stderr: "", launchError: error.localizedDescription)
                }
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                let errText = String(decoding: errData, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return RenderResult(exitCode: proc.terminationStatus, stderr: errText, launchError: nil)
            }.value
        } onCancel: {
            box.terminate()
        }
    }

    func export(
        plan: RoutedPlan,
        executableURL: URL,
        iptc: IPTCMetadata,
        categoryNameProvider: @Sendable (UUID) -> String?
    ) async -> DuckDevelopExportResult {
        var result = DuckDevelopExportResult()
        guard plan.hasDevelopedExports else { return result }

        let fm = FileManager.default
        let stagingRoot = fm.temporaryDirectory
            .appendingPathComponent("duckdevelop-companion-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        } catch {
            result.launchError = "Could not create staging directory: \(error.localizedDescription)"
            return result
        }
        defer { try? fm.removeItem(at: stagingRoot) }

        struct UniquePhotoJob {
            let photoID: UUID
            let baseName: String
            let tempRendered: URL
            let sourceXMP: URL?
            let tagNames: Set<String>
            let metadata: MetadataSnapshot
            let sortedDestinations: [URL]
            let flatDestinations: [URL]
        }

        var manifestJobs: [ManifestJob] = []
        var photoJobs: [UniquePhotoJob] = []
        var allTargetFolders: [URL] = []
        var seenPhotoIDs = Set<UUID>()

        for routed in plan.photos {
            guard seenPhotoIDs.insert(routed.photoSet.id).inserted else { continue }

            let folders = ExportPathRouter.destinationFolders(
                base: plan.baseDestination,
                rule: plan.rule,
                metadata: routed.metadata,
                assignedTags: routed.tags,
                categoryNameProvider: categoryNameProvider
            ).map { $0.standardizedFileURL }
            guard let firstRuleFolder = folders.first else { continue }

            let originalFolders = ExportPathRouter.originalDestinationFolders(
                base: plan.baseDestination,
                rule: plan.rule,
                sortOriginals: plan.sortOriginals,
                originalsFlatFolderSuffix: plan.originalsFlatFolderSuffix,
                metadata: routed.metadata,
                assignedTags: routed.tags,
                categoryNameProvider: categoryNameProvider
            ).map { $0.standardizedFileURL }
            let movedOrigFolder = originalFolders.first ?? firstRuleFolder

            guard let origURL = DuckDevelopLauncher.preferredDevelopURL(for: routed.photoSet) else {
                continue
            }
            let movedCandidate = movedOrigFolder.appendingPathComponent(origURL.lastPathComponent)
            let sourceURL = fm.fileExists(atPath: movedCandidate.path) ? movedCandidate : origURL

            let recipeName = "\(routed.photoSet.baseName).duckdevelop"
            let movedRecipe = movedOrigFolder.appendingPathComponent(recipeName)
            let origRecipe = origURL.deletingLastPathComponent().appendingPathComponent(recipeName)
            let recipePath: String? = fm.fileExists(atPath: movedRecipe.path) ? movedRecipe.path
                : (fm.fileExists(atPath: origRecipe.path) ? origRecipe.path : nil)

            let movedXMP = movedOrigFolder.appendingPathComponent("\(routed.photoSet.baseName).xmp")
            let origXMP = XMPTaggingService.exportSidecarURL(for: origURL)
            let sourceXMP: URL? = fm.fileExists(atPath: movedXMP.path) ? movedXMP
                : (fm.fileExists(atPath: origXMP.path) ? origXMP : nil)

            let outName = ExportPathRouter.developedFilename(
                baseName: routed.photoSet.baseName,
                fileSuffix: plan.developedFileSuffix,
                format: plan.developedFormat
            )

            var sortedDests: [URL] = []
            if plan.exportDevelopedSorted {
                var seenSortedFolders = Set<URL>()
                let sortedBaseFolders = plan.developedPlaceNextToOriginals ? originalFolders : folders
                for origFolder in sortedBaseFolders {
                    let editedFolder = ExportPathRouter.developedDestinationFolder(
                        for: origFolder,
                        relativeTo: plan.baseDestination,
                        suffix: plan.developedFolderSuffix,
                        placeNextToOriginals: plan.developedPlaceNextToOriginals,
                        baseSubfolder: plan.developedBaseSubfolder
                    ).standardizedFileURL
                    if seenSortedFolders.insert(editedFolder).inserted {
                        allTargetFolders.append(editedFolder)
                        sortedDests.append(editedFolder.appendingPathComponent(outName))
                    }
                }
            }

            var flatDests: [URL] = []
            if plan.exportDevelopedFlat {
                let flatFolder = ExportPathRouter.developedFlatFolder(
                    for: firstRuleFolder,
                    relativeTo: plan.baseDestination,
                    suffix: plan.developedFlatFolderSuffix,
                    baseSubfolder: plan.developedBaseSubfolder
                ).standardizedFileURL
                allTargetFolders.append(flatFolder)
                flatDests.append(flatFolder.appendingPathComponent(outName))
            }

            guard !sortedDests.isEmpty || !flatDests.isEmpty else { continue }

            let tempRendered = stagingRoot.appendingPathComponent("\(UUID().uuidString).\(plan.developedFormat)")
            manifestJobs.append(ManifestJob(
                sourcePath: sourceURL.path,
                recipePath: recipePath,
                outputPath: tempRendered.path
            ))
            photoJobs.append(UniquePhotoJob(
                photoID: routed.photoSet.id,
                baseName: routed.photoSet.baseName,
                tempRendered: tempRendered,
                sourceXMP: sourceXMP,
                tagNames: Set(routed.tags.map(\.name)),
                metadata: routed.metadata,
                sortedDestinations: sortedDests,
                flatDestinations: flatDests
            ))
        }

        guard !manifestJobs.isEmpty else { return result }

        // Enforce strict containment inside baseDestination before creating any directories.
        let uniqueTargetFolders = Array(Set(allTargetFolders))
        do {
            try RoutedTransferService.verifyContained(uniqueTargetFolders, under: plan.baseDestination)
            try RoutedTransferService.verifyExistingAncestorContainment(uniqueTargetFolders, under: plan.baseDestination, fileManager: fm)
            for folder in uniqueTargetFolders {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            try RoutedTransferService.verifyResolvedContainment(uniqueTargetFolders, under: plan.baseDestination)
        } catch {
            result.launchError = error.localizedDescription
            return result
        }

        let manifestURL = stagingRoot.appendingPathComponent("manifest.json")
        let manifest = Manifest(quality: UInt8(clamping: plan.developedQuality), jobs: manifestJobs)
        do {
            let data = try JSONEncoder().encode(manifest)
            try data.write(to: manifestURL, options: .atomic)
        } catch {
            result.launchError = "Could not write DuckDevelop manifest: \(error.localizedDescription)"
            return result
        }

        if Task.isCancelled {
            result.wasCancelled = true
            return result
        }

        // Render each unique photo ONCE in DuckDevelop.
        let runResult = await renderRunner(executableURL, manifestURL)
        if Task.isCancelled {
            result.wasCancelled = true
            return result
        }
        result.exitCode = runResult.exitCode
        result.stderr = runResult.stderr
        if let launchError = runResult.launchError {
            result.launchError = launchError
            return result
        }

        // Pre-reserve collision-safe destination URLs once via an O(1) occupied
        // set per folder (avoiding O(K^2) fileExists probes and enabling safe
        // parallel stamping/copying across jobs).
        var occupiedByDir: [URL: Set<String>] = [:]
        func reserveUniqueDestination(for rawURL: URL) -> URL {
            let dir = rawURL.deletingLastPathComponent().standardizedFileURL
            if occupiedByDir[dir] == nil {
                let existing = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
                occupiedByDir[dir] = Set(existing.map { $0.lowercased() })
            }
            let baseName = rawURL.lastPathComponent
            if occupiedByDir[dir]?.contains(baseName.lowercased()) == false {
                occupiedByDir[dir]?.insert(baseName.lowercased())
                return rawURL
            }
            let ext = rawURL.pathExtension
            let stem = rawURL.deletingPathExtension().lastPathComponent
            var counter = 1
            while true {
                let candidateName = ext.isEmpty ? "\(stem)_\(counter)" : "\(stem)_\(counter).\(ext)"
                if occupiedByDir[dir]?.contains(candidateName.lowercased()) == false {
                    occupiedByDir[dir]?.insert(candidateName.lowercased())
                    return dir.appendingPathComponent(candidateName)
                }
                counter += 1
            }
        }

        struct ResolvedPhotoJob: Sendable {
            let baseName: String
            let tempRendered: URL
            let sourceXMP: URL?
            let tagNames: Set<String>
            let metadata: MetadataSnapshot
            let flatDestinations: [URL]
            let sortedDestinations: [URL]
        }

        let resolvedJobs: [ResolvedPhotoJob] = photoJobs.map { job in
            ResolvedPhotoJob(
                baseName: job.baseName,
                tempRendered: job.tempRendered,
                sourceXMP: job.sourceXMP,
                tagNames: job.tagNames,
                metadata: job.metadata,
                flatDestinations: job.flatDestinations.map { reserveUniqueDestination(for: $0) },
                sortedDestinations: job.sortedDestinations.map { reserveUniqueDestination(for: $0) }
            )
        }

        struct JobOutcome: Sendable {
            let slot: Int
            var sortedCount: Int = 0
            var flatCount: Int = 0
            var failedFiles: [String] = []
            var warnings: [String] = []
            var wasCancelled: Bool = false
        }

        let limit = plan.embedXMPInDeveloped
            ? min(3, resolvedJobs.count)
            : min(8, max(1, ProcessInfo.processInfo.activeProcessorCount), resolvedJobs.count)
        let stampers = plan.embedXMPInDeveloped
            ? (0..<limit).map { _ in MetadataStamper(root: stampingRoot) }
            : []
        let embedXMP = plan.embedXMPInDeveloped
        let developedFormat = plan.developedFormat

        await withTaskGroup(of: JobOutcome.self) { group in
            var nextIdx = 0

            func enqueue(_ job: ResolvedPhotoJob, slot: Int) {
                let stamper = stampers.isEmpty ? nil : stampers[slot]
                group.addTask(priority: .userInitiated) {
                    var outcome = JobOutcome(slot: slot)
                    if Task.isCancelled {
                        outcome.wasCancelled = true
                        return outcome
                    }
                    let localFM = FileManager.default
                    let sidecarService = XMPTaggingService()
                    guard localFM.fileExists(atPath: job.tempRendered.path) else {
                        outcome.failedFiles.append("\(job.baseName): DuckDevelop did not produce rendered output")
                        return outcome
                    }

                    let payload = SidecarPayload(
                        tagNames: job.tagNames,
                        capture: job.metadata,
                        iptc: iptc
                    )

                    var readyToCopy = job.tempRendered
                    var needsSidecarFallback = false
                    if embedXMP, let stamper {
                        let stagedStamped = stagingRoot.appendingPathComponent("stamped-\(UUID().uuidString).\(developedFormat)")
                        let planned = PlannedFile(
                            source: job.tempRendered,
                            destination: stagedStamped,
                            resolution: .normal(stagedStamped),
                            sourceSidecar: job.sourceXMP,
                            writesSidecar: false
                        )
                        do {
                            let warnings = try await stamper.export(planned, payload: payload)
                            outcome.warnings.append(contentsOf: warnings)
                            readyToCopy = stagedStamped
                        } catch {
                            needsSidecarFallback = true
                            outcome.warnings.append("\(job.baseName): embedded XMP failed (\(error.localizedDescription)); wrote XMP sidecar instead.")
                        }
                    }

                    for dest in job.flatDestinations {
                        if Task.isCancelled { outcome.wasCancelled = true; return outcome }
                        do {
                            try localFM.copyItem(at: readyToCopy, to: dest)
                            if needsSidecarFallback {
                                try sidecarService.writeExportSidecar(
                                    payload,
                                    besideDestinationFile: dest,
                                    mergingSourceSidecar: job.sourceXMP,
                                    exclusive: false
                                )
                            }
                            outcome.flatCount += 1
                        } catch {
                            outcome.failedFiles.append("\(dest.lastPathComponent): \(error.localizedDescription)")
                        }
                    }

                    for dest in job.sortedDestinations {
                        if Task.isCancelled { outcome.wasCancelled = true; return outcome }
                        do {
                            try localFM.copyItem(at: readyToCopy, to: dest)
                            if needsSidecarFallback {
                                try sidecarService.writeExportSidecar(
                                    payload,
                                    besideDestinationFile: dest,
                                    mergingSourceSidecar: job.sourceXMP,
                                    exclusive: false
                                )
                            }
                            outcome.sortedCount += 1
                        } catch {
                            outcome.failedFiles.append("\(dest.lastPathComponent): \(error.localizedDescription)")
                        }
                    }
                    return outcome
                }
            }

            while nextIdx < limit {
                enqueue(resolvedJobs[nextIdx], slot: nextIdx)
                nextIdx += 1
            }

            for await outcome in group {
                result.sortedCount += outcome.sortedCount
                result.flatCount += outcome.flatCount
                result.failedFiles.append(contentsOf: outcome.failedFiles)
                result.warnings.append(contentsOf: outcome.warnings)
                if outcome.wasCancelled || Task.isCancelled {
                    if !result.wasCancelled {
                        result.wasCancelled = true
                        group.cancelAll()
                    }
                    continue
                }
                if !result.wasCancelled && nextIdx < resolvedJobs.count {
                    enqueue(resolvedJobs[nextIdx], slot: outcome.slot)
                    nextIdx += 1
                }
            }
        }

        return result
    }
}
