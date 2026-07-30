// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
@testable import Nusto

@MainActor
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

    func testBusyIndicator_onlyShowsWhenBusyAndNotHoveredOrEditing() {
        XCTAssertTrue(SidebarInactiveTabRow.showsBusyIndicator(
            hasBusy: true, isHovered: false, isEditing: false))
        XCTAssertFalse(SidebarInactiveTabRow.showsBusyIndicator(
            hasBusy: true, isHovered: true, isEditing: false))
        XCTAssertFalse(SidebarInactiveTabRow.showsBusyIndicator(
            hasBusy: true, isHovered: false, isEditing: true))
        XCTAssertFalse(SidebarInactiveTabRow.showsBusyIndicator(
            hasBusy: false, isHovered: false, isEditing: false))
    }

    func testTabBusyAggregation_usesSamePersistedAIClassificationAsExpandedRow() {
        let pane = Pane(kind: .terminal, aiKind: .kimi)
        let tab = WorkspaceTab(name: "busy", paneTree: PaneTree(.leaf(pane)))
        let workspace = Workspace(name: "workspace")
        let registry = PaneAIRegistry.shared
        defer { registry.releasePaneData(for: pane.id) }

        registry.setBusy(true, for: pane.id)

        XCTAssertTrue(
            SidebarShell.tabHasBusyAIPane(tab, in: workspace, using: registry)
        )
    }

    func testTabBusyAggregation_plainBusyPaneDoesNotShow() {
        let pane = Pane(kind: .terminal)
        let tab = WorkspaceTab(name: "shell", paneTree: PaneTree(.leaf(pane)))
        let workspace = Workspace(name: "workspace")
        let registry = PaneAIRegistry.shared
        defer { registry.releasePaneData(for: pane.id) }

        registry.setBusy(true, for: pane.id)

        XCTAssertFalse(
            SidebarShell.tabHasBusyAIPane(tab, in: workspace, using: registry)
        )
    }

    func testCompactPaneCount_showsExactValuesThrough99() {
        XCTAssertEqual(SidebarCompactTabRow.displayCount(0), "0")
        XCTAssertEqual(SidebarCompactTabRow.displayCount(7), "7")
        XCTAssertEqual(SidebarCompactTabRow.displayCount(99), "99")
    }

    func testCompactPaneCount_capsThreeDigits() {
        XCTAssertEqual(SidebarCompactTabRow.displayCount(100), "99+")
        XCTAssertEqual(SidebarCompactTabRow.displayCount(1_000), "99+")
    }

    func testCompactPaneCount_defensivelyClampsNegativeValues() {
        XCTAssertEqual(SidebarCompactTabRow.displayCount(-1), "0")
    }

    func testCompactLayoutFitsAllRequiredWorkspaceAndTabSignalsAt76Points() {
        XCTAssertEqual(
            SidebarCompactLayout.shellWidth,
            SidebarController.compactWidth
        )
        XCTAssertLessThanOrEqual(
            SidebarCompactLayout.tabRequiredWidth,
            SidebarCompactLayout.tabAvailableWidth
        )
        XCTAssertEqual(SidebarCompactLayout.workspaceHeaderHeight, 44)
        XCTAssertEqual(SidebarCompactLayout.workspaceCardHeight, 44)
        XCTAssertEqual(SidebarCompactLayout.workspaceIconSize, 20)
        XCTAssertEqual(SidebarCompactLayout.workspaceCountSize, 11)
        XCTAssertEqual(SidebarCompactLayout.workspaceAvailableWidth, 60)
        XCTAssertEqual(SidebarCompactLayout.controlHorizontalPadding, 8)
        XCTAssertEqual(SidebarCompactLayout.workspaceRowSpacing, 5)
        XCTAssertEqual(SidebarCompactLayout.newWorkspaceTopSpacing, 7)
        XCTAssertEqual(SidebarCompactLayout.tabAvailableWidth, 60)
    }
}
