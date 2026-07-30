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
@testable import Nusto

@MainActor
final class WorkspaceControllerTests: XCTestCase {
    func testCreateWorkspace_appendsToList() {
        let ctrl = WorkspaceController()
        let initial = ctrl.workspaces.count
        let new = ctrl.create(name: "Project A")
        XCTAssertEqual(ctrl.workspaces.count, initial + 1)
        XCTAssertEqual(ctrl.workspaces.last?.id, new.id)
    }

    func testCreateWorkspace_becomesActive() {
        let ctrl = WorkspaceController()
        let new = ctrl.create(name: "Project A")
        XCTAssertEqual(ctrl.activeId, new.id)
    }

    func testCloseWorkspace_focusesNeighbor() {
        let ctrl = WorkspaceController()
        let a = ctrl.create(name: "A")
        let b = ctrl.create(name: "B")
        ctrl.activate(id: a.id)
        let closedPaneIds = ctrl.close(id: a.id)
        XCTAssertEqual(ctrl.activeId, b.id)
        XCTAssertEqual(Set(closedPaneIds), Set(a.tabs.flatMap { $0.paneTree.allPaneIds }))
    }

    func testCloseLastWorkspace_createsReplacement() {
        let ctrl = WorkspaceController()
        ctrl.workspaces.forEach { ctrl.close(id: $0.id) }
        XCTAssertEqual(ctrl.workspaces.count, 1, "Should always keep at least 1 workspace")
    }

    func testRename_updatesName() {
        let ctrl = WorkspaceController()
        let ws = ctrl.create(name: "old")
        try? ctrl.rename(id: ws.id, to: "new")
        XCTAssertEqual(ctrl.workspaces.first(where: { $0.id == ws.id })?.name, "new")
    }

    func testRename_rejectsInvalidName() {
        let ctrl = WorkspaceController()
        let ws = ctrl.create(name: "ok")
        XCTAssertThrowsError(try ctrl.rename(id: ws.id, to: ""))
    }

    func testRenameTab_updatesTabName() {
        let ctrl = WorkspaceController()
        let ws = ctrl.create(name: "ws")
        let tabId = ws.tabs[0].id
        try? ctrl.renameTab(tabId: tabId, in: ws.id, to: "renamed-tab")
        let updated = ctrl.workspaces.first(where: { $0.id == ws.id })?
            .tabs.first(where: { $0.id == tabId })
        XCTAssertEqual(updated?.name, "renamed-tab")
    }

    func testRenameTab_rejectsInvalidName() {
        let ctrl = WorkspaceController()
        let ws = ctrl.create(name: "ws")
        XCTAssertThrowsError(try ctrl.renameTab(tabId: ws.tabs[0].id, in: ws.id, to: "   "))
    }

    /// I3: a workspace with a single tab renamed via the top tab bar must
    /// see the new name in the sidebar's data source (`ws.activeTab`) on
    /// the same mutation — the sidebar's active block reads the tab name
    /// directly, so no sync logic is needed.
    func testRenameTab_singleTabWorkspace_activeTabReflectsNewName() {
        let ctrl = WorkspaceController()
        let ws = ctrl.create(name: "ws")
        XCTAssertEqual(ws.tabs.count, 1)
        try? ctrl.renameTab(tabId: ws.tabs[0].id, in: ws.id, to: "paper-trading")
        XCTAssertEqual(
            ctrl.workspaces.first(where: { $0.id == ws.id })?.activeTab?.name,
            "paper-trading"
        )
    }

    /// Remote's tab_name source: the lookup must read the live tab object so
    /// a rename is visible on the next call without any re-registration.
    func testTabNameContainingPaneId_resolvesLiveAndReflectsRename() {
        let ctrl = WorkspaceController()
        let ws = ctrl.create(name: "ws")
        let tabId = ws.tabs[0].id
        let originalName = ws.tabs[0].name
        let paneId = ws.tabs[0].paneTree.allPaneIds[0]

        XCTAssertEqual(ctrl.tabName(containingPaneId: paneId), originalName)

        try? ctrl.renameTab(tabId: tabId, in: ws.id, to: "live-name")
        XCTAssertEqual(ctrl.tabName(containingPaneId: paneId), "live-name")
        XCTAssertNil(ctrl.tabName(containingPaneId: UUID()))
    }

