//
//  SettingsUpdatesPaneView.swift
//  DuckSort
//
//  Native macOS Settings pane for checking GitHub Releases, reading release notes,
//  and downloading & opening the latest DuckSort.dmg.
//

import AppKit
import SwiftUI

struct SettingsUpdatesPaneView: View {
    @ObservedObject var updater = AppUpdateService.shared

    var body: some View {
        Form {
            Section {
                LabeledContent("Installed Version") {
                    HStack(spacing: 6) {
                        Text("v\(updater.currentVersionString)")
                            .fontWeight(.semibold)
                        if !updater.currentBuildString.isEmpty {
                            Text("(Build \(updater.currentBuildString))")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                LabeledContent("Status") {
                    statusView
                }

                HStack {
                    Button {
                        Task { await updater.checkForUpdates(userInitiated: true) }
                    } label: {
                        Label("Check for Updates", systemImage: "arrow.clockwise")
                    }
                    .disabled(isBusy)

                    Spacer()

                    Button("GitHub Releases…") {
                        updater.openReleasesPage()
                    }
                    .buttonStyle(.link)
                }
            } header: {
                Text("Software Update")
            } footer: {
                Text("Checks GitHub Releases for newer versions of DuckSort and installs updates directly in place with automatic relaunch.")
            }

            if let release = activeRelease {
                Section {
                    HStack(alignment: .firstTextBaseline) {
                        Text(release.name.isEmpty ? release.tagName : release.name)
                            .font(.headline)
                        Spacer()
                        if let dmg = release.dmgAsset {
                            Text(ByteCountFormatter.string(fromByteCount: dmg.size, countStyle: .file))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !release.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ScrollView {
                            Text(release.body)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(minHeight: 100, maxHeight: 180)
                    }

                    HStack(spacing: 12) {
                        if case .downloaded(_, let dmgURL) = updater.state {
                            Button {
                                NSWorkspace.shared.open(dmgURL)
                            } label: {
                                Label("Open DMG", systemImage: "externaldrive.badge.checkmark")
                            }
                            .buttonStyle(.borderedProminent)

                            Button("Reveal in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([dmgURL])
                            }
                        } else {
                            Button {
                                Task { await updater.installAndRelaunch(for: release) }
                            } label: {
                                if case .downloading = updater.state {
                                    HStack(spacing: 6) {
                                        ProgressView()
                                            .controlSize(.small)
                                        Text("Downloading Update…")
                                    }
                                } else if case .installing = updater.state {
                                    HStack(spacing: 6) {
                                        ProgressView()
                                            .controlSize(.small)
                                        Text("Installing & Relaunching…")
                                    }
                                } else {
                                    Label(
                                        updater.canInstallInPlace ? "Install & Relaunch" : "Download & Open DMG",
                                        systemImage: "arrow.down.circle.fill"
                                    )
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(isBusy)

                            if updater.canInstallInPlace {
                                Button("Download DMG") {
                                    Task { await updater.downloadAndOpenDMG(for: release) }
                                }
                                .disabled(isBusy)
                            }
                        }

                        Button("View on GitHub") {
                            NSWorkspace.shared.open(release.htmlURL)
                        }
                    }
                } header: {
                    Text("Available Update")
                }
            }

            Section {
                Toggle("Automatically check for updates on launch", isOn: $updater.autoCheckEnabled)
            } header: {
                Text("Automatic Checks")
            } footer: {
                Text("When enabled, DuckSort checks GitHub Releases once at startup and updates the DuckSort menu if a newer version is available.")
            }
        }
        .formStyle(.grouped)
    }

    private var isBusy: Bool {
        switch updater.state {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    private var activeRelease: GitHubRelease? {
        switch updater.state {
        case .available(let release, _), .downloading(let release), .installing(let release), .downloaded(let release, _):
            return release
        default:
            return nil
        }
    }

    @ViewBuilder
    private var statusView: some View {
        switch updater.state {
        case .idle:
            Text("Not checked yet")
                .foregroundStyle(.secondary)
        case .checking:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Checking GitHub Releases…")
                    .foregroundStyle(.secondary)
            }
        case .upToDate(let checkedAt):
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Up to date (checked \(checkedAt.formatted(date: .omitted, time: .shortened)))")
                    .foregroundStyle(.secondary)
            }
        case .available(_, let latestVersion):
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(Color.accentColor)
                Text("\(latestVersion) is available")
                    .fontWeight(.medium)
            }
        case .downloading(let release):
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Downloading \(release.tagName)…")
                    .foregroundStyle(.secondary)
            }
        case .installing(let release):
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Installing \(release.tagName) & relaunching…")
                    .foregroundStyle(.secondary)
            }
        case .downloaded(_, let dmgURL):
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Saved \(dmgURL.lastPathComponent) to Downloads")
                    .foregroundStyle(.secondary)
            }
        case .failed(let message):
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
    }
}
