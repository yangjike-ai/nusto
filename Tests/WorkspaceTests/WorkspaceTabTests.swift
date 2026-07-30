// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
@testable import Nusto

final class WorkspaceTabTests: XCTestCase {

    func testWorkspaceTab_defaultGroupIsNil() {
        let tab = WorkspaceTab(name: "main")
        XCTAssertNil(tab.groupId)
        XCTAssertEqual(tab.name, "main")
        XCTAssertEqual(tab.paneTree.leafCount, 1)
    }

    func testWorkspaceTab_codableRoundTrip() throws {
        let tab = WorkspaceTab(name: "build", groupId: UUID())
        let data = try JSONEncoder().encode(tab)
        let decoded = try JSONDecoder().decode(WorkspaceTab.self, from: data)
        XCTAssertEqual(decoded, tab)
    }

    func testWorkspaceTabGroup_defaultsCollapsedFalse() {
        let g = WorkspaceTabGroup(name: "build")
        XCTAssertEqual(g.name, "build")
        XCTAssertFalse(g.collapsed)
    }

    func testWorkspaceTabGroup_codableRoundTrip() throws {
        let g = WorkspaceTabGroup(name: "docs", collapsed: true)
        let data = try JSONEncoder().encode(g)
        let decoded = try JSONDecoder().decode(WorkspaceTabGroup.self, from: data)
        XCTAssertEqual(decoded, g)
    }

    func testWorkspace_initCreatesSingleMainTabAsActive() {
        let ws = Workspace(name: "alpha")
        XCTAssertEqual(ws.tabs.count, 1)
        XCTAssertEqual(ws.tabs[0].name, "main")
        XCTAssertEqual(ws.activeTabId, ws.tabs[0].id)
        XCTAssertEqual(ws.tabGroups, [])
    }

    func testWorkspace_activeTabReturnsTheTabMatchingActiveId() {
        var ws = Workspace(name: "alpha")
        let extra = WorkspaceTab(name: "docs")
        ws.tabs.append(extra)
        ws.activeTabId = extra.id
        XCTAssertEqual(ws.activeTab?.id, extra.id)
    }
}
