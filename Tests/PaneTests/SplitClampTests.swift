// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
// Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import XCTest
@testable import Nusto

/// SplitNodeView.clamp is a pure function: given a raw ratio (mouse
/// position / container size) and a container size in points, return a
/// ratio that respects the 100pt minimum on both sides. The 100pt
/// floor is the user-facing rule from the spec.
final class SplitClampTests: XCTestCase {
    func testClamp_centerWhenContainerSmallerThanTwoMinima() {
        // 150pt < 200pt (= 2 × 100pt minimum) → clamp must force 0.5
        // regardless of raw, because there is no valid range for either side.
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.10, total: 150), 0.5)
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.50, total: 150), 0.5)
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.95, total: 150), 0.5)
    }

    func testClamp_centerExactlyAtTwoMinimaBoundary() {
        // total = 200pt: exactly the boundary. Range [100/200, 1-100/200] = [0.5, 0.5].
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.10, total: 200), 0.5)
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.95, total: 200), 0.5)
    }

    func testClamp_pinsToLowerBound() {
        // total = 400pt → lo = 100/400 = 0.25
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.10, total: 400), 0.25, accuracy: 1e-9)
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.00, total: 400), 0.25, accuracy: 1e-9)
        XCTAssertEqual(SplitNodeView.clamp(raw: -1.0, total: 400), 0.25, accuracy: 1e-9)
    }

    func testClamp_pinsToUpperBound() {
        // total = 400pt → hi = 1 - 0.25 = 0.75
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.95, total: 400), 0.75, accuracy: 1e-9)
        XCTAssertEqual(SplitNodeView.clamp(raw: 1.00, total: 400), 0.75, accuracy: 1e-9)
        XCTAssertEqual(SplitNodeView.clamp(raw: 2.00, total: 400), 0.75, accuracy: 1e-9)
    }

    func testClamp_passesThroughInsideRange() {
        // total = 1000pt → range [0.10, 0.90]
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.42, total: 1000), 0.42, accuracy: 1e-9)
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.50, total: 1000), 0.50, accuracy: 1e-9)
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.80, total: 1000), 0.80, accuracy: 1e-9)
    }
}
