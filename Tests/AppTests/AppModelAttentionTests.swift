// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

final class AppModelAttentionTests: XCTestCase {
    func testDecision_appActiveAndPaneVisible_doesNothing() {
        let d = AttentionDecision.compute(
            isAppActive: true,
            paneIsVisible: true)
        XCTAssertFalse(d.setRedDot)
        XCTAssertFalse(d.postNotification)
    }

    func testDecision_appActiveAndPaneNotVisible_redDotOnly() {
        let d = AttentionDecision.compute(
            isAppActive: true,
            paneIsVisible: false)
        XCTAssertTrue(d.setRedDot)
        XCTAssertFalse(d.postNotification)
    }

    func testDecision_appBackgrounded_redDotAndNotification() {
        let d = AttentionDecision.compute(
            isAppActive: false,
            paneIsVisible: false)
        XCTAssertTrue(d.setRedDot)
        XCTAssertTrue(d.postNotification)
    }

    func testDecision_appBackgroundedEvenIfWasVisible_redDotAndNotification() {
        let d = AttentionDecision.compute(
            isAppActive: false,
            paneIsVisible: true)
        XCTAssertTrue(d.setRedDot)
        XCTAssertTrue(d.postNotification)
    }
}
