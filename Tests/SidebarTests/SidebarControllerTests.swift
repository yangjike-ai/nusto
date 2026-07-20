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
    private static let collapsedKeyForTests = "nusto.sidebar.collapsedWorkspaces"

    override func setUp() async throws {
        UserDefaults.standard.removeObject(forKey: SidebarController.pinPersistKey)
        UserDefaults.standard.removeObject(forKey: SidebarController.pinnedWidthPersistKey)
        UserDefaults.standard.removeObject(forKey: Self.collapsedKeyForTests)
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: SidebarController.pinPersistKey)
        UserDefaults.standard.removeObject(forKey: SidebarController.pinnedWidthPersistKey)
        UserDefaults.standard.removeObject(forKey: Self.collapsedKeyForTests)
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
        // Pinned mode is drag-resizable; with no persisted width the
        // controller resolves to expandedWidth (clamped to the
        // min…max pinned range) so pinning keeps the floating panel's
        // width. setUp clears the persisted-width key, so this path is
        // deterministic regardless of the host app's real preferences.
        let ctrl = SidebarController()
        ctrl.togglePin()
        XCTAssertEqual(ctrl.inlineWidth, SidebarController.expandedWidth)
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

    func testCollapsed_togglePersistsAndRoundTrips() {
        let controller = SidebarController()
        let id = UUID()
        XCTAssertFalse(controller.isCollapsed(id))

        controller.toggleCollapsed(id)
        XCTAssertTrue(controller.isCollapsed(id))

        // New instance should observe the persisted value.
        let reloaded = SidebarController()
        XCTAssertTrue(reloaded.isCollapsed(id))
    }

    func testCollapsed_purgeRemovesEntry() {
        let controller = SidebarController()
        let id = UUID()
        controller.toggleCollapsed(id)
        XCTAssertTrue(controller.isCollapsed(id))

        controller.purgeCollapsedEntry(id)
        XCTAssertFalse(controller.isCollapsed(id))

        let reloaded = SidebarController()
        XCTAssertFalse(reloaded.isCollapsed(id))
    }

    func testCollapsed_loadTolerantOfBadData() {
        UserDefaults.standard.set(["not-a-uuid", "also-bad"],
                                  forKey: Self.collapsedKeyForTests)
        let controller = SidebarController()
        // Garbage strings are filtered out — loading must not crash.
        XCTAssertEqual(controller.collapsedWorkspaces, [])
    }

    func testCollapsed_notificationPurges() async {
        let controller = SidebarController()
        let id = UUID()
        controller.toggleCollapsed(id)
        XCTAssertTrue(controller.isCollapsed(id))

        NotificationCenter.default.post(
            name: .nustoWorkspaceClosed,
            object: nil,
            userInfo: ["id": id]
        )

        // Notification handler hops onto MainActor; yield until it lands.
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(controller.isCollapsed(id))
    }
}
