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
    func testAtlasGrokMemoryUsesOnlyAValidatedEffectiveHome() throws {
        let model = makeIsolatedModel()
        let temporaryPath = FileManager.default.temporaryDirectory.path
        let canonicalTemporaryPath = temporaryPath.hasPrefix("/var/")
            ? "/private\(temporaryPath)"
            : temporaryPath
        let root = URL(fileURLWithPath: canonicalTemporaryPath, isDirectory: true)
            .appendingPathComponent("nusto-grok-atlas-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        var settings = model.settings
        settings.quota.grokHomeOverride =
            root.appendingPathComponent("missing").path
        model.settings = settings

        XCTAssertNil(model.memoryStore.scope.grokHomeDirectory)
        XCTAssertFalse(model.memoryStore.scope.isEnabled(.grokMemory))

        let validHome = root.appendingPathComponent(".grok", isDirectory: true)
        try FileManager.default.createDirectory(
            at: validHome,
            withIntermediateDirectories: true
        )
        settings.quota.grokHomeOverride = validHome.path
        model.settings = settings

        XCTAssertEqual(model.memoryStore.scope.grokHomeDirectory, validHome.path)
        XCTAssertTrue(model.memoryStore.scope.isEnabled(.grokMemory))
    }

    @MainActor
    func testGrokTrackingFailedInstallRemainsVisibleAndRetriesSameConfiguration() throws {
        let temporaryPath = FileManager.default.temporaryDirectory.path
        let canonicalTemporaryPath = temporaryPath.hasPrefix("/var/")
            ? "/private\(temporaryPath)"
            : temporaryPath
        let root = URL(fileURLWithPath: canonicalTemporaryPath, isDirectory: true)
            .appendingPathComponent("nusto-grok-tracking-\(UUID())", isDirectory: true)
        let homeURL = root.appendingPathComponent(".grok", isDirectory: true)
        try FileManager.default.createDirectory(at: homeURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let attempts = GrokHookInstallAttempts()
        let selection = try GrokHomeResolver.resolve(
            override: homeURL.path,
            environment: [:],
            homeDirectory: root
        )
        let model = AppModel(
            persistence: WorkspacePersistence(directory: root),
            settingsStore: SettingsStore(directory: root),
            startsBackgroundServices: false,
            constructsRemoteController: false,
            grokHookInstallerFactory: { _ in
                SequencedGrokHookInstaller(
                    eventURL: root.appendingPathComponent("events.jsonl"),
                    attempts: attempts
                )
            },
            startsHeartbeatAutomatically: false
        )

        model._testConfigureGrokTracking(enabled: true, home: selection)
        XCTAssertEqual(attempts.count, 1)
        guard case .failed(let message) = model.grokTrackingState else {
            return XCTFail("Expected failed tracking state")
        }
        XCTAssertEqual(message, GrokHookInstallFixtureError.firstAttempt.localizedDescription)

        // Reapplying an unchanged Settings/Home generation must retry rather
        // than treating the failed install as already active.
        model._testConfigureGrokTracking(enabled: true, home: selection)
        XCTAssertEqual(attempts.count, 2)
        XCTAssertEqual(model.grokTrackingState, .active)

        model._testConfigureGrokTracking(enabled: false, home: selection)
        XCTAssertEqual(model.grokTrackingState, .disabled)
    }

    func testGrokAttentionNotificationCatalogContainsEnglishAndChineseCopy() throws {
        XCTAssertEqual(
            GrokAttentionNotificationCopy.bodyKey(for: .permissionPrompt),
            GrokAttentionNotificationCopy.permissionBodyKey
        )
        XCTAssertEqual(
            GrokAttentionNotificationCopy.bodyKey(for: .agentError),
            GrokAttentionNotificationCopy.errorBodyKey
        )

        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let catalogURL = repositoryRoot.appendingPathComponent(
            "Resources/Localizable.xcstrings"
        )
        let data = try Data(contentsOf: catalogURL)
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        let strings = try XCTUnwrap(root["strings"] as? [String: Any])

        func value(_ key: String, locale: String) throws -> String {
            let entry = try XCTUnwrap(strings[key] as? [String: Any])
            let localizations = try XCTUnwrap(
                entry["localizations"] as? [String: Any]
            )
            let localization = try XCTUnwrap(
                localizations[locale] as? [String: Any]
            )
            let unit = try XCTUnwrap(
                localization["stringUnit"] as? [String: Any]
            )
            return try XCTUnwrap(unit["value"] as? String)
        }

        XCTAssertEqual(
            try value(GrokAttentionNotificationCopy.titleKey, locale: "zh-Hans"),
            "Grok Build"
        )
        XCTAssertEqual(
            try value(GrokAttentionNotificationCopy.permissionBodyKey, locale: "en"),
            "Grok Build is waiting for permission."
        )
        XCTAssertEqual(
            try value(GrokAttentionNotificationCopy.permissionBodyKey, locale: "zh-Hans"),
            "Grok Build 正在等待授权。"
        )
        XCTAssertEqual(
            try value(GrokAttentionNotificationCopy.errorBodyKey, locale: "en"),
            "Grok Build needs attention."
        )
        XCTAssertEqual(
            try value(GrokAttentionNotificationCopy.errorBodyKey, locale: "zh-Hans"),
            "Grok Build 需要处理。"
        )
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

    // MARK: - Plan A: auto-close a tab whose last pane was closed

    @MainActor
    func testClosePaneCascading_lastPaneAutoClosesTab_whenOtherTabsRemain() {
        let model = makeIsolatedModel()
        guard let wsId = model.workspaces.activeId,
              let paneId = model.workspaces.workspaces
                  .first(where: { $0.id == wsId })?.activeTab?.paneTree.focusedPaneId
        else { XCTFail("Expected initial pane"); return }
        let second = model.workspaces.createTab(in: wsId, name: "second")

        XCTAssertTrue(model.closePaneCascading(paneId: paneId))

        let ws = model.workspaces.workspaces.first(where: { $0.id == wsId })
        XCTAssertEqual(model.workspaces.workspaces.count, 1, "workspace stays alive")
        XCTAssertEqual(ws?.tabs.count, 1, "emptied tab should auto-close")
        XCTAssertEqual(ws?.tabs.first?.id, second.id)
        XCTAssertEqual(ws?.activeTabId, second.id,
                       "neighbor tab activates, same as a manual tab close")
        XCTAssertTrue(model.undoCloseToastVisible, "undo banner still arms for this path")
    }

    @MainActor
    func testClosePaneCascading_lastPaneKeepsEmptyTab_whenSingleTabWorkspace() {
        let model = makeIsolatedModel()
        guard let wsId = model.workspaces.activeId,
              let paneId = model.workspaces.workspaces
                  .first(where: { $0.id == wsId })?.activeTab?.paneTree.focusedPaneId
        else { XCTFail("Expected initial pane"); return }

        XCTAssertTrue(model.closePaneCascading(paneId: paneId))

        let ws = model.workspaces.workspaces.first(where: { $0.id == wsId })
        XCTAssertEqual(ws?.tabs.count, 1,
                       "a workspace down to its last tab keeps the tab")
        XCTAssertEqual(ws?.activeTab?.paneTree.isEmpty, true,
                       "single-tab workspace keeps the EmptyWorkspaceView placeholder")
        XCTAssertTrue(model.undoCloseToastVisible)
    }

    @MainActor
    func testClosePaneCascading_lastPaneOfBackgroundTab_closesSilentlyWithoutFocusSteal() {
        let model = makeIsolatedModel()
        guard let wsId = model.workspaces.activeId,
              let mainTabId = model.workspaces.workspaces
                  .first(where: { $0.id == wsId })?.activeTabId
        else { XCTFail("Expected initial workspace"); return }
        let second = model.workspaces.createTab(in: wsId, name: "second")
        let backgroundPaneId = second.paneTree.focusedPaneId!

        XCTAssertTrue(model.closePaneCascading(paneId: backgroundPaneId))

        let ws = model.workspaces.workspaces.first(where: { $0.id == wsId })
        XCTAssertEqual(ws?.tabs.count, 1, "background tab should auto-close")
        XCTAssertEqual(ws?.tabs.first?.id, mainTabId)
        XCTAssertEqual(ws?.activeTabId, mainTabId,
                       "background tab auto-close must not steal the active tab")
        XCTAssertEqual(model.workspaces.activeId, wsId,
                       "background tab auto-close must not steal the active workspace")
    }

    @MainActor
    func testUndoLastPaneClose_recreatesAutoClosedTab() {
        let model = makeIsolatedModel()
        guard let wsId = model.workspaces.activeId,
              let mainTabId = model.workspaces.workspaces
                  .first(where: { $0.id == wsId })?.activeTabId,
              let paneId = model.workspaces.workspaces
                  .first(where: { $0.id == wsId })?.activeTab?.paneTree.focusedPaneId
        else { XCTFail("Expected initial pane"); return }
        let mainTabName = model.workspaces.workspaces
            .first(where: { $0.id == wsId })?.activeTab?.name
        let second = model.workspaces.createTab(in: wsId, name: "second")

        XCTAssertTrue(model.closePaneCascading(paneId: paneId))
        XCTAssertEqual(model.workspaces.workspaces.first(where: { $0.id == wsId })?.tabs.count, 1)

        model.undoLastPaneClose()

        let ws = model.workspaces.workspaces.first(where: { $0.id == wsId })
        XCTAssertEqual(ws?.tabs.count, 2, "undo must recreate the auto-closed tab")
        XCTAssertEqual(ws?.tabs.first?.id, mainTabId, "recreated with the same id")
        XCTAssertEqual(ws?.tabs.first?.name, mainTabName, "recreated with the same name")
        XCTAssertEqual(ws?.tabs.last?.id, second.id,
                       "recreated tab lands back at its original index")
        XCTAssertEqual(ws?.tabs.first?.paneTree.allPaneIds.contains(paneId), true,
                       "pane must be restored into the recreated tab")
        XCTAssertEqual(ws?.tabs.first?.paneTree.isEmpty, false)
        XCTAssertEqual(ws?.activeTabId, mainTabId,
                       "recreated tab comes forward so the undo is visible")
        XCTAssertEqual(model.workspaces.activeId, wsId,
                       "undo must not switch workspaces")
        XCTAssertFalse(model.undoCloseToastVisible, "undo dismisses the banner")
    }

    @MainActor
    func testClosePanesAsBatch_emptyingTab_autoClosesAndUndoRestoresAllPanes() {
        let model = makeIsolatedModel()
        guard let wsId = model.workspaces.activeId,
              let mainTabId = model.workspaces.workspaces
                  .first(where: { $0.id == wsId })?.activeTabId
        else { XCTFail("Expected initial workspace"); return }
        _ = model.workspaces.createTab(in: wsId, name: "second")
        model.workspaces.splitFocusedRight(in: wsId)
        let paneIds = model.workspaces.workspaces
            .first(where: { $0.id == wsId })?.tabs.first?.paneTree.allPaneIds ?? []
        XCTAssertEqual(paneIds.count, 2)

        model.closePanesAsBatch(ids: paneIds)
        XCTAssertEqual(model.workspaces.workspaces.first(where: { $0.id == wsId })?.tabs.count, 1,
                       "batch emptying a tab auto-closes it")

        model.undoLastPaneClose()

        let ws = model.workspaces.workspaces.first(where: { $0.id == wsId })
        XCTAssertEqual(ws?.tabs.count, 2)
        XCTAssertEqual(ws?.tabs.first?.id, mainTabId)
        XCTAssertEqual(Set(ws?.tabs.first?.paneTree.allPaneIds ?? []), Set(paneIds),
                       "batch undo restores every pane of the recreated tab")
        XCTAssertEqual(ws?.tabs.first?.paneTree.leafCount, 2,
                       "the split layout survives the round trip")
    }

    @MainActor
    func testAutoClosedTab_doesNotResurrectOnReload() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-appmodel-\(UUID())")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let model = AppModel(
            persistence: WorkspacePersistence(directory: tempDir),
            settingsStore: SettingsStore(directory: tempDir),
            startsBackgroundServices: false
        )
        guard let wsId = model.workspaces.activeId,
              let paneId = model.workspaces.workspaces
                  .first(where: { $0.id == wsId })?.activeTab?.paneTree.focusedPaneId
        else { XCTFail("Expected initial pane"); return }
        _ = model.workspaces.createTab(in: wsId, name: "second")

        XCTAssertTrue(model.closePaneCascading(paneId: paneId))
        model.saveState()

        let restored = try WorkspacePersistence(directory: tempDir).load()
        let ws = restored.workspaces.first(where: { $0.id == wsId })
        XCTAssertEqual(ws?.tabs.count, 1,
                       "the auto-closed tab must not be persisted")
        XCTAssertEqual(ws?.tabs.first?.name, "second")
    }
}

private final class GrokHookInstallAttempts {
    var count = 0
}

private enum GrokHookInstallFixtureError: LocalizedError {
    case firstAttempt

    var errorDescription: String? {
        "fixture hook install failed"
    }
}

private final class SequencedGrokHookInstaller: GrokHookInstalling {
    let eventURL: URL
    private let attempts: GrokHookInstallAttempts

    init(eventURL: URL, attempts: GrokHookInstallAttempts) {
        self.eventURL = eventURL
        self.attempts = attempts
    }

    func install() throws {
        attempts.count += 1
        if attempts.count == 1 {
            throw GrokHookInstallFixtureError.firstAttempt
        }
    }

    func uninstall() throws {}
}
