// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
@testable import Nusto

@MainActor
final class WorkspaceControllerMoveTabTests: XCTestCase {

    /// Default single-workspace controller with three tabs.
    /// Returns (controller, workspaceId, tabIds in current order).
    private func makeControllerWithThreeTabs() -> (WorkspaceController, UUID, [UUID]) {
        let controller = WorkspaceController()
        let wsId = controller.activeId!
        let first = controller.workspaces[0].tabs[0].id
        let second = controller.createTab(in: wsId, name: "docs").id
        let third = controller.createTab(in: wsId, name: "logs").id
        return (controller, wsId, [first, second, third])
    }

    private func tabIds(_ controller: WorkspaceController) -> [UUID] {
        controller.workspaces[0].tabs.map(\.id)
    }

    func testMoveTab_forward_reordersTabs() {
        let (controller, wsId, ids) = makeControllerWithThreeTabs()

        controller.moveTab(in: wsId, fromIndex: 0, toIndex: 2)

        XCTAssertEqual(tabIds(controller), [ids[1], ids[2], ids[0]])
    }

    func testMoveTab_backward_reordersTabs() {
        let (controller, wsId, ids) = makeControllerWithThreeTabs()

        controller.moveTab(in: wsId, fromIndex: 2, toIndex: 0)

        XCTAssertEqual(tabIds(controller), [ids[2], ids[0], ids[1]])
    }

    func testMoveTab_adjacentMove_swapsTabs() {
        let (controller, wsId, ids) = makeControllerWithThreeTabs()

        controller.moveTab(in: wsId, fromIndex: 0, toIndex: 1)

        XCTAssertEqual(tabIds(controller), [ids[1], ids[0], ids[2]])
    }

    func testMoveTab_sameIndex_isNoOp() {
        let (controller, wsId, ids) = makeControllerWithThreeTabs()

        controller.moveTab(in: wsId, fromIndex: 1, toIndex: 1)

        XCTAssertEqual(tabIds(controller), ids)
    }

    func testMoveTab_outOfRangeIndices_areNoOp() {
        let (controller, wsId, ids) = makeControllerWithThreeTabs()

        controller.moveTab(in: wsId, fromIndex: -1, toIndex: 1)
        controller.moveTab(in: wsId, fromIndex: 3, toIndex: 1)
        controller.moveTab(in: wsId, fromIndex: 0, toIndex: -1)
        controller.moveTab(in: wsId, fromIndex: 0, toIndex: 3)

        XCTAssertEqual(tabIds(controller), ids)
    }

    func testMoveTab_unknownWorkspaceId_isNoOp() {
        let (controller, _, ids) = makeControllerWithThreeTabs()

        controller.moveTab(in: UUID(), fromIndex: 0, toIndex: 2)

        XCTAssertEqual(tabIds(controller), ids)
    }

    func testMoveTab_preservesActiveTabId() {
        let (controller, wsId, ids) = makeControllerWithThreeTabs()
        controller.activateTab(tabId: ids[0], in: wsId)

        controller.moveTab(in: wsId, fromIndex: 0, toIndex: 2)

        XCTAssertEqual(controller.workspaces[0].activeTabId, ids[0],
                       "activeTabId is id-based; it must follow the tab through the reorder")
        XCTAssertEqual(controller.workspaces[0].tabs[2].id, ids[0])
    }

    func testMoveTab_doesNotTouchOtherWorkspaces() {
        let (controller, wsId, ids) = makeControllerWithThreeTabs()
        _ = controller.create(name: "other")
        let otherTabIds = controller.workspaces[1].tabs.map(\.id)

        controller.moveTab(in: wsId, fromIndex: 0, toIndex: 2)

        XCTAssertEqual(tabIds(controller), [ids[1], ids[2], ids[0]])
        XCTAssertEqual(controller.workspaces[1].tabs.map(\.id), otherTabIds)
    }
}