    func testReorder_movesByIndex() {
        let ctrl = WorkspaceController()
        let a = ctrl.create(name: "A")
        let b = ctrl.create(name: "B")
        ctrl.reorder(id: b.id, to: 0)
        XCTAssertEqual(ctrl.workspaces.first?.id, b.id)
    }

    func testSplitDoesNotDisposeExistingPaneIds() {
        let ctrl = WorkspaceController()
        guard let workspaceId = ctrl.activeId,
              let workspace = ctrl.workspaces.first(where: { $0.id == workspaceId }),
              let originalPaneId = workspace.activeTab?.paneTree.focusedPaneId
        else {
            XCTFail("Expected initial workspace and focused pane")
            return
        }

        ctrl.splitFocusedRight(in: workspaceId)

        let updated = ctrl.workspaces.first(where: { $0.id == workspaceId })
        XCTAssertTrue(updated?.activeTab?.paneTree.allPaneIds.contains(originalPaneId) == true)
        XCTAssertEqual(updated?.activeTab?.paneTree.leafCount, 2)
    }

    func testCloseFocusedPaneRemovesOnePaneIdFromTree() {
        let ctrl = WorkspaceController()
        guard let workspaceId = ctrl.activeId else {
            XCTFail("Expected initial workspace")
            return
        }

        ctrl.splitFocusedRight(in: workspaceId)
        let before = ctrl.workspaces.first(where: { $0.id == workspaceId })?.activeTab?.paneTree.leafCount
        let closedPaneId = ctrl.closeFocusedPane(in: workspaceId)
        let after = ctrl.workspaces.first(where: { $0.id == workspaceId })?.activeTab?.paneTree.leafCount

        XCTAssertNotNil(closedPaneId)
        XCTAssertEqual(before, 2)
        XCTAssertEqual(after, 1)
    }

    func testCloseFocusedPaneWithSinglePaneDoesNotDisposeTreePane() {
        let ctrl = WorkspaceController()
        guard let workspaceId = ctrl.activeId,
              let workspace = ctrl.workspaces.first(where: { $0.id == workspaceId }),
              let originalPaneId = workspace.activeTab?.paneTree.focusedPaneId
        else {
            XCTFail("Expected initial workspace and focused pane")
            return
        }

        let closedPaneId = ctrl.closeFocusedPane(in: workspaceId)

        let updated = ctrl.workspaces.first(where: { $0.id == workspaceId })
        XCTAssertNil(closedPaneId)
        XCTAssertEqual(updated?.activeTab?.paneTree.leafCount, 1)
        XCTAssertEqual(updated?.activeTab?.paneTree.focusedPaneId, originalPaneId)
    }

    func testFindWorkspaceMatchingCwd_returnsExactMatch() {
        let ctrl = WorkspaceController()
        let url = URL(fileURLWithPath: "/tmp/nusto-find-a")
        _ = ctrl.create(name: "A", cwd: url)
        let other = URL(fileURLWithPath: "/tmp/nusto-find-b")
        _ = ctrl.create(name: "B", cwd: other)
        XCTAssertEqual(ctrl.findWorkspace(matchingCwd: url)?.name, "A")
    }

    func testFindWorkspaceMatchingCwd_returnsNilWhenNoneMatch() {
        let ctrl = WorkspaceController()
        _ = ctrl.create(name: "X", cwd: URL(fileURLWithPath: "/tmp/x"))
        XCTAssertNil(ctrl.findWorkspace(matchingCwd: URL(fileURLWithPath: "/tmp/y")))
    }

