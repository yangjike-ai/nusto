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

    func testDefaultTabName_withoutCwd_returnsFallback() {
        let ws = Workspace(name: "alpha")  // cwd defaults to nil
        XCTAssertEqual(WorkspaceTabBar.defaultTabName(for: ws), "tab")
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
}
