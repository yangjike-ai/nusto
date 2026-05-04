// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

struct QuotaBarView: View {
    @ObservedObject var poller: QuotaPoller
    @State private var isHovered = false

    var body: some View {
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
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .frame(height: 24, alignment: .trailing)
        .fixedSize(horizontal: true, vertical: false)
        .opacity(isHovered ? 0.96 : 0.46)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture {
            NSApp.sendAction(NSSelectorFromString("showSettingsWindow:"), to: nil, from: nil)
        }
        .help(detailedTooltip)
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

    private var detailedTooltip: String {
        var lines: [String] = []
        if let c = poller.snapshot.claude {
            if let fh = c.fiveHour { lines.append("Claude 5h: \(fh.roundedUsedPercentage)%") }
            if let sd = c.sevenDay { lines.append("Claude 7d: \(sd.roundedUsedPercentage)%") }
        }
        if let cx = poller.snapshot.codex {
            for w in cx.windows {
                lines.append("Codex \(w.label): \(w.roundedUsedPercentage)%")
            }
        }
        return lines.isEmpty ? "Click to open Settings" : lines.joined(separator: "\n")
    }
}

private struct UsagePair: Equatable {
    var primary: Double?
    var secondary: Double?
}
