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

    func testActivateTab_byIndex_switchesToCorrectTab() {
        let controller = WorkspaceController()
        let wsId = controller.activeId!
        let second = controller.createTab(in: wsId, name: "docs")
        let third = controller.createTab(in: wsId, name: "logs")

        controller.activateTab(atIndex: 1)
        XCTAssertEqual(controller.workspaces[0].activeTabId, second.id)

        controller.activateTab(atIndex: 2)
        XCTAssertEqual(controller.workspaces[0].activeTabId, third.id)
    }

    func testActivateTab_byIndex_ignoresOutOfRange() {
        let controller = WorkspaceController()
        let originalActiveTabId = controller.workspaces[0].activeTabId

        controller.activateTab(atIndex: 99)
        XCTAssertEqual(controller.workspaces[0].activeTabId, originalActiveTabId)

        controller.activateTab(atIndex: -1)
        XCTAssertEqual(controller.workspaces[0].activeTabId, originalActiveTabId)
    }

    func testCycleToNextTab_wrapsAround() {
        let controller = WorkspaceController()
        let wsId = controller.activeId!
        let second = controller.createTab(in: wsId, name: "docs")
        let first = controller.workspaces[0].tabs[0]

        // Active is first; next → second
        controller.cycleToNextTab()
        XCTAssertEqual(controller.workspaces[0].activeTabId, second.id)

        // Active is second (last); next → wraps to first
        controller.cycleToNextTab()
        XCTAssertEqual(controller.workspaces[0].activeTabId, first.id)
    }

    func testCycleToPrevTab_wrapsAround() {
        let controller = WorkspaceController()
        let wsId = controller.activeId!
        let second = controller.createTab(in: wsId, name: "docs")
        let first = controller.workspaces[0].tabs[0]

        // Active is first; prev → wraps to last (second)
        controller.cycleToPrevTab()
        XCTAssertEqual(controller.workspaces[0].activeTabId, second.id)

        // Active is second; prev → first
        controller.cycleToPrevTab()
        XCTAssertEqual(controller.workspaces[0].activeTabId, first.id)
    }

    func testCycleToNextWorkspace_wrapsAround() {
        let controller = WorkspaceController()
        let ws1Id = controller.activeId!
        let ws2 = controller.create(name: "second")

        XCTAssertEqual(controller.activeId, ws2.id)
        controller.cycleToNextWorkspace()
        XCTAssertEqual(controller.activeId, ws1Id)
        controller.cycleToNextWorkspace()
        XCTAssertEqual(controller.activeId, ws2.id)
    }

    func testRenameTab_appliesValidName() throws {
        let controller = WorkspaceController()
        let wsId = controller.activeId!
        let tab = controller.createTab(in: wsId, name: "old")

        let didChange = try controller.renameTab(tabId: tab.id, in: wsId, to: "build")
        XCTAssertTrue(didChange)
        XCTAssertEqual(controller.workspaces[0].tabs.last?.name, "build")
    }

    func testRenameTab_trimsWhitespace() throws {
        let controller = WorkspaceController()
        let wsId = controller.activeId!
        let tab = controller.createTab(in: wsId, name: "old")

        _ = try controller.renameTab(tabId: tab.id, in: wsId, to: "  docs  ")
        XCTAssertEqual(controller.workspaces[0].tabs.last?.name, "docs")
    }

    func testRenameTab_rejectsEmpty() {
        let controller = WorkspaceController()
        let wsId = controller.activeId!
        let tab = controller.createTab(in: wsId, name: "old")

        XCTAssertThrowsError(try controller.renameTab(tabId: tab.id, in: wsId, to: "   "))
        XCTAssertEqual(controller.workspaces[0].tabs.last?.name, "old", "old name preserved on validation failure")
    }

    func testRenameTab_rejectsTooLong() {
        let controller = WorkspaceController()
        let wsId = controller.activeId!
        let tab = controller.createTab(in: wsId, name: "old")
        let tooLong = String(repeating: "x", count: 41)

        XCTAssertThrowsError(try controller.renameTab(tabId: tab.id, in: wsId, to: tooLong))
        XCTAssertEqual(controller.workspaces[0].tabs.last?.name, "old")
    }

    func testRenameTab_ignoresUnknownTabId() throws {
        let controller = WorkspaceController()
        let wsId = controller.activeId!
        let didChange = try controller.renameTab(tabId: UUID(), in: wsId, to: "ignored")
        XCTAssertFalse(didChange)
    }
}
