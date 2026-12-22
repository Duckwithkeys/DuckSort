//
//  StreamDeckSupport.swift
//  DuckSort
//
//  Localhost HTTP/JSON bridge (127.0.0.1:47123) and interactive Stream Deck+
//  hardware configurator for 8 LCD keys, 4 rotary dials (rotate + in-press),
//  and 4 touchscreen strip tap zones, auto-populated from DuckSort tags.
//

import AppKit
import Foundation
import Network
import SwiftUI

struct StreamDeckAction: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let title: String
    let category: String
    let systemImage: String
    let isDialCapable: Bool

    static let baseCatalog: [StreamDeckAction] = [
        .init(id: "none", title: "Unassigned", category: "General", systemImage: "minus.circle", isDialCapable: true),

        // Culling & Navigation
        .init(id: "flag_pick", title: "Pick Flag", category: "Culling", systemImage: "flag.fill", isDialCapable: false),
        .init(id: "flag_reject", title: "Reject Flag", category: "Culling", systemImage: "flag.slash.fill", isDialCapable: false),
        .init(id: "flag_clear", title: "Unflag", category: "Culling", systemImage: "flag", isDialCapable: false),
        .init(id: "rate_0", title: "Clear Rating", category: "Culling", systemImage: "star.slash", isDialCapable: false),
        .init(id: "rate_1", title: "Rate 1 Star", category: "Culling", systemImage: "star.fill", isDialCapable: false),
        .init(id: "rate_2", title: "Rate 2 Stars", category: "Culling", systemImage: "star.fill", isDialCapable: false),
        .init(id: "rate_3", title: "Rate 3 Stars", category: "Culling", systemImage: "star.fill", isDialCapable: false),
        .init(id: "rate_4", title: "Rate 4 Stars", category: "Culling", systemImage: "star.fill", isDialCapable: false),
        .init(id: "rate_5", title: "Rate 5 Stars", category: "Culling", systemImage: "star.fill", isDialCapable: false),
        .init(id: "prev_photo", title: "Previous Photo", category: "Navigation", systemImage: "chevron.left", isDialCapable: false),
        .init(id: "next_photo", title: "Next Photo", category: "Navigation", systemImage: "chevron.right", isDialCapable: false),
        .init(id: "scrub_photo", title: "Scrub Photos", category: "Dials", systemImage: "photo.on.rectangle", isDialCapable: true),
        .init(id: "scrub_rating", title: "Adjust Rating", category: "Dials", systemImage: "star", isDialCapable: true),

        // Workflow & Companion
        .init(id: "approve_people", title: "Approve People (P)", category: "People", systemImage: "person.crop.circle.badge.checkmark", isDialCapable: false),
        .init(id: "open_people", title: "Open People Window", category: "People", systemImage: "person.2", isDialCapable: false),
        .init(id: "open_duckdevelop", title: "Open in DuckDevelop", category: "Workflow", systemImage: "camera.aperture", isDialCapable: false),
        .init(id: "open_flagged_duckdevelop", title: "Open Flagged in DuckDevelop", category: "Workflow", systemImage: "wand.and.stars", isDialCapable: false),
        .init(id: "select_all", title: "Select All Visible", category: "Workflow", systemImage: "checkmark.square", isDialCapable: false),
        .init(id: "clear_selection", title: "Clear Selection", category: "Workflow", systemImage: "xmark.square", isDialCapable: false),
        .init(id: "copy_routed", title: "Copy with Active Rule…", category: "Export", systemImage: "doc.on.doc", isDialCapable: false),
        .init(id: "move_routed", title: "Move with Active Rule…", category: "Export", systemImage: "folder", isDialCapable: false),
        .init(id: "open_rules", title: "Export Rules Settings", category: "Workflow", systemImage: "gearshape", isDialCapable: false),
    ]

    @MainActor
    static func catalog(tagStore: TagStore) -> [StreamDeckAction] {
        var list = baseCatalog
        for cat in tagStore.categories {
            let tags = tagStore.tags(in: cat.id)
            for tag in tags {
                list.append(
                    StreamDeckAction(
                        id: "tag:\(tag.id.uuidString)",
                        title: tag.name,
                        category: "Tag (\(cat.name))",
                        systemImage: "tag.fill",
                        isDialCapable: false
                    )
                )
            }
        }
        return list
    }

    @MainActor
    static func byID(_ id: String, tagStore: TagStore) -> StreamDeckAction {
        catalog(tagStore: tagStore).first(where: { $0.id == id }) ?? baseCatalog[0]
    }
}

