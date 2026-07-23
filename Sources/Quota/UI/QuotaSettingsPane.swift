// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

struct QuotaSettingsPane: View {
    @EnvironmentObject var appModel: AppModel
    @State private var installer = ClaudeStatusLineInstaller()
    @State private var hookInstaller = ClaudeHookInstaller()
    @State private var kimiHookInstaller = KimiHookInstaller()
    @State private var installState: InstallState = .checking
    @State private var hookEnabled: Bool = ClaudeHookInstaller.isEnabledByUser
    @State private var kimiHookEnabled: Bool = KimiHookInstaller.isEnabledByUser

    enum InstallState {
        case checking, installed, notInstalled, claudeMissing
    }

    var body: some View {
        SettingsPaneShell(title: String(localized: "settings.quota.title")) {
            SettingsSection(label: String(localized: "settings.quota.section.titlebar")) {
                titlebarCard
                providerToggleCard(label: "Claude", keyPath: \.showClaude)
                providerToggleCard(label: "Codex", keyPath: \.showCodex)
                providerToggleCard(label: "Kimi", keyPath: \.showKimi)
            }
            SettingsSection(label: String(localized: "settings.quota.section.claude")) {
                claudeStatusCard
                claudeInstallCard
                realtimeTrackingCard
            }
            SettingsSection(label: String(localized: "settings.quota.section.codex")) {
                codexStatusCard
            }
            if FileManager.default.fileExists(atPath: kimiHookInstaller.kimiDir.path) {
                SettingsSection(label: String(localized: "settings.quota.section.kimi")) {
                    kimiRealtimeTrackingCard
                }
            }
        }
        .onAppear { detectInstallState() }
    }

    private var titlebarCard: some View {
        SettingsRowCard(
            label: String(localized: "settings.quota.titlebar.label"),
            content: {
                Text(String(localized: "settings.quota.titlebar.hint"))
                    .font(Typography.tag)
                    .foregroundColor(SettingsGlass.secondaryText)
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

    private func providerToggleCard(
        label: String,
        keyPath: WritableKeyPath<SettingsModel.Quota, Bool>
    ) -> some View {
        SettingsRowCard(
            label: label,
            content: { EmptyView() },
            trailing: {
                Toggle("", isOn: Binding(
                    get: { appModel.settings.quota[keyPath: keyPath] },
                    set: { newVal in
                        appModel.settings.quota[keyPath: keyPath] = newVal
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
            label: String(localized: "settings.quota.claude.statusline.label"),
            content: {
                Text(String(format: String(localized: "settings.quota.claude.scriptPath"),
                            installer.scriptURL.path))
                    .font(Typography.tag)
                    .foregroundColor(SettingsGlass.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            },
            trailing: { stateBadge }
        )
    }

    private var claudeInstallCard: some View {
        SettingsRowCard(label: String(localized: "settings.quota.claude.installCard")) {
            switch installState {
            case .installed:
                Button(String(localized: "settings.quota.claude.uninstall")) {
                    try? installer.uninstall()
                    detectInstallState()
                }
                .buttonStyle(.bordered)
            case .notInstalled:
                Button(String(localized: "settings.quota.claude.install")) {
                    try? installer.install()
                    detectInstallState()
                }
                .buttonStyle(.bordered)
            case .claudeMissing:
                Text(String(localized: "settings.quota.claude.missing"))
                    .foregroundColor(Palette.warning)
                    .font(Typography.body)
            case .checking:
                ProgressView().controlSize(.small)
            }
        }
    }

    private var realtimeTrackingCard: some View {
        SettingsRowCard(
            label: String(localized: "settings.quota.claude.realtime.label"),
            content: {
                Text(String(localized: "settings.quota.claude.realtime.hint"))
                    .font(Typography.tag)
                    .foregroundColor(SettingsGlass.secondaryText)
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
            label: String(localized: "settings.quota.codex.label"),
            content: {
                Text(String(localized: "settings.quota.codex.hint"))
                    .font(Typography.tag)
                    .foregroundColor(SettingsGlass.secondaryText)
            },
            trailing: {
                if FileManager.default.fileExists(atPath: CodexUsageReader.defaultRootURL.path) {
                    Text(String(localized: "settings.quota.codex.detected"))
                        .foregroundColor(Palette.success)
                        .font(Typography.body)
                } else {
                    Text(String(localized: "settings.quota.codex.notDetected"))
                        .foregroundColor(Palette.mutedText)
                        .font(Typography.body)
                }
            }
        )
    }

    // MARK: - Kimi

    private var kimiRealtimeTrackingCard: some View {
        SettingsRowCard(
            label: String(localized: "settings.quota.kimi.realtime.label"),
            content: {
                Text(String(localized: "settings.quota.kimi.realtime.hint"))
                    .font(Typography.tag)
                    .foregroundColor(SettingsGlass.secondaryText)
            },
            trailing: {
                Toggle("", isOn: Binding(
                    get: { kimiHookEnabled },
                    set: { newVal in
                        kimiHookEnabled = newVal
                        toggleKimiHook(newVal)
                    }
                ))
                .labelsHidden()
            }
        )
    }

    private func toggleKimiHook(_ enable: Bool) {
        do {
            if enable {
                try kimiHookInstaller.install()
            } else {
                try kimiHookInstaller.uninstall()
            }
            KimiHookInstaller.setEnabledPref(enable)
        } catch {
            // Same revert-on-failure rationale as the claude toggle.
            kimiHookEnabled = !enable
        }
    }

    // MARK: - Helpers

    @ViewBuilder
    private var stateBadge: some View {
        switch installState {
        case .installed:
            Text(String(localized: "settings.quota.claude.state.installed"))
                .foregroundColor(Palette.success)
                .font(Typography.body)
        case .notInstalled:
            Text(String(localized: "settings.quota.claude.state.notInstalled"))
                .foregroundColor(Palette.warning)
                .font(Typography.body)
        case .claudeMissing:
            Text(String(localized: "settings.quota.claude.state.missing"))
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
