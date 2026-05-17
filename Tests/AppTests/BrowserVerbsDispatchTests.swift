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

@MainActor
final class BrowserVerbsDispatchTests: XCTestCase {
    private func makeWorkspace(
        terminalId: UUID = UUID(),
        bondedBrowserId: UUID? = nil,
        freeBrowserId: UUID? = nil
    ) -> Workspace {
        let terminal = Pane(id: terminalId, kind: .terminal)
        var ws = Workspace(name: "ws")
        ws.tabs[0].paneTree = PaneTree(.leaf(terminal))
        if let bondedId = bondedBrowserId {
            let bonded = Pane(
                id: bondedId, kind: .browser,
                browser: .init(url: "https://bonded", owner: .agent(terminalId))
            )
            ws.tabs[0].paneTree.splitRight(of: terminalId, with: bonded)
        }
        if let freeId = freeBrowserId {
            let free = Pane(
                id: freeId, kind: .browser,
                browser: .init(url: "https://free", owner: .free)
            )
            ws.tabs[0].paneTree.splitRight(of: terminalId, with: free)
        }
        return ws
    }

    func testResolve_explicitId_returnsOkWhenInWorkspace() {
        let bondedId = UUID()
        let ws = makeWorkspace(bondedBrowserId: bondedId)
        let ctrl = WorkspaceController(initial: [ws])
        let dispatcher = BrowserVerbDispatcher(workspaceController: ctrl)

        let result = dispatcher.resolveBrowserPaneId(
            callerSessionId: nil,
            explicitId: bondedId.uuidString,
            method: "browser_url"
        )
        XCTAssertEqual(result, .ok(bondedId))
    }

    func testResolve_explicitId_returnsErrWhenUnknownUUID() {
        let ws = makeWorkspace()
        let ctrl = WorkspaceController(initial: [ws])
        let dispatcher = BrowserVerbDispatcher(workspaceController: ctrl)

        let result = dispatcher.resolveBrowserPaneId(
            callerSessionId: nil,
            explicitId: UUID().uuidString,
            method: "browser_url"
        )
        if case .err(let e) = result {
            XCTAssertEqual(e.code, BrowserVerbDispatcher.ResolveErrorCode.browserIdNotFound)
        } else {
            XCTFail("expected error, got \(result)")
        }
    }

    func testResolve_explicitId_returnsErrWhenNotAUUIDString() {
        let dispatcher = BrowserVerbDispatcher()
        let result = dispatcher.resolveBrowserPaneId(
            callerSessionId: nil,
            explicitId: "not-a-uuid",
            method: "browser_url"
        )
        if case .err(let e) = result {
            XCTAssertEqual(e.code, BrowserVerbDispatcher.ResolveErrorCode.browserIdNotFound)
        } else {
            XCTFail("expected error")
        }
    }

    func testResolve_noExplicitNoSession_returnsErr() {
        let dispatcher = BrowserVerbDispatcher()
        let result = dispatcher.resolveBrowserPaneId(
            callerSessionId: nil, explicitId: nil, method: "browser_navigate"
        )
        if case .err(let e) = result {
            XCTAssertEqual(e.code, BrowserVerbDispatcher.ResolveErrorCode.noCallerSession)
        } else {
            XCTFail("expected error")
        }
    }

    func testResolve_sessionWithBondedBrowser_returnsOk() {
        let terminalId = UUID()
        let bondedId = UUID()
        let ws = makeWorkspace(terminalId: terminalId, bondedBrowserId: bondedId)
        let ctrl = WorkspaceController(initial: [ws])
        let dispatcher = BrowserVerbDispatcher(workspaceController: ctrl)

        let result = dispatcher.resolveBrowserPaneId(
            callerSessionId: terminalId, explicitId: nil, method: "browser_url"
        )
        XCTAssertEqual(result, .ok(bondedId))
    }