struct StreamDeckDialSlot: Codable, Hashable, Sendable {
    var rotateActionID: String
    var pressActionID: String
    var touchTapActionID: String
    var sensitivity: Double
}

struct StreamDeckConfig: Codable, Hashable, Sendable {
    var isEnabled: Bool
    var port: UInt16
    var keys: [String]
    var dials: [StreamDeckDialSlot]

    static let defaultsKey = "ducksort.streamDeckConfig"

    @MainActor
    static func defaultProfile(tagStore: TagStore) -> StreamDeckConfig {
        var keys = [
            "approve_people", "flag_pick", "flag_reject", "open_duckdevelop",
            "prev_photo", "next_photo", "copy_routed", "rate_5",
        ]
        // Auto-populate the last 2 keys with the user's real first 2 tags if available
        let firstTags = tagStore.categories.flatMap { tagStore.tags(in: $0.id) }.prefix(2)
        for (offset, tag) in firstTags.enumerated() {
            keys[6 + offset] = "tag:\(tag.id.uuidString)"
        }
        return StreamDeckConfig(
            isEnabled: false,
            port: 47123,
            keys: keys,
            dials: [
                .init(rotateActionID: "scrub_photo", pressActionID: "open_duckdevelop", touchTapActionID: "flag_pick", sensitivity: 1.0),
                .init(rotateActionID: "scrub_rating", pressActionID: "rate_0", touchTapActionID: "flag_reject", sensitivity: 1.0),
                .init(rotateActionID: "none", pressActionID: "select_all", touchTapActionID: "clear_selection", sensitivity: 1.0),
                .init(rotateActionID: "none", pressActionID: "copy_routed", touchTapActionID: "open_flagged_duckdevelop", sensitivity: 1.0),
            ]
        )
    }

    @MainActor
    static func load(tagStore: TagStore) -> StreamDeckConfig {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              var cfg = try? JSONDecoder().decode(StreamDeckConfig.self, from: data) else {
            return .defaultProfile(tagStore: tagStore)
        }
        if cfg.keys.count < 8 { cfg.keys.append(contentsOf: Array(repeating: "none", count: 8 - cfg.keys.count)) }
        if cfg.dials.count < 4 {
            cfg.dials.append(contentsOf: Array(repeating: .init(rotateActionID: "none", pressActionID: "none", touchTapActionID: "none", sensitivity: 1.0), count: 4 - cfg.dials.count))
        }
        return cfg
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}

@MainActor
final class StreamDeckBridge: ObservableObject {
    @Published var config: StreamDeckConfig
    @Published private(set) var isListening = false
    @Published private(set) var lastStatus = "Bridge disabled"

    private var listener: NWListener?
    private weak var viewModel: PhotoLibraryViewModel?

    init(viewModel: PhotoLibraryViewModel) {
        self.viewModel = viewModel
        self.config = StreamDeckConfig.load(tagStore: viewModel.tagStore)
        if config.isEnabled {
            start()
        }
    }

    func updateConfig(_ next: StreamDeckConfig) {
        let portChanged = next.port != config.port
        let enabledChanged = next.isEnabled != config.isEnabled
        config = next
        config.save()
        if enabledChanged || portChanged {
            stop()
            if config.isEnabled {
                start()
            }
        }
    }

    func autoPopulateDefaults() {
        guard let vm = viewModel else { return }
        var next = StreamDeckConfig.defaultProfile(tagStore: vm.tagStore)
        next.isEnabled = config.isEnabled
        next.port = config.port
        updateConfig(next)
        lastStatus = "Auto-populated from your DuckSort tags & tools"
    }

