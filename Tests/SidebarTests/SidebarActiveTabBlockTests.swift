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

final class TabIconResolverTests: XCTestCase {

    private func shell(id: UUID = UUID()) -> PaneItem {
        PaneItem(pane: Pane(id: id, kind: .terminal, title: "t"), aiKind: nil, cwd: nil)
    }

    private func ai(id: UUID = UUID(), kind: AIKind = .claudeCode) -> PaneItem {
        PaneItem(pane: Pane(id: id, kind: .terminal, title: "t"), aiKind: kind, cwd: nil)
    }

    private func browser(id: UUID = UUID()) -> PaneItem {
        PaneItem(pane: Pane(id: id, kind: .browser, title: "b"), aiKind: nil, cwd: nil)
    }

    func testResolve_emptyTab_fallsBackToTerminal() {
        XCTAssertEqual(TabIconResolver.resolve(items: [], focusedPaneId: nil), .terminal)
    }

    func testResolve_focusedPaneWins() {
        let shellId = UUID()
        let aiId = UUID()
        // AI pane exists but the focused pane is the shell → terminal icon.
        XCTAssertEqual(
            TabIconResolver.resolve(items: [ai(id: aiId), shell(id: shellId)], focusedPaneId: shellId),
            .terminal
        )
    }

    func testResolve_noFocus_firstAiPaneWins() {
        XCTAssertEqual(
            TabIconResolver.resolve(items: [shell(), ai()], focusedPaneId: nil),
            .ai(.claudeCode)
        )
    }

    func testResolve_noAi_firstPaneKindWins() {
        XCTAssertEqual(
            TabIconResolver.resolve(items: [browser(), shell()], focusedPaneId: nil),
            .browser
        )
        XCTAssertEqual(
            TabIconResolver.resolve(items: [shell(), browser()], focusedPaneId: nil),
            .terminal
        )
    }

    func testResolve_staleFocusId_ignored() {
        // A focus id that isn't in the tab must not hide the AI icon.
        XCTAssertEqual(
            TabIconResolver.resolve(items: [shell(), ai()], focusedPaneId: UUID()),
            .ai(.claudeCode)
        )
    }
}
