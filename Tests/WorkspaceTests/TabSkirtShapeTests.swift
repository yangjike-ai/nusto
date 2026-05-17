// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
import SwiftUI
@testable import Nusto

final class TabSkirtShapeTests: XCTestCase {

    private let W: CGFloat = 14
    private var box: CGRect { CGRect(x: 0, y: 0, width: W, height: W) }

    /// Leading-side lens fills the bottom-right wedge (closer to the spot).
    func testLeadingFill_containsPointNearBottomRightCorner() {
        let p = TabSkirt(side: .leading, role: .fill).path(in: box)
        // (12.6, 12.6) — far from the outer-upper corner (0, 0), inside the lens
        XCTAssertTrue(p.contains(CGPoint(x: 12.6, y: 12.6)))
    }

    func testLeadingFill_excludesPointNearOuterCorner() {
        let p = TabSkirt(side: .leading, role: .fill).path(in: box)
        // (1.4, 1.4) — near (0, 0), inside the mask arc, NOT in the lens
        XCTAssertFalse(p.contains(CGPoint(x: 1.4, y: 1.4)))
    }

    /// Trailing-side lens fills the bottom-left wedge (mirror).
    func testTrailingFill_containsPointNearBottomLeftCorner() {
        let p = TabSkirt(side: .trailing, role: .fill).path(in: box)
        XCTAssertTrue(p.contains(CGPoint(x: 1.4, y: 12.6)))
    }

    func testTrailingFill_excludesPointNearOuterCorner() {
        let p = TabSkirt(side: .trailing, role: .fill).path(in: box)
        XCTAssertFalse(p.contains(CGPoint(x: 12.6, y: 1.4)))
    }

    /// Stroke role yields an OPEN path (the bare arc). SwiftUI's Path.contains
    /// implicitly closes open subpaths for hit-testing, so we verify a point
    /// in the bottom-right corner — outside the arc's implicit closure — is
    /// not contained, while confirming the path is non-empty.
    func testStroke_isOpenPath() {
        let p = TabSkirt(side: .leading, role: .stroke).path(in: box)
        // (12.6, 12.6) is in the bottom-right, well outside the arc's implicit
        // closure (which hugs the top-right wedge from (W,0) to (0,W)).
        XCTAssertFalse(p.contains(CGPoint(x: 12.6, y: 12.6)))
        XCTAssertFalse(p.isEmpty)  // sanity: path exists, just not the fill shape
    }
}
