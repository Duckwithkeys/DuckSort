//
//  UserDevelopPresetStore.swift
//  DuckSort
//
//  Atomic JSON persistence for custom user Develop presets.
//

import Foundation

struct UserDevelopPreset: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var name: String
    var adjustments: AdjustmentSet
    var createdAt: Date = Date()
}

@MainActor
final class UserDevelopPresetStore: ObservableObject {
    static let shared = UserDevelopPresetStore()

    @Published private(set) var presets: [UserDevelopPreset] = []
    private let storeURL: URL

    init(storeURL: URL? = nil) {
        if let storeURL {
            self.storeURL = storeURL
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.storeURL = support
                .appendingPathComponent("DuckSort", isDirectory: true)
                .appendingPathComponent("develop-presets.json")
        }
        load()
    }

    func load() {
        guard FileManager.default.fileExists(atPath: storeURL.path),
              let data = try? Data(contentsOf: storeURL),
              let decoded = try? JSONDecoder().decode([UserDevelopPreset].self, from: data) else {
            presets = []
            return
        }
        presets = decoded
    }

    func savePreset(name: String, adjustments: AdjustmentSet) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let preset = UserDevelopPreset(name: trimmed, adjustments: adjustments.clamped())
        presets.insert(preset, at: 0)
        persist()
    }

    func deletePreset(id: UUID) {
        presets.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        let dir = storeURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(presets) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }
}
