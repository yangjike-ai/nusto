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
#if canImport(MLX)
import MLX
import MLXNN
#endif

protocol EmbeddingPipelineProtocol {
    func embed(_ text: String) async throws -> [Float]
}

/// nomic-embed-text via MLX. v1 stand-in: deterministic 384-dim hash vector.
actor EmbeddingPipeline: EmbeddingPipelineProtocol {
    static let dim = 384

    static let shared = EmbeddingPipeline()

    private init() {}

    func embed(_ text: String) async throws -> [Float] {
        // STAND-IN: produce a deterministic 384-dim float array from a hash of
        // the text. This lets us test SimilarityComputer / EdgeBuilder without
        // requiring a real embedding model.
        // TODO(replace): Load nomic-embed-text via MLX and run inference.
        return Self.hashEmbedding(of: text)
    }

    static func hashEmbedding(of text: String) -> [Float] {
        var values: [Float] = []
        var hash: UInt64 = 0xcbf29ce484222325
        let bytes = Array(text.utf8)
        for i in 0..<dim {
            for byte in bytes {
                hash ^= UInt64(byte) &+ UInt64(i)
                hash = hash &* 0x100000001b3
            }
            // Convert to float in [-1, 1]
            let v = Float(Int64(bitPattern: hash) % 1000) / 500.0 - 1.0
            values.append(v)
        }
        return values
    }
}
