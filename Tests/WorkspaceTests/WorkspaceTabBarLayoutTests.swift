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

    // MARK: - activeSpotFrame (P2.4)

    func testActiveSpotFrame_noActiveIndex_returnsNil() {
        XCTAssertNil(WorkspaceTabBar.activeSpotFrame(containerWidth: 800, tabCount: 3, activeIndex: nil))
    }

    func testActiveSpotFrame_zeroTabs_returnsNil() {
        XCTAssertNil(WorkspaceTabBar.activeSpotFrame(containerWidth: 800, tabCount: 0, activeIndex: 0))
    }

    func testActiveSpotFrame_firstTab_startsAtLeadingInset() {
        // container 800 → available 800-4-32-24 = 740; 3 tabs → 246.7,
        // clamped to maxTabWidth 180. x starts at the 4pt leading inset.
        let frame = WorkspaceTabBar.activeSpotFrame(containerWidth: 800, tabCount: 3, activeIndex: 0)
        XCTAssertEqual(frame?.minX ?? -1, 4, accuracy: 0.5)
        XCTAssertEqual(frame?.width ?? -1, 180, accuracy: 0.5)
    }

    func testActiveSpotFrame_middleTab_offsetsByPerTab() {
        // container 556 → available 496; 4 tabs → 124 each.
        let frame = WorkspaceTabBar.activeSpotFrame(containerWidth: 556, tabCount: 4, activeIndex: 2)
        XCTAssertEqual(frame?.minX ?? -1, 252, accuracy: 0.5)
        XCTAssertEqual(frame?.width ?? -1, 124, accuracy: 0.5)
        XCTAssertEqual(frame?.minY ?? -1, 1, accuracy: 0.01)
        XCTAssertEqual(frame?.height ?? -1, WorkspaceTabBar.spotHeight, accuracy: 0.01)
    }

    func testActiveSpotFrame_galleryMode_usesScrollContentCoordinates() {
        // container 556 → available 496; 10 tabs × 60 = 600 > 496 → gallery
        // scroll. The frame is in scroll-content coordinates (not clamped to
        // the visible width); ContentView translates by the scroll offset.
        let frame = WorkspaceTabBar.activeSpotFrame(containerWidth: 556, tabCount: 10, activeIndex: 7)
        XCTAssertEqual(frame?.minX ?? -1, 424, accuracy: 0.5)
        XCTAssertEqual(frame?.width ?? -1, WorkspaceTabBar.minTabWidth, accuracy: 0.5)
    }

    // MARK: - Skirt visibility (P2.7)

    func testShowsLeadingSkirt_onlyWhenNotFirst() {
        XCTAssertFalse(WorkspaceTabBar.showsLeadingSkirt(activeIndex: 0))
        XCTAssertTrue(WorkspaceTabBar.showsLeadingSkirt(activeIndex: 1))
    }

    func testShowsTrailingSkirt_onlyWhenNotLast() {
        XCTAssertFalse(WorkspaceTabBar.showsTrailingSkirt(activeIndex: 2, tabCount: 3))
        XCTAssertTrue(WorkspaceTabBar.showsTrailingSkirt(activeIndex: 1, tabCount: 3))
        XCTAssertTrue(WorkspaceTabBar.showsTrailingSkirt(activeIndex: 0, tabCount: 3))
    }

    func testSkirtMatrix_singleTab_noSkirts() {
        XCTAssertFalse(WorkspaceTabBar.showsLeadingSkirt(activeIndex: 0))
        XCTAssertFalse(WorkspaceTabBar.showsTrailingSkirt(activeIndex: 0, tabCount: 1))
    }

    // MARK: - paneCardShape (P2.6 as amended 2026-07-22)

    func testPaneCardShape_allCornersRoundedWhenActiveTabNotLeftmost() {
        // Non-leftmost active tab: every corner stays 12pt.
        let shape = ContentView.paneCardShape(
            topLeadingRadius: ContentView.topLeadingCardCorner(activeIndex: 1))
        XCTAssertEqual(shape.cornerRadii.topLeading, 12, accuracy: 0.01)
        XCTAssertEqual(shape.cornerRadii.topTrailing, 12, accuracy: 0.01)
        XCTAssertEqual(shape.cornerRadii.bottomLeading, 12, accuracy: 0.01)
        XCTAssertEqual(shape.cornerRadii.bottomTrailing, 12, accuracy: 0.01)
    }

    func testPaneCardShape_squareTopLeadingWhenActiveTabLeftmost() {
        // Leftmost tab active: the TL corner flattens so the spot's left
        // edge lands on a straight corner; the other corners stay 12pt.
        let shape = ContentView.paneCardShape(
            topLeadingRadius: ContentView.topLeadingCardCorner(activeIndex: 0))
        XCTAssertEqual(shape.cornerRadii.topLeading, 0, accuracy: 0.01)
        XCTAssertEqual(shape.cornerRadii.topTrailing, 12, accuracy: 0.01)
        XCTAssertEqual(shape.cornerRadii.bottomLeading, 12, accuracy: 0.01)
        XCTAssertEqual(shape.cornerRadii.bottomTrailing, 12, accuracy: 0.01)
    }

    func testTopLeadingCardCorner_nilIndex_staysRounded() {
        XCTAssertEqual(ContentView.topLeadingCardCorner(activeIndex: nil), 12, accuracy: 0.01)
    }

    // MARK: - live drag reorder (P4)

    func testDragTargetIndex_noTranslation_staysAtOrigin() {
        XCTAssertEqual(WorkspaceTabBar.dragTargetIndex(fromIndex: 2, translation: 0, perTab: 100, leadingInset: 4, tabCount: 4), 2)
    }

    func testDragTargetIndex_halfCellRight_advancesOne() {
        // fromCenter 154; +60 → 214 → cell 2.
        XCTAssertEqual(WorkspaceTabBar.dragTargetIndex(fromIndex: 1, translation: 60, perTab: 100, leadingInset: 4, tabCount: 4), 2)
    }

    func testDragTargetIndex_oneCellRight_advancesOneExactly() {
        XCTAssertEqual(WorkspaceTabBar.dragTargetIndex(fromIndex: 1, translation: 100, perTab: 100, leadingInset: 4, tabCount: 4), 2)
    }

    func testDragTargetIndex_dragLeftPastStart_clampsToZero() {
        XCTAssertEqual(WorkspaceTabBar.dragTargetIndex(fromIndex: 1, translation: -500, perTab: 100, leadingInset: 4, tabCount: 4), 0)
    }

    func testDragTargetIndex_dragRightPastEnd_clampsToLast() {
        XCTAssertEqual(WorkspaceTabBar.dragTargetIndex(fromIndex: 0, translation: 9999, perTab: 100, leadingInset: 4, tabCount: 3), 2)
    }

    func testLiveDragCellOffset_draggedCell_followsTranslation() {
        XCTAssertEqual(WorkspaceTabBar.liveDragCellOffset(idx: 1, fromIndex: 1, target: 3, perTab: 100, translation: 217), 217, accuracy: 0.001)
    }

    func testLiveDragCellOffset_moveRight_siblingsBetweenShiftLeft() {
        XCTAssertEqual(WorkspaceTabBar.liveDragCellOffset(idx: 2, fromIndex: 1, target: 3, perTab: 100, translation: 250), -100, accuracy: 0.001)
        XCTAssertEqual(WorkspaceTabBar.liveDragCellOffset(idx: 3, fromIndex: 1, target: 3, perTab: 100, translation: 250), -100, accuracy: 0.001)
        XCTAssertEqual(WorkspaceTabBar.liveDragCellOffset(idx: 0, fromIndex: 1, target: 3, perTab: 100, translation: 250), 0, accuracy: 0.001)
    }

    func testLiveDragCellOffset_moveLeft_siblingsBetweenShiftRight() {
        XCTAssertEqual(WorkspaceTabBar.liveDragCellOffset(idx: 0, fromIndex: 3, target: 0, perTab: 100, translation: -300), 100, accuracy: 0.001)
        XCTAssertEqual(WorkspaceTabBar.liveDragCellOffset(idx: 2, fromIndex: 3, target: 0, perTab: 100, translation: -300), 100, accuracy: 0.001)
        XCTAssertEqual(WorkspaceTabBar.liveDragCellOffset(idx: 4, fromIndex: 3, target: 0, perTab: 100, translation: -300), 0, accuracy: 0.001)
    }
}
