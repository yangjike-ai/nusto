// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
import SwiftUI
@testable import Nusto

final class TabSkirtShapeTests: XCTestCase {

    private let W: CGFloat = 14
    private var box: CGRect { CGRect(x: 0, y: 0, width: W, height: W) }

    /// P2: skirts are stroke-only — the shape yields an OPEN path (the bare
    /// arc). SwiftUI's Path.contains implicitly closes open subpaths for
    /// hit-testing, so we verify a point in the bottom-right corner —
    /// outside the arc's implicit closure — is not contained, while
    /// confirming the path is non-empty.
    func testLeading_isOpenPath() {
        let p = TabSkirt(side: .leading).path(in: box)
        // (12.6, 12.6) is in the bottom-right, well outside the arc's implicit
        // closure (which hugs the top-right wedge from (W,0) to (0,W)).
        XCTAssertFalse(p.contains(CGPoint(x: 12.6, y: 12.6)))
        XCTAssertFalse(p.isEmpty)  // sanity: path exists, just not the fill shape
    }

    /// Mirror check for the trailing side: the bottom-left corner is outside
    /// the trailing arc's implicit closure.
    func testTrailing_isOpenPath() {
        let p = TabSkirt(side: .trailing).path(in: box)
        XCTAssertFalse(p.contains(CGPoint(x: 1.4, y: 12.6)))
        XCTAssertFalse(p.isEmpty)
    }
}
