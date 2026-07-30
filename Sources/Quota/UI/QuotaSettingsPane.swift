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
    @State private var grokHomeDraft: String = ""
    @State private var grokHomeDiagnostic: GrokHomeDiagnostic = .checking

    enum InstallState {
        case checking, installed, notInstalled, claudeMissing
    }

    private enum GrokHomeDiagnostic {
        case checking
        case valid(GrokHomeSelection)
        case invalid(String)
    }

    var body: some View {
        SettingsPaneShell(title: String(localized: "settings.quota.title")) {
            SettingsSection(label: String(localized: "settings.quota.section.titlebar")) {
                titlebarCard
                providerToggleCard(label: "Claude", keyPath: \.showClaude)
                providerToggleCard(label: "Codex", keyPath: \.showCodex)
                providerToggleCard(label: "Kimi", keyPath: \.showKimi)
                providerToggleCard(label: "Grok", keyPath: \.showGrok)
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
            SettingsSection(label: String(localized: "settings.quota.section.grok")) {
                grokIdentityCard
                grokHomeCard
                grokStatusTrackingCard
                grokAccountUsageCard
                grokUsageStatusCard
            }
        }
        .onAppear {
            detectInstallState()
            grokHomeDraft = appModel.settings.quota.grokHomeOverride ?? ""
            diagnoseGrokHome()
        }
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
                .accessibilityLabel(String(localized: "settings.quota.titlebar.label"))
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
                .accessibilityLabel(label)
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

    // MARK: - Grok Build

    private var grokIdentityCard: some View {
        SettingsRowCard(
            label: "Grok Build",
            content: {
                Text(String(localized: "settings.quota.grok.identity.hint"))
                    .font(Typography.tag)
                    .foregroundColor(SettingsGlass.secondaryText)
            },
            trailing: {
                AIIcon(kind: .grok)
                    .scaleEffect(1.15)
                    .accessibilityLabel("Grok")
            }
        )
    }

    private var grokHomeCard: some View {
        SettingsRowCard(label: "GROK_HOME") {
            VStack(alignment: .leading, spacing: 10) {
                TextField(
                    String(localized: "settings.quota.grok.home.placeholder"),
                    text: $grokHomeDraft
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced))
                .padding(.horizontal, 10)
                .frame(height: 34)
                .settingsInsetSurface()
                .onSubmit { applyGrokHome() }
                .onChange(of: grokHomeDraft) { _ in diagnoseGrokHome() }

                HStack(spacing: 8) {
                    Button(String(localized: "settings.quota.grok.home.use")) {
                        applyGrokHome()
                    }
                    .buttonStyle(SettingsActionButtonStyle(kind: .secondary))
                    .disabled(
                        grokHomeDraft
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                            .isEmpty
                    )
                    if appModel.settings.quota.grokHomeOverride != nil {
                        Button(String(localized: "settings.quota.grok.home.clear")) {
                            clearGrokHomeOverride()
                        }
                        .buttonStyle(.borderless)
                    }
                    Spacer()
                    grokHomeStatus
                }

                Text(String(localized: "settings.quota.grok.home.hint"))
                    .font(Typography.tag)
                    .foregroundColor(SettingsGlass.secondaryText)
                if case .valid(let selection) = grokHomeDiagnostic {
                    Text(selection.url.path)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(SettingsGlass.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private var grokStatusTrackingCard: some View {
        SettingsRowCard(
            label: String(localized: "settings.quota.grok.tracking.label"),
            content: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(localized: "settings.quota.grok.tracking.hint"))
                        .font(Typography.tag)
                        .foregroundColor(SettingsGlass.secondaryText)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(grokTrackingStatusColor)
                            .frame(width: 6, height: 6)
                        Text(grokTrackingStatusText)
                            .font(Typography.tag)
                            .foregroundColor(SettingsGlass.secondaryText)
                            .lineLimit(2)
                            .textSelection(.enabled)
                    }
                }
            },
            trailing: {
                Toggle("", isOn: Binding(
                    get: { appModel.settings.quota.trackGrokStatus },
                    set: { enabled in
                        guard !enabled || effectiveGrokHomeIsValid else { return }
                        appModel.settings.quota.trackGrokStatus = enabled
                        appModel.saveState()
                    }
                ))
                .labelsHidden()
                .accessibilityLabel(String(localized: "settings.quota.grok.tracking.label"))
                .disabled(
                    !appModel.settings.quota.trackGrokStatus
                        && !effectiveGrokHomeIsValid
                )
            }
        )
    }

    private var grokTrackingStatusText: String {
        switch appModel.grokTrackingState {
        case .disabled:
            return String(localized: "settings.quota.grok.tracking.status.off")
        case .installing:
            return String(localized: "settings.quota.grok.tracking.status.installing")
        case .active:
            return String(localized: "settings.quota.grok.tracking.status.active")
        case .invalidHome:
            return String(localized: "settings.quota.grok.tracking.status.invalidHome")
        case .failed(let detail):
            return "\(String(localized: "settings.quota.grok.tracking.status.failed")): \(detail)"
        }
    }

    private var grokTrackingStatusColor: Color {
        switch appModel.grokTrackingState {
        case .disabled:
            return Palette.mutedText
        case .installing:
            return Palette.cyan
        case .active:
            return Palette.success
        case .invalidHome:
            return Palette.warning
        case .failed:
            return Palette.alertRed
        }
    }

    private var grokAccountUsageCard: some View {
        SettingsRowCard(
            label: String(localized: "settings.quota.grok.accountUsage.label"),
            content: {
                Text(String(localized: "settings.quota.grok.accountUsage.hint"))
                    .font(Typography.tag)
                    .foregroundColor(SettingsGlass.secondaryText)
            },
            trailing: {
                Toggle("", isOn: Binding(
                    get: { appModel.settings.quota.readGrokAccountUsage },
                    set: { enabled in
                        guard !enabled || effectiveGrokHomeIsValid else { return }
                        appModel.settings.quota.readGrokAccountUsage = enabled
                        appModel.saveState()
                    }
                ))
                .labelsHidden()
                .accessibilityLabel(String(localized: "settings.quota.grok.accountUsage.label"))
                .disabled(
                    !appModel.settings.quota.readGrokAccountUsage
                        && !effectiveGrokHomeIsValid
                )
            }
        )
    }

    private var grokUsageStatusCard: some View {
        SettingsRowCard(
            label: String(localized: "settings.quota.grok.status.label"),
            content: {
                Text(grokUsageStatusText)
                    .font(Typography.tag)
                    .foregroundColor(SettingsGlass.secondaryText)
                    .textSelection(.enabled)
            },
            trailing: {
                Circle()
                    .fill(grokUsageStatusColor)
                    .frame(width: 7, height: 7)
            }
        )
    }

    @ViewBuilder
    private var grokHomeStatus: some View {
        switch grokHomeDiagnostic {
        case .checking:
            ProgressView().controlSize(.small)
        case .valid(let selection):
            VStack(alignment: .trailing, spacing: 1) {
                Text(String(localized: "settings.quota.grok.home.valid"))
                    .font(Typography.tag)
                    .foregroundColor(Palette.success)
                Text(grokHomeSourceLabel(selection.source))
                    .font(.system(size: 9.5))
                    .foregroundColor(SettingsGlass.secondaryText)
            }
        case .invalid(let reason):
            Text(reason)
                .font(Typography.tag)
                .foregroundColor(Palette.warning)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
        }
    }

    private var grokUsageStatusText: String {
        guard appModel.settings.quota.readGrokAccountUsage else {
            return String(localized: "settings.quota.grok.status.notAuthorized")
        }
        if case .invalid(let reason) = effectiveGrokHomeDiagnostic {
            return reason
        }
        switch appModel.grokBillingState {
        case .disabled:
            return String(localized: "settings.quota.grok.status.notAuthorized")
        case .loading:
            return String(localized: "settings.quota.grok.status.loading")
        case .available(let snapshot):
            return grokUsageDescription(
                prefix: String(localized: "settings.quota.grok.status.available"),
                snapshot: snapshot
            )
        case .stale(let snapshot):
            return grokUsageDescription(
                prefix: String(localized: "settings.quota.grok.status.stale"),
                snapshot: snapshot
            )
        case .unauthenticated:
            return String(localized: "settings.quota.grok.status.unauthenticated")
        case .unsupported:
            return String(localized: "settings.quota.grok.status.unsupported")
        case .unavailable:
            return appModel.grokHomeDiagnostic
                ?? String(localized: "settings.quota.grok.status.unavailable")
        }
    }

    private var effectiveGrokHomeIsValid: Bool {
        if case .valid = effectiveGrokHomeDiagnostic { return true }
        return false
    }

    private var effectiveGrokHomeDiagnostic: GrokHomeDiagnostic {
        do {
            return .valid(try GrokHomeResolver.resolve(
                override: appModel.settings.quota.grokHomeOverride
            ))
        } catch {
            return .invalid(
                grokHomeErrorMessage(error)
            )
        }
    }

    private var grokUsageStatusColor: Color {
        guard appModel.settings.quota.readGrokAccountUsage else {
            return Palette.mutedText
        }
        if case .invalid = effectiveGrokHomeDiagnostic {
            return Palette.warning
        }
        switch appModel.grokBillingState {
        case .available:
            return Palette.success
        case .loading:
            return Palette.cyan
        case .stale, .unauthenticated:
            return Palette.warning
        case .disabled, .unsupported:
            return Palette.mutedText
        case .unavailable:
            return Palette.alertRed
        }
    }

    private func grokUsageDescription(
        prefix: String,
        snapshot: GrokBillingSnapshot
    ) -> String {
        let periods = snapshot.periods.map {
            "\($0.kind.replacingOccurrences(of: "-", with: " ")) \(Int($0.usedPercentage.rounded()))%"
        }.joined(separator: " / ")
        return periods.isEmpty ? prefix : "\(prefix) · \(periods)"
    }

    private func diagnoseGrokHome() {
        let trimmed = grokHomeDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty, appModel.settings.quota.grokHomeOverride != nil {
            grokHomeDiagnostic = .invalid(
                grokHomeErrorMessage(
                    GrokHomeResolutionError.empty(source: .settingsOverride)
                )
            )
            return
        }
        let candidate = trimmed.isEmpty ? nil : trimmed
        do {
            grokHomeDiagnostic = .valid(try GrokHomeResolver.resolve(override: candidate))
        } catch {
            grokHomeDiagnostic = .invalid(grokHomeErrorMessage(error))
        }
    }

    private func applyGrokHome() {
        let trimmed = grokHomeDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let selection = try GrokHomeResolver.resolve(override: trimmed)
            appModel.settings.quota.grokHomeOverride = selection.url.path
            grokHomeDraft = selection.url.path
            grokHomeDiagnostic = .valid(selection)
            appModel.saveState()
        } catch {
            grokHomeDiagnostic = .invalid(grokHomeErrorMessage(error))
        }
    }

    private func clearGrokHomeOverride() {
        appModel.settings.quota.grokHomeOverride = nil
        grokHomeDraft = ""
        appModel.saveState()
        diagnoseGrokHome()
    }

    private func grokHomeSourceLabel(_ source: GrokHomeSource) -> String {
        switch source {
        case .settingsOverride:
            return String(localized: "settings.quota.grok.home.source.settings")
        case .environment:
            return String(localized: "settings.quota.grok.home.source.environment")
        case .defaultHome:
            return String(localized: "settings.quota.grok.home.source.default")
        }
    }

    private func grokHomeErrorMessage(_ error: Error) -> String {
        guard let resolutionError = error as? GrokHomeResolutionError else {
            return error.localizedDescription
        }
        switch resolutionError {
        case .empty:
            return String(localized: "settings.quota.grok.home.error.empty")
        case .notAbsolute:
            return String(localized: "settings.quota.grok.home.error.notAbsolute")
        case .tooBroad:
            return String(localized: "settings.quota.grok.home.error.tooBroad")
        case .symbolicLink:
            return String(localized: "settings.quota.grok.home.error.symbolicLink")
        case .missing:
            return String(localized: "settings.quota.grok.home.error.missing")
        case .notDirectory:
            return String(localized: "settings.quota.grok.home.error.notDirectory")
        case .replaced:
            return String(localized: "settings.quota.grok.home.error.replaced")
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
