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

final class PaneBrowserStateTests: XCTestCase {
    func testFreeBrowserCodableRoundTrip() throws {
        let pane = Pane(
            kind: .browser,
            browser: .init(url: "https://example.com", owner: .free)
        )
        let data = try JSONEncoder().encode(pane)
        let decoded = try JSONDecoder().decode(Pane.self, from: data)
        XCTAssertEqual(decoded.browser?.url, "https://example.com")
        XCTAssertEqual(decoded.browser?.owner, .free)
    }

    func testBondedBrowserCodableRoundTrip() throws {
        let sid = UUID()
        let pane = Pane(
            kind: .browser,
            browser: .init(url: "https://x", owner: .agent(sid))
        )
        let decoded = try JSONDecoder().decode(
            Pane.self,
            from: try JSONEncoder().encode(pane)
        )
        XCTAssertEqual(decoded.browser?.owner, .agent(sid))
    }

    func testTerminalPaneEncodesNoBrowserField() throws {
        let pane = Pane(kind: .terminal)
        let json = String(data: try JSONEncoder().encode(pane), encoding: .utf8)!
        XCTAssertFalse(json.contains("\"browser\""))
    }
}
