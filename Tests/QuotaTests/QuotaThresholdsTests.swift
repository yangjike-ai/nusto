import XCTest
@testable import nusto

final class QuotaThresholdsTests: XCTestCase {
    func testIsAtRisk_falseBelow90() {
        let snap = QuotaSnapshot(
            claude: ClaudeUsageSnapshot(
                fiveHour: ClaudeUsageWindow(usedPercentage: 89),
                sevenDay: ClaudeUsageWindow(usedPercentage: 50)
            ),
            codex: nil, capturedAt: Date()
        )
        XCTAssertFalse(QuotaThresholds.isAtRisk(snap))
    }

    func testIsAtRisk_trueAt90() {
        let snap = QuotaSnapshot(
            claude: ClaudeUsageSnapshot(
                fiveHour: ClaudeUsageWindow(usedPercentage: 90),
                sevenDay: ClaudeUsageWindow(usedPercentage: 5)
            ),
            codex: nil, capturedAt: Date()
        )
        XCTAssertTrue(QuotaThresholds.isAtRisk(snap))
    }

    func testIsAtRisk_trueIfCodexAt90() {
        let snap = QuotaSnapshot(
            claude: nil,
            codex: CodexUsageSnapshot(
                sourceFilePath: "x", capturedAt: nil,
                windows: [
                    CodexUsageWindow(key: "weekly", label: "7d",
                                      usedPercentage: 92, leftPercentage: 8,
                                      windowMinutes: 10080, resetsAt: nil)
                ]),
            capturedAt: Date()
        )
        XCTAssertTrue(QuotaThresholds.isAtRisk(snap))
    }

    func testColor_greenWhenSafe() {
        let snap = QuotaSnapshot(claude: nil, codex: nil, capturedAt: Date())
        XCTAssertEqual(QuotaThresholds.tintColor(snap), QuotaThresholds.greenTint)
    }
}
