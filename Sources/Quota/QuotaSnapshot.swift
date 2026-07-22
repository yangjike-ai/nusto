// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

struct QuotaSnapshot: Equatable, Sendable {
    var claude: ClaudeUsageSnapshot?
    var codex: CodexUsageSnapshot?
    var kimi: KimiUsageSnapshot?
    var capturedAt: Date

    static let empty = QuotaSnapshot(claude: nil, codex: nil, kimi: nil, capturedAt: Date.distantPast)

    var hasAnyClaudeData: Bool { claude != nil }
    var hasAnyCodexData: Bool { codex != nil }
    var hasAnyKimiData: Bool { kimi != nil }

    /// Source paths and capture mtimes are diagnostic metadata, not quota values.
    func hasSameQuotaValues(as other: QuotaSnapshot) -> Bool {
        claude?.fiveHour == other.claude?.fiveHour
            && claude?.sevenDay == other.claude?.sevenDay
            && codex?.windows == other.codex?.windows
            && kimi?.fiveHour == other.kimi?.fiveHour
            && kimi?.sevenDay == other.kimi?.sevenDay
    }
}
