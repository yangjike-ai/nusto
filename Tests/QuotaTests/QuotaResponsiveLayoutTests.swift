// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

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
        XCTAssertTrue(s.contains(fiveHourLabel))
        XCTAssertTrue(s.contains(weeklyLabel))
    }
    func testFormat_compactKeepsRealWindowLabels() {
        let snap = sampleSnapshot()
        let s = QuotaResponsiveLayout.format(snap, tier: .compact)
        XCTAssertTrue(s.contains(fiveHourLabel))
        XCTAssertTrue(s.contains(weeklyLabel))
        XCTAssertTrue(s.contains("Claude"))
    }
    func testFormat_dots_returnsEmpty() {
        XCTAssertEqual(QuotaResponsiveLayout.format(sampleSnapshot(), tier: .dots), "")
    }

    func testCodexPeriods_bothWindowsShowsEachOnce() {
        let summary = QuotaPresentation.summary(
            for: .codex,
            snapshot: codexSnapshot([
                codexWindow(minutes: 300, percentage: 12),
                codexWindow(minutes: 10080, percentage: 49),
            ])
        )

        XCTAssertEqual(summary?.periods.map(\.label), [fiveHourLabel, weeklyLabel])
        XCTAssertEqual(
            summary.map(QuotaPresentation.periodText),
            "\(fiveHourLabel) 12% / \(weeklyLabel) 49%"
        )
    }

    func testCodexPeriods_hourOnlyShowsOnceWithoutWeeklyFallback() {
        let snapshot = codexSnapshot([
            codexWindow(minutes: 300, percentage: 12),
        ])
        let summary = QuotaPresentation.summary(
            for: .codex,
            snapshot: snapshot
        )

        XCTAssertEqual(summary?.periods.map(\.label), [fiveHourLabel])
        XCTAssertEqual(
            summary.map(QuotaPresentation.periodText),
            "\(fiveHourLabel) 12%"
        )
        XCTAssertEqual(
            QuotaResponsiveLayout.format(snapshot, tier: .compact),
            "Cx \(fiveHourLabel) 12%"
        )
    }

    func testCodexPeriods_weeklyOnlyShowsOnceWithoutShortWindowFallback() {
        let snapshot = codexSnapshot([
            codexWindow(minutes: 10080, percentage: 49),
        ])
        let summary = QuotaPresentation.summary(
            for: .codex,
            snapshot: snapshot
        )
        let responsive = QuotaResponsiveLayout.format(snapshot, tier: .compact)

        XCTAssertEqual(summary?.periods.map(\.label), [weeklyLabel])
        XCTAssertEqual(
            summary.map(QuotaPresentation.periodText),
            "\(weeklyLabel) 49%"
        )
        XCTAssertEqual(responsive, "Cx \(weeklyLabel) 49%")
        XCTAssertEqual(responsive.components(separatedBy: "49%").count - 1, 1)
        XCTAssertFalse(responsive.contains("0%"))
    }

    func testCodexPeriods_noneOmitsProvider() {
        let snapshot = codexSnapshot([])

        XCTAssertNil(
            QuotaPresentation.summary(for: .codex, snapshot: snapshot)
        )
        XCTAssertEqual(
            QuotaResponsiveLayout.format(snapshot, tier: .compact),
            ""
        )
    }

    func testClaudeAndKimiSingleWindowsKeepTheirRealPeriods() {
        let snapshot = QuotaSnapshot(
            claude: ClaudeUsageSnapshot(
                fiveHour: ClaudeUsageWindow(usedPercentage: 7),
                sevenDay: nil
            ),
            codex: nil,
            kimi: KimiUsageSnapshot(
                fiveHour: nil,
                sevenDay: KimiUsageWindow(usedPercentage: 61)
            ),
            capturedAt: Date()
        )

        XCTAssertEqual(
            QuotaPresentation.summary(
                for: .claude,
                snapshot: snapshot
            ).map(QuotaPresentation.periodText),
            "\(fiveHourLabel) 7%"
        )
        XCTAssertEqual(
            QuotaPresentation.summary(
                for: .kimi,
                snapshot: snapshot
            ).map(QuotaPresentation.periodText),
            "\(weeklyLabel) 61%"
        )
    }

    func testKimiSummaryUsesLoaderFreshnessContract() {
        let snapshot = QuotaSnapshot(
            claude: nil,
            codex: nil,
            kimi: KimiUsageSnapshot(
                fiveHour: KimiUsageWindow(usedPercentage: 23),
                sevenDay: nil
            ),
            capturedAt: Date()
        )

        XCTAssertEqual(
            QuotaPresentation.summary(
                for: .kimi,
                snapshot: snapshot,
                freshness: QuotaFreshness(
                    codexIsStale: false,
                    kimiIsStale: true
                )
            )?.isStale,
            true
        )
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

    private var fiveHourLabel: String {
        String(localized: "quota.period.fiveHour")
    }

    private var weeklyLabel: String {
        String(localized: "quota.tooltip.weekly")
    }

    private func codexSnapshot(
        _ windows: [CodexUsageWindow]
    ) -> QuotaSnapshot {
        QuotaSnapshot(
            claude: nil,
            codex: CodexUsageSnapshot(
                sourceFilePath: "x",
                capturedAt: nil,
                windows: windows
            ),
            kimi: nil,
            capturedAt: Date()
        )
    }

    private func codexWindow(
        minutes: Int,
        percentage: Double
    ) -> CodexUsageWindow {
        CodexUsageWindow(
            key: "\(minutes)",
            label: "\(minutes)",
            usedPercentage: percentage,
            leftPercentage: 100 - percentage,
            windowMinutes: minutes,
            resetsAt: nil
        )
    }
}
