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

/// Exercises `GhosttyActionEvent.parseOpenURL` directly — the shared
/// parser used by every OPEN_URL action. Full action-pipeline coverage
/// (kind handling, paneId resolution) lives in `GhosttyActionDispatcherTests`.
final class GhosttyActionEventTests: XCTestCase {
    func test_parseOpenURL_plainAscii() {
        XCTAssertEqual(
            GhosttyActionEvent.parseOpenURL("https://anthropic.com")?.absoluteString,
            "https://anthropic.com"
        )
    }

    func test_parseOpenURL_withSpaces_percentEncodes() {
        let url = GhosttyActionEvent.parseOpenURL("https://example.com/path with spaces")
        XCTAssertEqual(url?.scheme, "https")
        XCTAssertNotNil(url, "URL with spaces should percent-encode rather than drop")
    }

    func test_parseOpenURL_withUnicode_percentEncodes() {
        let url = GhosttyActionEvent.parseOpenURL("https://example.com/路径")
        XCTAssertEqual(url?.scheme, "https")
    }

    /// ⌘+click on a bare filesystem path must yield a `file://` URL or
    /// `NSWorkspace.open` silently refuses it.
    func test_parseOpenURL_absolutePath_isFileURL() {
        let url = GhosttyActionEvent.parseOpenURL("/Users/test/work/index.html")
        XCTAssertEqual(url?.isFileURL, true)
        XCTAssertEqual(url?.path, "/Users/test/work/index.html")
    }

    func test_parseOpenURL_tildePath_expandsHome() {
        let url = GhosttyActionEvent.parseOpenURL("~/Documents/foo.txt")
        XCTAssertEqual(url?.isFileURL, true)
        XCTAssertEqual(url?.path,
                       (NSString(string: "~/Documents/foo.txt") as String as NSString)
                            .expandingTildeInPath)
    }
}
