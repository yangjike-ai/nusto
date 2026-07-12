// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

struct QuotaBarView: View {
    @ObservedObject var poller: QuotaPoller
    @State private var isHovered = false
    @State private var showPopover = false
    @State private var hoverTask: Task<Void, Never>?

    var body: some View {
        Group {
            if #available(macOS 14.0, *) {
                SettingsLink {
                    barContent
                }
                .buttonStyle(.plain)
            } else {
                barContent
                    .onTapGesture {
                        NSApp.sendAction(NSSelectorFromString("showSettingsWindow:"), to: nil, from: nil)
                    }
            }
        }
        .onHover { hovering in
            isHovered = hovering
            hoverTask?.cancel()
            // Slight open delay debounces accidental hovers (e.g. cursor
            // skimming the titlebar). Slight close delay gives the user
            // a moment to read before dismiss.
            hoverTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(hovering ? 220 : 120))
                if Task.isCancelled { return }
                showPopover = hovering
            }
        }
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            QuotaTooltipContent(
                snapshot: poller.snapshot,
                status: poller.status,
                freshness: poller.freshness
            )
                .padding(14)
        }
    }

    private var barContent: some View {
        HStack(spacing: 7) {
            if let claudePair {
                usageGroup(kind: .claudeCode, pair: claudePair)
            }
            if claudePair != nil, codexPair != nil {
                divider
            }
            if let codexPair {
                usageGroup(kind: .codex, pair: codexPair)
            }
            if claudePair == nil, codexPair == nil, poller.status.isUnknown {
                Text("Quota --")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(Palette.subtleText)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .frame(height: 24, alignment: .trailing)
        .fixedSize(horizontal: true, vertical: false)
        .opacity(isHovered ? 0.96 : 0.46)
        .contentShape(Rectangle())
    }

    private func usageGroup(kind: AIKind, pair: UsagePair) -> some View {
        HStack(spacing: 5) {
            AIIcon(kind: kind)
            percentagePair(pair)
        }
    }

    private func percentagePair(_ pair: UsagePair) -> some View {
        HStack(spacing: 3) {
            percentageText(pair.primary)
            Text("/")
                .foregroundColor(Palette.subtleText)
            percentageText(pair.secondary)
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .lineLimit(1)
    }

    private func percentageText(_ percentage: Double?) -> some View {
        Text(formattedPercentage(percentage))
            .foregroundColor(QuotaThresholds.tintColor(forPercentage: percentage))
    }

    private var divider: some View {
        Rectangle()
            .fill(Palette.subtleText.opacity(0.45))
            .frame(width: 1, height: 12)
    }

    private var claudePair: UsagePair? {
        guard let claude = poller.snapshot.claude,
              claude.fiveHour != nil || claude.sevenDay != nil else { return nil }
        return UsagePair(
            primary: claude.fiveHour?.usedPercentage,
            secondary: claude.sevenDay?.usedPercentage
        )
    }

    private var codexPair: UsagePair? {
        guard let codex = poller.snapshot.codex, !codex.windows.isEmpty else { return nil }
        return UsagePair(
            primary: codexWindow(codex, minutes: 300)?.usedPercentage ?? codex.windows.first?.usedPercentage,
            secondary: codexWindow(codex, minutes: 10080)?.usedPercentage ?? codex.windows.dropFirst().first?.usedPercentage
        )
    }

    private func codexWindow(_ snap: CodexUsageSnapshot, minutes: Int) -> CodexUsageWindow? {
        snap.windows.first(where: { $0.windowMinutes == minutes })
    }

    private func formattedPercentage(_ percentage: Double?) -> String {
        guard let percentage else { return "--%" }
        return "\(Int(percentage.rounded()))%"
    }

}

private struct UsagePair: Equatable {
    var primary: Double?
    var secondary: Double?
}

/// Hover popover that explains the compact "39% / 45% | 1% / 13%" header
/// in the titlebar — users couldn't tell at a glance which number meant
/// what or when the quotas reset. Two rows per AI: the 5-hour Usage
/// window and the 7-day Weekly window, each with a monospaced bar +
/// percentage + a relative reset time.
private struct QuotaTooltipContent: View {
    let snapshot: QuotaSnapshot
    let status: QuotaLoadStatus
    let freshness: QuotaFreshness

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
            if let claude = snapshot.claude, !claude.isEmpty {
                aiBlock(
                    title: "Claude",
                    usage: claude.fiveHour.map {
                        Row(percent: $0.usedPercentage, resetsAt: $0.resetsAt)
                    },
                    weekly: claude.sevenDay.map {
                        Row(percent: $0.usedPercentage, resetsAt: $0.resetsAt)
                    }
                )
            }
            if let codex = snapshot.codex, !codex.windows.isEmpty {
                aiBlock(
                    title: "Codex",
                    usage: codex.windows.first(where: { $0.windowMinutes == 300 }).map {
                        Row(percent: $0.usedPercentage, resetsAt: $0.resetsAt)
                    },
                    weekly: codex.windows.first(where: { $0.windowMinutes == 10080 }).map {
                        Row(percent: $0.usedPercentage, resetsAt: $0.resetsAt)
                    },
                    isStale: freshness.codexIsStale
                )
            }
            if (snapshot.claude?.isEmpty ?? true),
               (snapshot.codex?.windows.isEmpty ?? true),
               status == .unavailable {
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

    private struct Row {
        let percent: Double
        let resetsAt: Date?
    }

    @ViewBuilder
    private func aiBlock(title: String, usage: Row?, weekly: Row?, isStale: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(Palette.subtleText)
                .tracking(1.5)
            if let usage {
                row(label: String(localized: "quota.tooltip.usage"), row: usage)
            }
            if let weekly {
                row(label: String(localized: "quota.tooltip.weekly"), row: weekly)
            }
        }
        .opacity(isStale ? 0.45 : 1.0)
    }

    private func row(label: String, row: Row) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(Palette.foreground)
                .frame(width: 50, alignment: .leading)
            Text(barText(percent: row.percent))
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(QuotaThresholds.tintColor(forPercentage: row.percent))
            Text("\(Int(row.percent.rounded()))%")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(Palette.foreground)
                .frame(width: 38, alignment: .trailing)
            Text(resetText(row.resetsAt))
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
