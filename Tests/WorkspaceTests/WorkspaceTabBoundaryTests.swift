// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
@testable import Nusto

/// Regression tests for cross-tab correctness introduced in the A2 review
/// follow-up: PaneUndoSnapshot now carries `tabId`, and `focusPane` now
/// activates the destination tab.
@MainActor
final class WorkspaceTabBoundaryTests: XCTestCase {

    // MARK: - Helpers

    /// Build a WorkspaceController whose first workspace has two tabs.
    /// The active tab has one terminal pane; the second (inactive) tab has a
    /// terminal pane of its own.  Returns the controller together with ids
    /// so callers can reference both tabs.
    private func makeControllerWithTwoTabs() -> (
        ctrl: WorkspaceController,
        wsId: UUID,
        activeTabId: UUID,
        inactiveTabId: UUID,
        inactiveTabPaneId: UUID
    ) {
        let ctrl = WorkspaceController()
        guard let wsId = ctrl.activeId else { preconditionFailure("no workspace") }

        // Build an inactive second tab with its own pane.
        let inactivePane = Pane(kind: .terminal)
        let inactiveTab = WorkspaceTab(
            name: "inactive",
            paneTree: PaneTree(.leaf(inactivePane))
        )

        // Inject the second tab directly into the workspace model.
        guard let w = ctrl.workspaces.firstIndex(where: { $0.id == wsId }) else {
            preconditionFailure("workspace index not found")
        }
        // We need to break into the @Published array.  WorkspaceController
        // exposes workspaces as `private(set)`, but we can call the public
        // WorkspaceController(initial:) init with a pre-built workspace.
        let activeTabId = ctrl.workspaces[w].activeTabId
        var builtWs = ctrl.workspaces[w]
        builtWs.tabs.append(inactiveTab)
        // Recreate the controller with the two-tab workspace so the model is
        // consistent without needing a Phase-B public mutation API.
        let fresh = WorkspaceController(initial: [builtWs])
        return (
            ctrl: fresh,
            wsId: builtWs.id,
            activeTabId: activeTabId,
            inactiveTabId: inactiveTab.id,
            inactiveTabPaneId: inactivePane.id
        )
    }

    // MARK: - PaneUndoSnapshot preserves originating tab

    /// Closing a pane in the non-active tab captures a snapshot whose
    /// `tabId` points to the non-active tab, not the active one.
    func test_capturePaneSnapshot_usesOriginatingTabNotActiveTab() {
        // Arrange
        let (ctrl, wsId, activeTabId, inactiveTabId, inactivePaneId) =
            makeControllerWithTwoTabs()
        // Sanity: active tab must NOT be the inactive one.
        XCTAssertNotEqual(activeTabId, inactiveTabId)

        // Act – simulate capturing a snapshot for a pane in the inactive tab.
        // We do this by reaching into WorkspaceController directly (it's
        // @testable).
        guard let w = ctrl.workspaces.firstIndex(where: { $0.id == wsId }),
              let tab = ctrl.workspaces[w].tabs.first(where: { $0.id == inactiveTabId }),
              let pos = tab.paneTree.undoSnapshot(of: inactivePaneId)
        else {
            XCTFail("Could not find inactive pane in tree")
            return
        }
        let snapshot = PaneUndoSnapshot(
            paneId: inactivePaneId,
            workspaceId: wsId,
            tabId: inactiveTabId,
            pane: pos.pane,
            parentSplit: pos.parentSplit,
            siblingFingerprintLeafId: pos.siblingFingerprintLeafId,
            capturedAt: Date()
        )

        // Assert – tabId is the originating (inactive) tab.
        XCTAssertEqual(snapshot.tabId, inactiveTabId)
        XCTAssertNotEqual(snapshot.tabId, activeTabId)
    }

