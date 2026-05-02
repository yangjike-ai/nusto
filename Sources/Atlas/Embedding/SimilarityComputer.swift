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

enum SimilarityComputer {
    static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Double = 0, magA: Double = 0, magB: Double = 0
        for i in 0..<a.count {
            let ai = Double(a[i]), bi = Double(b[i])
            dot += ai * bi
            magA += ai * ai
            magB += bi * bi
        }
        guard magA > 0 && magB > 0 else { return 0 }
        return dot / (sqrt(magA) * sqrt(magB))
    }

    /// Compute pairwise cosine similarity above threshold. O(n²); for ~250 nodes this is fine.
    /// Returns `(idA, idB, similarity)` for distinct pairs.
    static func pairsAboveThreshold(_ embeddings: [(UUID, [Float])], threshold: Double = 0.78)
        -> [(UUID, UUID, Double)]
    {
        var result: [(UUID, UUID, Double)] = []
        for i in 0..<embeddings.count {
            for j in (i + 1)..<embeddings.count {
                let sim = cosine(embeddings[i].1, embeddings[j].1)
                if sim >= threshold {
                    result.append((embeddings[i].0, embeddings[j].0, sim))
                }
            }
        }
        return result
    }
}
