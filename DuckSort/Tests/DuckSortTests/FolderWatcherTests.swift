import Testing
import Foundation
@testable import DuckSort

struct FolderWatcherTests {
    @Test
    func ignoresNoisePaths() {
        #expect(FolderWatcher.isIgnoredPath("/tmp/shoot/.DS_Store"))
        #expect(FolderWatcher.isIgnoredPath("/tmp/shoot/._IMG_001.JPG"))
        #expect(FolderWatcher.isIgnoredPath("/tmp/shoot/IMG_001.jpg.tmp"))
        #expect(FolderWatcher.isIgnoredPath("/tmp/shoot/.Spotlight-V100/Store-V2"))
        #expect(!FolderWatcher.isIgnoredPath("/tmp/shoot/IMG_001.RAF"))
        #expect(!FolderWatcher.isIgnoredPath("/tmp/shoot/Subfolder"))
    }

    @Test
    func detectsAddedAndDeletedFilesWithCoalescing() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuckSortWatcherTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            private var batches: [FolderWatchBatch] = []
            func append(_ batch: FolderWatchBatch) {
                lock.lock()
                batches.append(batch)
                lock.unlock()
            }
            func snapshot() -> [FolderWatchBatch] {
                lock.lock()
                defer { lock.unlock() }
                return batches
            }
        }

        let collector = Collector()
        let watcher = FolderWatcher(latency: 0.1, debounceInterval: 0.15, ignoreSelf: false) { batch in
            collector.append(batch)
        }
        watcher.updateWatchedDirectories([root])
        defer { watcher.stop() }

        // Give FSEventStream a moment to attach.
        try await Task.sleep(nanoseconds: 250_000_000)

        // Burst-create 10 files; they should coalesce cleanly.
        for i in 0..<10 {
            let file = root.appendingPathComponent("IMG_\(i).jpg")
            try Data([0xFF, 0xD8, 0xFF]).write(to: file)
        }

        // Wait up to 2.5 seconds for the coalesced callback.
        var received = false
        for _ in 0..<25 {
            if !collector.snapshot().isEmpty {
                received = true
                break
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        #expect(received)
        let batches = collector.snapshot()
        #expect(batches.count <= 3)
    }

    @Test
    @MainActor
    func incrementalSyncPreservesUntouchedPhotoSets() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuckSortSyncTest-\(UUID().uuidString)")
        let subA = root.appendingPathComponent("A")
        let subB = root.appendingPathComponent("B")
        try FileManager.default.createDirectory(at: subA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: subB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fileA = subA.appendingPathComponent("IMG_A1.jpg")
        let fileB = subB.appendingPathComponent("IMG_B1.jpg")
        try Data([0xFF, 0xD8, 0xFF]).write(to: fileA)
        try Data([0xFF, 0xD8, 0xFF]).write(to: fileB)

        let vm = PhotoLibraryViewModel.makeForTesting(in: root.appendingPathComponent("stores", isDirectory: true))
        vm.importURLs([root])
        // Wait with deadline for initial scan triggered by importURLs to settle
        let scanDeadline = ContinuousClock.now + .seconds(15)
        while vm.isScanning && ContinuousClock.now < scanDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!vm.isScanning)
        var setA = PhotoSet(baseName: "IMG_A1", mediaFiles: [fileA.standardizedFileURL], editPath: nil)
        setA.rating = 5
        let setB = PhotoSet(baseName: "IMG_B1", mediaFiles: [fileB.standardizedFileURL], editPath: nil)
        vm.photoSets = [setA, setB]

        // Add IMG_B2.jpg in subB and remove IMG_B1.jpg
        let fileB2 = subB.appendingPathComponent("IMG_B2.jpg")
        try Data([0xFF, 0xD8, 0xFF]).write(to: fileB2)
        try FileManager.default.removeItem(at: fileB)

        vm.applyFolderWatchBatch(FolderWatchBatch(changedDirectories: [subB], requiresFullRescan: false))
        let syncDeadline = ContinuousClock.now + .seconds(15)
        while Set(vm.photoSets.map(\.baseName)) != ["IMG_A1", "IMG_B2"] && ContinuousClock.now < syncDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }

        #expect(Set(vm.photoSets.map(\.baseName)) == ["IMG_A1", "IMG_B2"])
        let retainedA = vm.photoSets.first(where: { $0.baseName == "IMG_A1" })
        #expect(retainedA?.id == setA.id)
        #expect(retainedA?.rating == 5)
    }
}
