// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
// Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import XCTest
@testable import Nusto

final class AppModelAttentionTests: XCTestCase {
    func testDecision_appActiveAndPaneFocused_doesNothing() {
        let d = AttentionDecision.compute(
            isAppActive: true,
            paneIsFocused: true)
        XCTAssertFalse(d.setRedDot)
        XCTAssertFalse(d.postNotification)
    }

    func testDecision_appActiveAndPaneUnfocused_redDotOnly() {
        let d = AttentionDecision.compute(
            isAppActive: true,
            paneIsFocused: false)
        XCTAssertTrue(d.setRedDot)
        XCTAssertFalse(d.postNotification)
    }

    func testDecision_appBackgrounded_redDotAndNotification() {
        let d = AttentionDecision.compute(
            isAppActive: false,
            paneIsFocused: false)
        XCTAssertTrue(d.setRedDot)
        XCTAssertTrue(d.postNotification)
    }

    /// App backgrounded but the pane that just went idle was the
    /// last-focused pane. We still want signals — the user isn't here.
    func testDecision_appBackgroundedEvenIfWasFocused_redDotAndNotification() {
        let d = AttentionDecision.compute(
            isAppActive: false,
            paneIsFocused: true)
        XCTAssertTrue(d.setRedDot)
        XCTAssertTrue(d.postNotification)
    }
}
