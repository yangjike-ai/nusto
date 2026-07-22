// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
@testable import Nusto

final class SidebarInactiveTabRowTests: XCTestCase {

    func testTapAction_firstTap_activates() {
        XCTAssertEqual(
            SidebarInactiveTabRow.tapAction(lastTapAt: nil, now: Date()),
            .activate
        )
    }

    func testTapAction_secondTapWithinWindow_renames() {
        let now = Date()
        XCTAssertEqual(
            SidebarInactiveTabRow.tapAction(lastTapAt: now.addingTimeInterval(-0.2), now: now),
            .rename
        )
    }

    func testTapAction_secondTapAfterWindow_activates() {
        let now = Date()
        XCTAssertEqual(
            SidebarInactiveTabRow.tapAction(lastTapAt: now.addingTimeInterval(-1.0), now: now),
            .activate
        )
    }

    func testTapAction_exactlyAtWindowBoundary_activates() {
        let now = Date()
        XCTAssertEqual(
            SidebarInactiveTabRow.tapAction(lastTapAt: now.addingTimeInterval(-0.45), now: now),
            .activate
        )
    }
}
