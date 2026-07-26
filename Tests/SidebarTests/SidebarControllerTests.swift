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
        UserDefaults.standard.removeObject(forKey: SidebarController.densityPersistKey)
        UserDefaults.standard.removeObject(forKey: SidebarController.pinPersistKey)
        UserDefaults.standard.removeObject(forKey: SidebarController.pinnedWidthPersistKey)
        UserDefaults.standard.removeObject(forKey: Self.collapsedKeyForTests)
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: SidebarController.densityPersistKey)
        UserDefaults.standard.removeObject(forKey: SidebarController.pinPersistKey)
        UserDefaults.standard.removeObject(forKey: SidebarController.pinnedWidthPersistKey)
        UserDefaults.standard.removeObject(forKey: Self.collapsedKeyForTests)
    }

    func testInitialState_isAlwaysVisibleCompactRail() {
        let ctrl = SidebarController()
        XCTAssertEqual(ctrl.density, .compact)
        XCTAssertTrue(ctrl.isCompact)
        XCTAssertEqual(ctrl.inlineWidth, SidebarController.compactWidth)
    }

    func testLegacyPinnedTrue_migratesToDetailed() {
        UserDefaults.standard.set(true, forKey: SidebarController.pinPersistKey)
        let ctrl = SidebarController()
        XCTAssertEqual(ctrl.density, .detailed)
        XCTAssertFalse(ctrl.isCompact)
        XCTAssertEqual(ctrl.inlineWidth, SidebarController.defaultDetailedWidth)
        XCTAssertEqual(
            UserDefaults.standard.string(forKey: SidebarController.densityPersistKey),
            SidebarDensity.detailed.rawValue
        )
    }

    func testLegacyPinnedFalse_migratesToCompact() {
        UserDefaults.standard.set(false, forKey: SidebarController.pinPersistKey)
        let ctrl = SidebarController()
        XCTAssertEqual(ctrl.density, .compact)
        XCTAssertEqual(
            UserDefaults.standard.string(forKey: SidebarController.densityPersistKey),
            SidebarDensity.compact.rawValue
        )
    }

    func testStoredDensityWinsOverLegacyPin() {
        UserDefaults.standard.set(SidebarDensity.compact.rawValue,
                                  forKey: SidebarController.densityPersistKey)
        UserDefaults.standard.set(true, forKey: SidebarController.pinPersistKey)
        XCTAssertEqual(SidebarController().density, .compact)
    }

    func testToggleDensity_persists() {
        let ctrl1 = SidebarController()
        ctrl1.toggleDensity()
        XCTAssertEqual(ctrl1.density, .detailed)
        let ctrl2 = SidebarController()
        XCTAssertEqual(ctrl2.density, .detailed)
    }

    func testCompactModeShowsWorkspacesButNotSidebarTabRows() {
        let ctrl = SidebarController()
        let workspaceId = UUID()

        XCTAssertFalse(ctrl.showsTabRows(for: workspaceId))

        ctrl.setDensity(.detailed)
        XCTAssertTrue(ctrl.showsTabRows(for: workspaceId))

        ctrl.toggleCollapsed(workspaceId)
        XCTAssertFalse(ctrl.showsTabRows(for: workspaceId))
    }

    func testCompactActionButtonsMatchWorkspaceWidth() {
        XCTAssertEqual(
            SidebarDensityButton.controlWidth(for: .compact),
            SidebarDensityButton.compactWidth
        )
        XCTAssertEqual(SidebarDensityButton.compactWidth, 60)
        XCTAssertEqual(SidebarDensityButton.controlHeight(for: .compact), 30)
        XCTAssertEqual(SidebarDensityButton.controlHeight(for: .detailed), 28)
        XCTAssertEqual(NewSpaceButton.compactWidth, 60)
        XCTAssertEqual(NewSpaceButton.compactHeight, 30)
        XCTAssertEqual(
            SidebarDensityButton.compactWidth,
            SidebarCompactLayout.shellWidth
                - 2 * SidebarCompactLayout.controlHorizontalPadding
        )
        XCTAssertEqual(
            NewSpaceButton.compactWidth,
            SidebarCompactLayout.workspaceAvailableWidth
        )
        XCTAssertTrue(
            SidebarDensityButton.showsExpansionCue(for: .compact)
        )
        XCTAssertFalse(
            SidebarDensityButton.showsExpansionCue(for: .detailed)
        )
    }

    func testCompactInlineWidth_isNeverZero() {
        let ctrl = SidebarController()
        XCTAssertEqual(ctrl.inlineWidth, 76)
    }

    func testDetailedWidth_isResizableAndClamped() {
        let ctrl = SidebarController()
        ctrl.setDetailedWidth(500)
        XCTAssertEqual(ctrl.detailedWidth, SidebarController.maxDetailedWidth)
        ctrl.setDetailedWidth(100)
        XCTAssertEqual(ctrl.detailedWidth, SidebarController.minDetailedWidth)
        ctrl.setDensity(.detailed)
        XCTAssertEqual(ctrl.inlineWidth, SidebarController.minDetailedWidth)
    }

    func testDetailedWidth_roundTripsThroughLegacyWidthKey() {
        let ctrl = SidebarController()
        ctrl.setDetailedWidth(318)
        ctrl.persistDetailedWidth()

        let reloaded = SidebarController()
        XCTAssertEqual(reloaded.detailedWidth, 318)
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
