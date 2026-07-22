// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

enum QuotaResponsiveLayout {
    enum Tier { case full, compact, dots }

    static func tier(forWidth width: CGFloat) -> Tier {
        switch width {
        case ..<300: return .dots
        case 300..<600: return .compact
        default: return .full
        }
    }

    static func format(_ snap: QuotaSnapshot, tier: Tier) -> String {
        switch tier {
        case .full: return formatFull(snap)
        case .compact: return formatCompact(snap)
        case .dots: return ""
        }
    }

    private static func formatFull(_ snap: QuotaSnapshot) -> String {
        var parts: [String] = []
        if let c = snap.claude {
            let fh = c.fiveHour?.roundedUsedPercentage
            let sd = c.sevenDay?.roundedUsedPercentage
            if let fh, let sd {
                parts.append("Claude  5h \(fh)% | 7d \(sd)%")
            }
        }
        if let cx = snap.codex, !cx.windows.isEmpty {
            let fh = codexWindow(cx, minutes: 300)?.roundedUsedPercentage
            let sd = codexWindow(cx, minutes: 10080)?.roundedUsedPercentage
            if let fh, let sd {
                parts.append("Cx \(fh)% / \(sd)%")
            }
        }
        if let k = snap.kimi {
            let fh = k.fiveHour?.roundedUsedPercentage
            let sd = k.sevenDay?.roundedUsedPercentage
            if let fh, let sd {
                parts.append("Kimi 5h \(fh)% | 7d \(sd)%")
            }
        }
        return parts.joined(separator: " · ")
    }

    private static func formatCompact(_ snap: QuotaSnapshot) -> String {
        var parts: [String] = []
        if let c = snap.claude,
           let fh = c.fiveHour?.roundedUsedPercentage,
           let sd = c.sevenDay?.roundedUsedPercentage {
            parts.append("Claude  \(fh)% / \(sd)%")
        }
        if let cx = snap.codex, !cx.windows.isEmpty {
            let fh = codexWindow(cx, minutes: 300)?.roundedUsedPercentage ?? 0
            let sd = codexWindow(cx, minutes: 10080)?.roundedUsedPercentage ?? 0
            parts.append("Cx \(fh)% / \(sd)%")
        }
        if let k = snap.kimi {
            let fh = k.fiveHour?.roundedUsedPercentage ?? 0
            let sd = k.sevenDay?.roundedUsedPercentage ?? 0
            parts.append("Km \(fh)% / \(sd)%")
        }
        return parts.joined(separator: " · ")
    }

    /// Match Codex windows by `windowMinutes` (300 = 5h, 10080 = 7d), so
    /// rollout files keyed `primary`/`secondary` are read the same way as
    /// the legacy `5h`/`weekly`-keyed schema.
    private static func codexWindow(_ snap: CodexUsageSnapshot, minutes: Int) -> CodexUsageWindow? {
        snap.windows.first(where: { $0.windowMinutes == minutes })
    }
}
