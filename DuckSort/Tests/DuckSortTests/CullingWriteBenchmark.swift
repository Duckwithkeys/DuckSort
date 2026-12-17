import AppKit
import Testing
@testable import DuckSort

/// Run alone from the Swift package to measure local culling without competing tests.
/// DUCKSORT_BENCHMARK=1 swift test -c release --filter CullingWriteBenchmark
/// Completion includes the return to the main actor. It does not measure display
/// refresh or guarantee that the filesystem has flushed its buffers to storage.
@MainActor
struct CullingWriteBenchmark {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_BENCHMARK"] == "1"))
    func localSidecarLatency() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TagStore(storeURL: root.appendingPathComponent("tags.json"))
        let packs = TagPackLibrary(storeURL: root.appendingPathComponent("packs.json"))
        let model = PhotoLibraryViewModel(tagStore: store, packLibrary: packs)
        let fixture = root.appendingPathComponent("fixture.jpg")
        try ImageFixture.writeJPEG(to: fixture, cameraModel: "Camera", lensModel: "Lens", iso: 100)
        model.photoSets = try (1...5000).map { index in
            let stem = "Photo-\(index)"
            let file = root.appendingPathComponent("\(stem).jpg")
            try FileManager.default.linkItem(at: fixture, to: file)
            return PhotoSet(baseName: stem, mediaFiles: [file], editPath: nil)
        }
        model.updateDerivedState()
        let targets = Array(model.filteredPhotoSets.prefix(120))
        try #require(targets.count == 120)
        let shortcuts = PhotoKeyboardShortcuts(viewModel: model, autoAdvance: true)
        let clock = ContinuousClock()
        let reader = XMPTaggingService()

        // Rate new files, then pick the same photos with their metadata cached.
        for (key, code, rate, offset) in [("4", UInt16(21), 10, 0), ("4", 21, 30, 60), ("z", 6, 30, 0)] {
            let photos = targets[offset..<(offset + 60)]
            if key == "z" {
                for photo in photos {
                    model.setPhotoMetadata(for: photo.id, metadata: MetadataSnapshot(rating: 4))
                }
            }
            let event = try keyEvent(key, code: code)
            model.focusedPhotoIndex = offset
            var handling: [Duration] = []
            var completion: [Duration] = []
            var pending = 0
            var overlaps = 0
            var previousUnsaved = 0
            var previous: PhotoSet?
            let phase = clock.now
            for photo in photos {
                try #require(model.currentFocusedPhotoSet?.id == photo.id)
                if pending > 0 { overlaps += 1 }
                // Probe before dispatch. The main actor may still be waiting to
                // acknowledge a write that is already visible on disk.
                if let previous {
                    let saved = reader.readSidecarData(from: previous)
                    if key == "z" ? saved.pick != 1 : saved.rating != 4 { previousUnsaved += 1 }
                }
                previous = photo
                let start = clock.now
                let handled = shortcuts.handle(event, firstResponder: nil)
                handling.append(start.duration(to: clock.now))
                #expect(handled)
                pending += 1
                Task { @MainActor in
                    await model.waitForPendingEdits()
                    completion.append(start.duration(to: clock.now))
                    pending -= 1
                }
                if photo.id != photos.last?.id {
                    try await clock.sleep(until: start + .seconds(1.0 / Double(rate)))
                }
            }
            let lastKey = clock.now
            await model.waitForPendingEdits()
            while pending > 0 { await Task.yield() }
            let end = clock.now
            print("Culling \(key) at \(rate)/s, 60 keys in \(phase.duration(to: end)), callbacks pending \(overlaps)/59, previous edit missing \(previousUnsaved)/59, final drain \(lastKey.duration(to: end))")
            report("handler", handling)
            report("completion", completion)
            #expect(model.errorMessage == nil)
            for photo in photos {
                let data = reader.readSidecarData(from: photo)
                #expect(data.rating == 4)
                if key == "z" { #expect(data.pick == 1) }
            }
        }

        let photos = targets.prefix(60)
        model.replaceSelection(with: photos.map(\.id))
        let event = try keyEvent("5", code: 23)
        let start = clock.now
        let handled = shortcuts.handle(event, firstResponder: nil)
        let returned = clock.now
        await model.waitForPendingEdits()
        print("Culling 60-photo batch handler \(start.duration(to: returned)), completion \(start.duration(to: clock.now))")
        #expect(handled)
        #expect(model.errorMessage == nil)
        for photo in photos {
            let data = reader.readSidecarData(from: photo)
            #expect(data.rating == 5)
            #expect(data.pick == 1)
        }
        await store.waitForSave()
    }

    private func keyEvent(_ key: String, code: UInt16) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, characters: key,
            charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
    }

    private func report(_ label: String, _ samples: [Duration]) {
        let times = samples.sorted()
        print("Culling \(label) p50 \(times[times.count / 2]), p95 \(times[times.count * 95 / 100 - 1]), max \(times[times.count - 1])")
    }
}
