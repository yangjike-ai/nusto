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

/// Smoke tests for the verbs added in T25–T27. Live `WKWebView` calls
/// require a real WKWebView, which we don't spin up in unit tests; these
/// tests exercise the resolution + JSON shape paths and verify each
/// verb is at least routed (no longer returning `Method not found`).
@MainActor
final class BrowserVerbsImplTests: XCTestCase {
    private func makeWorkspace(
        terminalId: UUID = UUID(),
        bondedBrowserId: UUID? = nil
    ) -> Workspace {
        let terminal = Pane(id: terminalId, kind: .terminal)
        var ws = Workspace(name: "ws")
        ws.tabs[0].paneTree = PaneTree(.leaf(terminal))
        if let bondedId = bondedBrowserId {
            let bonded = Pane(
                id: bondedId, kind: .browser,
                browser: .init(url: "https://bonded.example", owner: .agent(terminalId))
            )
            ws.tabs[0].paneTree.splitRight(of: terminalId, with: bonded)
        }
        return ws
    }

    // MARK: - T25: navigation

    func testDispatch_navigate_noSession_returnsNoCallerSession() async {
        let dispatcher = BrowserVerbDispatcher()
        let resp = await dispatcher.dispatch(
            method: "browser_navigate",
            params: ["url": AnyCodable("https://example.com")],
            id: 1, callerSessionId: nil
        )
        XCTAssertEqual(resp.error?.code, BrowserVerbDispatcher.ResolveErrorCode.noCallerSession)
    }

    func testDispatch_navigate_autoSpawn_succeedsForCallerWithTerminal() async {
        let terminalId = UUID()
        let ws = makeWorkspace(terminalId: terminalId)
        let ctrl = WorkspaceController(initial: [ws])
        let dispatcher = BrowserVerbDispatcher(workspaceController: ctrl)
        let resp = await dispatcher.dispatch(
            method: "browser_navigate",
            params: ["url": AnyCodable("https://example.com")],
            id: 7, callerSessionId: terminalId
        )
        // No registered WKWebView, but spawn returns the new pane id and
        // the verb's success response carries it.
        XCTAssertNil(resp.error)
        let dict = resp.result?.value as? [String: Any]
        XCTAssertEqual(dict?["url"] as? String, "https://example.com")
        XCTAssertNotNil(dict?["browser_id"] as? String)
    }

    func testDispatch_navigate_existingBondedNoWebView_returnsNoWebView() async {
        let terminalId = UUID()
        let bondedId = UUID()
        let ws = makeWorkspace(terminalId: terminalId, bondedBrowserId: bondedId)
        let ctrl = WorkspaceController(initial: [ws])
        let dispatcher = BrowserVerbDispatcher(workspaceController: ctrl)
        let resp = await dispatcher.dispatch(
            method: "browser_navigate",
            params: ["url": AnyCodable("https://x")],
            id: 1, callerSessionId: terminalId
        )
        // resolution succeeds (bonded pane exists in workspace), but the
        // WKWebView registry isn't populated under unit-test conditions.
        XCTAssertEqual(resp.error?.code, -32004)
    }

    // MARK: - browser_url / browser_title (workspace fallback path)

    func testDispatch_browserURL_fallsBackToPanePersistedURL() async {
        let terminalId = UUID()
        let bondedId = UUID()
        let ws = makeWorkspace(terminalId: terminalId, bondedBrowserId: bondedId)
        let ctrl = WorkspaceController(initial: [ws])
        let dispatcher = BrowserVerbDispatcher(workspaceController: ctrl)
        let resp = await dispatcher.dispatch(
            method: "browser_url", params: nil, id: 9, callerSessionId: terminalId
        )
        XCTAssertNil(resp.error)
        let dict = resp.result?.value as? [String: Any]
        XCTAssertEqual(dict?["url"] as? String, "https://bonded.example")
    }

    func testDispatch_browserTitle_fallsBackToPanePersistedTitle() async {
        let terminalId = UUID()
        let bondedId = UUID()
        let ws = makeWorkspace(terminalId: terminalId, bondedBrowserId: bondedId)
        let ctrl = WorkspaceController(initial: [ws])
        let dispatcher = BrowserVerbDispatcher(workspaceController: ctrl)
        let resp = await dispatcher.dispatch(
            method: "browser_title", params: nil, id: 11, callerSessionId: terminalId
        )
        XCTAssertNil(resp.error)
        let dict = resp.result?.value as? [String: Any]
        XCTAssertNotNil(dict?["title"])
    }

    // MARK: - back/forward/reload return no_webview when unregistered

    func testDispatch_back_unregisteredWebView_returnsNoWebView() async {
        let terminalId = UUID()
        let bondedId = UUID()
        let ws = makeWorkspace(terminalId: terminalId, bondedBrowserId: bondedId)
        let ctrl = WorkspaceController(initial: [ws])
        let dispatcher = BrowserVerbDispatcher(workspaceController: ctrl)
        let resp = await dispatcher.dispatch(
            method: "browser_back", params: nil, id: 2, callerSessionId: terminalId
        )
        XCTAssertEqual(resp.error?.code, -32004)
    }

