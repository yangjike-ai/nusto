// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later. See LICENSE.

import AppKit
import SwiftUI

private enum AboutLinks {
    static let website = URL(string: "https://nusto.top")!
    static let github  = URL(string: "https://github.com/yangjike-ai/nusto")!
}

struct AboutPane: View {
    @EnvironmentObject var appModel: AppModel

    var body: some View {
        SettingsPaneShell(title: "About") {
            headerChips
            SettingsRowCard(label: "Version") { versionLine }
            updateCard
            SettingsRowCard(label: "License") { licenseBlock }
        }
    }

    private var headerChips: some View {
        HStack(spacing: 6) {
            AboutHeaderChip(
                label: "Website",
                kind: .systemImage("globe"),
                url: AboutLinks.website,
                accessibilityLabel: "Open Nusto website"
            )
            AboutHeaderChip(
                label: "GitHub",
                kind: .asset("github-mark"),
                url: AboutLinks.github,
                accessibilityLabel: "Open Nusto on GitHub"
            )
            Spacer(minLength: 0)
        }
    }

    private var versionLine: some View {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return Text("Nusto v\(version)  ·  build \(build)")
            .font(Typography.body)
            .foregroundColor(Palette.foreground)
    }

    private var licenseBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("AGPL-3.0-or-later. Source code is the executable.")
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
            Text("Embeds GhosttyKit (MIT, see ghostty/LICENSE in the source tree).")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
        }
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    private var updateCard: some View {
        SettingsRowCard(label: "Update") {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                updateCardContent(now: context.date)
            }
        }
    }

    @ViewBuilder
    private func updateCardContent(now: Date) -> some View {
        let display = UpdateDisplayState.from(
            updateState: appModel.update.state,
            isChecking: appModel.heartbeat.isChecking,
            lastCheckedAt: appModel.heartbeat.lastCheckedAt,
            heartbeatError: appModel.heartbeat.latestError
        )

        VStack(alignment: .leading, spacing: 8) {
            statusRow(for: display)
            subtitle(for: display, now: now)
            if case .readyToInstall(let ready) = display,
               let notes = ready.notes?.trimmingCharacters(in: .whitespacesAndNewlines),
               !notes.isEmpty {
                releaseNotesBlock(notes)
            }
            actionButton(for: display)
        }
    }

    @ViewBuilder
    private func statusRow(for display: UpdateDisplayState) -> some View {
        HStack(spacing: 8) {
            statusIcon(for: display)
            Text(statusText(for: display))
                .font(Typography.body)
                .foregroundColor(statusForeground(for: display))
        }
    }

    @ViewBuilder
    private func statusIcon(for display: UpdateDisplayState) -> some View {
        switch display {
        case .upToDate:
            Image(systemName: "checkmark.circle")
                .resizable()
                .scaledToFit()
                .frame(width: 14, height: 14)
                .foregroundColor(Palette.cyan)
                .accessibilityHidden(true)
        case .readyToInstall:
            Circle()
                .fill(Palette.cyan)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
        case .failed:
            Circle()
                .fill(Palette.alertRed)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
        case .neverChecked, .checking, .downloading, .verifying, .installing:
            EmptyView()
        }
    }

    private func statusText(for display: UpdateDisplayState) -> String {
        switch display {
        case .neverChecked:                   return "Update status pending"
        case .checking:                       return "Checking for updates…"
        case .upToDate:                       return "You're on the latest version"
        case .downloading(let v):             return "Downloading v\(v)"
        case .verifying(let v):               return "Verifying v\(v)"
        case .readyToInstall(let r):          return "Update ready · Nusto v\(r.targetVersion)"
        case .installing(let v):              return "Installing v\(v)"
        case .failed(let m):                  return m
        }
    }

    private func statusForeground(for display: UpdateDisplayState) -> Color {
        switch display {
        case .failed: return Palette.warning
        default:      return Palette.foreground
        }
    }

    @ViewBuilder
    private func subtitle(for display: UpdateDisplayState, now: Date) -> some View {
        let lastChecked = appModel.heartbeat.lastCheckedAt

        switch display {
        case .neverChecked:
            Text("Not checked yet")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .tracking(LetterSpacing.tag)
        case .readyToInstall(let r):
            let delta = "v\(r.currentVersion) → v\(r.targetVersion)"
            let suffix: String = {
                guard let lastChecked else { return "" }
                return "  ·  \(relativeText(date: lastChecked, now: now))"
            }()
            Text(delta + suffix)
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .tracking(LetterSpacing.tag)
        default:
            if let lastChecked {
                Text(relativeText(date: lastChecked, now: now))
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
                    .tracking(LetterSpacing.tag)
            }
        }
    }

    private func relativeText(date: Date, now: Date) -> String {
        "Last checked · " + Self.relativeFormatter.localizedString(for: date, relativeTo: now)
    }

    @ViewBuilder
    private func releaseNotesBlock(_ notes: String) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Rectangle()
                .fill(Palette.cyan)
                .frame(width: 2)
            ScrollView(.vertical, showsIndicators: true) {
                Text(notes)
                    .font(Typography.body)
                    .foregroundColor(Palette.foreground)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(maxHeight: 100)
            .background(Color.black.opacity(0.25))
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    @ViewBuilder
    private func actionButton(for display: UpdateDisplayState) -> some View {
        switch display {
        case .readyToInstall:
            Button("Install and Relaunch") {
                appModel.update.installReadyUpdate()
            }
            .buttonStyle(.borderedProminent)
            .tint(Palette.cyan)
        case .checking:
            Button(action: {}) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Checking…")
                }
            }
            .disabled(true)
        case .downloading, .verifying, .installing:
            Button("Check for updates") {}.disabled(true)
        case .neverChecked, .upToDate, .failed:
            Button("Check for updates") {
                appModel.heartbeat.triggerNow(minimumVisibleDuration: 0.6)
            }
        }
    }
}

private struct AboutHeaderChip: View {
    enum IconKind {
        case systemImage(String)
        case asset(String)
    }

    let label: String
    let kind: IconKind
    let url: URL
    let accessibilityLabel: String

    var body: some View {
        Button(action: { NSWorkspace.shared.open(url) }) {
            HStack(spacing: 6) {
                icon
                    .frame(width: 11, height: 11)
                Text(label.uppercased())
                    .font(Typography.tag)
                    .tracking(LetterSpacing.tag)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(Palette.cyan.opacity(0.07))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(Palette.cyan.opacity(0.18), lineWidth: 1)
                    )
            )
            .foregroundColor(Palette.cyan)
        }
        .buttonStyle(.plain)
        .help(url.absoluteString)
        .accessibilityLabel(accessibilityLabel)
    }

    @ViewBuilder
    private var icon: some View {
        switch kind {
        case .systemImage(let name):
            Image(systemName: name).resizable().scaledToFit()
        case .asset(let name):
            Image(name).resizable().renderingMode(.template).scaledToFit()
        }
    }
}
