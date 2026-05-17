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

final class AppModelTests: XCTestCase {
    @MainActor
    private func makeIsolatedModel(startsBackgroundServices: Bool = false) -> AppModel {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-appmodel-\(UUID())")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        return AppModel(
            persistence: WorkspacePersistence(directory: tempDir),
            settingsStore: SettingsStore(directory: tempDir),
            startsBackgroundServices: startsBackgroundServices
        )
    }

    @MainActor
    func testInitialState_hasOneWorkspace() {
        let model = makeIsolatedModel()
        XCTAssertEqual(model.workspaces.workspaces.count, 1)
    }

    @MainActor
    func testInitialState_activeWorkspaceSet() {
        let model = makeIsolatedModel()
        XCTAssertNotNil(model.workspaces.activeId)
    }

    @MainActor
    func testInitialState_canDisableBackgroundHeartbeatForTests() {
        let model = makeIsolatedModel(startsBackgroundServices: false)

        XCTAssertNil(model.heartbeat.latestServerTime)
        XCTAssertEqual(model.heartbeat.latestIntervalSeconds, 3600)
        XCTAssertEqual(model.update.state, .idle)
    }

    @MainActor
    func testDefaultBackgroundServicesDisabledUnderXCTest() {
        XCTAssertFalse(AppModel.defaultStartsBackgroundServices)
    }

    @MainActor
    func testCloseFocusedPaneRemovesRemoteTerminalRegistration() {
        let model = makeIsolatedModel()
        guard let workspaceId = model.workspaces.activeId else {
            XCTFail("Expected initial workspace")
            return
        }
        model.workspaces.splitFocusedRight(in: workspaceId)
        guard let paneId = model.workspaces.workspaces
            .first(where: { $0.id == workspaceId })?
            .activeTab?.paneTree
            .focusedPaneId
        else {
            XCTFail("Expected focused pane")
            return
        }
        model.remote.sessionRegistry.upsertTerminal(.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: nil,
            visibleText: ""
        ))

        let closedPaneId = model.closeFocusedPane(in: workspaceId)

        XCTAssertEqual(closedPaneId, paneId)
        XCTAssertFalse(model.remote.sessionRegistry.containsTerminal(paneId: paneId))
    }

    // MARK: - Cascade close (Task 19)

    @MainActor
    func testClosePaneCascading_closesBondedBrowserWithEmptyURL() {
        let model = makeIsolatedModel()
        guard let wsId = model.workspaces.activeId,
              let terminalId = model.workspaces.workspaces
                  .first(where: { $0.id == wsId })?.activeTab?.paneTree.focusedPaneId
        else { XCTFail("Expected initial pane"); return }

        // Bonded browser with empty URL → no alert path.
        guard let bondedId = model.workspaces
            .spawnBrowserPane(near: terminalId, url: "", owner: .agent(terminalId))
        else { XCTFail("Expected to spawn bonded browser"); return }

        // Add a sibling terminal so the workspace doesn't refuse to close
        // its only pane (closeFocusedPane requires leafCount > 1).
        model.workspaces.splitFocusedRight(in: wsId)

        XCTAssertTrue(model.closePaneCascading(paneId: terminalId))

        let remaining = model.workspaces.workspaces
            .first(where: { $0.id == wsId })?.activeTab?.paneTree.allPaneIds ?? []
        XCTAssertFalse(remaining.contains(terminalId), "Terminal should be gone")
        XCTAssertFalse(remaining.contains(bondedId), "Bonded browser should be gone")
    }

    @MainActor
    func testClosePaneCascading_leavesUnboundBrowsersAlone() {
        let model = makeIsolatedModel()
        guard let wsId = model.workspaces.activeId,
              let terminalId = model.workspaces.workspaces
                  .first(where: { $0.id == wsId })?.activeTab?.paneTree.focusedPaneId
        else { XCTFail("Expected initial pane"); return }

        guard let bondedId = model.workspaces
                  .spawnBrowserPane(near: terminalId, url: "", owner: .agent(terminalId)),
              let freeId = model.workspaces
                  .spawnBrowserPane(near: terminalId, url: "", owner: .free)
        else { XCTFail("Expected to spawn browsers"); return }

        XCTAssertTrue(model.closePaneCascading(paneId: terminalId))

        let remaining = model.workspaces.workspaces
            .first(where: { $0.id == wsId })?.activeTab?.paneTree.allPaneIds ?? []
        XCTAssertFalse(remaining.contains(terminalId), "Terminal should be gone")
        XCTAssertFalse(remaining.contains(bondedId), "Bonded browser should be gone")
        XCTAssertTrue(remaining.contains(freeId), "Free browser should remain")
    }

    @MainActor
    func testClosePaneCascading_plainTerminalUnaffected() {
        let model = makeIsolatedModel()
        guard let wsId = model.workspaces.activeId,
              let firstId = model.workspaces.workspaces
                  .first(where: { $0.id == wsId })?.activeTab?.paneTree.focusedPaneId
        else { XCTFail("Expected initial pane"); return }

        // Two plain terminals, no browsers — cascade should be a no-op
        // beyond the regular close.
        model.workspaces.splitFocusedRight(in: wsId)

        XCTAssertTrue(model.closePaneCascading(paneId: firstId))

        let remaining = model.workspaces.workspaces
            .first(where: { $0.id == wsId })?.activeTab?.paneTree.allPaneIds ?? []
        XCTAssertFalse(remaining.contains(firstId))
        XCTAssertEqual(remaining.count, 1)
    }

    // MARK: - Browser MCP wiring (Task 29)

    @MainActor
    func testStartBrowserMCP_bindsSocketAndCleansUpOnStop() throws {
        let model = makeIsolatedModel()
        // makeIsolatedModel uses startsBackgroundServices: false to avoid
        // racing the heartbeat — call startBrowserMCP() explicitly so this
        // test exercises the live bind path without dragging in the rest
        // of the background services.
        model.startBrowserMCP()
        defer { model.stopBrowserMCP() }

        let socketURL = model.browserSocketServer.socketURL
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: socketURL.path),
            "BrowserSocketServer should bind a socket file at \(socketURL.path)"
        )

        model.stopBrowserMCP()
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: socketURL.path),
            "stopBrowserMCP should remove the per-pid runtime directory"
        )
    }

    @MainActor
    func testCloseWorkspaceRemovesRemoteTerminalRegistrations() {
        let model = makeIsolatedModel()
        guard let workspaceId = model.workspaces.activeId else {
            XCTFail("Expected initial workspace")
            return
        }
        model.workspaces.splitFocusedRight(in: workspaceId)
        guard let paneIds = model.workspaces.workspaces
            .first(where: { $0.id == workspaceId })?
            .activeTab?.paneTree
            .allPaneIds
        else {
            XCTFail("Expected workspace panes")
            return
        }
        paneIds.forEach { paneId in
            model.remote.sessionRegistry.upsertTerminal(.fake(
                paneId: paneId,
                title: "Claude",
                foregroundPID: nil,
                visibleText: ""
            ))
        }

        let closedPaneIds = model.closeWorkspace(id: workspaceId)

        XCTAssertEqual(Set(closedPaneIds), Set(paneIds))
        paneIds.forEach { paneId in
            XCTAssertFalse(model.remote.sessionRegistry.containsTerminal(paneId: paneId))
        }
    }
}
