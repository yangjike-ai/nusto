// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
@testable import Nusto

final class SidebarActiveTabBlockTests: XCTestCase {

    private func makePaneItem() -> PaneItem {
        PaneItem(pane: Pane(kind: .terminal, title: "t"), aiKind: nil, cwd: nil)
    }

    // I4.4 — global vs local emphasis decision

    func testEmphasis_globallyActiveWorkspace_isGlobal() {
        XCTAssertEqual(SidebarActiveTabBlock.emphasis(isGloballyActive: true), .global)
    }

    func testEmphasis_locallyActiveTabInInactiveWorkspace_isLocal() {
        XCTAssertEqual(SidebarActiveTabBlock.emphasis(isGloballyActive: false), .local)
    }

    func testAccentBar_onlyWhenGlobal() {
        XCTAssertTrue(SidebarActiveTabBlock.showsAccentBar(isGloballyActive: true))
        XCTAssertFalse(SidebarActiveTabBlock.showsAccentBar(isGloballyActive: false))
    }

    // I4.8 — empty hint branch

    func testEmptyHint_shownWhenNoPaneItems() {
        XCTAssertTrue(SidebarActiveTabBlock.showsEmptyHint(paneItems: []))
    }

    func testEmptyHint_hiddenWhenPaneItemsExist() {
        XCTAssertFalse(SidebarActiveTabBlock.showsEmptyHint(paneItems: [makePaneItem()]))
    }
}
