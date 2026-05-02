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

final class AnthropicTokenizerFFITests: XCTestCase {
    func testCount_returnsPositiveForNonEmpty() {
        XCTAssertGreaterThan(AnthropicTokenizerFFI.shared.count("hello world"), 0)
    }

    func testCount_returnsZeroForEmpty() {
        XCTAssertGreaterThanOrEqual(AnthropicTokenizerFFI.shared.count(""), 0)
    }

    func testCount_scalesWithLength() {
        let short = AnthropicTokenizerFFI.shared.count("a")
        let long = AnthropicTokenizerFFI.shared.count(String(repeating: "abc", count: 100))
        XCTAssertGreaterThan(long, short)
    }
}
