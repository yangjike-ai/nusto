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
            let fh = cx.windows.first(where: { $0.key.contains("5h") })?.roundedUsedPercentage
            let sd = cx.windows.first(where: { $0.key.contains("week") || $0.key.contains("7d") })?.roundedUsedPercentage
            if let fh, let sd {
                parts.append("Cx \(fh)% / \(sd)%")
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
            let fh = cx.windows.first(where: { $0.key.contains("5h") })?.roundedUsedPercentage ?? 0
            let sd = cx.windows.first(where: { $0.key.contains("week") })?.roundedUsedPercentage ?? 0
            parts.append("Cx \(fh)% / \(sd)%")
        }
        return parts.joined(separator: " · ")
    }
}
