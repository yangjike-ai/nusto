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

import AppKit
import XCTest
@testable import Nusto

final class PseudoFullscreenControllerTests: XCTestCase {
    func testEnterStoresOriginalAndReturnsVisibleFrame() {
        var state = PseudoFullscreenState()
        let original = NSRect(x: 120, y: 140, width: 900, height: 620)
        let visible = NSRect(x: 0, y: 25, width: 1440, height: 875)

        let next = state.nextFrame(current: original, visibleFrame: visible, fallbackFrame: original)

        XCTAssertEqual(next, visible)
        XCTAssertTrue(state.isExpanded)
    }

    func testSecondToggleRestoresOriginalFrame() {
        var state = PseudoFullscreenState()
        let original = NSRect(x: 120, y: 140, width: 900, height: 620)
        let visible = NSRect(x: 0, y: 25, width: 1440, height: 875)

        _ = state.nextFrame(current: original, visibleFrame: visible, fallbackFrame: original)
        let restored = state.nextFrame(current: visible, visibleFrame: visible, fallbackFrame: original)

        XCTAssertEqual(restored, original)
        XCTAssertFalse(state.isExpanded)
    }

    func testRestoreFallsBackWhenSavedFrameIsEmpty() {
        var state = PseudoFullscreenState(savedFrame: .zero)
        let current = NSRect(x: 0, y: 25, width: 1440, height: 875)
        let fallback = NSRect(x: 220, y: 180, width: 1000, height: 700)

        let restored = state.nextFrame(current: current, visibleFrame: current, fallbackFrame: fallback)

        XCTAssertEqual(restored, fallback)
        XCTAssertFalse(state.isExpanded)
    }

    func testTitlebarHitTestAcceptsPointAboveContentLayoutRect() {
        let hitTest = PseudoFullscreenTitlebarHitTest(
            contentBounds: NSRect(x: 0, y: 0, width: 1000, height: 700),
            contentLayoutRect: NSRect(x: 0, y: 0, width: 1000, height: 664),
            excludedFrames: []
        )

        XCTAssertTrue(hitTest.containsTitlebarPoint(NSPoint(x: 420, y: 684)))
    }

    func testTitlebarHitTestRejectsPointInsideContentLayoutRect() {
        let hitTest = PseudoFullscreenTitlebarHitTest(
            contentBounds: NSRect(x: 0, y: 0, width: 1000, height: 700),
            contentLayoutRect: NSRect(x: 0, y: 0, width: 1000, height: 664),
            excludedFrames: []
        )

        XCTAssertFalse(hitTest.containsTitlebarPoint(NSPoint(x: 420, y: 640)))
    }

    func testTitlebarHitTestRejectsPointInsideInteractiveFrame() {
        let hitTest = PseudoFullscreenTitlebarHitTest(
            contentBounds: NSRect(x: 0, y: 0, width: 1000, height: 700),
            contentLayoutRect: NSRect(x: 0, y: 0, width: 1000, height: 664),
            excludedFrames: [
                NSRect(x: 72, y: 668, width: 700, height: 32),
                NSRect(x: 8, y: 668, width: 48, height: 32),
            ]
        )

        XCTAssertFalse(hitTest.containsTitlebarPoint(NSPoint(x: 420, y: 684)))
        XCTAssertFalse(hitTest.containsTitlebarPoint(NSPoint(x: 30, y: 684)))
        XCTAssertTrue(hitTest.containsTitlebarPoint(NSPoint(x: 900, y: 684)))
    }
}