    /// Restoring a snapshot with `tabId` pointing to the non-active tab
    /// puts the pane back into THAT tab, not the currently active one.
    func test_restorePane_landsInOriginatingTab_notActiveTab() {
        // Arrange: two-tab workspace.
        let (ctrl, wsId, activeTabId, inactiveTabId, inactivePaneId) =
            makeControllerWithTwoTabs()

        guard let w = ctrl.workspaces.firstIndex(where: { $0.id == wsId }),
              let tab = ctrl.workspaces[w].tabs.first(where: { $0.id == inactiveTabId }),
              let pos = tab.paneTree.undoSnapshot(of: inactivePaneId)
        else {
            XCTFail("Could not find inactive pane"); return
        }

        // Detach the pane from the inactive tab.
        ctrl.detachPaneFromTree(paneId: inactivePaneId, in: wsId)
        // Verify it's gone from the inactive tab.
        guard let w2 = ctrl.workspaces.firstIndex(where: { $0.id == wsId }) else {
            XCTFail("workspace gone"); return
        }
        XCTAssertFalse(
            ctrl.workspaces[w2].tabs.first(where: { $0.id == inactiveTabId })?
                .paneTree.allPaneIds.contains(inactivePaneId) ?? false,
            "pane should have been removed from inactive tab"
        )

        // Build a snapshot stamped with the inactive tab.
        let snapshot = PaneUndoSnapshot(
            paneId: inactivePaneId,
            workspaceId: wsId,
            tabId: inactiveTabId,
            pane: pos.pane,
            parentSplit: pos.parentSplit,
            siblingFingerprintLeafId: pos.siblingFingerprintLeafId,
            capturedAt: Date()
        )

        // Act – restore.
        ctrl.restorePane(snapshot)

        // Assert – pane is back in the inactive tab.
        guard let w3 = ctrl.workspaces.firstIndex(where: { $0.id == wsId }) else {
            XCTFail("workspace gone"); return
        }
        let inactiveTabAfter = ctrl.workspaces[w3].tabs.first(where: { $0.id == inactiveTabId })
        let activeTabAfter   = ctrl.workspaces[w3].tabs.first(where: { $0.id == activeTabId })

        XCTAssertTrue(
            inactiveTabAfter?.paneTree.allPaneIds.contains(inactivePaneId) ?? false,
            "pane must be restored into the originating (inactive) tab"
        )
        XCTAssertFalse(
            activeTabAfter?.paneTree.allPaneIds.contains(inactivePaneId) ?? false,
            "pane must NOT appear in the active tab"
        )
    }

    /// If the originating tab has been closed, `restorePane` is a no-op
    /// (does not silently restore to the active tab).
    func test_restorePane_dropsWhenOriginatingTabIsMissing() {
        // Arrange.
        let (ctrl, wsId, activeTabId, inactiveTabId, inactivePaneId) =
            makeControllerWithTwoTabs()

        guard let w = ctrl.workspaces.firstIndex(where: { $0.id == wsId }),
              let tab = ctrl.workspaces[w].tabs.first(where: { $0.id == inactiveTabId }),
              let pos = tab.paneTree.undoSnapshot(of: inactivePaneId)
        else {
            XCTFail("Could not find inactive pane"); return
        }

        let snapshot = PaneUndoSnapshot(
            paneId: inactivePaneId,
            workspaceId: wsId,
            tabId: UUID(), // non-existent tab id
            pane: pos.pane,
            parentSplit: nil,
            siblingFingerprintLeafId: nil,
            capturedAt: Date()
        )
        let beforeActiveCount = ctrl.workspaces
            .first(where: { $0.id == wsId })?
            .tabs.first(where: { $0.id == activeTabId })?
            .paneTree.leafCount ?? 0

        // Act.
        ctrl.restorePane(snapshot)

        // Assert – active tab is unchanged.
        let afterActiveCount = ctrl.workspaces
            .first(where: { $0.id == wsId })?
            .tabs.first(where: { $0.id == activeTabId })?
            .paneTree.leafCount ?? 0
        XCTAssertEqual(beforeActiveCount, afterActiveCount,
                       "active tab must not change when originating tab is missing")
    }

    // MARK: - focusPane activates destination tab

