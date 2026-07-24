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
}
