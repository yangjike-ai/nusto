// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

struct QuotaBarView: View {
    @ObservedObject var poller: QuotaPoller
    let quotaSettings: SettingsModel.Quota
    let grokState: GrokBillingLoadState
    let isCompact: Bool
    let isPresented: Bool
    let action: () -> Void
    @State private var isHovered = false

    init(
        poller: QuotaPoller,
        quotaSettings: SettingsModel.Quota,
        grokState: GrokBillingLoadState = .disabled,
        isCompact: Bool,
        isPresented: Bool,
        action: @escaping () -> Void
    ) {
        self.poller = poller
        self.quotaSettings = quotaSettings
        self.grokState = grokState
        self.isCompact = isCompact
        self.isPresented = isPresented
        self.action = action
    }

    var body: some View {
        Button(action: action) {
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
        .opacity((isHovered || isPresented) ? 0.96 : 0.66)
        .contentShape(Rectangle())
    }

    private var detailedLabel: some View {
        HStack(spacing: 7) {
            compactLabel
            Text(String(localized: "settings.quota.title"))
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(Palette.foreground)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 36)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.white.opacity(isHovered || isPresented ? 0.055 : 0.025))
        )
        .contentShape(Rectangle())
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
}

/// Popover shared by compact and detailed sidebar presentations.
struct QuotaTooltipContent: View {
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
        .frame(maxWidth: .infinity, alignment: .leading)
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
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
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
