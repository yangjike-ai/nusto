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
        let v = try await EmbeddingPipeline.shared.embed("hello")
        XCTAssertEqual(v.count, EmbeddingPipeline.dim)
    }

    func testEmbed_isDeterministic() async throws {
        let v1 = try await EmbeddingPipeline.shared.embed("text")
        let v2 = try await EmbeddingPipeline.shared.embed("text")
        XCTAssertEqual(v1, v2)
    }

    func testEmbed_differsForDifferentInputs() async throws {
        let v1 = try await EmbeddingPipeline.shared.embed("a")
        let v2 = try await EmbeddingPipeline.shared.embed("b")
        XCTAssertNotEqual(v1, v2)
    }
}
