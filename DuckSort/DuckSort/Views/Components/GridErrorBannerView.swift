//
//  GridErrorBannerView.swift
//  DuckSort
//
//  Top-anchored dismissable error banner for grid-level and non-fatal failures,
//  such as scan errors or unreadable files. Replaces blocking modal Alerts.
//

import SwiftUI

struct SidecarConflictBanner: View {
    let files: [URL]
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.s12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.Color.warning)
            VStack(alignment: .leading) {
                Text("Multiple XMP sidecars found for \(files.count) \(files.count == 1 ? "file" : "files")")
                    .font(Theme.Font.bodyBold)
                Text("Edits and transfers are blocked for the affected photo sets. Keep one matching sidecar per file, then rescan.")
                    .font(Theme.Font.caption)
                    .fixedSize(horizontal: false, vertical: true)
                DisclosureGroup("Affected files") {
                    ScrollView {
                        LazyVStack(alignment: .leading) {
                            ForEach(files.indices, id: \.self) { index in
                                Text(files[index].path).textSelection(.enabled)
                            }
                        }
                    }
                    .frame(maxHeight: 160)
                }
            }
            Button(action: onDismiss) { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss sidecar warning")
        }
        .padding(Theme.Space.s12)
        .background(Theme.Color.cellBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.l))
        .shadow(radius: 4)
        .padding(Theme.Space.s12)
    }
}

struct GridErrorBannerView: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        let formatted = ErrorFormatter.format(message)
        HStack(spacing: Theme.Space.s12) {
            Image(systemName: "exclamationmark.octagon.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Theme.Color.danger)

            VStack(alignment: .leading, spacing: 2) {
                Text(formatted.cleanMessage)
                    .font(Theme.Font.bodyBold)
                    .foregroundStyle(Theme.Color.textPrimary)
                    .lineLimit(1)

                Text(formatted.suggestion)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }

            Spacer()

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.Color.textSecondary)
                    .padding(Theme.Space.s6)
                    .background(Circle().fill(Theme.Color.separator.opacity(0.3)))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, Theme.Space.s16)
        .padding(.vertical, Theme.Space.s12)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.l)
                .fill(Theme.Color.cellBackground)
                .shadow(color: .black.opacity(0.15), radius: 6, x: 0, y: 3)
        )

        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.l)
                .stroke(Theme.Color.danger.opacity(0.3), lineWidth: Theme.Stroke.hairline)
        )
        .transition(.move(edge: .top).combined(with: .opacity))
        .padding(.top, Theme.Space.s12)
        .padding(.horizontal, Theme.Space.s20)
    }
}
