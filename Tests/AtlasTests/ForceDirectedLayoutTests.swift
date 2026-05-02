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
@testable import nusto

final class ForceDirectedLayoutTests: XCTestCase {
    func testCompute_returnsCoordinatesForEachNode() {
        let nodes = (0..<5).map { i in
            MemoryNode(filePath: "/n\(i).md", displayName: "n\(i)", content: "x", source: .userClaudeMd)
        }
        let coords = ForceDirectedLayout.compute(nodes: nodes, edges: [])
        XCTAssertEqual(coords.count, 5)
    }

    func testCompute_keepsCoordinatesWithinBounds() {
        let nodes = (0..<10).map { _ in
            MemoryNode(filePath: "/x.md", displayName: "x", content: "", source: .userClaudeMd)
        }
        let coords = ForceDirectedLayout.compute(nodes: nodes, edges: [], bounds: CGRect(x: 0, y: 0, width: 1000, height: 1000))
        for c in coords.values {
            XCTAssertGreaterThanOrEqual(c.x, 0)
            XCTAssertLessThanOrEqual(c.x, 1000)
            XCTAssertGreaterThanOrEqual(c.y, 0)
            XCTAssertLessThanOrEqual(c.y, 1000)
        }
    }
}
