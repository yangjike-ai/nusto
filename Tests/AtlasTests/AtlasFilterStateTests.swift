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

@MainActor
final class AtlasFilterStateTests: XCTestCase {

    private func makeNodes() -> [MemoryNode] {
        [
            MemoryNode(filePath: "/proj/CLAUDE.md", displayName: "CLAUDE.md",
                       content: "Use Effect.ts everywhere.",
                       source: .userClaudeMd, projectCwd: "/proj"),
            MemoryNode(filePath: "/proj/auto/note.md", displayName: "Notes on retry policy",
                       content: "fetcher uses exponential backoff",
                       source: .autoMemory, projectCwd: "/proj"),
            MemoryNode(filePath: "/global/CLAUDE.md", displayName: "global",
                       content: "commit small often",
                       source: .global),
            MemoryNode(filePath: "/orphan.md", displayName: "orphan",
                       content: "unrelated", source: .global),
        ]
    }

    private func edges(connecting nodes: [MemoryNode]) -> [MemoryEdge] {
        // 0 ↔ 1, 0 ↔ 2 — orphan stays orphan.
        [
            MemoryEdge(from: nodes[0].id, to: nodes[1].id, kind: .explicit, weight: 1.0),
            MemoryEdge(from: nodes[0].id, to: nodes[2].id, kind: .similarity, weight: 0.4),
        ]
    }

    func testEmptyFilters_returnsEmptySet() {
        let nodes = makeNodes()
        let result = AtlasFilterState.visibleIds(
            nodes: nodes, edges: edges(connecting: nodes),
            searchText: "", activeProject: nil,
            enabledSources: Set(MemorySource.allCases),
            orphansOnly: false, minHits: 0
        )
        // Empty set encodes "no filter" — graph view skips the dim pass.
        XCTAssertTrue(result.isEmpty)
    }

    func testSearch_matchesContent() {
        let nodes = makeNodes()
        let result = AtlasFilterState.visibleIds(
            nodes: nodes, edges: edges(connecting: nodes),
            searchText: "fetcher", activeProject: nil,
            enabledSources: Set(MemorySource.allCases),
            orphansOnly: false, minHits: 0
        )
        XCTAssertEqual(result, [nodes[1].id])
    }

    func testSearch_matchesDisplayName() {
        let nodes = makeNodes()
        let result = AtlasFilterState.visibleIds(
            nodes: nodes, edges: edges(connecting: nodes),
            searchText: "global", activeProject: nil,
            enabledSources: Set(MemorySource.allCases),
            orphansOnly: false, minHits: 0
        )
        XCTAssertEqual(result, [nodes[2].id])
    }

    func testActiveProject_global() {
        let nodes = makeNodes()
        let result = AtlasFilterState.visibleIds(
            nodes: nodes, edges: edges(connecting: nodes),
            searchText: "", activeProject: "global",
            enabledSources: Set(MemorySource.allCases),
            orphansOnly: false, minHits: 0
        )
        XCTAssertEqual(result, Set([nodes[2].id, nodes[3].id]))
    }

    func testActiveProject_specific() {
        let nodes = makeNodes()
        let result = AtlasFilterState.visibleIds(
            nodes: nodes, edges: edges(connecting: nodes),
            searchText: "", activeProject: "/proj",
            enabledSources: Set(MemorySource.allCases),
            orphansOnly: false, minHits: 0
        )
        XCTAssertEqual(result, Set([nodes[0].id, nodes[1].id]))
    }

    func testSourceFilter_excludesUnselectedSources() {
        let nodes = makeNodes()
        let result = AtlasFilterState.visibleIds(
            nodes: nodes, edges: edges(connecting: nodes),
            searchText: "", activeProject: nil,
            enabledSources: [.global], orphansOnly: false, minHits: 0
        )
        XCTAssertEqual(result, Set([nodes[2].id, nodes[3].id]))
    }

    func testOrphansOnly_keepsZeroDegreeNodes() {
        let nodes = makeNodes()
        let result = AtlasFilterState.visibleIds(
            nodes: nodes, edges: edges(connecting: nodes),
            searchText: "", activeProject: nil,
            enabledSources: Set(MemorySource.allCases),
            orphansOnly: true, minHits: 0
        )
        XCTAssertEqual(result, [nodes[3].id])
    }

    func testFiltersCompose_searchPlusSource() {
        let nodes = makeNodes()
        // "global" content hit — but we restrict to autoMemory source.
        let result = AtlasFilterState.visibleIds(
            nodes: nodes, edges: edges(connecting: nodes),
            searchText: "global", activeProject: nil,
            enabledSources: [.autoMemory], orphansOnly: false, minHits: 0
        )
        XCTAssertTrue(result.isEmpty)
    }
}
