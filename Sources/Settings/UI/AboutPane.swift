// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later. See LICENSE.

import AppKit
import SwiftUI

private enum AboutLinks {
    static let website = URL(string: "https://nusto-remote.alibaba-inc.com/marketing/")!
    static let github  = URL(string: "https://github.com/yangjike-ai/nusto")!
    static let latestDownload = website
}

struct AboutPane: View {
    @EnvironmentObject var appModel: AppModel

    var body: some View {
        SettingsPaneShell(title: String(localized: "settings.about.title")) {
            headerChips
            SettingsRowCard(label: String(localized: "settings.about.version.label")) { versionLine }
            updateCard
            betaUpdatesCard
            SettingsRowCard(label: String(localized: "settings.about.license.label")) { licenseBlock }
        }
    }

    private var headerChips: some View {
        HStack(spacing: 6) {
            AboutHeaderChip(
                label: String(localized: "settings.about.chip.website"),
                kind: .systemImage("globe"),
                url: AboutLinks.website,
                accessibilityLabel: String(localized: "settings.about.chip.website.a11y")
            )
            AboutHeaderChip(
                label: "GitHub",
                kind: .asset("github-mark"),
                url: AboutLinks.github,
                accessibilityLabel: String(localized: "settings.about.chip.github.a11y")
            )
            Spacer(minLength: 0)
        }
    }

    private var versionLine: some View {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return Text(String(format: String(localized: "settings.about.version.line"), version, build))
            .font(Typography.body)
            .foregroundColor(Palette.foreground)
    }

    private var licenseBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(String(localized: "settings.about.license.body"))
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
            Text(String(localized: "settings.about.license.embeds"))
                .font(Typography.tag)
                .foregroundColor(SettingsGlass.secondaryText)
        }
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    private var updateCard: some View {
        SettingsRowCard(label: String(localized: "settings.about.update.label")) {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                updateCardContent(now: context.date)
            }
        }
    }

    /// Beta-channel opt-in. Lives next to the update card because it only
    /// affects which releases the heartbeat update check offers.
    private var betaUpdatesCard: some View {
        SettingsRowCard(
            label: String(localized: "settings.about.betaUpdates.label"),
            content: {
                Text(String(localized: "settings.about.betaUpdates.hint"))
                    .font(Typography.tag)
                    .foregroundColor(SettingsGlass.secondaryText)
            },
            trailing: {
                Toggle("", isOn: Binding(
                    get: { appModel.settings.general.acceptBetaUpdates },
                    set: {
                        appModel.settings.general.acceptBetaUpdates = $0
                        try? appModel.persist()
                    }
                ))
                .labelsHidden()
            }
        )
    }

    @ViewBuilder
    private func updateCardContent(now: Date) -> some View {
        let display = UpdateDisplayState.from(
            updateState: appModel.update.state,
            isChecking: appModel.heartbeat.isChecking,
            lastCheckedAt: appModel.heartbeat.lastCheckedAt,
            heartbeatError: appModel.heartbeat.latestError,
            serverReportedUpdateAvailable:
                appModel.heartbeat.latestUpdateAvailable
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
        case .blocked, .failed:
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
        case .neverChecked:                   return String(localized: "settings.about.update.status.neverChecked")
        case .checking:                       return String(localized: "settings.about.update.status.checking")
        case .upToDate:                       return String(localized: "settings.about.update.status.upToDate")
        case .blocked:                        return String(localized: "settings.about.update.status.blocked")
        case .downloading(let v):             return String(format: String(localized: "settings.about.update.status.downloading"), v)
        case .verifying(let v):               return String(format: String(localized: "settings.about.update.status.verifying"), v)
        case .readyToInstall(let r):          return String(format: String(localized: "settings.about.update.status.ready"), r.targetVersion)
        case .installing(let v):              return String(format: String(localized: "settings.about.update.status.installing"), v)
        case .failed(let m):                  return m
        }
    }

    private func statusForeground(for display: UpdateDisplayState) -> Color {
        switch display {
        case .blocked, .failed: return Palette.warning
        default:      return Palette.foreground
        }
    }

    @ViewBuilder
    private func subtitle(for display: UpdateDisplayState, now: Date) -> some View {
        let lastChecked = appModel.heartbeat.lastCheckedAt

        switch display {
        case .neverChecked:
            Text(String(localized: "settings.about.update.notChecked"))
                .font(Typography.tag)
                .foregroundColor(SettingsGlass.secondaryText)
                .tracking(LetterSpacing.tag)
        case .readyToInstall(let r):
            let delta = String(format: String(localized: "settings.about.update.versionDelta"),
                               r.currentVersion, r.targetVersion)
            let suffix: String = {
                guard let lastChecked else { return "" }
                return "  ·  \(relativeText(date: lastChecked, now: now))"
            }()
            Text(delta + suffix)
                .font(Typography.tag)
                .foregroundColor(SettingsGlass.secondaryText)
                .tracking(LetterSpacing.tag)
        default:
            if let lastChecked {
                Text(relativeText(date: lastChecked, now: now))
                    .font(Typography.tag)
                    .foregroundColor(SettingsGlass.secondaryText)
                    .tracking(LetterSpacing.tag)
            }
        }
    }

    private func relativeText(date: Date, now: Date) -> String {
        String(format: String(localized: "settings.about.update.lastChecked"),
               Self.relativeFormatter.localizedString(for: date, relativeTo: now))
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
        }
        .settingsInsetSurface(cornerRadius: 6)
    }

    @ViewBuilder
    private func actionButton(for display: UpdateDisplayState) -> some View {
        switch display {
        case .readyToInstall:
            Button(String(localized: "settings.about.update.installRelaunch")) {
                appModel.update.installReadyUpdate()
            }
            .buttonStyle(.borderedProminent)
            .tint(Palette.cyan)
        case .checking:
            Button(action: {}) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(String(localized: "settings.about.update.checkingButton"))
                }
            }
            .disabled(true)
        case .downloading, .verifying, .installing:
            Button(String(localized: "settings.about.update.check")) {}.disabled(true)
        case .blocked:
            HStack(spacing: 8) {
                checkForUpdatesButton
                manualDownloadButton
            }
        case .failed:
            if updateRecoveryIsBlocked {
                manualDownloadButton
            } else {
                HStack(spacing: 8) {
                    checkForUpdatesButton
                    manualDownloadButton
                }
            }
        case .neverChecked, .upToDate:
            checkForUpdatesButton
        }
    }

    private var updateRecoveryIsBlocked: Bool {
        guard case .failed(let failure) = appModel.update.state else {
            return false
        }
        switch failure {
        case .installRecoveryRequired, .localStateBlocked:
            return true
        default:
            return false
        }
    }

    private var checkForUpdatesButton: some View {
        Button(String(localized: "settings.about.update.check")) {
            appModel.heartbeat.triggerNow(minimumVisibleDuration: 0.6)
        }
    }

    private var manualDownloadButton: some View {
        Button(String(localized: "settings.about.update.downloadLatest")) {
            NSWorkspace.shared.open(AboutLinks.latestDownload)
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
