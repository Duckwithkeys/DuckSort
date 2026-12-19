import Combine
import Foundation

@MainActor
final class PeopleModelDownload: ObservableObject {
    static let shared = PeopleModelDownload()
    private let store: PeopleModelStore
    private let root: URL
    private let defaults: UserDefaults
    private var generation = UUID()
    @Published private(set) var task: Task<Void, Never>?
    @Published private(set) var status = ""
    @Published private(set) var error: String?
    @Published private(set) var activation = UUID()

    init(root: URL = PeopleModelStore.location, defaults: UserDefaults = .standard) {
        self.root = root
        self.defaults = defaults
        store = PeopleModelStore(root: root)
    }

    func start(from source: URL = PeopleModelStore.release) {
        guard task == nil else { return }
        let token = UUID()
        generation = token
        error = nil
        status = "Checking models…"
        let start = Date()
        task = Task {
            defer { task = nil }
            do {
                try Task.checkCancellation()
                try await store.install(from: source) { [self] name, done, total in
                    Task { @MainActor in
                        guard self.generation == token, self.task != nil else { return }
                        let elapsed = Date().timeIntervalSince(start)
                        let rate = elapsed > 0 ? Double(done) / elapsed : 0
                        var text = "\(name) · \(done / 1_000_000) of \(total / 1_000_000) MB"
                        if done < total, rate > 0, elapsed > 1 {
                            let speed = ByteCountFormatter.string(fromByteCount: Int64(rate), countStyle: .file)
                            text += " · \(speed)/s · \(Int(ceil(Double(total - done) / rate)))s left"
                        }
                        self.status = text
                    }
                }
                let pair = PeopleModelStore.standard
                defaults.set(pair.detector.rawValue, forKey: "people.detector")
                defaults.set(pair.recognizer.rawValue, forKey: "people.recognizer")
                defaults.set(root.path, forKey: "people.modelDirectory")
                activation = UUID()
                status = "Models ready"
            } catch {
                status = ""
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func cancel() { task?.cancel() }
}
