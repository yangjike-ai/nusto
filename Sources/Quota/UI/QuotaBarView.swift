// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

struct QuotaBarView: View {
    @ObservedObject var poller: QuotaPoller

    // Titlebar accessory has fixed 380×28 frame (set in MainWindowController).
    // Locking the tier to .compact avoids a SwiftUI/AppKit constraint cycle that
    // appeared when GeometryReader+PreferenceKey fed availableWidth back into a
    // tier that changed the intrinsic content size mid-display-cycle.
    private static let tier: QuotaResponsiveLayout.Tier = .compact

    var body: some View {
        HStack(spacing: 8) {
            quotaText
            gearButton
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 2)
        .frame(width: 360, height: 24, alignment: .trailing)
    }

    // The percentage label. Tap also opens Settings — the gear icon next to it
    // is the explicit affordance, but the text region itself stays clickable
    // so quick taps still work the way users learned.
    @ViewBuilder
    private var quotaText: some View {
        Group {
            switch Self.tier {
            case .full, .compact:
                Text(QuotaResponsiveLayout.format(poller.snapshot, tier: Self.tier))
                    .font(Typography.body)
                    .tracking(LetterSpacing.body)
                    .foregroundColor(QuotaThresholds.tintColor(poller.snapshot))
                    .lineLimit(1)
                    .truncationMode(.tail)
            case .dots:
                dotsView
            }
        }
        .help(detailedTooltip)
        .contentShape(Rectangle())
        .onTapGesture {
            NSApp.sendAction(NSSelectorFromString("showSettingsWindow:"), to: nil, from: nil)
        }
    }

    private var gearButton: some View {
        GearButton {
            NSApp.sendAction(NSSelectorFromString("showSettingsWindow:"), to: nil, from: nil)
        }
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

/// Subtle hover-bg gear button. Tap = open Settings.
private struct GearButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Image(systemName: "gearshape")
            .font(.system(size: 12, weight: .regular))
            .foregroundColor(isHovered ? Palette.foreground : Palette.subtleText)
            .frame(width: 22, height: 22)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(isHovered ? Color.white.opacity(0.06) : Color.clear)
            )
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .onTapGesture { action() }
            .help("Open Settings")
    }
}
