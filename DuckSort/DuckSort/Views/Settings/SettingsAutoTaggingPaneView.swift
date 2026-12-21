//
//  SettingsAutoTaggingPaneView.swift
//  DuckSort
//
//  Native macOS grouped Form for On-Device AI Vision Auto-Tagging and Speed Culling.
//

import SwiftUI
import UniformTypeIdentifiers

struct SettingsAutoTaggingPaneView: View {
    @ObservedObject var preferences: UserPreferences
    @ObservedObject var tagStore: TagStore

    var body: some View {
        Form {
            Section {
                Toggle("Enable AI Vision Auto-Tagging", isOn: $preferences.autoTaggingEnabled)

                LabeledContent("Trigger Shortcut") {
                    ShortcutRecorderView(hotkey: $preferences.aiVisionHotkey)
                }
                .disabled(!preferences.autoTaggingEnabled)

                LabeledContent("Processing") {
                    Label("On-Device Apple Vision", systemImage: "checkmark.shield.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("AI Vision Auto-Tagging")
            } footer: {
                Text("Analyzes photos locally using Apple Vision to suggest scene, object, and subject tags without sending data off your Mac.")
            }

            Section {
                Toggle("Enable Speed Culling (Auto-Advance)", isOn: $preferences.speedCullingEnabled)

                LabeledContent("Toggle Shortcut") {
                    ShortcutRecorderView(hotkey: $preferences.autoAdvanceToggleHotkey)
                }

                Toggle("Play Audio Feedback on Advance", isOn: $preferences.autoAdvanceSoundEnabled)
                    .disabled(!preferences.speedCullingEnabled)

                Toggle("Trackpad Haptic Click on Advance", isOn: $preferences.autoAdvanceHapticEnabled)
                    .disabled(!preferences.speedCullingEnabled)
            } header: {
                Text("Speed Culling")
            } footer: {
                Text("Automatically steps to the next photo immediately after assigning a star rating, pick flag, tag, or People tag (P).")
            }

            PeopleModelSettings()
        }
        .formStyle(.grouped)
    }
}

struct PeopleModelInstallControls: View {
    @ObservedObject private var download = PeopleModelDownload.shared
    @AppStorage("people.modelDirectory") private var directory = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if download.task != nil {
                HStack {
                    Text(download.status).monospacedDigit()
                    Button("Cancel") { download.cancel() }
                }
            } else {
                if let error = download.error {
                    Text(error).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    download.start()
                } label: {
                    if download.error != nil {
                        Text("Retry Download")
                    } else if directory == PeopleModelStore.location.path {
                        Text("Verify and Repair Models")
                    } else {
                        Label("Download YuNet 1280 + AuraFace (242 MB)", systemImage: "arrow.down.circle")
                    }
                }
                .help("Install and select the standard models. Photos stay on this Mac.")
            }
        }.controlSize(.small)
    }
}

private struct PeopleModelSettings: View {
    @ObservedObject private var download = PeopleModelDownload.shared
    @AppStorage("people.detector") private var detector = FaceModelSelection.Detector.yuNet1280
    @AppStorage("people.recognizer") private var recognizer = FaceModelSelection.Recognizer.sFace
    @AppStorage("people.modelDirectory") private var directory = ""
    @State private var comparing = false
    @State private var message: String?

    private var selection: FaceModelSelection {
        FaceModelSelection(detector: detector, recognizer: recognizer)
    }

    var body: some View {
        Section {
            PeopleModelInstallControls().disabled(comparing)
            LabeledContent("Compiled Core ML models") {
                HStack(spacing: 8) {
                    if directory.isEmpty {
                        Text("Not Selected")
                            .foregroundStyle(.secondary)
                    } else if directory == PeopleModelStore.location.path {
                        Text("YuNet 1280 + AuraFace").help(directory)
                    } else {
                        Text(URL(fileURLWithPath: directory).lastPathComponent)
                            .foregroundStyle(.secondary)
                            .help(directory)
                    }
                    Button("Choose Folder…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.message = "Choose the folder containing the compiled .mlmodelc models."
                        if panel.runModal() == .OK, let url = panel.url {
                            directory = url.path
                            message = nil
                        }
                    }
                }
            }
            .disabled(comparing || download.task != nil)

            DisclosureGroup("Advanced · Face models") {
                Picker("Detection", selection: $detector) {
                    Text("YuNet · 1280 · FP32").tag(FaceModelSelection.Detector.yuNet1280)
                    Text("YuNet · 640 · FP32").tag(FaceModelSelection.Detector.yuNet)
                    Text("YuNet · 640 · FP16").tag(FaceModelSelection.Detector.yuNetHalf)
                }
                .disabled(directory == PeopleModelStore.location.path)
                Picker("Recognition", selection: $recognizer) {
                    Text("SFace · FP32").tag(FaceModelSelection.Recognizer.sFace)
                    Text("SFace · FP16").tag(FaceModelSelection.Recognizer.sFaceHalf)
                    Text("AuraFace · FP32").tag(FaceModelSelection.Recognizer.auraFace)
                }
                .disabled(directory == PeopleModelStore.location.path)
                Button(comparing ? "Comparing…" : "Compare Two Photos…", action: compare)
                    .disabled(directory.isEmpty)
                if let message { Text(message).textSelection(.enabled) }
                Text("Choose two photos with one face each. This experiment runs locally and leaves tags unchanged. Similarity scores are uncalibrated.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .disabled(comparing || download.task != nil)
            .onChange(of: selection) { message = nil }
        } header: {
            Text("People")
        }
    }

    private func compare() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.message = "Choose two photos with one visible face each."
        guard panel.runModal() == .OK else { return }
        let photos = panel.urls
        guard photos.count == 2 else {
            message = FaceModelError.photoCount.localizedDescription
            return
        }
        let pair = selection
        let folder = URL(fileURLWithPath: directory)
        comparing = true
        message = nil
        Task {
            defer { comparing = false }
            do {
                let score = try await Task.detached(priority: .utility) {
                    try FacePipeline(selection: pair, directory: folder).compare(photos)
                }.value
                message = "Cosine similarity  " + score.formatted(.number.precision(.fractionLength(4)))
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
