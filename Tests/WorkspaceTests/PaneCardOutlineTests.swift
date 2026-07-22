// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
import SwiftUI
@testable import Nusto

final class PaneCardOutlineTests: XCTestCase {

    // MARK: - ContentView.cardGapRect (P2.3, P2.4, P2.10)

    func testCardGapRect_noSpot_returnsNil() {
        XCTAssertNil(ContentView.cardGapRect(
            spotFrame: nil, activeIndex: 0, tabCount: 1,
            containerWidth: 800, scrollOffset: 0
        ))
    }

    func testCardGapRect_firstTab_extendsOnlyTrailing() {
        // Spot [0, 180]; first of 3 → no leading skirt, trailing skirt 14.
        let gap = ContentView.cardGapRect(
            spotFrame: CGRect(x: 0, y: 1, width: 180, height: 31),
            activeIndex: 0, tabCount: 3, containerWidth: 800, scrollOffset: 0
        )
        XCTAssertEqual(gap?.minX ?? -1, 0, accuracy: 0.01)
        XCTAssertEqual(gap?.width ?? -1, 194, accuracy: 0.01)
    }

    func testCardGapRect_middleTab_extendsBothSidesBySkirtRadius() {
        // Spot [180, 360] → gap [166, 374].
        let gap = ContentView.cardGapRect(
            spotFrame: CGRect(x: 180, y: 1, width: 180, height: 31),
            activeIndex: 1, tabCount: 3, containerWidth: 800, scrollOffset: 0
        )
        XCTAssertEqual(gap?.minX ?? -1, 166, accuracy: 0.01)
        XCTAssertEqual(gap?.width ?? -1, 208, accuracy: 0.01)
    }

    func testCardGapRect_lastTab_extendsOnlyLeading() {
        // Spot [360, 540]; last of 3 → leading 14, no trailing extension.
        let gap = ContentView.cardGapRect(
            spotFrame: CGRect(x: 360, y: 1, width: 180, height: 31),
            activeIndex: 2, tabCount: 3, containerWidth: 800, scrollOffset: 0
        )
        XCTAssertEqual(gap?.minX ?? -1, 346, accuracy: 0.01)
        XCTAssertEqual(gap?.maxX ?? -1, 540, accuracy: 0.01)
    }

    func testCardGapRect_galleryScroll_translatesByOffset() {
        // Spot [420, 480] in scroll-content coords, offset 400, middle tab →
        // gap [420-14-400, 480+14-400] = [6, 94] in card coords.
        let gap = ContentView.cardGapRect(
            spotFrame: CGRect(x: 420, y: 1, width: 60, height: 31),
            activeIndex: 7, tabCount: 10, containerWidth: 556, scrollOffset: 400
        )
        XCTAssertEqual(gap?.minX ?? -1, 6, accuracy: 0.01)
        XCTAssertEqual(gap?.maxX ?? -1, 94, accuracy: 0.01)
    }

    func testCardGapRect_galleryScroll_clampsToCardBounds() {
        // First tab, spot [0, 60] in content coords, offset 30 →
        // [0-0-30, 60+14-30] = [-30, 44] clamped to [0, 44].
        let gap = ContentView.cardGapRect(
            spotFrame: CGRect(x: 0, y: 1, width: 60, height: 31),
            activeIndex: 0, tabCount: 10, containerWidth: 556, scrollOffset: 30
        )
        XCTAssertEqual(gap?.minX ?? -1, 0, accuracy: 0.01)
        XCTAssertEqual(gap?.maxX ?? -1, 44, accuracy: 0.01)
    }

    func testCardGapRect_activeTabFullyScrolledOut_returnsNil() {
        // Spot [420, 480], offset 600 → entirely left of the card → no gap
        // (the hairline runs full-width; the spot isn't visible anyway).
        XCTAssertNil(ContentView.cardGapRect(
            spotFrame: CGRect(x: 420, y: 1, width: 60, height: 31),
            activeIndex: 7, tabCount: 10, containerWidth: 556, scrollOffset: 600
        ))
    }

    // MARK: - PaneCardOutline shape (P2.3, P2.9)

    func testAnimatableData_roundTripsGap() {
        var shape = PaneCardOutline(cornerRadius: 12, gapRect: CGRect(x: 100, y: 0, width: 200, height: 0))
        XCTAssertEqual(shape.animatableData.first, 100, accuracy: 0.01)
        XCTAssertEqual(shape.animatableData.second, 200, accuracy: 0.01)
        shape.animatableData = AnimatablePair(150, 220)
        XCTAssertEqual(shape.gapX, 150, accuracy: 0.01)
        XCTAssertEqual(shape.gapWidth, 220, accuracy: 0.01)
    }

