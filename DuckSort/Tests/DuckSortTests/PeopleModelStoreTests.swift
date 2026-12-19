import Foundation
import Testing
@testable import DuckSort

struct PeopleModelStoreTests {
    @MainActor @Test func cancelledInstallKeepsManualPreferences() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("/manual", forKey: "people.modelDirectory")
        defaults.set("SFace", forKey: "people.recognizer")
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let download = PeopleModelDownload(root: root, defaults: defaults)
        download.start(from: root)
        download.cancel()
        await download.task?.value
        #expect(defaults.string(forKey: "people.modelDirectory") == "/manual")
        #expect(defaults.string(forKey: "people.recognizer") == "SFace")
        #expect(download.error == nil)
        download.start(from: root)
        await download.task?.value
        #expect(download.error != nil)
        #expect(defaults.string(forKey: "people.modelDirectory") == "/manual")
    }

    @Test func catalogAndIdentity() throws {
        let models = try PeopleModelStore.catalog()
        #expect(models.map(\.name) == ["YuNet1280", "AuraFace"])
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("data")
        try Data("abc".utf8).write(to: file)
        let first = try PeopleModelStore.identity(root)
        try Data("abc".utf8).write(to: root.appendingPathComponent(".DS_Store"))
        #expect(try PeopleModelStore.identity(root) == first)
        try Data("abd".utf8).write(to: file)
        #expect(try PeopleModelStore.identity(root) != first)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: file)
        #expect(throws: PeopleModelStore.Failure.invalid) { try PeopleModelStore.identity(root) }
    }

    @Test func corruptDownloadPreservesActiveModels() async throws {
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let models = root.appendingPathComponent("Models")
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        let active = models.appendingPathComponent("active.json")
        let old = Data("preserve".utf8)
        try old.write(to: active)
        let first = try #require(PeopleModelStore.catalog().first)
        let file = root.appendingPathComponent("YuNet1280.tar.zst")
        for size in [10, Int(first.bytes)] {
            try Data(count: size).write(to: file)
            await #expect(throws: PeopleModelStore.Failure.invalid) {
                try await PeopleModelStore(root: models).install(from: root)
            }
            #expect(try Data(contentsOf: active) == old)
            #expect(try FileManager.default.contentsOfDirectory(atPath: models.path) == ["active.json"])
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUCKSORT_MODEL_RELEASE"] != nil))
    @MainActor func installAndReuseCompiledModels() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["DUCKSORT_MODEL_RELEASE"])
        let source = try #require(URL(string: path))
        let root = try TempDir.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let download = PeopleModelDownload(root: root, defaults: defaults)
        download.start(from: source)
        await download.task?.value
        try #require(download.error == nil)
        #expect(defaults.string(forKey: "people.modelDirectory") == root.path)
        #expect(defaults.string(forKey: "people.detector") == "YuNet1280")
        #expect(defaults.string(forKey: "people.recognizer") == "AuraFace")
        let selection = FaceModelSelection(recognizer: .auraFace)
        #expect(selection.isInstalled(in: root))
        let pipeline = try FacePipeline(selection: selection, directory: root)
        let fixtures = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["DUCKSORT_FACE_FIXTURES"]))
        let image = fixtures.appendingPathComponent("astronaut.png")
        #expect(try pipeline.embedding(at: image).values.count == 512)
        let worker = PeopleScanner()
        let manual = fixtures.appendingPathComponent("PeopleModels")
        let (managedFile, _) = try await worker.lookup(image, in: root, selection: selection, directory: root)
        let (manualFile, _) = try await worker.lookup(image, in: root, selection: selection, directory: manual)
        #expect(managedFile == manualFile)
        let store = PeopleModelStore(root: root)
        try await store.install(from: root.appendingPathComponent("offline"))
        for model in try PeopleModelStore.catalog() {
            let folder = root.appendingPathComponent(model.id).appendingPathComponent(model.name + ".mlmodelc")
            #expect(try PeopleModelStore.identity(folder) == model.id)
        }
    }
}
