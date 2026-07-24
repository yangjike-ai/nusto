// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
@testable import Nusto

@MainActor
final class WorkspaceControllerMovePaneTests: XCTestCase {

    /// Default single-workspace controller whose first tab gets three
    /// panes (via the public split API; each split focuses the new pane,
    /// so the second split chains off the first). Returns (controller,
    /// workspaceId, tabId, paneIds in DFS order).
    private func makeControllerWithThreePanes() -> (WorkspaceController, UUID, UUID, [UUID]) {
        let controller = WorkspaceController()
        let wsId = controller.activeId!
        let tabId = controller.workspaces[0].tabs[0].id
        controller.splitFocusedRight(in: wsId)
        controller.splitFocusedRight(in: wsId)
        let ids = controller.workspaces[0].tabs[0].paneTree.allPaneIds
        return (controller, wsId, tabId, ids)
    }

    private func paneIds(_ controller: WorkspaceController, tab: Int = 0) -> [UUID] {
        controller.workspaces[0].tabs[tab].paneTree.allPaneIds
    }

    func testMovePane_forward_reordersPanes() {
        let (controller, wsId, tabId, ids) = makeControllerWithThreePanes()

        controller.movePane(in: wsId, tabId: tabId, fromIndex: 0, toIndex: 2)

        XCTAssertEqual(paneIds(controller), [ids[1], ids[2], ids[0]])
    }

    func testMovePane_backward_reordersPanes() {
        let (controller, wsId, tabId, ids) = makeControllerWithThreePanes()

        controller.movePane(in: wsId, tabId: tabId, fromIndex: 2, toIndex: 0)

        XCTAssertEqual(paneIds(controller), [ids[2], ids[0], ids[1]])
    }

    func testMovePane_adjacentMove_swapsPanes() {
        let (controller, wsId, tabId, ids) = makeControllerWithThreePanes()

        controller.movePane(in: wsId, tabId: tabId, fromIndex: 0, toIndex: 1)

        XCTAssertEqual(paneIds(controller), [ids[1], ids[0], ids[2]])
    }

    func testMovePane_sameIndex_isNoOp() {
        let (controller, wsId, tabId, ids) = makeControllerWithThreePanes()

        controller.movePane(in: wsId, tabId: tabId, fromIndex: 1, toIndex: 1)

        XCTAssertEqual(paneIds(controller), ids)
    }

    func testMovePane_outOfRangeIndices_areNoOp() {
        let (controller, wsId, tabId, ids) = makeControllerWithThreePanes()

        controller.movePane(in: wsId, tabId: tabId, fromIndex: -1, toIndex: 1)
        controller.movePane(in: wsId, tabId: tabId, fromIndex: 3, toIndex: 1)
        controller.movePane(in: wsId, tabId: tabId, fromIndex: 0, toIndex: -1)
        controller.movePane(in: wsId, tabId: tabId, fromIndex: 0, toIndex: 3)

        XCTAssertEqual(paneIds(controller), ids)
    }

    func testMovePane_unknownWorkspaceId_isNoOp() {
        let (controller, _, tabId, ids) = makeControllerWithThreePanes()

        controller.movePane(in: UUID(), tabId: tabId, fromIndex: 0, toIndex: 2)

        XCTAssertEqual(paneIds(controller), ids)
    }

    func testMovePane_unknownTabId_isNoOp() {
        let (controller, wsId, _, ids) = makeControllerWithThreePanes()

        controller.movePane(in: wsId, tabId: UUID(), fromIndex: 0, toIndex: 2)

        XCTAssertEqual(paneIds(controller), ids)
    }

    func testMovePane_doesNotTouchOtherTabs() {
        let (controller, wsId, tabId, ids) = makeControllerWithThreePanes()
        _ = controller.createTab(in: wsId, name: "docs")
        let otherTabPaneIds = paneIds(controller, tab: 1)

        controller.movePane(in: wsId, tabId: tabId, fromIndex: 0, toIndex: 2)

        XCTAssertEqual(paneIds(controller), [ids[1], ids[2], ids[0]])
        XCTAssertEqual(paneIds(controller, tab: 1), otherTabPaneIds)
    }

    func testMovePane_preservesFocusedPaneId() {
        let (controller, wsId, tabId, ids) = makeControllerWithThreePanes()
        controller.focusPane(ids[1], in: wsId)

        controller.movePane(in: wsId, tabId: tabId, fromIndex: 1, toIndex: 2)

        XCTAssertEqual(controller.workspaces[0].tabs[0].paneTree.focusedPaneId, ids[1])
    }
}
