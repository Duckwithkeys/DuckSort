//
//  FolderWatcher.swift
//  DuckSort
//
//  Lightweight recursive directory watcher powered by macOS CoreServices
//  FSEvents. Uses a single kernel event stream across all open source folders
//  (avoiding per-directory file descriptor exhaustion), kernel-level latency
//  coalescing, self-event filtering, and an explicit suppression window for
//  DuckSort's own transfers and XMP writes.
//

import CoreServices
import Foundation

struct FolderWatchBatch: Sendable, Equatable {
    /// Directories that had files/subfolders added, removed, or renamed.
    let changedDirectories: Set<URL>
    /// True when the OS requests a root-level rescan (e.g. event queue drop or root replaced).
    let requiresFullRescan: Bool
}

final class FolderWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.ducksort.folder-watcher", qos: .utility)
    private let latency: CFTimeInterval
    private let debounceInterval: TimeInterval
    private let ignoreSelf: Bool
    private let onChange: @Sendable (FolderWatchBatch) -> Void

    private var stream: FSEventStreamRef?
    private var watchedRoots: [URL] = []
    private var pendingDirectories: Set<URL> = []
    private var pendingFullRescan = false
    private var debounceWorkItem: DispatchWorkItem?
    private var suppressionDepth = 0
    private var suppressedUntil: Date = .distantPast

    init(
        latency: CFTimeInterval = 0.75,
        debounceInterval: TimeInterval = 0.40,
        ignoreSelf: Bool = true,
        onChange: @escaping @Sendable (FolderWatchBatch) -> Void
    ) {
        self.latency = latency
        self.debounceInterval = debounceInterval
        self.ignoreSelf = ignoreSelf
        self.onChange = onChange
    }

    deinit {
        stopSync()
    }

    func updateWatchedDirectories(_ directories: [URL]) {
        let normalized = Array(Set(directories.map { $0.standardizedFileURL }))
            .sorted { $0.path < $1.path }
        queue.async { [weak self] in
            guard let self else { return }
            guard normalized != self.watchedRoots else { return }
            self.stopStreamLocked()
            self.watchedRoots = normalized
            guard !normalized.isEmpty else { return }
            self.startStreamLocked(for: normalized)
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopStreamLocked()
            self?.watchedRoots = []
        }
    }

    private func stopSync() {
        queue.sync {
            stopStreamLocked()
            watchedRoots = []
        }
    }

    /// Temporarily suppress incoming filesystem notifications (e.g. during
    /// DuckSort's own transfers, trash deletions, or batch XMP writes).
    func beginSuppression() {
        queue.async { [weak self] in
            self?.suppressionDepth += 1
        }
    }

    func endSuppression(gracePeriod: TimeInterval = 1.0) {
        queue.async { [weak self] in
            guard let self else { return }
            self.suppressionDepth = max(0, self.suppressionDepth - 1)
            if self.suppressionDepth == 0 {
                let deadline = Date().addingTimeInterval(gracePeriod)
                if deadline > self.suppressedUntil {
                    self.suppressedUntil = deadline
                }
            }
        }
    }

    func suppress(for duration: TimeInterval) {
        queue.async { [weak self] in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(duration)
            if deadline > self.suppressedUntil {
                self.suppressedUntil = deadline
            }
        }
    }

    // MARK: - Stream lifecycle (queue-confined)

    private func startStreamLocked(for roots: [URL]) {
        let paths = roots.map(\.path) as CFArray
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        var flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
        )
        if ignoreSelf {
            flags |= FSEventStreamCreateFlags(kFSEventStreamCreateFlagIgnoreSelf)
        }

        let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, eventFlags, _ in
            guard let info, numEvents > 0 else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            guard let pathsArray = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] else {
                return
            }
            watcher.handleEventsLocked(paths: pathsArray, flags: eventFlags, count: numEvents)
        }

        guard let newStream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            paths,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else {
            AppLogger.scanner.error("FolderWatcher: failed to create FSEventStream for \(roots.count) root(s)")
            return
        }

        FSEventStreamSetDispatchQueue(newStream, queue)
        if FSEventStreamStart(newStream) {
            stream = newStream
            AppLogger.scanner.info("FolderWatcher: watching \(roots.count) root folder(s)")
        } else {
            FSEventStreamInvalidate(newStream)
            FSEventStreamRelease(newStream)
            AppLogger.scanner.error("FolderWatcher: failed to start FSEventStream")
        }
    }

    private func stopStreamLocked() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        pendingDirectories.removeAll()
        pendingFullRescan = false

        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    // MARK: - Event filtering & coalescing (queue-confined)

    private func handleEventsLocked(
        paths: [String],
        flags: UnsafePointer<FSEventStreamEventFlags>,
        count: Int
    ) {
        if suppressionDepth > 0 || Date() < suppressedUntil {
            return
        }

        let structuralMask = FSEventStreamEventFlags(
            kFSEventStreamEventFlagItemCreated
                | kFSEventStreamEventFlagItemRemoved
                | kFSEventStreamEventFlagItemRenamed
                | kFSEventStreamEventFlagItemModified
        )
        let fullRescanMask = FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs
                | kFSEventStreamEventFlagUserDropped
                | kFSEventStreamEventFlagKernelDropped
                | kFSEventStreamEventFlagRootChanged
                | kFSEventStreamEventFlagUnmount
        )

        var receivedRelevantEvent = false

        for i in 0..<min(count, paths.count) {
            let flag = flags[i]
            let path = paths[i]

            if (flag & fullRescanMask) != 0 {
                pendingFullRescan = true
                receivedRelevantEvent = true
                continue
            }

            // Ignore pure metadata/finder-info/xattr churn unless structural or file modification happened.
            if (flag & structuralMask) == 0 {
                continue
            }

            if Self.isIgnoredPath(path) {
                continue
            }

            let url = URL(fileURLWithPath: path).standardizedFileURL
            let isDirFlag = (flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir)) != 0
            if isDirFlag {
                // Directory created/removed/renamed: check both the directory and its parent.
                pendingDirectories.insert(url)
                pendingDirectories.insert(url.deletingLastPathComponent().standardizedFileURL)
            } else {
                pendingDirectories.insert(url.deletingLastPathComponent().standardizedFileURL)
            }
            receivedRelevantEvent = true
        }

        guard receivedRelevantEvent else { return }
        scheduleFlushLocked()
    }

    private func scheduleFlushLocked() {
        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.suppressionDepth > 0 || Date() < self.suppressedUntil {
                self.pendingDirectories.removeAll()
                self.pendingFullRescan = false
                return
            }
            let batch = FolderWatchBatch(
                changedDirectories: self.pendingDirectories,
                requiresFullRescan: self.pendingFullRescan
            )
            self.pendingDirectories.removeAll()
            self.pendingFullRescan = false
            guard batch.requiresFullRescan || !batch.changedDirectories.isEmpty else { return }
            self.onChange(batch)
        }
        debounceWorkItem = work
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: work)
    }

    static func isIgnoredPath(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        if name.isEmpty { return true }
        if name == ".DS_Store"
            || name == ".localized"
            || name.hasPrefix("._")
            || name.hasSuffix(".tmp")
            || name.hasSuffix(".part")
            || name.hasSuffix(".crdownload")
            || name.hasSuffix("~")
        {
            return true
        }
        if path.contains("/.Spotlight-V100")
            || path.contains("/.Trashes")
            || path.contains("/.fseventsd")
            || path.contains("/.TemporaryItems")
        {
            return true
        }
        return false
    }
}
