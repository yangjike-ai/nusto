// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
@testable import Nusto

final class LiveReorderTests: XCTestCase {

    private func makeState(fromIndex: Int, translation: CGFloat, target: Int) -> LiveReorderState<UUID> {
        LiveReorderState(draggedId: UUID(), fromIndex: fromIndex, translation: translation, target: target)
    }

    // MARK: - dragTargetIndex (pane rows: uniform 20pt)

    func testDragTargetIndex_noTranslation_staysAtOrigin() {
        XCTAssertEqual(LiveReorder.dragTargetIndex(translation: 0, rowHeight: 20, fromIndex: 2, itemCount: 4), 2)
    }

    func testDragTargetIndex_halfRowDown_advancesOne() {
        // fromCenter 30; +12 → 42 → row 2.
        XCTAssertEqual(LiveReorder.dragTargetIndex(translation: 12, rowHeight: 20, fromIndex: 1, itemCount: 4), 2)
    }

    func testDragTargetIndex_oneRowDown_advancesOneExactly() {
        XCTAssertEqual(LiveReorder.dragTargetIndex(translation: 20, rowHeight: 20, fromIndex: 1, itemCount: 4), 2)
    }

    func testDragTargetIndex_halfRowUp_retreatsOne() {
        // fromCenter 30; -12 → 18 → row 0.
        XCTAssertEqual(LiveReorder.dragTargetIndex(translation: -12, rowHeight: 20, fromIndex: 1, itemCount: 4), 0)
    }

    func testDragTargetIndex_dragUpPastStart_clampsToZero() {
        XCTAssertEqual(LiveReorder.dragTargetIndex(translation: -500, rowHeight: 20, fromIndex: 1, itemCount: 4), 0)
    }

    func testDragTargetIndex_dragDownPastEnd_clampsToLast() {
        XCTAssertEqual(LiveReorder.dragTargetIndex(translation: 9999, rowHeight: 20, fromIndex: 0, itemCount: 3), 2)
    }

    func testDragTargetIndex_zeroRowHeight_returnsOrigin() {
        XCTAssertEqual(LiveReorder.dragTargetIndex(translation: 40, rowHeight: 0, fromIndex: 1, itemCount: 4), 1)
    }

    // MARK: - liveReorderCellOffset

    func testLiveReorderCellOffset_nilState_isZero() {
        XCTAssertEqual(LiveReorder.liveReorderCellOffset(index: 1, state: nil as LiveReorderState<UUID>?, rowHeight: 20), 0, accuracy: 0.001)
    }

    func testLiveReorderCellOffset_draggedRow_followsTranslation() {
        let state = makeState(fromIndex: 1, translation: 17, target: 3)
        XCTAssertEqual(LiveReorder.liveReorderCellOffset(index: 1, state: state, rowHeight: 20), 17, accuracy: 0.001)
    }

    func testLiveReorderCellOffset_moveDown_siblingsBetweenShiftUp() {
        let state = makeState(fromIndex: 1, translation: 25, target: 3)
        XCTAssertEqual(LiveReorder.liveReorderCellOffset(index: 2, state: state, rowHeight: 20), -20, accuracy: 0.001)
        XCTAssertEqual(LiveReorder.liveReorderCellOffset(index: 3, state: state, rowHeight: 20), -20, accuracy: 0.001)
        XCTAssertEqual(LiveReorder.liveReorderCellOffset(index: 0, state: state, rowHeight: 20), 0, accuracy: 0.001)
    }

    func testLiveReorderCellOffset_moveUp_siblingsBetweenShiftDown() {
        let state = makeState(fromIndex: 3, translation: -60, target: 0)
        XCTAssertEqual(LiveReorder.liveReorderCellOffset(index: 0, state: state, rowHeight: 20), 20, accuracy: 0.001)
        XCTAssertEqual(LiveReorder.liveReorderCellOffset(index: 2, state: state, rowHeight: 20), 20, accuracy: 0.001)
        XCTAssertEqual(LiveReorder.liveReorderCellOffset(index: 4, state: state, rowHeight: 20), 0, accuracy: 0.001)
    }

    // MARK: - dragTargetIndex (cumulative row heights)

    func testCumulativeDragTargetIndex_noTranslation_staysAtOrigin() {
        XCTAssertEqual(LiveReorder.dragTargetIndex(translation: 0, rowHeights: [30, 50, 30], fromIndex: 1), 1)
    }

    func testCumulativeDragTargetIndex_uniformHeights_matchesEqualGrid() {
        // With identical pitches the cumulative band model must reduce to
        // the equal-grid version exactly. The 7.3 stride never lands on an
        // exact band boundary, where the two float paths could legitimately
        // disagree by one ULP.
        let heights: [CGFloat] = [20, 20, 20, 20]
        for from in 0..<4 {
            for t in stride(from: -80.0, through: 80.0, by: 7.3) {
                XCTAssertEqual(
                    LiveReorder.dragTargetIndex(translation: t, rowHeights: heights, fromIndex: from),
                    LiveReorder.dragTargetIndex(translation: t, rowHeight: 20, fromIndex: from, itemCount: 4),
                    "from=\(from) translation=\(t)"
                )
            }
        }
    }

