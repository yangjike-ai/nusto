// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
@testable import Nusto

@MainActor
final class WorkspaceTabActivationTests: XCTestCase {

    func testCreateTab_appendsTabToWorkspace() {
        let controller = WorkspaceController()
        let wsId = controller.activeId!

        XCTAssertEqual(controller.workspaces[0].tabs.count, 1)
        let newTab = controller.createTab(in: wsId, name: "docs")

        XCTAssertEqual(controller.workspaces[0].tabs.count, 2)
        XCTAssertEqual(controller.workspaces[0].tabs[1].id, newTab.id)
        XCTAssertEqual(controller.workspaces[0].tabs[1].name, "docs")
    }

    func testCreateTab_doesNotChangeActiveTab() {
        let controller = WorkspaceController()
        let wsId = controller.activeId!
        let originalActiveTabId = controller.workspaces[0].activeTabId

        _ = controller.createTab(in: wsId, name: "docs")

        XCTAssertEqual(controller.workspaces[0].activeTabId, originalActiveTabId,
                       "creating a tab must not auto-activate it")
    }

    func testActivateTab_setsActiveTabId() {
        let controller = WorkspaceController()
        let wsId = controller.activeId!
        let extra = controller.createTab(in: wsId, name: "docs")

        controller.activateTab(tabId: extra.id, in: wsId)
        XCTAssertEqual(controller.workspaces[0].activeTabId, extra.id)
    }

    func testActivateTab_ignoresUnknownTabId() {
        let controller = WorkspaceController()
        let wsId = controller.activeId!
        let originalActiveTabId = controller.workspaces[0].activeTabId

        controller.activateTab(tabId: UUID(), in: wsId)
        XCTAssertEqual(controller.workspaces[0].activeTabId, originalActiveTabId)
    }

    func testActivateTab_ignoresUnknownWorkspaceId() {
        let controller = WorkspaceController()
        let originalActiveTabId = controller.workspaces[0].activeTabId

        controller.activateTab(tabId: UUID(), in: UUID())
        XCTAssertEqual(controller.workspaces[0].activeTabId, originalActiveTabId)
    }

    func testCloseTab_removesTabAndPicksNeighbor() {
        let controller = WorkspaceController()
        let wsId = controller.activeId!
        let extra = controller.createTab(in: wsId, name: "docs")
        controller.activateTab(tabId: extra.id, in: wsId)
        XCTAssertEqual(controller.workspaces[0].tabs.count, 2)

        controller.closeTab(tabId: extra.id, in: wsId)

        XCTAssertEqual(controller.workspaces[0].tabs.count, 1)
        XCTAssertEqual(controller.workspaces[0].activeTabId, controller.workspaces[0].tabs[0].id,
                       "after closing the active tab, the remaining tab should become active")
    }

    func testCloseLastTab_closesWorkspace() {
        let controller = WorkspaceController()
        let wsId = controller.activeId!
        let onlyTabId = controller.workspaces[0].activeTabId

        controller.closeTab(tabId: onlyTabId, in: wsId)

        // Existing controller invariant: always keep at least one workspace alive.
        // Closing the last tab cascades into close(workspace), which itself recreates
        // a replacement workspace because workspaces would otherwise be empty.
        XCTAssertEqual(controller.workspaces.count, 1)
        XCTAssertNotEqual(controller.workspaces[0].id, wsId,
                          "the old workspace should be gone; a replacement takes its place")
        XCTAssertEqual(controller.workspaces[0].tabs.count, 1)
    }

    func testCloseTab_inactiveTab_keepsActiveTabUnchanged() {
        let controller = WorkspaceController()
        let wsId = controller.activeId!
        let originalActiveTabId = controller.workspaces[0].activeTabId
        let extra = controller.createTab(in: wsId, name: "docs")
        // Keep the original tab active.

        controller.closeTab(tabId: extra.id, in: wsId)

        XCTAssertEqual(controller.workspaces[0].tabs.count, 1)
        XCTAssertEqual(controller.workspaces[0].activeTabId, originalActiveTabId)
    }

    func testCloseTab_returnsClosedPaneIdsForResourceCleanup() {
        let controller = WorkspaceController()
        let wsId = controller.activeId!
        let extra = controller.createTab(in: wsId, name: "docs")
        controller.activateTab(tabId: extra.id, in: wsId)
        let extraTabPaneIds = controller.workspaces[0].tabs[1].paneTree.allPaneIds

        let returned = controller.closeTab(tabId: extra.id, in: wsId)

        XCTAssertEqual(Set(returned), Set(extraTabPaneIds),
                       "closeTab must return the pane IDs of the closed tab so AppModel can release per-pane resources")
    }
}
