// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
@testable import Nusto

final class GraphLabelVisibilityTests: XCTestCase {

    private let focused = UUID(), neighbour = UUID(), hub = UUID(), leaf = UUID()

    private func visible(at zoom: CGFloat,
                         id: UUID,
                         degree: Int) -> Bool {
        GraphLabelOverlay.isVisible(
            id: id,
            degree: degree,
            scale: zoom,
            focusedId: focused,
            neighbours: [neighbour])
    }

    func test_below06_noLabels() {
        XCTAssertFalse(visible(at: 0.5, id: focused, degree: 50))
        XCTAssertFalse(visible(at: 0.5, id: hub,     degree: 20))
        XCTAssertFalse(visible(at: 0.5, id: leaf,    degree: 1))
    }

    func test_06to10_focusedOnly() {
        XCTAssertTrue (visible(at: 0.8, id: focused,   degree: 1))
        XCTAssertFalse(visible(at: 0.8, id: neighbour, degree: 1))
        XCTAssertFalse(visible(at: 0.8, id: hub,       degree: 20))
        XCTAssertFalse(visible(at: 0.8, id: leaf,      degree: 1))
    }

    func test_10to18_hubsPlusFocusedAndNeighbours() {
        XCTAssertTrue (visible(at: 1.4, id: focused,   degree: 1))
        XCTAssertTrue (visible(at: 1.4, id: neighbour, degree: 1))
        XCTAssertTrue (visible(at: 1.4, id: hub,       degree: 5))
        XCTAssertFalse(visible(at: 1.4, id: leaf,      degree: 4))
    }

    func test_18plus_all() {
        XCTAssertTrue(visible(at: 1.9, id: focused,   degree: 0))
        XCTAssertTrue(visible(at: 1.9, id: neighbour, degree: 0))
        XCTAssertTrue(visible(at: 1.9, id: hub,       degree: 12))
        XCTAssertTrue(visible(at: 1.9, id: leaf,      degree: 1))
    }
}
