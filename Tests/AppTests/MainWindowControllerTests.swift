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
    func testApplicationMenuSettingsUsesExplicitNustoAction() throws {
        let menu = MainMenuBuilder.build()
        let appMenu = try XCTUnwrap(menu.items.first?.submenu)
        let settingsItem = try XCTUnwrap(
            appMenu.items.first {
                $0.action == #selector(NustoMenuActions.showSettings(_:))
            }
        )

        XCTAssertEqual(settingsItem.keyEquivalent, ",")
        XCTAssertEqual(settingsItem.keyEquivalentModifierMask, [.command])
        XCTAssertTrue(NustoMenuActions.instancesRespond(to: settingsItem.action!))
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
    func testMainWindowDoesNotInstallRightTitlebarAccessory() {
        let model = makeIsolatedModel()
        model.settings.quota.showInTitlebar = true
        model.settings.remote.show = true
        let controller = MainWindowController(
            appModel: model,
            bgController: BackgroundController(settings: model.settings)
        )
        defer { controller.window?.close() }

        XCTAssertTrue(
            controller.window?.titlebarAccessoryViewControllers.isEmpty == true
        )
    }
}
