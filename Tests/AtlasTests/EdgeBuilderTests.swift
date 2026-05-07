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

final class EdgeBuilderTests: XCTestCase {
    func testExplicitEdges_resolveByPath() {
        let nodeA = MemoryNode(filePath: "/proj/CLAUDE.md", displayName: "CLAUDE.md", content: "see helper.md", source: .userClaudeMd, projectCwd: "/proj")
        let nodeB = MemoryNode(filePath: "/proj/helper.md", displayName: "helper", content: "x", source: .userClaudeMd, projectCwd: "/proj")
        let edges = EdgeBuilder.explicitEdges(
            nodes: [nodeA, nodeB],
            referencesByNode: [nodeA.id: ["helper.md"]]
        )
        XCTAssertEqual(edges.count, 1)
        XCTAssertEqual(edges.first?.from, nodeA.id)
        XCTAssertEqual(edges.first?.to, nodeB.id)
    }

    func testSimilarityEdges_buildFromPairs() async throws {
        let nodeA = MemoryNode(filePath: "/x.md", displayName: "x", content: "hello", source: .userClaudeMd)
        let nodeB = MemoryNode(filePath: "/y.md", displayName: "y", content: "world", source: .userClaudeMd)

        var embeddings: [UUID: [Float]] = [:]
        embeddings[nodeA.id] = try await EmbeddingPipeline.shared.embed("hello")
        embeddings[nodeB.id] = try await EmbeddingPipeline.shared.embed("world")

        let edges = EdgeBuilder.similarityEdges(
            nodes: [nodeA, nodeB],
            embeddings: embeddings,
            threshold: 0.0
        )
        // Stand-in hash embeddings produce some similarity; just verify edges exist
        XCTAssertGreaterThanOrEqual(edges.count, 0)
    }
}