    func testResolve_sessionNoBonded_navigate_returnsAutoSpawnSentinel() {
        let terminalId = UUID()
        let ws = makeWorkspace(terminalId: terminalId)
        let ctrl = WorkspaceController(initial: [ws])
        let dispatcher = BrowserVerbDispatcher(workspaceController: ctrl)

        let result = dispatcher.resolveBrowserPaneId(
            callerSessionId: terminalId, explicitId: nil, method: "browser_navigate"
        )
        if case .err(let e) = result {
            XCTAssertEqual(e.code, BrowserVerbDispatcher.ResolveErrorCode.autoSpawnRequired)
        } else {
            XCTFail("expected auto_spawn_required signal")
        }
    }

    func testResolve_sessionNoBonded_nonNavigate_returnsNoBondedBrowser() {
        let terminalId = UUID()
        let ws = makeWorkspace(terminalId: terminalId)
        let ctrl = WorkspaceController(initial: [ws])
        let dispatcher = BrowserVerbDispatcher(workspaceController: ctrl)

        let result = dispatcher.resolveBrowserPaneId(
            callerSessionId: terminalId, explicitId: nil, method: "browser_url"
        )
        if case .err(let e) = result {
            XCTAssertEqual(e.code, BrowserVerbDispatcher.ResolveErrorCode.noBondedBrowser)
        } else {
            XCTFail("expected no_bonded_browser")
        }
    }

    func testResolve_freeBrowserDoesNotMatchAgentSession() {
        let terminalId = UUID()
        let freeId = UUID()
        let ws = makeWorkspace(terminalId: terminalId, freeBrowserId: freeId)
        let ctrl = WorkspaceController(initial: [ws])
        let dispatcher = BrowserVerbDispatcher(workspaceController: ctrl)

        let result = dispatcher.resolveBrowserPaneId(
            callerSessionId: terminalId, explicitId: nil, method: "browser_url"
        )
        if case .err(let e) = result {
            XCTAssertEqual(e.code, BrowserVerbDispatcher.ResolveErrorCode.noBondedBrowser)
        } else {
            XCTFail("expected no_bonded_browser")
        }
    }

    func testDispatch_unknownMethod_returnsMethodNotFound() async {
        let dispatcher = BrowserVerbDispatcher()
        let resp = await dispatcher.dispatch(
            method: "browser_no_such_thing",
            params: nil, id: 99, callerSessionId: nil
        )
        XCTAssertEqual(resp.error?.code, -32601)
        XCTAssertEqual(resp.id, 99)
    }

    func testDispatch_browserList_returnsEmptyArrayWhenNoController() async {
        let dispatcher = BrowserVerbDispatcher()
        let resp = await dispatcher.dispatch(
            method: "browser_list",
            params: nil, id: 1, callerSessionId: nil
        )
        XCTAssertNil(resp.error)
        let list = resp.result?.value as? [Any]
        XCTAssertEqual(list?.count, 0)
    }

    func testDispatch_browserList_returnsBrowsersForCallerWorkspace() async {
        let terminalId = UUID()
        let bondedId = UUID()
        let ws = makeWorkspace(terminalId: terminalId, bondedBrowserId: bondedId)
        let ctrl = WorkspaceController(initial: [ws])
        let dispatcher = BrowserVerbDispatcher(workspaceController: ctrl)

        let resp = await dispatcher.dispatch(
            method: "browser_list",
            params: nil, id: 2, callerSessionId: terminalId
        )
        let list = resp.result?.value as? [[String: Any]]
        XCTAssertEqual(list?.count, 1)
        XCTAssertEqual(list?.first?["id"] as? String, bondedId.uuidString)
        XCTAssertEqual(list?.first?["owner"] as? String, "agent")
        XCTAssertEqual(list?.first?["paired_terminal_id"] as? String, terminalId.uuidString)
        XCTAssertEqual(list?.first?["url"] as? String, "https://bonded")
    }
}