    func testFindWorkspaceMatchingCwd_collapsesSymlinkVariants() throws {
        // /tmp on macOS is a symlink to /private/tmp. URLs that point at the
        // same canonical path (after resolvingSymlinksInPath) must collapse.
        // resolvingSymlinksInPath only resolves /tmp on macOS when the path
        // actually exists on disk — the directory creation below is required
        // for canonicalizeCwd to collapse the two URL forms.
        let dir = URL(fileURLWithPath: "/tmp/nusto-find-symlink")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let ctrl = WorkspaceController()
        _ = ctrl.create(name: "S", cwd: dir)
        let viaPrivate = URL(fileURLWithPath: "/private/tmp/nusto-find-symlink")
        XCTAssertEqual(ctrl.findWorkspace(matchingCwd: viaPrivate)?.name, "S")
    }

    func testFindWorkspaceMatchingCwd_picksMostRecentOnCollision() {
        let ctrl = WorkspaceController()
        let url = URL(fileURLWithPath: "/tmp/nusto-find-collide")
        _ = ctrl.create(name: "old", cwd: url)
        _ = ctrl.create(name: "new", cwd: url)
        XCTAssertEqual(ctrl.findWorkspace(matchingCwd: url)?.name, "new")
    }

    func testSplitFocusedRightWithCwd_threadsCwdToNewPane() {
        let ctrl = WorkspaceController()
        guard let workspaceId = ctrl.activeId else {
            return XCTFail("Expected initial workspace")
        }
        let originalIds = Set(
            ctrl.workspaces.first(where: { $0.id == workspaceId })?
                .activeTab?.paneTree.allPaneIds ?? []
        )
        ctrl.splitFocusedRight(in: workspaceId, cwd: URL(fileURLWithPath: "/tmp/nusto-split"))
        let updated = ctrl.workspaces.first(where: { $0.id == workspaceId })!
        let newId = updated.activeTab?.paneTree.allPaneIds.first { !originalIds.contains($0) }
        XCTAssertNotNil(newId)
        var foundCwd: String?
        var tree = updated.activeTab!.paneTree
        tree.updateLeaves { pane in
            if pane.id == newId { foundCwd = pane.cwd }
            return pane
        }
        XCTAssertEqual(foundCwd, "/tmp/nusto-split")
    }

    func testSpawnBrowserPaneSplitsAndAddsBrowser() {
        let ctrl = WorkspaceController()
        guard let wsId = ctrl.activeId,
              let terminalId = ctrl.workspaces.first(where: { $0.id == wsId })?.activeTab?.paneTree.focusedPaneId
        else { XCTFail("Expected initial pane"); return }

        let newId = ctrl.spawnBrowserPane(near: terminalId, url: "https://example.com")

        XCTAssertNotNil(newId)
        let updated = ctrl.workspaces.first(where: { $0.id == wsId })
        XCTAssertEqual(updated?.activeTab?.paneTree.leafCount, 2)
        // Find the new browser leaf.
        let panes = collectPanes(in: updated!.activeTab!.paneTree.root)
        let browser = panes.first(where: { $0.id == newId })
        XCTAssertEqual(browser?.kind, .browser)
        XCTAssertEqual(browser?.browser?.url, "https://example.com")
        XCTAssertEqual(browser?.browser?.owner, .free)
        XCTAssertEqual(updated?.activeTab?.paneTree.focusedPaneId, newId)
    }

    func testSpawnBrowserPaneWithAgentOwner() {
        let ctrl = WorkspaceController()
        let sid = UUID()
        guard let wsId = ctrl.activeId,
              let terminalId = ctrl.workspaces.first(where: { $0.id == wsId })?.activeTab?.paneTree.focusedPaneId
        else { XCTFail("Expected initial pane"); return }

        let newId = ctrl.spawnBrowserPane(near: terminalId, url: "https://x", owner: .agent(sid))

        let updated = ctrl.workspaces.first(where: { $0.id == wsId })
        let panes = collectPanes(in: updated!.activeTab!.paneTree.root)
        let browser = panes.first(where: { $0.id == newId })
        XCTAssertEqual(browser?.browser?.owner, .agent(sid))
    }

