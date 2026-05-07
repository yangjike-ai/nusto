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
import Combine
@testable import Nusto

@MainActor
final class SidebarControllerTests: XCTestCase {
    override func setUp() async throws {
        UserDefaults.standard.removeObject(forKey: SidebarController.pinPersistKey)
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: SidebarController.pinPersistKey)
    }

    func testInitialState_collapsedAndUnpinned() {
        let ctrl = SidebarController()
        XCTAssertEqual(ctrl.state, .collapsed)
        XCTAssertFalse(ctrl.isPinned)
    }

    func testHover_expandsAfterDelay() async {
        let ctrl = SidebarController(hoverDelay: .milliseconds(10))
        ctrl.hoverEntered()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(ctrl.state, .expanded)
    }

    func testHoverExit_collapsesUnpinned() async {
        let ctrl = SidebarController(hoverDelay: .milliseconds(10),
                                     hoverExitDelay: .milliseconds(10))
        ctrl.hoverEntered()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(ctrl.state, .expanded)
        ctrl.hoverExited()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(ctrl.state, .collapsed)
    }

    func testHoverExit_doesNotCollapse_whenPinned() async {
        let ctrl = SidebarController(hoverDelay: .milliseconds(10),
                                     hoverExitDelay: .milliseconds(10))
        ctrl.togglePin()
        XCTAssertEqual(ctrl.state, .expanded)
        ctrl.hoverEntered()
        ctrl.hoverExited()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(ctrl.state, .expanded)
    }

    func testHoverExitFollowedByEnter_cancelsCollapse() async {
        // Mid-animation hit-test flap: exit then re-enter inside the exit window
        // must keep the sidebar expanded.
        let ctrl = SidebarController(hoverDelay: .milliseconds(10),
                                     hoverExitDelay: .milliseconds(60))
        ctrl.hoverEntered()
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(ctrl.state, .expanded)
        ctrl.hoverExited()
        try? await Task.sleep(nanoseconds: 20_000_000)  // less than exit delay
        ctrl.hoverEntered()
        try? await Task.sleep(nanoseconds: 80_000_000)  // past original exit window
        XCTAssertEqual(ctrl.state, .expanded, "Re-enter must cancel the pending collapse")
    }

    func testTogglePin_persists() {
        let ctrl1 = SidebarController()
        ctrl1.togglePin()
        XCTAssertTrue(ctrl1.isPinned)
        let ctrl2 = SidebarController()
        XCTAssertTrue(ctrl2.isPinned)
        ctrl2.togglePin()
    }

    func testInlineWidth_unpinnedIsZero() {
        // Unpinned sidebar is overlay-only; takes no inline space.
        let ctrl = SidebarController()
        XCTAssertEqual(ctrl.inlineWidth, 0)
    }

    func testInlineWidth_pinnedIsExpanded() {
        // Pinned mode is now drag-resizable; defaults to minPinnedWidth (200)
        // when no width has been persisted.
        let ctrl = SidebarController()
        ctrl.togglePin()
        XCTAssertEqual(ctrl.inlineWidth, SidebarController.minPinnedWidth)
        ctrl.togglePin()
    }

    func testOverlayVisible_onlyWhenUnpinnedAndExpanded() async {
        let ctrl = SidebarController(hoverDelay: .milliseconds(10))
        XCTAssertFalse(ctrl.isOverlayVisible, "collapsed unpinned: hidden")
        ctrl.hoverEntered()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(ctrl.isOverlayVisible, "expanded unpinned: overlay shown")
        ctrl.togglePin()
        XCTAssertFalse(ctrl.isOverlayVisible, "pinned: not overlay (inline)")
        ctrl.togglePin()
    }
}