    func testPath_withoutGap_coversFullTopEdge() {
        let shape = PaneCardOutline(cornerRadius: 12, gapRect: nil)
        let path = shape.path(in: CGRect(x: 0, y: 0, width: 400, height: 300))
        let stroked = path.cgPath.copy(
            strokingWithWidth: 1, lineCap: .butt, lineJoin: .miter,
            miterLimit: 1, transform: .identity
        )
        XCTAssertTrue(stroked.contains(CGPoint(x: 200, y: 0.25)))
    }

    func testPath_withGap_omitsTopEdgeUnderSpot() {
        let shape = PaneCardOutline(cornerRadius: 12, gapRect: CGRect(x: 100, y: 0, width: 200, height: 0))
        let path = shape.path(in: CGRect(x: 0, y: 0, width: 400, height: 300))
        let stroked = path.cgPath.copy(
            strokingWithWidth: 1, lineCap: .butt, lineJoin: .miter,
            miterLimit: 1, transform: .identity
        )
        XCTAssertFalse(stroked.contains(CGPoint(x: 200, y: 0.25)))  // inside the gap
        XCTAssertTrue(stroked.contains(CGPoint(x: 50, y: 0.25)))    // left of the gap
        XCTAssertTrue(stroked.contains(CGPoint(x: 350, y: 0.25)))   // right of the gap
    }

    func testPath_withGapBeyondTrailingCorner_drawsNoStrokePastCornerTangent() {
        // gapX at/past the corner arc zone (scrolled-out-right zero-width
        // fallback): g0 must clamp to r.maxX - c so the top edge never draws
        // across the top-right corner arc.
        let shape = PaneCardOutline(cornerRadius: 12, gapRect: CGRect(x: 400, y: 0, width: 0, height: 0))
        let path = shape.path(in: CGRect(x: 0, y: 0, width: 400, height: 300))
        let stroked = path.cgPath.copy(
            strokingWithWidth: 1, lineCap: .butt, lineJoin: .miter,
            miterLimit: 1, transform: .identity
        )
        // Corner tangent point: (r.maxX - c, r.minY) = (399.75-12, 0.25) ≈ (387.75, 0.25).
        // A point 6pt past the tangent on the top edge (x = 394) must NOT be stroked.
        XCTAssertFalse(stroked.contains(CGPoint(x: 394, y: 0.25)))
        // The tangent point itself stays stroked (full perimeter, zero-width gap).
        XCTAssertTrue(stroked.contains(CGPoint(x: 387.75, y: 0.25)))
    }

    func testPath_squareTopLeadingCorner_runsHairlineIntoCorner() {
        // Leftmost tab active: TL corner goes square, gap starts at the 4pt
        // strip inset. The hairline must run from the corner point straight
        // to the gap edge — no arc, no break under the spot's left edge.
        let shape = PaneCardOutline(
            cornerRadius: 12, gapRect: CGRect(x: 4, y: 0, width: 194, height: 0),
            topLeadingRadius: 0
        )
        let path = shape.path(in: CGRect(x: 0, y: 0, width: 400, height: 300))
        let stroked = path.cgPath.copy(
            strokingWithWidth: 1, lineCap: .butt, lineJoin: .miter,
            miterLimit: 1, transform: .identity
        )
        // Corner point itself is stroked (sharp 90° turn).
        XCTAssertTrue(stroked.contains(CGPoint(x: 0.25, y: 0.25)))
        // Connector between corner and gap leading edge (x = 4).
        XCTAssertTrue(stroked.contains(CGPoint(x: 2, y: 0.25)))
        // Inside the gap: no stroke.
        XCTAssertFalse(stroked.contains(CGPoint(x: 100, y: 0.25)))
        // Left edge below the corner still stroked.
        XCTAssertTrue(stroked.contains(CGPoint(x: 0.25, y: 50)))
    }

    func testPath_squareTopLeadingCorner_roundsAgainWhenRadiusRestored() {
        // Same geometry with the radius restored (active tab not leftmost):
        // the TL arc returns and the connector extends only into the arc's
        // endpoint, not past it.
        let shape = PaneCardOutline(
            cornerRadius: 12, gapRect: CGRect(x: 4, y: 0, width: 194, height: 0),
            topLeadingRadius: 12
        )
        let path = shape.path(in: CGRect(x: 0, y: 0, width: 400, height: 300))
        let stroked = path.cgPath.copy(
            strokingWithWidth: 1, lineCap: .butt, lineJoin: .miter,
            miterLimit: 1, transform: .identity
        )
        // The arc endpoint on the top edge (12.25, 0.25) is stroked…
        XCTAssertTrue(stroked.contains(CGPoint(x: 12.25, y: 0.25)))
        // …and the connector from the arc endpoint leftward to the gap at
        // x = 4 is stroked (first-tab break fix)…
        XCTAssertTrue(stroked.contains(CGPoint(x: 8, y: 0.25)))
        // …but the corner point is NOT stroked — the arc bulges inward.
        XCTAssertFalse(stroked.contains(CGPoint(x: 0.25, y: 0.25)))
    }
}
