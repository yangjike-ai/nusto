// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import nusto

final class QuotaResponsiveLayoutTests: XCTestCase {
    func testLayout_full_whenWideEnough() {
        XCTAssertEqual(QuotaResponsiveLayout.tier(forWidth: 700), .full)
    }
    func testLayout_compact_atMid() {
        XCTAssertEqual(QuotaResponsiveLayout.tier(forWidth: 400), .compact)
    }
    func testLayout_dots_whenNarrow() {
        XCTAssertEqual(QuotaResponsiveLayout.tier(forWidth: 200), .dots)
    }
    func testFormat_full_includesLabels() {
        let snap = sampleSnapshot()
        let s = QuotaResponsiveLayout.format(snap, tier: .full)
        XCTAssertTrue(s.contains("Claude"))
        XCTAssertTrue(s.contains("5h"))
        XCTAssertTrue(s.contains("7d"))
    }
    func testFormat_compact_dropsWindowLabels() {
        let snap = sampleSnapshot()
        let s = QuotaResponsiveLayout.format(snap, tier: .compact)
        XCTAssertFalse(s.contains("5h"))
        XCTAssertFalse(s.contains("7d"))
        XCTAssertTrue(s.contains("Claude"))
    }
    func testFormat_dots_returnsEmpty() {
        XCTAssertEqual(QuotaResponsiveLayout.format(sampleSnapshot(), tier: .dots), "")
    }

    private func sampleSnapshot() -> QuotaSnapshot {
        QuotaSnapshot(
            claude: ClaudeUsageSnapshot(
                fiveHour: ClaudeUsageWindow(usedPercentage: 8),
                sevenDay: ClaudeUsageWindow(usedPercentage: 0)
            ),
            codex: CodexUsageSnapshot(
                sourceFilePath: "x", capturedAt: nil,
                windows: [
                    CodexUsageWindow(key: "5h", label: "5h", usedPercentage: 0, leftPercentage: 100, windowMinutes: 300, resetsAt: nil),
                    CodexUsageWindow(key: "weekly", label: "7d", usedPercentage: 5, leftPercentage: 95, windowMinutes: 10080, resetsAt: nil)
                ]
            ),
            capturedAt: Date()
        )
    }
}
