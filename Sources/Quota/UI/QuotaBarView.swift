// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

struct QuotaBarView: View {
    @ObservedObject var poller: QuotaPoller
    @State private var availableWidth: CGFloat = 800
    @State private var showingPopover = false

    var body: some View {
        let tier = QuotaResponsiveLayout.tier(forWidth: availableWidth)
        Group {
            switch tier {
            case .full, .compact:
                Text(QuotaResponsiveLayout.format(poller.snapshot, tier: tier))
                    .font(Typography.body)
                    .tracking(LetterSpacing.body)
                    .foregroundColor(QuotaThresholds.tintColor(poller.snapshot))
            case .dots:
                dotsView
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: WidthKey.self, value: geo.size.width)
            }
        )
        .onPreferenceChange(WidthKey.self) { availableWidth = $0 }
        .onTapGesture {
            NSApp.sendAction(Selector("showSettingsWindow:"), to: nil, from: nil)
        }
        .help(detailedTooltip)
        .onHover { hovering in showingPopover = hovering }
        .popover(isPresented: $showingPopover, arrowEdge: .top) { QuotaPopover(snapshot: poller.snapshot) }
    }

    private var dotsView: some View {
        HStack(spacing: 3) {
            ForEach(dotColors.indices, id: \.self) { idx in
                Circle().fill(dotColors[idx]).frame(width: 6, height: 6)
            }
        }
    }

    private var dotColors: [Color] {
        var arr: [Color] = []
        if let c = poller.snapshot.claude {
            arr.append((c.fiveHour?.usedPercentage ?? 0) >= QuotaThresholds.redPercentage ? Palette.alertRed : Palette.success)
            arr.append((c.sevenDay?.usedPercentage ?? 0) >= QuotaThresholds.redPercentage ? Palette.alertRed : Palette.success)
        }
        if let cx = poller.snapshot.codex {
            for w in cx.windows.prefix(2) {
                arr.append(w.usedPercentage >= QuotaThresholds.redPercentage ? Palette.alertRed : Palette.success)
            }
        }
        return arr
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

private struct WidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
