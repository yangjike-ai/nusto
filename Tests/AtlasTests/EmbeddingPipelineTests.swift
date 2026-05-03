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

final class EmbeddingPipelineTests: XCTestCase {
    func testEmbed_returns384Dim() async throws {
        let v = try await EmbeddingPipeline.shared.embed("hello world")
        XCTAssertEqual(v.count, EmbeddingPipeline.dim)
    }

    func testEmbed_isDeterministic() async throws {
        let v1 = try await EmbeddingPipeline.shared.embed("ml research notes")
        let v2 = try await EmbeddingPipeline.shared.embed("ml research notes")
        XCTAssertEqual(v1, v2)
    }

    func testEmbed_differsForDifferentInputs() async throws {
        let v1 = try await EmbeddingPipeline.shared.embed("alpha beta")
        let v2 = try await EmbeddingPipeline.shared.embed("gamma delta")
        XCTAssertNotEqual(v1, v2)
    }

    // MARK: - Hashing vectorizer behaviour

    func testTokenize_dropsShortAndPunctuation() {
        XCTAssertEqual(
            EmbeddingPipeline.tokenize("Hello, AI! Go-now."),
            ["hello", "ai", "go", "now"]
        )
    }

    func testTokenize_dropsSingleChars() {
        XCTAssertEqual(
            EmbeddingPipeline.tokenize("a b cd ef"),
            ["cd", "ef"]
        )
    }

    func testHashingVectorize_emptyReturnsZeros() {
        let v = EmbeddingPipeline.hashingVectorize("")
        XCTAssertEqual(v.count, EmbeddingPipeline.dim)
        XCTAssertTrue(v.allSatisfy { $0 == 0 })
    }

    func testHashingVectorize_isUnitNorm() {
        let v = EmbeddingPipeline.hashingVectorize("the quick brown fox")
        var sumSq: Float = 0
        for x in v { sumSq += x * x }
        XCTAssertEqual(sqrt(sumSq), 1.0, accuracy: 0.001)
    }

    func testCosine_identicalText_isOne() {
        let a = EmbeddingPipeline.hashingVectorize("retry policy in fetcher")
        let b = EmbeddingPipeline.hashingVectorize("retry policy in fetcher")
        XCTAssertEqual(SimilarityComputer.cosine(a, b), 1.0, accuracy: 0.001)
    }

    func testCosine_disjointVocabulary_isLow() {
        let a = EmbeddingPipeline.hashingVectorize("matrix factorization linear algebra")
        let b = EmbeddingPipeline.hashingVectorize("kubernetes deployment yaml")
        let sim = SimilarityComputer.cosine(a, b)
        XCTAssertLessThan(sim, 0.15, "Disjoint texts should be near-orthogonal, got \(sim)")
    }

    func testCosine_sharedVocabulary_isHigher() {
        // Two memos that both talk about retry + fetcher.
        let a = EmbeddingPipeline.hashingVectorize("retry policy fetcher http timeout")
        let b = EmbeddingPipeline.hashingVectorize("fetcher retry timeout backoff strategy")
        let disjoint = EmbeddingPipeline.hashingVectorize("kubernetes deployment yaml")
        let simAB = SimilarityComputer.cosine(a, b)
        let simAD = SimilarityComputer.cosine(a, disjoint)
        XCTAssertGreaterThan(simAB, simAD,
            "Shared-vocab pair (\(simAB)) should be more similar than disjoint pair (\(simAD))")
        XCTAssertGreaterThan(simAB, 0.3,
            "Shared-vocab pair should clear a meaningful threshold, got \(simAB)")
    }
}
