// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
import SwiftUI
@testable import Nusto

final class WorkspaceTabBarAnimationTests: XCTestCase {

    func testStandard_constantsMatchSpec() {
        XCTAssertEqual(WorkspaceTabBarAnimation.controlPoints.0, 0.55, accuracy: 0.001)
        XCTAssertEqual(WorkspaceTabBarAnimation.controlPoints.1, 0.05, accuracy: 0.001)
        XCTAssertEqual(WorkspaceTabBarAnimation.controlPoints.2, 0.25, accuracy: 0.001)
        XCTAssertEqual(WorkspaceTabBarAnimation.controlPoints.3, 1.00, accuracy: 0.001)
        XCTAssertEqual(WorkspaceTabBarAnimation.duration, 0.18, accuracy: 0.001)
    }
}
