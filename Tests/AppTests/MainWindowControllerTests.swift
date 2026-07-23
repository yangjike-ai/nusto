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

import AppKit
import XCTest
@testable import Nusto

final class MainWindowControllerTests: XCTestCase {
    @MainActor
    func testSettingsRequestPostsNotificationOnModernMacOS() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.isOperatingSystemAtLeast(
                OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)
            )
        )
        let notification = expectation(
            forNotification: .nustoRequestOpenSettings,
            object: nil
        )

        SettingsWindowRequest.open()

        wait(for: [notification], timeout: 1)
    }

    @MainActor
    func testApplicationMenuSettingsUsesExplicitNustoAction() throws {
        let menu = MainMenuBuilder.build()
        let appMenu = try XCTUnwrap(menu.items.first?.submenu)
        let settingsItem = try XCTUnwrap(
            appMenu.items.first {
                $0.action == #selector(NustoMenuActions.openSettings(_:))
            }
        )

        XCTAssertEqual(settingsItem.keyEquivalent, ",")
        XCTAssertEqual(settingsItem.keyEquivalentModifierMask, [.command])
        XCTAssertTrue(NustoMenuActions.instancesRespond(to: settingsItem.action!))
    }

    @MainActor
    func testMenuSettingsActionPostsSettingsRequestOnModernMacOS() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.isOperatingSystemAtLeast(
                OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)
            )
        )
        let notification = expectation(
            forNotification: .nustoRequestOpenSettings,
            object: nil
        )

        NustoMenuActions().openSettings(nil)

        wait(for: [notification], timeout: 1)
    }

    @MainActor
    private func makeIsolatedModel() -> AppModel {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-main-window-\(UUID())")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        return AppModel(
            persistence: WorkspacePersistence(directory: tempDir),
            settingsStore: SettingsStore(directory: tempDir)
        )
    }

    @MainActor
    func testTitlebarAccessoryWidthFitsQuotaAndRemoteControls() {
        let model = makeIsolatedModel()
        model.settings.quota.showInTitlebar = true
        model.settings.remote.enabled = true
        model.settings.remote.show = true
        let controller = MainWindowController(
            appModel: model,
            bgController: BackgroundController(settings: model.settings)
        )
        defer { controller.window?.close() }

        let width = controller.window?
            .titlebarAccessoryViewControllers
            .first?
            .view
            .frame
            .width ?? 0

        XCTAssertGreaterThanOrEqual(width, 236)
    }

    @MainActor
    func testTitlebarAccessoryWidthForIdleUpdateCombinations() {
        XCTAssertEqual(
            MainWindowController.titlebarAccessoryWidthForTesting(
                showsQuota: false,
                remoteShow: false,
                updateState: .idle
            ),
            0
        )
        XCTAssertEqual(
            MainWindowController.titlebarAccessoryWidthForTesting(
                showsQuota: false,
                remoteShow: true,
                updateState: .idle
            ),
            36
        )
        XCTAssertEqual(
            MainWindowController.titlebarAccessoryWidthForTesting(
                showsQuota: true,
                remoteShow: false,
                updateState: .idle
            ),
            224
        )
        XCTAssertEqual(
            MainWindowController.titlebarAccessoryWidthForTesting(
                showsQuota: true,
                remoteShow: true,
                updateState: .idle
            ),
            254
        )
        // Three providers actually rendering widen the quota slot by 80pt.
        XCTAssertEqual(
            MainWindowController.titlebarAccessoryWidthForTesting(
                showsQuota: true,
                visibleQuotaProviders: 3,
                remoteShow: false,
                updateState: .idle
            ),
            304
        )
        XCTAssertEqual(
            MainWindowController.titlebarAccessoryWidthForTesting(
                showsQuota: true,
                visibleQuotaProviders: 3,
                remoteShow: true,
                updateState: .idle
            ),
            334
        )
        // Zero visible providers (enabled but no data yet, or the "Quota --"
        // fallback) keeps the base reservation — no dead space, no collapse.
        XCTAssertEqual(
            MainWindowController.titlebarAccessoryWidthForTesting(
                showsQuota: true,
                visibleQuotaProviders: 0,
                remoteShow: false,
                updateState: .idle
            ),
            224
        )
    }

    @MainActor
    func testTitlebarAccessoryWidthForReadyUpdateCombinations() {
        let readyState = UpdateState.readyToInstall(ready())

        XCTAssertEqual(
            MainWindowController.titlebarAccessoryWidthForTesting(
                showsQuota: false,
                remoteShow: false,
                updateState: readyState
            ),
            92
        )
        XCTAssertEqual(
            MainWindowController.titlebarAccessoryWidthForTesting(
                showsQuota: false,
                remoteShow: true,
                updateState: readyState
            ),
            122
        )
        XCTAssertEqual(
            MainWindowController.titlebarAccessoryWidthForTesting(
                showsQuota: true,
                remoteShow: false,
                updateState: readyState
            ),
            310
        )
        XCTAssertEqual(
            MainWindowController.titlebarAccessoryWidthForTesting(
                showsQuota: true,
                remoteShow: true,
                updateState: readyState
            ),
            340
        )
        XCTAssertEqual(
            MainWindowController.titlebarAccessoryWidthForTesting(
                showsQuota: true,
                visibleQuotaProviders: 3,
                remoteShow: false,
                updateState: readyState
            ),
            390
        )
        XCTAssertEqual(
            MainWindowController.titlebarAccessoryWidthForTesting(
                showsQuota: true,
                visibleQuotaProviders: 3,
                remoteShow: true,
                updateState: readyState
            ),
            420
        )
    }

    private func ready() -> UpdateReady {
        UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: nil,
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: URL(fileURLWithPath: "/tmp/Nusto.app"),
            publishedAt: nil
        )
    }
}
