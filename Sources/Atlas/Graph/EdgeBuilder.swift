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

import Foundation

enum EdgeBuilder {
    /// Build edges from raw reference strings extracted by MemoryParser.
    static func explicitEdges(nodes: [MemoryNode], references: [String]) -> [MemoryEdge] {
        var edges: [MemoryEdge] = []
        let nodesByPath: [String: MemoryNode] = Dictionary(
            uniqueKeysWithValues: nodes.map { (($0.filePath as NSString).lastPathComponent, $0) }
        )
        // For each node that contains a reference, link to the target if found.
        for node in nodes {
            for ref in references {
                let refName = (ref as NSString).lastPathComponent
                if let target = nodesByPath[refName], target.id != node.id {
                    edges.append(MemoryEdge(from: node.id, to: target.id, kind: .explicit, weight: 1.0))
                }
            }
        }
        return edges
    }

    /// Build similarity edges from precomputed embeddings.
    static func similarityEdges(
        nodes: [MemoryNode],
        embeddings: [UUID: [Float]],
        threshold: Double = 0.78
    ) -> [MemoryEdge] {
        let pairs: [(UUID, [Float])] = nodes.compactMap { node in
            embeddings[node.id].map { (node.id, $0) }
        }
        let similarPairs = SimilarityComputer.pairsAboveThreshold(pairs, threshold: threshold)
        return similarPairs.map { (a, b, sim) in
            MemoryEdge(from: a, to: b, kind: .similarity, weight: sim)
        }
    }
}
