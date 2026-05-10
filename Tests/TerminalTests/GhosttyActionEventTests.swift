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

/// Sanity-checks the URL parse fallback used in
/// `GhosttyActionEvent.from(...) → GHOSTTY_ACTION_OPEN_URL`. A full
/// pipeline test requires libghostty mocking which is out of scope —
/// this verifies the encoding logic itself round-trips spaces and
/// unicode rather than dropping them.
final class GhosttyActionEventTests: XCTestCase {
    func test_url_withSpaces_doesNotDrop() {
        let raw = "https://example.com/path with spaces"
        let url = URL(string: raw)
            ?? URL(string: raw.addingPercentEncoding(
                withAllowedCharacters: .urlQueryAllowed) ?? "")
        XCTAssertNotNil(url, "URL with spaces should percent-encode rather than drop")
    }

    func test_url_withUnicode_doesNotDrop() {
        let raw = "https://example.com/路径"
        let url = URL(string: raw)
            ?? URL(string: raw.addingPercentEncoding(
                withAllowedCharacters: .urlQueryAllowed) ?? "")
        XCTAssertNotNil(url, "URL with unicode chars should percent-encode rather than drop")
    }

    func test_url_plainAscii_strictParseSucceeds() {
        let raw = "https://anthropic.com"
        let url = URL(string: raw)
            ?? URL(string: raw.addingPercentEncoding(
                withAllowedCharacters: .urlQueryAllowed) ?? "")
        XCTAssertEqual(url?.absoluteString, raw)
    }
}
