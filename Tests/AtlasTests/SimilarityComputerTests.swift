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

final class SimilarityComputerTests: XCTestCase {
    func testCosineSim_identicalVectors_returns1() {
        let a: [Float] = [1, 0, 0]
        XCTAssertEqual(SimilarityComputer.cosine(a, a), 1.0, accuracy: 0.001)
    }

    func testCosineSim_orthogonalVectors_returns0() {
        let a: [Float] = [1, 0]
        let b: [Float] = [0, 1]
        XCTAssertEqual(SimilarityComputer.cosine(a, b), 0.0, accuracy: 0.001)
    }

    func testCosineSim_oppositeVectors_returnsMinus1() {
        let a: [Float] = [1, 0]
        let b: [Float] = [-1, 0]
        XCTAssertEqual(SimilarityComputer.cosine(a, b), -1.0, accuracy: 0.001)
    }

    func testPairs_filtersAboveThreshold() {
        let embeddings: [(UUID, [Float])] = [
            (UUID(), [1, 0, 0]),
            (UUID(), [0.9, 0.1, 0]),
            (UUID(), [0, 1, 0])
        ]
        let pairs = SimilarityComputer.pairsAboveThreshold(embeddings, threshold: 0.85)
        XCTAssertEqual(pairs.count, 1)
    }
}
