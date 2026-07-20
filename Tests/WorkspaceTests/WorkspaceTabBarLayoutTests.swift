// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
import Foundation
@testable import Nusto

final class WorkspaceTabBarLayoutTests: XCTestCase {

    func testDefaultTabName_withCwd_returnsAbbreviatedPath() {
        var ws = Workspace(name: "alpha")
        ws.cwd = URL(fileURLWithPath: NSHomeDirectory() + "/work/gitlab/nusto")
        XCTAssertEqual(WorkspaceTabBar.defaultTabName(for: ws), "~/work/gitlab/nusto")
    }

    func testDefaultTabName_withoutCwd_returnsHomeFallback() {
        let ws = Workspace(name: "alpha")  // cwd defaults to nil
        // No workspace cwd → matches where a fresh shell will actually pwd to (~).
        XCTAssertEqual(WorkspaceTabBar.defaultTabName(for: ws), "~")
    }

    func testDefaultTabName_withCwdOutsideHome_returnsFullPath() {
        var ws = Workspace(name: "alpha")
        ws.cwd = URL(fileURLWithPath: "/tmp/somewhere")
        XCTAssertEqual(WorkspaceTabBar.defaultTabName(for: ws), "/tmp/somewhere")
    }

    func testShortcutLabel_validRange() {
        XCTAssertEqual(WorkspaceTabBar.shortcutLabel(forIndex: 0), "⌘1")
        XCTAssertEqual(WorkspaceTabBar.shortcutLabel(forIndex: 8), "⌘9")
    }

    func testShortcutLabel_outOfRange() {
        XCTAssertNil(WorkspaceTabBar.shortcutLabel(forIndex: 9))
        XCTAssertNil(WorkspaceTabBar.shortcutLabel(forIndex: -1))
    }

    // MARK: - perTabWidth

    func testPerTabWidth_oneTab_returnsMax() {
        // 1 tab in 800pt → 800/1 clamped to max 180
        XCTAssertEqual(WorkspaceTabBar.perTabWidth(availableWidth: 800, tabCount: 1), 180, accuracy: 0.5)
    }

    func testPerTabWidth_manyTabsInLargeWindow_returnsMax() {
        // 5 tabs in 1000pt → 1000/5 = 200 clamped to 180
        XCTAssertEqual(WorkspaceTabBar.perTabWidth(availableWidth: 1000, tabCount: 5), 180, accuracy: 0.5)
    }

    func testPerTabWidth_tightFit_returnsEqualShare() {
        // 4 tabs in 500pt → 125 each (between 60 and 180)
        XCTAssertEqual(WorkspaceTabBar.perTabWidth(availableWidth: 500, tabCount: 4), 125, accuracy: 0.5)
    }

    func testPerTabWidth_overflowingShrinks_returnsMin() {
        // 10 tabs in 400pt → 40 each clamped UP to min 60
        XCTAssertEqual(WorkspaceTabBar.perTabWidth(availableWidth: 400, tabCount: 10), 60, accuracy: 0.5)
    }

    func testPerTabWidth_zeroCount_returnsMin() {
        // Edge: 0 tabs (transient state during workspace creation)
        XCTAssertEqual(WorkspaceTabBar.perTabWidth(availableWidth: 800, tabCount: 0), 60, accuracy: 0.5)
    }

    // MARK: - needsGalleryScroll

    func testNeedsGalleryScroll_falseWhenTabsFitAtMin() {
        // 5 tabs * 60 = 300 < 500 → no scroll
        XCTAssertFalse(WorkspaceTabBar.needsGalleryScroll(availableWidth: 500, tabCount: 5))
    }

    func testNeedsGalleryScroll_trueWhenMinTotalExceedsAvailable() {
        // 10 tabs * 60 = 600 > 500 → scroll
        XCTAssertTrue(WorkspaceTabBar.needsGalleryScroll(availableWidth: 500, tabCount: 10))
    }

    func testNeedsGalleryScroll_falseWhenZeroTabs() {
        XCTAssertFalse(WorkspaceTabBar.needsGalleryScroll(availableWidth: 500, tabCount: 0))
    }

    // MARK: - floatingLeadingInset (P2.5)

    func testFloatingLeadingInset_isCornerPad() {
        // 4pt cosmetic pad so the first tab doesn't crowd the window's
        // rounded corner (owner-approved, plan Task 1 step 1.5). Both chrome
        // modes use the same inset.
        XCTAssertEqual(WorkspaceTabBar.floatingLeadingInset, 4)
    }
}