    func start() {
        stop()
        guard let nwPort = NWEndpoint.Port(rawValue: config.port) else {
            lastStatus = "Invalid port"
            return
        }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: nwPort)
        do {
            let l = try NWListener(using: params)
            l.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.isListening = true
                        self.lastStatus = "Listening on 127.0.0.1:\(self.config.port)"
                    case .failed(let err):
                        self.isListening = false
                        self.lastStatus = "Bridge error: \(err.localizedDescription)"
                    case .cancelled:
                        self.isListening = false
                        self.lastStatus = "Bridge stopped"
                    default:
                        break
                    }
                }
            }
            l.newConnectionHandler = { [weak self] conn in
                self?.handle(connection: conn)
            }
            l.start(queue: .global(qos: .userInitiated))
            listener = l
        } catch {
            lastStatus = "Could not start bridge: \(error.localizedDescription)"
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isListening = false
        lastStatus = "Bridge disabled"
    }

    nonisolated private func handle(connection: NWConnection) {
        connection.start(queue: .global(qos: .userInitiated))
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
            guard let self, let data, let raw = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }
            let firstLine = raw.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
            let parts = firstLine.split(separator: " ")
            let method = parts.first.map(String.init) ?? "GET"
            let path = parts.count > 1 ? String(parts[1]) : "/"
            let bodyString = raw.components(separatedBy: "\r\n\r\n").dropFirst().joined(separator: "\r\n\r\n")

            Task { @MainActor [weak self] in
                guard let self else { connection.cancel(); return }
                let (status, json) = self.route(method: method, path: path, body: bodyString)
                let resp = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nAccess-Control-Allow-Origin: *\r\nContent-Length: \(json.utf8.count)\r\nConnection: close\r\n\r\n\(json)"
                connection.send(content: Data(resp.utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        }
    }

    private func route(method: String, path: String, body: String) -> (String, String) {
        guard let vm = viewModel else { return ("503 Service Unavailable", "{}") }
        if method == "OPTIONS" { return ("204 No Content", "") }
        if method == "GET", path == "/state" {
            let focused: PhotoSet? = (vm.focusedPhotoIndex >= 0 && vm.focusedPhotoIndex < vm.filteredPhotoSets.count)
                ? vm.filteredPhotoSets[vm.focusedPhotoIndex]
                : vm.selectedPhotoSets.first
            let state: [String: Any] = [
                "app": "DuckSort",
                "photo": focused?.baseName ?? "",
                "rating": focused?.rating ?? 0,
                "pick": focused?.pick ?? 0,
                "selectedCount": vm.selectedPhotoSets.count,
                "totalVisible": vm.filteredPhotoSets.count,
            ]
            return ("200 OK", Self.jsonString(state))
        }
        if method == "GET", path == "/catalog" {
            let data = (try? JSONEncoder().encode(StreamDeckAction.catalog(tagStore: vm.tagStore))) ?? Data("[]".utf8)
            return ("200 OK", String(decoding: data, as: UTF8.self))
        }
        if method == "GET", path == "/profile" {
            let data = (try? JSONEncoder().encode(config)) ?? Data("{}".utf8)
            return ("200 OK", String(decoding: data, as: UTF8.self))
        }
        if method == "POST", path == "/command" {
            guard let data = body.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let actionID = obj["action"] as? String else {
                return ("400 Bad Request", "{\"ok\":false,\"error\":\"Missing action\"}")
            }
            let delta = (obj["delta"] as? Double)
            let ok = dispatch(actionID: actionID, delta: delta)
            lastStatus = ok ? "Ran \(StreamDeckAction.byID(actionID, tagStore: vm.tagStore).title)" : "Unknown action: \(actionID)"
            return (ok ? "200 OK" : "404 Not Found", "{\"ok\":\(ok)}")
        }
        return ("404 Not Found", "{\"error\":\"Not found\"}")
    }

    @discardableResult
    func dispatch(actionID: String, delta: Double? = nil) -> Bool {
        guard let vm = viewModel else { return false }
        let targetIDs: [PhotoSet.ID] = !vm.selectedPhotoSets.isEmpty
            ? vm.selectedPhotoSets.map(\.id)
            : (focusedPhoto().map { [$0.id] } ?? [])
        if actionID.hasPrefix("tag:") {
            let rawID = String(actionID.dropFirst(4))
            guard let uuid = UUID(uuidString: rawID),
                  let tag = vm.tagStore.categories.flatMap({ vm.tagStore.tags(in: $0.id) }).first(where: { $0.id == uuid }) else {
                return false
            }
            vm.applyTagToSelection(tag)
            return true
        }
        switch actionID {
        case "none": return true
        case "flag_pick": vm.setPick(1, forIDs: targetIDs); return true
        case "flag_reject": vm.setPick(-1, forIDs: targetIDs); return true
        case "flag_clear": vm.setPick(0, forIDs: targetIDs); return true
        case "rate_0": vm.setRating(nil, forIDs: targetIDs); return true
        case "rate_1": vm.setRating(1, forIDs: targetIDs); return true
        case "rate_2": vm.setRating(2, forIDs: targetIDs); return true
        case "rate_3": vm.setRating(3, forIDs: targetIDs); return true
        case "rate_4": vm.setRating(4, forIDs: targetIDs); return true
        case "rate_5": vm.setRating(5, forIDs: targetIDs); return true
        case "prev_photo": moveFocus(by: -1); return true
        case "next_photo": moveFocus(by: 1); return true
        case "scrub_photo": moveFocus(by: (delta ?? 1) >= 0 ? 1 : -1); return true
        case "scrub_rating":
            let cur = focusedPhoto()?.rating ?? 0
            let next = max(0, min(5, cur + ((delta ?? 1) >= 0 ? 1 : -1)))
            vm.setRating(next == 0 ? nil : next, forIDs: targetIDs)
            return true
        case "approve_people":
            guard let photo = vm.currentFocusedPhotoSet ?? focusedPhoto() else { return false }
            vm.applyPeople(to: photo.id, advance: true)
            return true
        case "open_people":
            let photoID = vm.currentFocusedPhotoSet?.id ?? focusedPhoto()?.id
            FloatingWindowManager.shared.showPeople(viewModel: vm, photoID: photoID)
            return true
        case "open_duckdevelop": vm.openSelectedInDuckDevelop(); return true
        case "open_flagged_duckdevelop": vm.openFlaggedInDuckDevelop(); return true
        case "select_all": vm.selectVisiblePhotoSets(); return true
        case "clear_selection": vm.clearSelection(); return true
        case "copy_routed":
            guard let dest = vm.destinationDirectory, let rule = vm.ruleStore.selectedRule else { return false }
            let photos = vm.selectedPhotoSets.isEmpty ? vm.filteredPhotoSets : vm.selectedPhotoSets
            vm.prepareRoutedPlan(.copyOriginals, photos: photos, to: dest, rule: rule)
            return true
        case "move_routed":
            guard let dest = vm.destinationDirectory, let rule = vm.ruleStore.selectedRule else { return false }
            let photos = vm.selectedPhotoSets.isEmpty ? vm.filteredPhotoSets : vm.selectedPhotoSets
            vm.prepareRoutedPlan(.moveOriginals, photos: photos, to: dest, rule: rule)
            return true
        case "open_rules": FloatingWindowManager.shared.showSettings(viewModel: vm, initialTab: .rules); return true
        default: return false
        }
    }

    private func focusedPhoto() -> PhotoSet? {
        guard let vm = viewModel else { return nil }
        if vm.focusedPhotoIndex >= 0 && vm.focusedPhotoIndex < vm.filteredPhotoSets.count {
            return vm.filteredPhotoSets[vm.focusedPhotoIndex]
        }
        return vm.selectedPhotoSets.first
    }

    private func moveFocus(by delta: Int) {
        guard let vm = viewModel, !vm.filteredPhotoSets.isEmpty else { return }
        let cur = max(0, vm.focusedPhotoIndex)
        let next = max(0, min(vm.filteredPhotoSets.count - 1, cur + delta))
        let target = vm.filteredPhotoSets[next]
        vm.focusedPhotoIndex = next
        vm.selectionAnchorID = target.id
        vm.clearSelection()
        vm.setSelection(true, for: target.id)
    }

    func exportProfilePanel() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "DuckSort-StreamDeckPlus.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let data = try? JSONEncoder().encode(config) {
            try? data.write(to: url)
            lastStatus = "Exported \(url.lastPathComponent)"
        }
    }

    private static func jsonString(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Settings Pane (Interactive Stream Deck+ Hardware Configurator)

struct SettingsStreamDeckPaneView: View {
    @ObservedObject var viewModel: PhotoLibraryViewModel
    @ObservedObject var bridge: StreamDeckBridge

    enum Selection: Hashable {
        case key(Int)
        case dial(Int)
    }

    @State private var selection: Selection = .key(0)

    var body: some View {
        let catalog = StreamDeckAction.catalog(tagStore: viewModel.tagStore)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Label("Stream Deck+ Configuration", systemImage: "square.grid.2x2")
                        .font(.headline)
                    Spacer()
                    HStack(spacing: 6) {
                        Circle()
                            .fill(bridge.isListening ? Color.green : Color.secondary)
                            .frame(width: 8, height: 8)
                        Text(bridge.lastStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: Binding(
                    get: { bridge.config.isEnabled },
                    set: { on in
                        var next = bridge.config
                        next.isEnabled = on
                        bridge.updateConfig(next)
                    }
                )) {
                    Text("Enable local Stream Deck+ bridge (127.0.0.1:\(String(bridge.config.port)))")
                }

                // Hardware Mockup: 2x4 LCD Keys + Touch Strip + 4 Rotary Dials
                VStack(spacing: 12) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                        ForEach(0..<8, id: \.self) { idx in
                            let action = StreamDeckAction.byID(bridge.config.keys[idx], tagStore: viewModel.tagStore)
                            let isSelected = selection == .key(idx)
                            Button { selection = .key(idx) } label: {
                                VStack(spacing: 5) {
                                    Image(systemName: action.systemImage)
                                        .font(.system(size: 16, weight: .medium))
                                    Text(action.title)
                                        .font(.system(size: 10, weight: .medium))
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, minHeight: 58)
                                .background(
                                    isSelected ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(isSelected ? Color.accentColor : Color.secondary.opacity(0.28), lineWidth: isSelected ? 1.5 : 0.75)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    HStack(spacing: 10) {
                        ForEach(0..<4, id: \.self) { idx in
                            let slot = bridge.config.dials[idx]
                            let isSelected = selection == .dial(idx)
                            Button { selection = .dial(idx) } label: {
                                VStack(spacing: 6) {
                                    VStack(spacing: 2) {
                                        Text(StreamDeckAction.byID(slot.rotateActionID, tagStore: viewModel.tagStore).title)
                                            .font(.system(size: 10, weight: .semibold))
                                            .lineLimit(1)
                                        Text("Tap: \(StreamDeckAction.byID(slot.touchTapActionID, tagStore: viewModel.tagStore).title)")
                                            .font(.system(size: 9))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                                    .padding(.horizontal, 4)
                                    .background(Color.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))

                                    Circle()
                                        .fill(isSelected ? Color.accentColor.opacity(0.32) : Color.primary.opacity(0.08))
                                        .frame(width: 42, height: 42)
                                        .overlay(Circle().stroke(isSelected ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: isSelected ? 1.5 : 1))
                                        .overlay(
                                            Text("D\(idx + 1)")
                                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        )

                                    Text("Press: \(StreamDeckAction.byID(slot.pressActionID, tagStore: viewModel.tagStore).title)")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(6)
                                .background(
                                    isSelected ? Color.accentColor.opacity(0.12) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 10)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(14)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                Group {
                    switch selection {
                    case .key(let idx):
                        HStack {
                            Text("LCD Key \(idx + 1) Action:")
                                .font(.subheadline.weight(.medium))
                            Picker("", selection: Binding(
                                get: { bridge.config.keys[idx] },
                                set: { val in
                                    var next = bridge.config
                                    next.keys[idx] = val
                                    bridge.updateConfig(next)
                                }
                            )) {
                                ForEach(catalog) { act in
                                    Text("\(act.category) — \(act.title)").tag(act.id)
                                }
                            }
                            .labelsHidden()
                        }
                    case .dial(let idx):
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Dial \(idx + 1) Mapping")
                                .font(.subheadline.weight(.medium))
                            HStack {
                                Text("Rotate:").frame(width: 82, alignment: .leading).font(.caption)
                                Picker("", selection: Binding(
                                    get: { bridge.config.dials[idx].rotateActionID },
                                    set: { val in
                                        var next = bridge.config
                                        next.dials[idx].rotateActionID = val
                                        bridge.updateConfig(next)
                                    }
                                )) {
                                    ForEach(catalog.filter(\.isDialCapable)) { act in
                                        Text(act.title).tag(act.id)
                                    }
                                }
                                .labelsHidden()
                            }
                            HStack {
                                Text("In-Press:").frame(width: 82, alignment: .leading).font(.caption)
                                Picker("", selection: Binding(
                                    get: { bridge.config.dials[idx].pressActionID },
                                    set: { val in
                                        var next = bridge.config
                                        next.dials[idx].pressActionID = val
                                        bridge.updateConfig(next)
                                    }
                                )) {
                                    ForEach(catalog) { act in
                                        Text("\(act.category) — \(act.title)").tag(act.id)
                                    }
                                }
                                .labelsHidden()
                            }
                            HStack {
                                Text("Touchscreen:").frame(width: 82, alignment: .leading).font(.caption)
                                Picker("", selection: Binding(
                                    get: { bridge.config.dials[idx].touchTapActionID },
                                    set: { val in
                                        var next = bridge.config
                                        next.dials[idx].touchTapActionID = val
                                        bridge.updateConfig(next)
                                    }
                                )) {
                                    ForEach(catalog) { act in
                                        Text("\(act.category) — \(act.title)").tag(act.id)
                                    }
                                }
                                .labelsHidden()
                            }
                        }
                    }
                }
                .padding(12)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))

                HStack {
                    Button("Auto-Populate from Tags & Tools") {
                        bridge.autoPopulateDefaults()
                    }
                    Button("Export Profile JSON…") {
                        bridge.exportProfilePanel()
                    }
                    Spacer()
                }
            }
            .padding(20)
        }
    }
}
