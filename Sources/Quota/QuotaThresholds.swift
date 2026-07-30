// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

enum QuotaThresholds {
    static let redPercentage: Double = 90
    static let greenTint = Palette.success
    static let redTint = Palette.alertRed

    static func isAtRisk(
        _ snap: QuotaSnapshot,
        grokState: GrokBillingLoadState = .disabled
    ) -> Bool {
        let claudeAtRisk = (snap.claude?.fiveHour?.usedPercentage ?? 0) >= redPercentage
                       || (snap.claude?.sevenDay?.usedPercentage ?? 0) >= redPercentage
        let codexAtRisk = (snap.codex?.windows ?? []).contains { $0.usedPercentage >= redPercentage }
        let kimiAtRisk = (snap.kimi?.fiveHour?.usedPercentage ?? 0) >= redPercentage
                     || (snap.kimi?.sevenDay?.usedPercentage ?? 0) >= redPercentage
        let grokAtRisk: Bool
        switch grokState {
        case .available(let snapshot), .stale(let snapshot):
            grokAtRisk = snapshot.periods.contains {
                $0.usedPercentage >= redPercentage
            }
        case .disabled, .loading, .unauthenticated, .unsupported, .unavailable:
            grokAtRisk = false
        }
        return claudeAtRisk || codexAtRisk || kimiAtRisk || grokAtRisk
    }

    static func tintColor(_ snap: QuotaSnapshot) -> Color {
        isAtRisk(snap) ? redTint : greenTint
    }

    static func tintColor(forPercentage percentage: Double?) -> Color {
        guard let percentage else { return Palette.subtleText }
        switch percentage {
        case ..<30:
            return Palette.cyan
        case ..<65:
            return Palette.success
        case ..<85:
            return Color(red: 255/255, green: 209/255, blue: 102/255)
        case ..<95:
            return Color(red: 255/255, green: 161/255, blue: 74/255)
        default:
            return Color(red: 255/255, green: 81/255, blue: 81/255)
        }
    }
}
