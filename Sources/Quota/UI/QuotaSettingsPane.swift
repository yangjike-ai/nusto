// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

struct QuotaSettingsPane: View {
    @EnvironmentObject var appModel: AppModel
    @State private var installer = ClaudeStatusLineInstaller()
    @State private var hookInstaller = ClaudeHookInstaller()
    @State private var installState: InstallState = .checking
    @State private var hookEnabled: Bool = ClaudeHookInstaller.isEnabledByUser

    enum InstallState {
        case checking, installed, notInstalled, claudeMissing
    }

    var body: some View {
        SettingsPaneShell(title: "Quota") {
            SettingsSection(label: "Titlebar") {
                titlebarCard
            }
            SettingsSection(label: "Claude Code Tracker") {
                claudeStatusCard
                claudeInstallCard
                realtimeTrackingCard
            }
            SettingsSection(label: "Codex CLI Tracker") {
                codexStatusCard
            }
        }
        .onAppear { detectInstallState() }
    }

    private var titlebarCard: some View {
        SettingsRowCard(
            label: "Show quota in titlebar",
            content: {
                Text("Keep Claude and Codex usage visible in the window titlebar.")
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
            },
            trailing: {
                Toggle("", isOn: Binding(
                    get: { appModel.settings.quota.showInTitlebar },
                    set: { newVal in
                        appModel.settings.quota.showInTitlebar = newVal
                        appModel.saveState()
                    }
                ))
                .labelsHidden()
            }
        )
    }

    // MARK: - Claude

    private var claudeStatusCard: some View {
        SettingsRowCard(
            label: "Statusline hook",
            content: {
                Text("Script path: \(installer.scriptURL.path)")
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            },
            trailing: { stateBadge }
        )
    }

    private var claudeInstallCard: some View {
        SettingsRowCard(label: "Install / uninstall") {
            switch installState {
            case .installed:
                Button("Uninstall") {
                    try? installer.uninstall()
                    detectInstallState()
                }
                .buttonStyle(.bordered)
            case .notInstalled:
                Button("Install") {
                    try? installer.install()
                    detectInstallState()
                }
                .buttonStyle(.bordered)
            case .claudeMissing:
                Text("Claude Code not detected. Install the CLI first.")
                    .foregroundColor(Palette.warning)
                    .font(Typography.body)
            case .checking:
                ProgressView().controlSize(.small)
            }
        }
    }

    private var realtimeTrackingCard: some View {
        SettingsRowCard(
            label: "Real-time AI session tracking",
            content: {
                Text("When on, Nusto installs a small hook into ~/.claude/settings.json so the sidebar updates the moment you start or stop a Claude Code session — bypassing the 1.5s polling fallback.")
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
            },
            trailing: {
                Toggle("", isOn: Binding(
                    get: { hookEnabled },
                    set: { newVal in
                        hookEnabled = newVal
                        toggleHook(newVal)
                    }
                ))
                .labelsHidden()
            }
        )
    }

    private func toggleHook(_ enable: Bool) {
        do {
            if enable {
                try hookInstaller.install()
            } else {
                try hookInstaller.uninstall()
            }
            ClaudeHookInstaller.setEnabledPref(enable)
        } catch {
            // Surface failures by reverting the toggle. The Settings UI
            // doesn't have a generic error toast yet; a write that fails
            // typically means the file is locked or read-only — rare.
            hookEnabled = !enable
        }
    }

    // MARK: - Codex

    private var codexStatusCard: some View {
        SettingsRowCard(
            label: "Codex sessions",
            content: {
                Text("Codex needs no installation — Nusto reads ~/.codex/sessions/rollout-*.jsonl directly.")
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
            },
            trailing: {
                if FileManager.default.fileExists(atPath: CodexUsageReader.defaultRootURL.path) {
                    Text("Detected")
                        .foregroundColor(Palette.success)
                        .font(Typography.body)
                } else {
                    Text("Not detected")
                        .foregroundColor(Palette.mutedText)
                        .font(Typography.body)
                }
            }
        )
    }

    // MARK: - Helpers

    @ViewBuilder
    private var stateBadge: some View {
        switch installState {
        case .installed:
            Text("Installed")
                .foregroundColor(Palette.success)
                .font(Typography.body)
        case .notInstalled:
            Text("Not installed")
                .foregroundColor(Palette.warning)
                .font(Typography.body)
        case .claudeMissing:
            Text("Claude missing")
                .foregroundColor(Palette.alertRed)
                .font(Typography.body)
        case .checking:
            ProgressView().controlSize(.small)
        }
    }

    private func detectInstallState() {
        installState = .checking
        Task {
            let claudeExists = FileManager.default.fileExists(atPath: installer.claudeDir.path)
            let scriptExists = FileManager.default.fileExists(atPath: installer.scriptURL.path)
            await MainActor.run {
                if !claudeExists { installState = .claudeMissing }
                else if scriptExists { installState = .installed }
                else { installState = .notInstalled }
            }
        }
    }
}
