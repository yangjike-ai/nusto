// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
@testable import Nusto

final class SidebarActiveTabBlockTests: XCTestCase {

    private func makePaneItem() -> PaneItem {
        PaneItem(pane: Pane(kind: .terminal, title: "t"), aiKind: nil, cwd: nil)
    }

    // I4.8 — empty hint branch

    func testEmptyHint_shownWhenNoPaneItems() {
        XCTAssertTrue(SidebarActiveTabBlock.showsEmptyHint(paneItems: []))
    }

    func testEmptyHint_hiddenWhenPaneItemsExist() {
        XCTAssertFalse(SidebarActiveTabBlock.showsEmptyHint(paneItems: [makePaneItem()]))
    }
}
