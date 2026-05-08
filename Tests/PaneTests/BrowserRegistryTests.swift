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
import WebKit
@testable import Nusto

@MainActor
final class BrowserRegistryTests: XCTestCase {
    func testRegisterAndLookup() {
        let reg = BrowserRegistry()
        let id = UUID()
        let webView = WKWebView()
        reg.register(paneId: id, webView: webView)
        XCTAssertTrue(reg.webView(for: id) === webView)
    }

    func testUnregister() {
        let reg = BrowserRegistry()
        let id = UUID()
        reg.register(paneId: id, webView: WKWebView())
        reg.unregister(paneId: id)
        XCTAssertNil(reg.webView(for: id))
    }

    func testAllPaneIds() {
        let reg = BrowserRegistry()
        let id1 = UUID()
        let id2 = UUID()
        reg.register(paneId: id1, webView: WKWebView())
        reg.register(paneId: id2, webView: WKWebView())
        XCTAssertEqual(Set(reg.allPaneIds), Set([id1, id2]))
    }
}
