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
            legacyUpdateCard   // replaced in Task 9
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

    /// Temporary preserved rendering — replaced wholesale in the next task.
    /// Drops the old HEARTBEAT row but keeps UPDATE compatibility while we build out
    /// the state-machine-driven rewrite.
    @ViewBuilder
    private var legacyUpdateCard: some View {
        SettingsRowCard(label: "Update") {
            VStack(alignment: .leading, spacing: 6) {
                legacyUpdateStatus
                Button("Check for updates") {
                    appModel.heartbeat.triggerNow()
                }
            }
        }
    }

    @ViewBuilder
    private var legacyUpdateStatus: some View {
        switch appModel.update.state {
        case .idle:
            Text("No verified update ready")
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
        case .downloading(let v):
            Text("Downloading \(v)").font(Typography.body).foregroundColor(Palette.foreground)
        case .verifying(let v):
            Text("Verifying \(v)").font(Typography.body).foregroundColor(Palette.foreground)
        case .readyToInstall(let r):
            Text("Ready to install \(r.targetVersion)").font(Typography.body).foregroundColor(Palette.foreground)
        case .installing(let v):
            Text("Installing \(v)").font(Typography.body).foregroundColor(Palette.foreground)
        case .failed(let f):
            Text(f.localizedDescription).font(Typography.body).foregroundColor(Palette.warning)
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
