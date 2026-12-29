//
//  ExportRuleStore.swift
//  PhotomatorSort
//
//  Observable container for saved export routing rules. Persists to JSON.
//

import Foundation
import SwiftUI

@MainActor
final class ExportRuleStore: ObservableObject {

    @Published private(set) var rules: [ExportPathRule] = []
    @Published var selectedRuleID: UUID?

    private let storeURL: URL

    private struct PersistedShape: Codable {
        var rules: [ExportPathRule]
        var selectedRuleID: UUID?
    }

    init(storeURL: URL? = nil) {
        if let storeURL {
            try? FileManager.default.createDirectory(
                at: storeURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            self.storeURL = storeURL
        } else {
            let appSupport = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask)
                .first ?? FileManager.default.temporaryDirectory
            let folder = appSupport.appendingPathComponent("DuckSort", isDirectory: true)
            let oldFolder = appSupport.appendingPathComponent("PhotomatorSort", isDirectory: true)
            
            if !FileManager.default.fileExists(atPath: folder.path) && FileManager.default.fileExists(atPath: oldFolder.path) {
                try? FileManager.default.moveItem(at: oldFolder, to: folder)
            }
            
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            self.storeURL = folder.appendingPathComponent("export-rules.json")
        }
        load()
        if rules.isEmpty {
            rules = [Self.makeDefaultRule()]
        }
        if selectedRuleID == nil {
            selectedRuleID = rules.first?.id
        }
    }

    var selectedRule: ExportPathRule? {
        guard let id = selectedRuleID else { return nil }
        return rules.first(where: { $0.id == id })
    }

    func selectRule(id: UUID) {
        guard selectedRuleID != id else { return }
        selectedRuleID = id
        save()
    }

    @discardableResult
    func addRule(name: String) -> ExportPathRule {
        let rule = ExportPathRule(name: name, components: [])
        rules.append(rule)
        selectedRuleID = rule.id
        save()
        return rule
    }

    func updateRule(_ rule: ExportPathRule) {
        guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        rules[index] = rule
        save()
    }

    func deleteRule(id: UUID) {
        rules.removeAll { $0.id == id }
        if selectedRuleID == id {
            selectedRuleID = rules.first?.id
        }
        save()
    }

    // MARK: - Persistence

    func load() {
        guard FileManager.default.fileExists(atPath: storeURL.path) else { return }
        do {
            let data = try Data(contentsOf: storeURL)
            let decoded = try JSONDecoder().decode(PersistedShape.self, from: data)
            rules = decoded.rules
            selectedRuleID = decoded.selectedRuleID
        } catch {
            print("Failed to load ExportRuleStore JSON: \(error)")
        }
    }

    func save() {
        let shape = PersistedShape(rules: rules, selectedRuleID: selectedRuleID)
        do {
            let data = try JSONEncoder().encode(shape)
            try data.write(to: storeURL, options: .atomic)
        } catch {
            print("Failed to save ExportRuleStore JSON: \(error)")
        }
    }

    // MARK: - Defaults

    static func makeDefaultRule() -> ExportPathRule {
        // Generic first rule. Tag category ids are placeholders and will be
        // resolved against the tag store on apply.
        ExportPathRule(
            name: "Camera / Date",
            components: [.cameraModel, .captureDate]
        )
    }
}
