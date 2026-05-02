// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

struct QuotaSnapshot: Equatable {
    var claude: ClaudeUsageSnapshot?
    var codex: CodexUsageSnapshot?
    var capturedAt: Date

    static let empty = QuotaSnapshot(claude: nil, codex: nil, capturedAt: Date.distantPast)

    var hasAnyClaudeData: Bool { claude != nil }
    var hasAnyCodexData: Bool { codex != nil }
}
