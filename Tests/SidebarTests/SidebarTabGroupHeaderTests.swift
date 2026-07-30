// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
@testable import Nusto

final class SidebarTabGroupHeaderTests: XCTestCase {

    func testShouldBubbleAttention_whenCollapsedAndAnyChildHasAttention() {
        XCTAssertTrue(SidebarTabGroupHeader.shouldBubble(
            collapsed: true,
            childAttentionStates: [false, true, false]
        ))
    }

    func testShouldBubbleAttention_falseWhenExpandedEvenIfChildrenAttention() {
        XCTAssertFalse(SidebarTabGroupHeader.shouldBubble(
            collapsed: false,
            childAttentionStates: [true]
        ))
    }

    func testShouldBubbleAttention_falseWhenNoChildAttention() {
        XCTAssertFalse(SidebarTabGroupHeader.shouldBubble(
            collapsed: true,
            childAttentionStates: [false, false]
        ))
    }
}
