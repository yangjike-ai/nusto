// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import Combine
import XCTest
@testable import Nusto

@MainActor
final class WorkspaceControllerMountedTabsTests: XCTestCase {

    private var cancellables: Set<AnyCancellable> = []

    // P3.1/P3.3: a fresh controller seeds the initial workspace's main tab.
    func testInit_seedsInitialWorkspaceActiveTab() {
        let ctrl = WorkspaceController()
        let ws = ctrl.workspaces[0]
        XCTAssertEqual(ctrl.mountedTabIdsByWorkspace, [ws.id: [ws.activeTabId]])
    }

    // P3.3: session-restore shape — every initial workspace's active tab is
    // seeded (AppModel builds the controller with the restored array).
    func testInit_seedsEveryInitialWorkspaceActiveTab() {
        let ws1 = Workspace(name: "one")
        let ws2 = Workspace(name: "two")
        let ctrl = WorkspaceController(initial: [ws1, ws2])
        XCTAssertEqual(
            ctrl.mountedTabIdsByWorkspace,
            [ws1.id: [ws1.activeTabId], ws2.id: [ws2.activeTabId]]
        )
    }

    // P3.2: activateTab funnels through setActiveTab → insert.
    func testActivateTab_insertsIntoMountedSet() {
        let ctrl = WorkspaceController()
        let wsId = ctrl.activeId!
        let tab = ctrl.createTab(in: wsId, name: "docs")
        XCTAssertFalse(ctrl.mountedTabIdsByWorkspace[wsId]!.contains(tab.id))

        ctrl.activateTab(tabId: tab.id, in: wsId)

        XCTAssertTrue(ctrl.mountedTabIdsByWorkspace[wsId]!.contains(tab.id))
    }

    // P3.2: the focusPane cross-tab write must also mount — palette jumps and
    // notification clicks reach activeTabId only through this path.
    func testFocusPane_crossTab_insertsDestinationTab() {
        let ctrl = WorkspaceController()
        let wsId = ctrl.activeId!
        let tab = ctrl.createTab(in: wsId, name: "docs")
        let paneId = ctrl.workspaces[0].tabs[1].paneTree.allPaneIds.first!

        ctrl.focusPane(paneId, in: wsId)

        XCTAssertEqual(ctrl.workspaces[0].activeTabId, tab.id)
        XCTAssertTrue(ctrl.mountedTabIdsByWorkspace[wsId]!.contains(tab.id))
    }

    // P3.2/P3.4: closing the active tab activates the neighbour through the
    // funnel (already mounted from its first visit) and removes the closed
    // tab's id.
    func testCloseTab_activeTab_removesIdAndKeepsNeighbourMounted() {
        let ctrl = WorkspaceController()
        let wsId = ctrl.activeId!
        let mainTabId = ctrl.workspaces[0].activeTabId
        let tab = ctrl.createTab(in: wsId, name: "docs")
        ctrl.activateTab(tabId: tab.id, in: wsId)

        ctrl.closeTab(tabId: tab.id, in: wsId)

        XCTAssertEqual(ctrl.workspaces[0].activeTabId, mainTabId)
        XCTAssertEqual(ctrl.mountedTabIdsByWorkspace[wsId], Set([mainTabId]))
    }

    // P3.4: closing a mounted-but-inactive tab removes just its id.
    func testCloseTab_inactiveTab_removesId() {
        let ctrl = WorkspaceController()
        let wsId = ctrl.activeId!
        let mainTabId = ctrl.workspaces[0].activeTabId
        let tab = ctrl.createTab(in: wsId, name: "docs")
        ctrl.activateTab(tabId: tab.id, in: wsId)
        ctrl.activateTab(tabId: mainTabId, in: wsId)

        ctrl.closeTab(tabId: tab.id, in: wsId)

        XCTAssertEqual(ctrl.mountedTabIdsByWorkspace[wsId], Set([mainTabId]))
    }

    // P3.1: guarded insert — re-activating an already-mounted tab must not
    // re-publish the dictionary.
    func testActivateTab_alreadyMounted_doesNotRepublish() {
        let ctrl = WorkspaceController()
        let wsId = ctrl.activeId!
        var emissions: [[UUID: Set<UUID>]] = []
        ctrl.$mountedTabIdsByWorkspace
            .sink { emissions.append($0) }
            .store(in: &cancellables)

        let tab = ctrl.createTab(in: wsId, name: "docs")
        ctrl.activateTab(tabId: tab.id, in: wsId)
        ctrl.activateTab(tabId: tab.id, in: wsId)

        // Initial replay on subscription + exactly one insert emission.
        XCTAssertEqual(emissions.count, 2)
    }

    // P3.3: createTab does not activate → must not mount (a created-but-never-
    // activated tab keeps its PTY unspawned).
    func testCreateTab_doesNotInsert() {
        let ctrl = WorkspaceController()
        let wsId = ctrl.activeId!
        let before = ctrl.mountedTabIdsByWorkspace[wsId]

        _ = ctrl.createTab(in: wsId, name: "docs")

        XCTAssertEqual(ctrl.mountedTabIdsByWorkspace[wsId], before)
    }

    // P3.3: create(name:) activates the new workspace → seed its main tab.
    func testCreateWorkspace_seedsMainTab() {
        let ctrl = WorkspaceController()
        let ws = ctrl.create(name: "second")
        XCTAssertEqual(ctrl.mountedTabIdsByWorkspace[ws.id], Set([ws.activeTabId]))
    }

    // P3.4: closing a workspace clears its entry. P3.3: the replacement
    // workspace created when the last one closes is seeded.
    func testCloseWorkspace_clearsEntry_andSeedsReplacement() {
        let ctrl = WorkspaceController()
        let wsId = ctrl.activeId!

        ctrl.close(id: wsId)

        XCTAssertNil(ctrl.mountedTabIdsByWorkspace[wsId])
        let replacement = ctrl.workspaces[0]
        XCTAssertNotEqual(replacement.id, wsId)
        XCTAssertEqual(ctrl.mountedTabIdsByWorkspace[replacement.id], Set([replacement.activeTabId]))
    }
}
