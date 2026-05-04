import XCTest
import SwiftUI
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

    func testColorForPercentage_usesContextBands() {
        XCTAssertEqual(QuotaThresholds.tintColor(forPercentage: 10), Palette.cyan)
        XCTAssertEqual(QuotaThresholds.tintColor(forPercentage: 40), Palette.success)
        XCTAssertEqual(QuotaThresholds.tintColor(forPercentage: 70), Color(red: 255/255, green: 209/255, blue: 102/255))
        XCTAssertEqual(QuotaThresholds.tintColor(forPercentage: 88), Color(red: 255/255, green: 161/255, blue: 74/255))
        XCTAssertEqual(QuotaThresholds.tintColor(forPercentage: 96), Color(red: 255/255, green: 81/255, blue: 81/255))
    }

    func testColorForMissingPercentage_isMuted() {
        XCTAssertEqual(QuotaThresholds.tintColor(forPercentage: nil), Palette.subtleText)
    }
}
