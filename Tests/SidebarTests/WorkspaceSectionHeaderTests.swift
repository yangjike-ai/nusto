// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
@testable import Nusto

final class WorkspaceSectionHeaderTests: XCTestCase {

    func testDisplayLabel_uppercasesName() {
        XCTAssertEqual(WorkspaceSectionHeader.displayLabel(for: "ml-research"), "ML-RESEARCH")
    }

    func testDisplayLabel_leavesCJKUntouched() {
        XCTAssertEqual(WorkspaceSectionHeader.displayLabel(for: "研究"), "研究")
    }

    func testAttentionBubble_collapsedWithChildAttention_shows() {
        XCTAssertTrue(WorkspaceSectionHeader.showsAttentionBubble(
            isCollapsed: true, childAttentionStates: [false, true, false]))
    }

    func testAttentionBubble_expanded_hides() {
        XCTAssertFalse(WorkspaceSectionHeader.showsAttentionBubble(
            isCollapsed: false, childAttentionStates: [true]))
    }

    func testAttentionBubble_collapsedNoChildAttention_hides() {
        XCTAssertFalse(WorkspaceSectionHeader.showsAttentionBubble(
            isCollapsed: true, childAttentionStates: [false, false]))
    }

    func testAttentionBubble_noTabs_hides() {
        XCTAssertFalse(WorkspaceSectionHeader.showsAttentionBubble(
            isCollapsed: true, childAttentionStates: []))
    }

    func testBusyIndicator_collapsedWithChildBusy_shows() {
        XCTAssertTrue(WorkspaceSectionHeader.showsBusyIndicator(
            isCollapsed: true, childBusyStates: [false, true, false]))
    }

    func testBusyIndicator_expanded_hides() {
        XCTAssertFalse(WorkspaceSectionHeader.showsBusyIndicator(
            isCollapsed: false, childBusyStates: [true]))
    }

    func testBusyIndicator_collapsedNoChildBusy_hides() {
        XCTAssertFalse(WorkspaceSectionHeader.showsBusyIndicator(
            isCollapsed: true, childBusyStates: [false, false]))
    }

    func testBusyIndicator_noTabs_hides() {
        XCTAssertFalse(WorkspaceSectionHeader.showsBusyIndicator(
            isCollapsed: true, childBusyStates: []))
    }
}
