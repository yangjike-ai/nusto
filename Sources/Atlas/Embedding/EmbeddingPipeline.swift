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

protocol EmbeddingPipelineProtocol: Sendable {
    func embed(_ text: String) async throws -> [Float]
}

/// Local embedding pipeline.
///
/// **Status: hashing-vectorizer (bag of unigrams + bigrams), not a learned
/// model.** Real semantic embeddings need MLX + a downloaded model
/// (nomic-embed-text, ~80 MB). That work is deferred — for V1, we ship
/// something that's actually useful for clustering even without ML.
///
/// Algorithm
/// 1. Lowercase, strip punctuation to spaces, split on whitespace.
/// 2. Keep tokens of length ≥ 2 (drops "a", "i", but keeps "go", "ai").
/// 3. Hash each unigram + adjacent bigram to a slot in a 384-dim vector,
///    accumulating term frequency.
/// 4. L2-normalize so cosine ∈ [0, 1] for non-negative vectors.
///
/// Properties
/// - Same text → identical vector → cosine = 1.0.
/// - Disjoint vocabulary → cosine ≈ 0.
/// - Shared vocabulary → cosine ∝ Jaccard-ish overlap, weighted by TF.
/// - Stable: deterministic per-process hash; persists across runs.
///
/// This isn't real semantic similarity — synonyms still look orthogonal.
/// But it's strictly better than the previous content-hash stand-in
/// (where every text mapped to a near-orthogonal random vector regardless
/// of content), and it's enough for the Atlas clustering view to start
/// surfacing real connections between memories.
actor EmbeddingPipeline: EmbeddingPipelineProtocol {
    static let dim = 384

    static let shared = EmbeddingPipeline()

    private init() {}

    func embed(_ text: String) async throws -> [Float] {
        return Self.hashingVectorize(text)
    }

    // MARK: - Hashing vectorizer

    /// Pure function — exposed for testing.
    static func hashingVectorize(_ text: String) -> [Float] {
        var v = [Float](repeating: 0, count: dim)
        let tokens = tokenize(text)
        guard !tokens.isEmpty else { return v }

        // Unigrams.
        for token in tokens {
            let slot = stableHash(token) % UInt64(dim)
            v[Int(slot)] += 1
        }
        // Bigrams (consecutive token pairs).
        if tokens.count >= 2 {
            for i in 0..<(tokens.count - 1) {
                let bigram = tokens[i] + " " + tokens[i + 1]
                let slot = stableHash(bigram) % UInt64(dim)
                v[Int(slot)] += 1
            }
        }
        // L2 normalize.
        var sumSq: Float = 0
        for x in v { sumSq += x * x }
        let norm = sqrt(sumSq)
        guard norm > 0 else { return v }
        for i in 0..<v.count { v[i] /= norm }
        return v
    }

    /// Tokenize: lowercase, replace punctuation with spaces, split, keep ≥ 2 chars.
    /// Treats CJK and Latin uniformly — CJK still ends up as runs of "word"
    /// scalars between separators, which is good enough for V1.
    static func tokenize(_ text: String) -> [String] {
        let lowered = text.lowercased()
        var current = ""
        var tokens: [String] = []
        for scalar in lowered.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else {
                if current.count >= 2 { tokens.append(current) }
                current = ""
            }
        }
        if current.count >= 2 { tokens.append(current) }
        return tokens
    }

    /// FNV-1a 64-bit hash. Stable across builds and runs (no per-process seed),
    /// so atlas vectors persist between sessions.
    static func stableHash(_ s: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in s.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return hash
    }

    // Old name kept for any caller that snuck in. Delegates to the new impl.
    static func hashEmbedding(of text: String) -> [Float] {
        return hashingVectorize(text)
    }
}