    func testSpawnBrowserPaneReturnsNilForUnknownNear() {
        let ctrl = WorkspaceController()
        XCTAssertNil(ctrl.spawnBrowserPane(near: UUID()))
    }

    func testUpdatePaneBrowserOwner_handsFreeBrowserToAgent() {
        let sid = UUID()
        let browserPane = Pane(
            kind: .browser,
            browser: .init(url: "https://example.com", owner: .free)
        )
        var ws = Workspace(name: "ws")
        ws.tabs[0].paneTree = PaneTree(.leaf(browserPane))
        let ctrl = WorkspaceController(initial: [ws])

        ctrl.updatePaneBrowserOwner(paneId: browserPane.id, owner: .agent(sid))

        let updated = ctrl.workspaces.first?.activeTab?.paneTree.root
        guard case .leaf(let p) = updated else {
            XCTFail("Expected single leaf"); return
        }
        XCTAssertEqual(p.browser?.owner, .agent(sid))
        XCTAssertEqual(p.browser?.url, "https://example.com")
    }

    func testUpdatePaneBrowserOwner_releasesAgentOwnedBrowser() {
        let sid = UUID()
        let browserPane = Pane(
            kind: .browser,
            browser: .init(url: "https://x", owner: .agent(sid))
        )
        var ws = Workspace(name: "ws")
        ws.tabs[0].paneTree = PaneTree(.leaf(browserPane))
        let ctrl = WorkspaceController(initial: [ws])

        ctrl.updatePaneBrowserOwner(paneId: browserPane.id, owner: .free)

        let updated = ctrl.workspaces.first?.activeTab?.paneTree.root
        guard case .leaf(let p) = updated else {
            XCTFail("Expected single leaf"); return
        }
        XCTAssertEqual(p.browser?.owner, .free)
    }

    func testUpdatePaneBrowserOwner_ignoresTerminalPanes() {
        let ctrl = WorkspaceController()
        guard let wsId = ctrl.activeId,
              let paneId = ctrl.workspaces.first(where: { $0.id == wsId })?.activeTab?.paneTree.focusedPaneId
        else { XCTFail("Expected initial pane"); return }

        ctrl.updatePaneBrowserOwner(paneId: paneId, owner: .agent(UUID()))

        let pane = ctrl.workspaces.first?.activeTab?.paneTree.root
        guard case .leaf(let p) = pane else { XCTFail("Expected leaf"); return }
        XCTAssertNil(p.browser, "Terminal panes should not gain browser state")
    }

    // MARK: - Cascade close (Task 19)

    func testBondedBrowserIds_returnsAgentOwnedBrowsers() {
        let ctrl = WorkspaceController()
        guard let wsId = ctrl.activeId,
              let terminalId = ctrl.workspaces.first(where: { $0.id == wsId })?.activeTab?.paneTree.focusedPaneId
        else { XCTFail("Expected initial pane"); return }

        let bondedId = ctrl.spawnBrowserPane(near: terminalId, owner: .agent(terminalId))
        let freeId = ctrl.spawnBrowserPane(near: terminalId, owner: .free)

        let bonded = ctrl.bondedBrowserIds(forTerminalPane: terminalId)
        XCTAssertEqual(bonded, [bondedId])
        XCTAssertFalse(bonded.contains(freeId ?? UUID()))
    }

    func testBondedBrowserIds_emptyForUnknownTerminal() {
        let ctrl = WorkspaceController()
        XCTAssertTrue(ctrl.bondedBrowserIds(forTerminalPane: UUID()).isEmpty)
    }

