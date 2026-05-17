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

final class WorkspacePersistenceBrowserTests: XCTestCase {
    var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-ws-browser-\(UUID())")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testPersistence_roundTripsFreeBrowserPane() throws {
        let store = WorkspacePersistence(directory: tempDir)
        let terminal = Pane(kind: .terminal)
        let browser = Pane(
            kind: .browser,
            browser: .init(url: "https://example.com", owner: .free)
        )
        var workspace = Workspace(name: "WithFreeBrowser")
        workspace.tabs[0].paneTree = PaneTree(
            .split(
                id: UUID(), direction: .vertical, ratio: 0.5,
                left: .leaf(terminal), right: .leaf(browser)
            )
        )
        try store.save(workspaces: [workspace], activeId: workspace.id)

        let loaded = try store.load()
        let restored = loaded.workspaces.first
        let restoredBrowser = firstBrowserLeaf(restored?.activeTab?.paneTree.root)
        XCTAssertEqual(restoredBrowser?.browser?.url, "https://example.com")
        XCTAssertEqual(restoredBrowser?.browser?.owner, .free)
    }

    func testPersistence_roundTripsBondedBrowserPane() throws {
        let store = WorkspacePersistence(directory: tempDir)
        let terminal = Pane(kind: .terminal)
        let sid = terminal.id
        let browser = Pane(
            kind: .browser,
            browser: .init(url: "https://nusto.dev", owner: .agent(sid))
        )
        var workspace = Workspace(name: "WithBondedBrowser")
        workspace.tabs[0].paneTree = PaneTree(
            .split(
                id: UUID(), direction: .vertical, ratio: 0.5,
                left: .leaf(terminal), right: .leaf(browser)
            )
        )
        try store.save(workspaces: [workspace], activeId: workspace.id)

        let loaded = try store.load()
        let restored = loaded.workspaces.first
        let restoredBrowser = firstBrowserLeaf(restored?.activeTab?.paneTree.root)
        XCTAssertEqual(restoredBrowser?.browser?.url, "https://nusto.dev")
        XCTAssertEqual(restoredBrowser?.browser?.owner, .agent(sid))
    }

    func testReconcile_resetsOrphanedAgentToFree() {
        // Browser bonded to a session id that does NOT exist in any
        // workspace tree (terminal pane was deleted). Reconcile should
        // reset owner to .free.
        let orphanSid = UUID()
        let terminal = Pane(kind: .terminal)
        let browser = Pane(
            kind: .browser,
            browser: .init(url: "https://x", owner: .agent(orphanSid))
        )
        var workspace = Workspace(name: "Orphan")
        workspace.tabs[0].paneTree = PaneTree(
            .split(
                id: UUID(), direction: .vertical, ratio: 0.5,
                left: .leaf(terminal), right: .leaf(browser)
            )
        )

        let reconciled = WorkspaceController
            .reconcilingBrowserOwnership(in: [workspace])

        let recovered = firstBrowserLeaf(reconciled.first?.activeTab?.paneTree.root)
        XCTAssertEqual(recovered?.browser?.owner, .free)
    }

    func testReconcile_keepsBondedAgentWhenTerminalStillPresent() {
        // Browser bonded to a terminal pane that IS in the same tree —
        // reconcile must leave it alone.
        let terminal = Pane(kind: .terminal)
        let sid = terminal.id
        let browser = Pane(
            kind: .browser,
            browser: .init(url: "https://x", owner: .agent(sid))
        )
        var workspace = Workspace(name: "StillBonded")
        workspace.tabs[0].paneTree = PaneTree(
            .split(
                id: UUID(), direction: .vertical, ratio: 0.5,
                left: .leaf(terminal), right: .leaf(browser)
            )
        )

        let reconciled = WorkspaceController
            .reconcilingBrowserOwnership(in: [workspace])

        let stillBonded = firstBrowserLeaf(reconciled.first?.activeTab?.paneTree.root)
        XCTAssertEqual(stillBonded?.browser?.owner, .agent(sid))
    }

    private func firstBrowserLeaf(_ node: PaneNode?) -> Pane? {
        guard let node else { return nil }
        switch node {
        case .leaf(let pane):
            return pane.kind == .browser ? pane : nil
        case .split(_, _, _, let l, let r):
            return firstBrowserLeaf(l) ?? firstBrowserLeaf(r)
        }
    }
}