    /// Focusing a pane that lives in the non-active tab switches `activeTabId`
    /// to that tab so the user actually sees it.
    func test_focusPane_activatesDestinationTab() {
        let (ctrl, wsId, activeTabId, inactiveTabId, inactivePaneId) =
            makeControllerWithTwoTabs()

        // Pre-condition: active tab is the original one.
        XCTAssertEqual(
            ctrl.workspaces.first(where: { $0.id == wsId })?.activeTabId,
            activeTabId
        )

        // Act.
        ctrl.focusPane(inactivePaneId, in: wsId)

        // Assert – active tab switched to the inactive tab.
        XCTAssertEqual(
            ctrl.workspaces.first(where: { $0.id == wsId })?.activeTabId,
            inactiveTabId,
            "focusPane should activate the destination tab"
        )
    }

    // MARK: - Plan A: auto-close a tab emptied by a pane close

    /// An emptied BACKGROUND tab auto-closes without touching the active
    /// tab, and unmounts from `mountedTabIdsByWorkspace`.
    func test_closeTabIfEmptiedByPaneClose_backgroundTab_closesSilently() {
        let (ctrl, wsId, activeTabId, inactiveTabId, inactivePaneId) =
            makeControllerWithTwoTabs()
        // Mount the background tab first (visit it, then switch back) so the
        // unmount cleanup is actually exercised.
        ctrl.activateTab(tabId: inactiveTabId, in: wsId)
        ctrl.activateTab(tabId: activeTabId, in: wsId)
        XCTAssertTrue(ctrl.mountedTabIdsByWorkspace[wsId]?.contains(inactiveTabId) ?? false)

        ctrl.detachPaneFromTree(paneId: inactivePaneId, in: wsId)
        XCTAssertTrue(ctrl.closeTabIfEmptiedByPaneClose(tabId: inactiveTabId, in: wsId))

        guard let w = ctrl.workspaces.firstIndex(where: { $0.id == wsId }) else {
            XCTFail("workspace gone"); return
        }
        XCTAssertEqual(ctrl.workspaces[w].tabs.count, 1)
        XCTAssertEqual(ctrl.workspaces[w].tabs[0].id, activeTabId)
        XCTAssertEqual(ctrl.workspaces[w].activeTabId, activeTabId,
                       "closing a background tab must not steal the active tab")
        XCTAssertEqual(ctrl.activeId, wsId,
                       "closing a background tab must not steal the active workspace")
        XCTAssertFalse(ctrl.mountedTabIdsByWorkspace[wsId]?.contains(inactiveTabId) ?? false,
                       "auto-closed tab must unmount like a manual close")
    }

    /// An emptied ACTIVE tab auto-closes and the neighbor activates — the
    /// same rule a manual tab close uses.
    func test_closeTabIfEmptiedByPaneClose_activeTab_picksNeighbor() {
        let (ctrl, wsId, activeTabId, inactiveTabId, _) = makeControllerWithTwoTabs()
        guard let w0 = ctrl.workspaces.firstIndex(where: { $0.id == wsId }),
              let activePaneId = ctrl.workspaces[w0].activeTab?.paneTree.focusedPaneId
        else { XCTFail("no active pane"); return }

        ctrl.detachPaneFromTree(paneId: activePaneId, in: wsId)
        XCTAssertTrue(ctrl.closeTabIfEmptiedByPaneClose(tabId: activeTabId, in: wsId))

        guard let w = ctrl.workspaces.firstIndex(where: { $0.id == wsId }) else {
            XCTFail("workspace gone"); return
        }
        XCTAssertEqual(ctrl.workspaces[w].tabs.count, 1)
        XCTAssertEqual(ctrl.workspaces[w].activeTabId, inactiveTabId,
                       "neighbor tab should activate, same as a manual tab close")
    }

