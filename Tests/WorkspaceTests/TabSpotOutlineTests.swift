// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
import SwiftUI
@testable import Nusto

final class TabSpotOutlineTests: XCTestCase {

    private let W: CGFloat = 110
    private let H: CGFloat = 31
    private var box: CGRect { CGRect(x: 0, y: 0, width: W, height: H) }

    /// The outline path is OPEN (no bottom edge, no closeSubpath).
    /// SwiftUI's `Path.contains` implicitly closes open paths, so a
    /// point deep in the visible spot area should test as contained
    /// (closure includes the bottom), but the path's own bounding
    /// box should reflect a real top-left to bottom-right rect.
    func testOutline_pathHasCorrectBoundingRect() {
        let p = TabSpotOutline(topLeadingRadius: 12, topTrailingRadius: 8).path(in: box)
        XCTAssertFalse(p.isEmpty)
        let bounds = p.boundingRect
        XCTAssertEqual(bounds.minX, 0, accuracy: 0.5)
        XCTAssertEqual(bounds.minY, 0, accuracy: 0.5)
        XCTAssertEqual(bounds.maxX, W, accuracy: 0.5)
        // Bottom endpoints are at y = H (the line stops there, not a closed edge)
        XCTAssertEqual(bounds.maxY, H, accuracy: 0.5)
    }

    /// Different radii produce different paths (sanity check that the
    /// parameters are actually being used).
    func testOutline_differentRadiiProduceDifferentPaths() {
        let p12 = TabSpotOutline(topLeadingRadius: 12, topTrailingRadius: 8).path(in: box)
        let p8  = TabSpotOutline(topLeadingRadius: 8,  topTrailingRadius: 8).path(in: box)
        // Use a coarse signature: compare CG path data length (different commands).
        XCTAssertNotEqual(p12.description, p8.description)
    }

    /// Symmetric radii (12, 12) produce a symmetric path.
    func testOutline_symmetricRadiiAreSymmetric() {
        let p = TabSpotOutline(topLeadingRadius: 12, topTrailingRadius: 12).path(in: box)
        // The path should start near (0, 12) [start of left arc] or similar
        // and end at (W, H) [bottom-right end of right vertical]. Test that
        // the bounding rect's centre x is W/2 ± 0.5 (no leftward/rightward bias).
        let mid = p.boundingRect.midX
        XCTAssertEqual(mid, W / 2, accuracy: 0.5)
    }

    /// When skirts are present, the vertical edges stop short so the outline
    /// doesn't create a Y-junction "line head" where it meets the skirt arc.
    func testOutline_shortensLeftEdgeWhenLeadingSkirtPresent() {
        let pNoSkirt   = TabSpotOutline(topLeadingRadius: 12, topTrailingRadius: 8, leadingSkirtRadius: 0,  trailingSkirtRadius: 0).path(in: box)
        // Both skirts present: both edges stop at H - 14, so maxY = H - 14.
        let pWithSkirt = TabSpotOutline(topLeadingRadius: 12, topTrailingRadius: 8, leadingSkirtRadius: 14, trailingSkirtRadius: 14).path(in: box)
        // No skirt: outline ends at (0, H) and (W, H). maxY = H.
        XCTAssertEqual(pNoSkirt.boundingRect.maxY, H, accuracy: 0.5)
        // Both skirts: outline ends at (0, H - 14) and (W, H - 14). maxY = H - 14.
        XCTAssertEqual(pWithSkirt.boundingRect.maxY, H - 14, accuracy: 0.5)
    }
}
