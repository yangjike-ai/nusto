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
    /// Build edges from per-node reference strings extracted by MemoryParser.
    /// Keying by source node is crucial: the previous flat-list signature
    /// pooled every node's references into one array and then took the
    /// cartesian product with all nodes, which produced a near-complete
    /// graph (the user-reported 314-node freeze).
    static func explicitEdges(nodes: [MemoryNode], referencesByNode: [UUID: [String]]) -> [MemoryEdge] {
        var edges: [MemoryEdge] = []
        let nodesByName: [String: [MemoryNode]] = Dictionary(
            grouping: nodes, by: { ($0.filePath as NSString).lastPathComponent }
        )
        for node in nodes {
            for ref in referencesByNode[node.id] ?? [] {
                let refName = (ref as NSString).lastPathComponent
                for target in nodesByName[refName] ?? [] where target.id != node.id {
                    edges.append(MemoryEdge(from: node.id, to: target.id, kind: .explicit, weight: 1.0))
                }
            }
        }
        return edges
    }

    /// Build similarity edges from precomputed embeddings, capped at
    /// `perNodeCap` strongest neighbours per node. Without the cap a hub
    /// node in a large vault attracts hundreds of similarity edges and
    /// the layout/render goes quadratic in visible edges.
    static func similarityEdges(
        nodes: [MemoryNode],
        embeddings: [UUID: [Float]],
        threshold: Double = 0.78,
        perNodeCap: Int = 8
    ) -> [MemoryEdge] {
        let pairs: [(UUID, [Float])] = nodes.compactMap { node in
            embeddings[node.id].map { (node.id, $0) }
        }
        let similarPairs = SimilarityComputer.pairsAboveThreshold(pairs, threshold: threshold)
        // Greedy: sort by descending similarity, accept a pair only if both
        // endpoints still have headroom under the per-node cap.
        let sorted = similarPairs.sorted { $0.2 > $1.2 }
        var degree: [UUID: Int] = [:]
        var kept: [MemoryEdge] = []
        for (a, b, sim) in sorted {
            if degree[a, default: 0] >= perNodeCap { continue }
            if degree[b, default: 0] >= perNodeCap { continue }
            degree[a, default: 0] += 1
            degree[b, default: 0] += 1
            kept.append(MemoryEdge(from: a, to: b, kind: .similarity, weight: sim))
        }
        return kept
    }
}
