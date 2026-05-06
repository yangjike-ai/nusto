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

final class AnthropicTokenizerFFITests: XCTestCase {
    private let tok = AnthropicTokenizerFFI.shared

    func testCount_returnsZeroForEmpty() {
        XCTAssertEqual(tok.count(""), 0)
    }

    func testCount_returnsPositiveForNonEmpty() {
        XCTAssertGreaterThan(tok.count("hello world"), 0)
    }

    func testCount_scalesWithLength() {
        let short = tok.count("a")
        let long = tok.count(String(repeating: "abc", count: 100))
        XCTAssertGreaterThan(long, short)
    }

    func testCount_asciiNearThreeAndAHalfCharsPerToken() {
        // 35 ASCII chars → ~10 tokens (35 / 3.5).
        let text = String(repeating: "a", count: 35)
        let n = tok.count(text)
        XCTAssertEqual(n, 10)
    }

    func testCount_cjkNearOneAndAHalfCharsPerToken() {
        // 15 CJK chars → 10 tokens (15 / 1.5). Each is non-ASCII.
        let text = String(repeating: "中", count: 15)
        let n = tok.count(text)
        XCTAssertEqual(n, 10)
    }

    func testCount_mixedAddsBothBuckets() {
        // 7 ASCII (2 tokens, ceil) + 3 CJK (2 tokens, ceil) = 4
        let n = tok.count("hello, 世界。")
        // ASCII: "hello, " = 7 chars / 3.5 = 2 tokens
        // Non-ASCII: "世界。" = 3 chars / 1.5 = 2 tokens
        XCTAssertEqual(n, 4)
    }

    func testCount_singleCharAlwaysAtLeastOne() {
        XCTAssertGreaterThanOrEqual(tok.count("a"), 1)
        XCTAssertGreaterThanOrEqual(tok.count("中"), 1)
    }
}