    func testDispatch_forward_unregisteredWebView_returnsNoWebView() async {
        let terminalId = UUID()
        let bondedId = UUID()
        let ws = makeWorkspace(terminalId: terminalId, bondedBrowserId: bondedId)
        let ctrl = WorkspaceController(initial: [ws])
        let dispatcher = BrowserVerbDispatcher(workspaceController: ctrl)
        let resp = await dispatcher.dispatch(
            method: "browser_forward", params: nil, id: 2, callerSessionId: terminalId
        )
        XCTAssertEqual(resp.error?.code, -32004)
    }

    func testDispatch_reload_unregisteredWebView_returnsNoWebView() async {
        let terminalId = UUID()
        let bondedId = UUID()
        let ws = makeWorkspace(terminalId: terminalId, bondedBrowserId: bondedId)
        let ctrl = WorkspaceController(initial: [ws])
        let dispatcher = BrowserVerbDispatcher(workspaceController: ctrl)
        let resp = await dispatcher.dispatch(
            method: "browser_reload", params: nil, id: 2, callerSessionId: terminalId
        )
        XCTAssertEqual(resp.error?.code, -32004)
    }

    // MARK: - T26: DOM verbs route correctly

    func testDispatch_snapshot_unregisteredWebView_returnsNoWebView() async {
        let terminalId = UUID()
        let bondedId = UUID()
        let ws = makeWorkspace(terminalId: terminalId, bondedBrowserId: bondedId)
        let ctrl = WorkspaceController(initial: [ws])
        let dispatcher = BrowserVerbDispatcher(workspaceController: ctrl)
        let resp = await dispatcher.dispatch(
            method: "browser_snapshot", params: nil, id: 3, callerSessionId: terminalId
        )
        XCTAssertEqual(resp.error?.code, -32004)
    }

    func testDispatch_click_missingRef_returnsInvalidParams() async {
        let terminalId = UUID()
        let bondedId = UUID()
        let ws = makeWorkspace(terminalId: terminalId, bondedBrowserId: bondedId)
        let ctrl = WorkspaceController(initial: [ws])
        let dispatcher = BrowserVerbDispatcher(workspaceController: ctrl)
        let resp = await dispatcher.dispatch(
            method: "browser_click", params: nil, id: 4, callerSessionId: terminalId
        )
        XCTAssertEqual(resp.error?.code, -32602)
    }

    func testDispatch_fill_missingRef_returnsInvalidParams() async {
        let terminalId = UUID()
        let bondedId = UUID()
        let ws = makeWorkspace(terminalId: terminalId, bondedBrowserId: bondedId)
        let ctrl = WorkspaceController(initial: [ws])
        let dispatcher = BrowserVerbDispatcher(workspaceController: ctrl)
        let resp = await dispatcher.dispatch(
            method: "browser_fill", params: ["text": AnyCodable("hi")], id: 5, callerSessionId: terminalId
        )
        XCTAssertEqual(resp.error?.code, -32602)
    }

    func testDispatch_evaluate_missingJS_returnsInvalidParams() async {
        let terminalId = UUID()
        let bondedId = UUID()
        let ws = makeWorkspace(terminalId: terminalId, bondedBrowserId: bondedId)
        let ctrl = WorkspaceController(initial: [ws])
        let dispatcher = BrowserVerbDispatcher(workspaceController: ctrl)
        let resp = await dispatcher.dispatch(
            method: "browser_evaluate", params: nil, id: 6, callerSessionId: terminalId
        )
        XCTAssertEqual(resp.error?.code, -32602)
    }

    func testDispatch_screenshot_unregisteredWebView_returnsNoWebView() async {
        let terminalId = UUID()
        let bondedId = UUID()
        let ws = makeWorkspace(terminalId: terminalId, bondedBrowserId: bondedId)
        let ctrl = WorkspaceController(initial: [ws])
        let dispatcher = BrowserVerbDispatcher(workspaceController: ctrl)
        let resp = await dispatcher.dispatch(
            method: "browser_screenshot", params: nil, id: 8, callerSessionId: terminalId
        )
        XCTAssertEqual(resp.error?.code, -32004)
    }

    // MARK: - T27: console_logs

    func testDispatch_consoleLogs_unregisteredWebView_returnsNoWebView() async {
        let terminalId = UUID()
        let bondedId = UUID()
        let ws = makeWorkspace(terminalId: terminalId, bondedBrowserId: bondedId)
        let ctrl = WorkspaceController(initial: [ws])
        let dispatcher = BrowserVerbDispatcher(workspaceController: ctrl)
        let resp = await dispatcher.dispatch(
            method: "browser_console_logs", params: nil, id: 10, callerSessionId: terminalId
        )
        XCTAssertEqual(resp.error?.code, -32004)
    }

    func testDispatch_consoleLogs_acceptsSinceParam() async {
        // The since param is read off Int or Double; resolution
        // succeeds, then we hit no_webview because the registry is
        // empty in unit tests. This proves the param handling doesn't
        // crash with various numeric encodings.
        let terminalId = UUID()
        let bondedId = UUID()
        let ws = makeWorkspace(terminalId: terminalId, bondedBrowserId: bondedId)
        let ctrl = WorkspaceController(initial: [ws])
        let dispatcher = BrowserVerbDispatcher(workspaceController: ctrl)
        let resp = await dispatcher.dispatch(
            method: "browser_console_logs",
            params: ["since": AnyCodable(123_000)], id: 12, callerSessionId: terminalId
        )
        XCTAssertEqual(resp.error?.code, -32004)
    }
}