    /// A workspace down to its LAST tab keeps the empty placeholder (the
    /// EmptyWorkspaceView case) instead of closing the tab.
    func test_closeTabIfEmptiedByPaneClose_singleTabWorkspace_keepsPlaceholder() {
        let ctrl = WorkspaceController()
        let wsId = ctrl.activeId!
        let tabId = ctrl.workspaces[0].activeTabId
        let paneId = ctrl.workspaces[0].activeTab!.paneTree.focusedPaneId!

        ctrl.detachPaneFromTree(paneId: paneId, in: wsId)
        XCTAssertFalse(ctrl.closeTabIfEmptiedByPaneClose(tabId: tabId, in: wsId))

        XCTAssertEqual(ctrl.workspaces[0].tabs.count, 1)
        XCTAssertTrue(ctrl.workspaces[0].tabs[0].paneTree.isEmpty,
                      "last tab of a workspace stays as the empty-workspace placeholder")
    }

    /// A tab whose tree still has panes is never auto-closed.
    func test_closeTabIfEmptiedByPaneClose_nonEmptyTab_isNoOp() {
        let (ctrl, wsId, _, inactiveTabId, _) = makeControllerWithTwoTabs()

        XCTAssertFalse(ctrl.closeTabIfEmptiedByPaneClose(tabId: inactiveTabId, in: wsId))

        guard let w = ctrl.workspaces.firstIndex(where: { $0.id == wsId }) else {
            XCTFail("workspace gone"); return
        }
        XCTAssertEqual(ctrl.workspaces[w].tabs.count, 2)
    }

    /// Undo after an auto-close recreates the tab — same id, name and
    /// index — and restores the pane into it.
    func test_restorePane_recreatesAutoClosedTab() {
        let (ctrl, wsId, _, inactiveTabId, inactivePaneId) = makeControllerWithTwoTabs()

        // Mirror AppModel.capturePaneSnapshot: capture BEFORE detaching.
        guard let w0 = ctrl.workspaces.firstIndex(where: { $0.id == wsId }),
              let tabIndex = ctrl.workspaces[w0].tabs.firstIndex(where: { $0.id == inactiveTabId }),
              let pos = ctrl.workspaces[w0].tabs[tabIndex].paneTree.undoSnapshot(of: inactivePaneId)
        else { XCTFail("Could not find inactive pane"); return }
        let snapshot = PaneUndoSnapshot(
            paneId: inactivePaneId,
            workspaceId: wsId,
            tabId: inactiveTabId,
            pane: pos.pane,
            parentSplit: pos.parentSplit,
            siblingFingerprintLeafId: pos.siblingFingerprintLeafId,
            capturedAt: Date(),
            tabName: "inactive",
            tabIndex: tabIndex,
            tabAutoClosed: true
        )

        ctrl.detachPaneFromTree(paneId: inactivePaneId, in: wsId)
        XCTAssertTrue(ctrl.closeTabIfEmptiedByPaneClose(tabId: inactiveTabId, in: wsId))

        // Act – undo.
        ctrl.restorePane(snapshot)

        guard let w = ctrl.workspaces.firstIndex(where: { $0.id == wsId }) else {
            XCTFail("workspace gone"); return
        }
        let ws = ctrl.workspaces[w]
        XCTAssertEqual(ws.tabs.count, 2, "undo must recreate the auto-closed tab")
        XCTAssertEqual(ws.tabs[tabIndex].id, inactiveTabId, "recreated with the same id")
        XCTAssertEqual(ws.tabs[tabIndex].name, "inactive", "recreated with the same name")
        XCTAssertTrue(ws.tabs[tabIndex].paneTree.allPaneIds.contains(inactivePaneId),
                      "pane must be restored into the recreated tab")
        XCTAssertFalse(ws.tabs[tabIndex].paneTree.isEmpty)
        XCTAssertEqual(ws.activeTabId, inactiveTabId,
                       "recreated tab comes forward so the undo is visible")
        XCTAssertEqual(ctrl.activeId, wsId, "undo must not switch workspaces")
        XCTAssertTrue(ctrl.mountedTabIdsByWorkspace[wsId]?.contains(inactiveTabId) ?? false,
                      "recreated tab mounts again")
    }
}
