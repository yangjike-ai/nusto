// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

struct QuotaBarView: View {
    @ObservedObject var poller: QuotaPoller
    let quotaSettings: SettingsModel.Quota
    let grokState: GrokBillingLoadState
    let isCompact: Bool
    @State private var isHovered = false
    @State private var showPopover = false

    init(
        poller: QuotaPoller,
        quotaSettings: SettingsModel.Quota,
        grokState: GrokBillingLoadState = .disabled,
        isCompact: Bool
    ) {
        self.poller = poller
        self.quotaSettings = quotaSettings
        self.grokState = grokState
        self.isCompact = isCompact
    }

    var body: some View {
        Button {
            showPopover.toggle()
        } label: {
            if isCompact {
                compactLabel
            } else {
                detailedLabel
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("AI quota")
        .accessibilityLabel("AI quota")
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("Opens quota details")
        .popover(isPresented: $showPopover, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 0) {
                QuotaTooltipContent(
                    snapshot: poller.snapshot,
                    status: poller.status,
                    freshness: poller.freshness,
                    quotaSettings: quotaSettings,
                    grokState: grokState
                )
                .padding(14)
                Divider()
                    .opacity(0.35)
                Button {
                    showPopover = false
                    openQuotaSettings()
                } label: {
                    Label(
                        String(localized: "sidebar.quick.settings"),
                        systemImage: "gearshape"
                    )
                    .font(Typography.tag)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
                .buttonStyle(.plain)
            }
            .background(Palette.background)
        }
    }

    /// Per-provider sidebar visibility, extracted as a pure function so the
    /// on/off matrix is testable without rendering SwiftUI. A provider group
    /// renders only when its settings toggle is on AND it has data to show.
    static func showsProvider(
        _ provider: QuotaProvider,
        hasData: Bool,
        settings: SettingsModel.Quota
    ) -> Bool {
        QuotaPresentation.isEnabled(provider, in: settings) && hasData
    }

    /// How many provider groups the bar would actually render for this
    /// snapshot + settings. Kept as a pure function so provider settings and
    /// dataless states remain independently testable.
    static func visibleProviderCount(
        snapshot: QuotaSnapshot,
        grokState: GrokBillingLoadState = .disabled,
        settings: SettingsModel.Quota
    ) -> Int {
        let claudeHasData = snapshot.claude?.fiveHour != nil || snapshot.claude?.sevenDay != nil
        let codexHasData = !(snapshot.codex?.windows.isEmpty ?? true)
        let kimiHasData = snapshot.kimi?.fiveHour != nil || snapshot.kimi?.sevenDay != nil
        return [
            showsProvider(.claude, hasData: claudeHasData, settings: settings),
            showsProvider(.codex, hasData: codexHasData, settings: settings),
            showsProvider(.kimi, hasData: kimiHasData, settings: settings),
            showsProvider(
                .grok,
                hasData: {
                    switch grokState {
                    case .available(let value), .stale(let value):
                        return !value.periods.isEmpty
                    case .disabled, .loading, .unauthenticated, .unsupported, .unavailable:
                        return false
                    }
                }(),
                settings: settings
            ),
        ].filter { $0 }.count
    }

    private var summaries: [QuotaProviderSummary] {
        QuotaPresentation.summaries(
            snapshot: poller.snapshot,
            settings: quotaSettings,
            freshness: poller.freshness,
            grokState: grokState
        )
    }

    private var compactLabel: some View {
        ZStack {
            Image(systemName: "gauge.with.dots.needle.33percent")
                .font(.system(size: 15, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(
                    QuotaThresholds.isAtRisk(poller.snapshot, grokState: grokState)
                        ? Palette.alertRed
                        : Palette.cyan
                )
                .frame(width: 28, height: 28)

            if QuotaThresholds.isAtRisk(poller.snapshot, grokState: grokState) {
                Circle()
                    .fill(Palette.alertRed)
                    .overlay(
                        Circle().stroke(Palette.background.opacity(0.95), lineWidth: 1)
                    )
                    .frame(width: 6, height: 6)
                    .frame(width: 28, height: 28, alignment: .topTrailing)
            }

            if poller.status == .loading {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.42)
                    .frame(width: 8, height: 8)
                    .frame(width: 28, height: 28, alignment: .bottomTrailing)
            }

            if summaries.contains(where: \.isStale) {
                Image(systemName: "clock.fill")
                    .font(.system(size: 5.5, weight: .bold))
                    .foregroundColor(Palette.warning)
                    .frame(width: 8, height: 8)
                    .frame(width: 28, height: 28, alignment: .bottomLeading)
            }
        }
        .opacity((isHovered || showPopover) ? 0.96 : 0.66)
        .contentShape(Rectangle())
    }

    private var detailedLabel: some View {
        VStack(alignment: .leading, spacing: 5) {
            if summaries.isEmpty {
                HStack(spacing: 7) {
                    Image(systemName: "gauge.with.dots.needle.33percent")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Palette.subtleText)
                    Text("Quota")
                        .font(Typography.body)
                        .foregroundColor(Palette.foreground)
                    Spacer(minLength: 8)
                    if poller.status == .loading {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text("--")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(Palette.subtleText)
                    }
                }
            } else {
                ForEach(summaries) { summary in
                    providerRow(summary)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.white.opacity(isHovered || showPopover ? 0.055 : 0.025))
        )
        .contentShape(Rectangle())
    }

    private func providerRow(_ summary: QuotaProviderSummary) -> some View {
        HStack(spacing: 7) {
            AIIcon(kind: summary.aiKind)
            Text(summary.displayName)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(Palette.foreground)
            if summary.isStale {
                Text(String(localized: "quota.status.cached"))
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundColor(Palette.warning)
            }
            Spacer(minLength: 6)
            periodValues(summary.periods)
        }
        .opacity(summary.isStale ? 0.45 : 1)
    }

    private func periodValues(_ periods: [QuotaPeriodSummary]) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(periods.enumerated()), id: \.element.id) { index, period in
                if index > 0 {
                    Text("/")
                        .foregroundColor(Palette.subtleText)
                }
                Text("\(period.label) ")
                    .foregroundColor(Palette.subtleText)
                + Text("\(period.roundedPercentage)%")
                    .foregroundColor(
                        QuotaThresholds.tintColor(forPercentage: period.percentage)
                    )
            }
        }
        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var accessibilityValue: String {
        let value = summaries
            .map {
                let stale = $0.isStale
                    ? ", \(String(localized: "quota.status.cached"))"
                    : ""
                return "\($0.displayName), \(QuotaPresentation.periodText(for: $0))\(stale)"
            }
            .joined(separator: "; ")
        return value.isEmpty ? "No quota data" : value
    }

    /// Deep-link into Settings → Quota: the pending pane covers a cold
    /// Settings scene, the notification an already-open one. The
    /// window-opening itself is done by the caller via `SettingsOpener`.
    private func openQuotaSettings() {
        SettingsDeepLink.pendingPane = .quota
        SettingsWindowController.shared.show()
        NotificationCenter.default.post(name: .nustoOpenSettingsPane, object: SettingsPane.quota)
    }

}

/// Popover shared by compact and detailed sidebar presentations.
private struct QuotaTooltipContent: View {
    let snapshot: QuotaSnapshot
    let status: QuotaLoadStatus
    let freshness: QuotaFreshness
    let quotaSettings: SettingsModel.Quota
    let grokState: GrokBillingLoadState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if pollerIsLoading {
                Text("Checking quota…")
                    .font(.system(size: 11))
                    .foregroundColor(Palette.subtleText)
            }
            if case .stale(let message) = status {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundColor(Palette.subtleText)
            }
            ForEach(summaries) { summary in
                aiBlock(summary)
            }
            if summaries.isEmpty, status == .unavailable {
                Text(String(localized: "quota.tooltip.noUsage"))
                    .font(.system(size: 11))
                    .foregroundColor(Palette.subtleText)
            }
        }
        .frame(minWidth: 320)
    }

    private var pollerIsLoading: Bool {
        status == .loading
    }

    private var summaries: [QuotaProviderSummary] {
        QuotaPresentation.summaries(
            snapshot: snapshot,
            settings: quotaSettings,
            freshness: freshness,
            grokState: grokState
        )
    }

    @ViewBuilder
    private func aiBlock(_ summary: QuotaProviderSummary) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(summary.displayName.uppercased())
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(Palette.subtleText)
                    .tracking(1.5)
                if summary.isStale {
                    Text(String(localized: "quota.status.cached"))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundColor(Palette.warning)
                }
            }
            ForEach(summary.periods) { period in
                row(period)
            }
        }
        .opacity(summary.isStale ? 0.45 : 1.0)
    }

    private func row(_ period: QuotaPeriodSummary) -> some View {
        HStack(spacing: 10) {
            Text(period.label)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(Palette.foreground)
                .frame(width: 50, alignment: .leading)
            Text(barText(percent: period.percentage))
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(
                    QuotaThresholds.tintColor(forPercentage: period.percentage)
                )
            Text("\(period.roundedPercentage)%")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(Palette.foreground)
                .frame(width: 38, alignment: .trailing)
            Text(resetText(period.resetsAt))
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(Palette.subtleText)
        }
    }

    private func barText(percent: Double, width: Int = 10) -> String {
        let clamped = max(0, min(100, percent))
        let filled = Int((clamped / 100.0 * Double(width)).rounded())
        return String(repeating: "█", count: filled)
            + String(repeating: "░", count: width - filled)
    }

    private func resetText(_ resetsAt: Date?) -> String {
        guard let resetsAt else { return "" }
        let interval = resetsAt.timeIntervalSinceNow
        if interval <= 0 { return String(localized: "quota.tooltip.stale") }
        let totalMinutes = Int(interval / 60)
        let days = totalMinutes / (60 * 24)
        let hours = (totalMinutes % (60 * 24)) / 60
        let minutes = totalMinutes % 60
        if days > 0 { return String(format: String(localized: "quota.tooltip.resetIn.days"), days, hours) }
        if hours > 0 { return String(format: String(localized: "quota.tooltip.resetIn.hours"), hours, minutes) }
        return String(format: String(localized: "quota.tooltip.resetIn.minutes"), minutes)
    }
}