    func testShouldConfirmCascadeClose_falseWhenBondedBrowserHasEmptyURL() {
        let ctrl = WorkspaceController()
        guard let wsId = ctrl.activeId,
              let terminalId = ctrl.workspaces.first(where: { $0.id == wsId })?.activeTab?.paneTree.focusedPaneId
        else { XCTFail("Expected initial pane"); return }

        _ = ctrl.spawnBrowserPane(near: terminalId, url: "", owner: .agent(terminalId))

        XCTAssertFalse(ctrl.shouldConfirmCascadeClose(forTerminalPane: terminalId))
    }

    func testShouldConfirmCascadeClose_trueWhenBondedBrowserHasNavigated() {
        let ctrl = WorkspaceController()
        guard let wsId = ctrl.activeId,
              let terminalId = ctrl.workspaces.first(where: { $0.id == wsId })?.activeTab?.paneTree.focusedPaneId
        else { XCTFail("Expected initial pane"); return }

        _ = ctrl.spawnBrowserPane(near: terminalId, url: "https://example.com", owner: .agent(terminalId))

        XCTAssertTrue(ctrl.shouldConfirmCascadeClose(forTerminalPane: terminalId))
    }

    func testShouldConfirmCascadeClose_ignoresFreeBrowsers() {
        let ctrl = WorkspaceController()
        guard let wsId = ctrl.activeId,
              let terminalId = ctrl.workspaces.first(where: { $0.id == wsId })?.activeTab?.paneTree.focusedPaneId
        else { XCTFail("Expected initial pane"); return }

        _ = ctrl.spawnBrowserPane(near: terminalId, url: "https://example.com", owner: .free)

        XCTAssertFalse(ctrl.shouldConfirmCascadeClose(forTerminalPane: terminalId))
    }

    private func collectPanes(in node: PaneNode) -> [Pane] {
        switch node {
        case .leaf(let p): return [p]
        case .split(_, _, _, let l, let r):
            return collectPanes(in: l) + collectPanes(in: r)
        }
    }

    // MARK: - openOrFocusBondedBrowser

    func testOpenOrFocusBondedBrowser_spawnsAndBondsWhenWorkspaceHasNoBrowser() {
        let ctrl = WorkspaceController()
        let sid = UUID()
        guard let wsId = ctrl.activeId,
              let terminalId = ctrl.workspaces.first(where: { $0.id == wsId })?.activeTab?.paneTree.focusedPaneId
        else { XCTFail("Expected initial pane"); return }

        let resultId = ctrl.openOrFocusBondedBrowser(near: terminalId, sessionId: sid)

        XCTAssertNotNil(resultId)
        let updated = ctrl.workspaces.first(where: { $0.id == wsId })
        XCTAssertEqual(updated?.activeTab?.paneTree.leafCount, 2, "should have spawned a new browser pane")
        let panes = collectPanes(in: updated!.activeTab!.paneTree.root)
        let browser = panes.first(where: { $0.kind == .browser })
        XCTAssertEqual(browser?.id, resultId)
        XCTAssertEqual(browser?.browser?.owner, .agent(sid))
        XCTAssertEqual(updated?.activeTab?.paneTree.focusedPaneId, resultId)
    }

    func testOpenOrFocusBondedBrowser_adoptsFreeBrowserAndFocuses() {
        let sid = UUID()
        let terminalPane = Pane(kind: .terminal)
        let freeBrowser = Pane(
            kind: .browser,
            browser: .init(url: "https://example.com", owner: .free)
        )
        var ws = Workspace(name: "ws")
        var tree = PaneTree(.leaf(terminalPane))
        tree.splitRight(of: terminalPane.id, with: freeBrowser)
        ws.tabs[0].paneTree = tree
        let ctrl = WorkspaceController(initial: [ws])

        let resultId = ctrl.openOrFocusBondedBrowser(near: terminalPane.id, sessionId: sid)

        XCTAssertEqual(resultId, freeBrowser.id, "should return existing free browser id")
        let updated = ctrl.workspaces.first
        XCTAssertEqual(updated?.activeTab?.paneTree.leafCount, 2, "no new pane spawned")
        let panes = collectPanes(in: updated!.activeTab!.paneTree.root)
        let bonded = panes.first(where: { $0.id == freeBrowser.id })
        XCTAssertEqual(bonded?.browser?.owner, .agent(sid), "free browser adopted by agent")
        XCTAssertEqual(updated?.activeTab?.paneTree.focusedPaneId, freeBrowser.id, "focus moves to adopted browser")
    }