    func testCumulativeDragTargetIndex_tallNeighbour_holdsTargetAcrossItsBand() {
        // heights [30, 30, 90, 30] → tops [0, 30, 60, 150]; dragging row 1
        // (center 45) down: row 2's band starts at 60 and — being 90pt
        // tall — holds the target until 150.
        let heights: [CGFloat] = [30, 30, 90, 30]
        XCTAssertEqual(LiveReorder.dragTargetIndex(translation: 14, rowHeights: heights, fromIndex: 1), 1)
        XCTAssertEqual(LiveReorder.dragTargetIndex(translation: 16, rowHeights: heights, fromIndex: 1), 2)
        XCTAssertEqual(LiveReorder.dragTargetIndex(translation: 100, rowHeights: heights, fromIndex: 1), 2)
        XCTAssertEqual(LiveReorder.dragTargetIndex(translation: 106, rowHeights: heights, fromIndex: 1), 3)
    }

    func testCumulativeDragTargetIndex_dragTallRowUpAcrossShortRows() {
        // heights [20, 20, 80] → tops [0, 20, 40]; dragging the tall row 2
        // (center 80) up crosses row 1's top (20) at translation -60.
        let heights: [CGFloat] = [20, 20, 80]
        XCTAssertEqual(LiveReorder.dragTargetIndex(translation: -59, rowHeights: heights, fromIndex: 2), 1)
        XCTAssertEqual(LiveReorder.dragTargetIndex(translation: -61, rowHeights: heights, fromIndex: 2), 0)
    }

    func testCumulativeDragTargetIndex_clampsToEnds() {
        let heights: [CGFloat] = [30, 50, 30]
        XCTAssertEqual(LiveReorder.dragTargetIndex(translation: -999, rowHeights: heights, fromIndex: 1), 0)
        XCTAssertEqual(LiveReorder.dragTargetIndex(translation: 9999, rowHeights: heights, fromIndex: 0), 2)
    }

    func testCumulativeDragTargetIndex_guards_returnOrigin() {
        XCTAssertEqual(LiveReorder.dragTargetIndex(translation: 40, rowHeights: [], fromIndex: 2), 2)
        XCTAssertEqual(LiveReorder.dragTargetIndex(translation: 40, rowHeights: [30], fromIndex: 5), 5)
    }

    // MARK: - liveReorderCellOffset (cumulative row heights)

    func testCumulativeCellOffset_nilState_isZero() {
        XCTAssertEqual(LiveReorder.liveReorderCellOffset(index: 1, state: nil as LiveReorderState<UUID>?, rowHeights: [30, 50]), 0, accuracy: 0.001)
    }

    func testCumulativeCellOffset_draggedRow_followsTranslation() {
        let state = makeState(fromIndex: 1, translation: 17, target: 2)
        XCTAssertEqual(LiveReorder.liveReorderCellOffset(index: 1, state: state, rowHeights: [30, 50, 30]), 17, accuracy: 0.001)
    }

    func testCumulativeCellOffset_moveDown_siblingsShiftByDraggedRowsPitch() {
        // The dragged row 0 is 50pt tall: siblings slide up by 50 — the
        // DRAGGED row's pitch, not their own 30pt height.
        let state = makeState(fromIndex: 0, translation: 60, target: 2)
        let heights: [CGFloat] = [50, 30, 30, 30]
        XCTAssertEqual(LiveReorder.liveReorderCellOffset(index: 1, state: state, rowHeights: heights), -50, accuracy: 0.001)
        XCTAssertEqual(LiveReorder.liveReorderCellOffset(index: 2, state: state, rowHeights: heights), -50, accuracy: 0.001)
        XCTAssertEqual(LiveReorder.liveReorderCellOffset(index: 3, state: state, rowHeights: heights), 0, accuracy: 0.001)
    }

    func testCumulativeCellOffset_moveUp_siblingsShiftByDraggedRowsPitch() {
        let state = makeState(fromIndex: 2, translation: -70, target: 0)
        let heights: [CGFloat] = [30, 30, 80]
        XCTAssertEqual(LiveReorder.liveReorderCellOffset(index: 0, state: state, rowHeights: heights), 80, accuracy: 0.001)
        XCTAssertEqual(LiveReorder.liveReorderCellOffset(index: 1, state: state, rowHeights: heights), 80, accuracy: 0.001)
    }

    func testCumulativeCellOffset_outOfRangeFromIndex_isZero() {
        let state = makeState(fromIndex: 5, translation: 10, target: 0)
        XCTAssertEqual(LiveReorder.liveReorderCellOffset(index: 0, state: state, rowHeights: [30, 30]), 0, accuracy: 0.001)
    }
}
