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

/// Stable-id semantics tests. (PinnedMemoryStore was deleted along with
/// the pin feature — these node-id tests live here because they're the
/// closest-standing unit-tests for MemoryNode identity.)
final class StableNodeIdTests: XCTestCase {
    func testStableId_isDeterministicAcrossInstances() {
        let a = MemoryNode(filePath: "/a.md", displayName: "A", content: "x", source: .global)
        let b = MemoryNode(filePath: "/a.md", displayName: "A", content: "different", source: .global)
        // Same filePath + sectionPath → same id, even with different
        // content. Lets a re-scan keep node positions stable instead of
        // treating every refresh as a brand-new graph.
        XCTAssertEqual(a.id, b.id)
    }

    func testStableId_differsByFilePath() {
        let a = MemoryNode(filePath: "/a.md", displayName: "A", content: "x", source: .global)
        let b = MemoryNode(filePath: "/b.md", displayName: "A", content: "x", source: .global)
        XCTAssertNotEqual(a.id, b.id)
    }

    func testStableId_differsBySectionPath() {
        let a = MemoryNode(filePath: "/a.md", displayName: "A", content: "x", source: .global)
        let b = MemoryNode(filePath: "/a.md", sectionPath: ["S"], displayName: "S", content: "x", source: .global)
        XCTAssertNotEqual(a.id, b.id)
    }
}