    func testOpenOrFocusBondedBrowser_focusesAlreadyBondedBrowser() {
        let sid = UUID()
        let terminalPane = Pane(kind: .terminal)
        let bondedBrowser = Pane(
            kind: .browser,
            browser: .init(url: "https://x", owner: .agent(sid))
        )
        var ws = Workspace(name: "ws")
        var tree = PaneTree(.leaf(terminalPane))
        tree.splitRight(of: terminalPane.id, with: bondedBrowser)
        ws.tabs[0].paneTree = tree
        let ctrl = WorkspaceController(initial: [ws])

        let resultId = ctrl.openOrFocusBondedBrowser(near: terminalPane.id, sessionId: sid)

        XCTAssertEqual(resultId, bondedBrowser.id, "should return existing bonded browser id")
        let updated = ctrl.workspaces.first
        XCTAssertEqual(updated?.activeTab?.paneTree.leafCount, 2, "no new pane spawned")
        XCTAssertEqual(updated?.activeTab?.paneTree.focusedPaneId, bondedBrowser.id, "focus moves to bonded browser")
    }

    func testOpenOrFocusBondedBrowser_returnsNilForUnknownNear() {
        let ctrl = WorkspaceController()
        XCTAssertNil(ctrl.openOrFocusBondedBrowser(near: UUID(), sessionId: UUID()))
    }

    // MARK: - setSplitRatio

    func testSetSplitRatio_updatesWorkspaceModel() {
        let ctrl = WorkspaceController()
        let ws = ctrl.workspaces[0]
        // Create a split so a divider exists.
        ctrl.splitFocusedRight(in: ws.id)
        guard case .split(let splitId, _, let before, _, _) = ctrl.workspaces[0].activeTab?.paneTree.root else {
            XCTFail(); return
        }
        XCTAssertEqual(before, 0.5)

        ctrl.setSplitRatio(in: ws.id, splitId: splitId, to: 0.7)

        guard case .split(_, _, let after, _, _) = ctrl.workspaces[0].activeTab?.paneTree.root else {
            XCTFail(); return
        }
        XCTAssertEqual(after, 0.7, accuracy: 1e-9)
    }

    func testSetSplitRatio_unknownWorkspaceIsNoOp() {
        let ctrl = WorkspaceController()
        let ws = ctrl.workspaces[0]
        ctrl.splitFocusedRight(in: ws.id)
        guard case .split(let splitId, _, let before, _, _) = ctrl.workspaces[0].activeTab?.paneTree.root else {
            XCTFail(); return
        }

        ctrl.setSplitRatio(in: UUID(), splitId: splitId, to: 0.2)

        guard case .split(_, _, let after, _, _) = ctrl.workspaces[0].activeTab?.paneTree.root else {
            XCTFail(); return
        }
        XCTAssertEqual(before, after)
    }

    func testSetSplitRatio_unknownSplitIdIsNoOp() {
        let ctrl = WorkspaceController()
        let ws = ctrl.workspaces[0]
        ctrl.splitFocusedRight(in: ws.id)
        guard case .split(_, _, let before, _, _) = ctrl.workspaces[0].activeTab?.paneTree.root else {
            XCTFail(); return
        }

        ctrl.setSplitRatio(in: ws.id, splitId: UUID(), to: 0.2)

        guard case .split(_, _, let after, _, _) = ctrl.workspaces[0].activeTab?.paneTree.root else {
            XCTFail(); return
        }
        XCTAssertEqual(before, after)
    }
}
