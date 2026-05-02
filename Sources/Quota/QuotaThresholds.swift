// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

enum QuotaThresholds {
    static let redPercentage: Double = 90
    static let greenTint = Palette.success
    static let redTint = Palette.alertRed

    static func isAtRisk(_ snap: QuotaSnapshot) -> Bool {
        let claudeAtRisk = (snap.claude?.fiveHour?.usedPercentage ?? 0) >= redPercentage
                       || (snap.claude?.sevenDay?.usedPercentage ?? 0) >= redPercentage
        let codexAtRisk = (snap.codex?.windows ?? []).contains { $0.usedPercentage >= redPercentage }
        return claudeAtRisk || codexAtRisk
    }

    static func tintColor(_ snap: QuotaSnapshot) -> Color {
        isAtRisk(snap) ? redTint : greenTint
    }
}
