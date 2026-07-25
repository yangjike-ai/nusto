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

final class ShortcutDefinitionsTests: XCTestCase {
    func testBuiltinIncludesCommandCommaSettingsBinding() {
        let match = ShortcutDefinitions.builtin.first {
            $0.key == ","
                && $0.modifiers == [.command]
                && isOpenSettings($0.action)
        }

        XCTAssertNotNil(match)
    }

    func testBuiltinIncludesSidebarDensityBinding() {
        let match = ShortcutDefinitions.builtin.first {
            $0.key == "b"
                && $0.modifiers == [.command, .shift]
                && isToggleSidebarDensity($0.action)
        }
        XCTAssertNotNil(match)
    }

    func testSidebarDensityKeepsLegacyPersistenceActionName() {
        XCTAssertTrue(ShortcutPersistence.defaultsJSON.contains("\"action\" : \"toggleSidebarPin\""))
        XCTAssertFalse(ShortcutPersistence.defaultsJSON.contains("\"action\" : \"toggleSidebarDensity\""))
    }

    func testSidebarDensityParsesLegacyAndDescriptiveActionNames() throws {
        XCTAssertTrue(isToggleSidebarDensity(
            try ShortcutPersistence.parseActionForTesting("toggleSidebarPin")
        ))
        XCTAssertTrue(isToggleSidebarDensity(
            try ShortcutPersistence.parseActionForTesting("toggleSidebarDensity")
        ))
    }

    /// T20 — ⌥⌘I is bound as the DevTools discovery shortcut. Confirms
    /// users hitting the standard browser DevTools chord get the
    /// `.showBrowserDevToolsHint` action (which logs to Console; see
    /// `ShortcutHandler.handle(.showBrowserDevToolsHint)` for why no UI).
    func testBuiltin_includesDevToolsHintBinding() throws {
        // The binding is only registered when the browser pane feature
        // flag is on; skipped while the feature is gated off.
        try XCTSkipUnless(FeatureFlags.browserPane,
            "browser pane entry points are hidden while FeatureFlags.browserPane is off")
        let match = ShortcutDefinitions.builtin.first {
            $0.key == "i"
                && $0.modifiers == [.command, .option]
                && isShowBrowserDevToolsHint($0.action)
        }
        XCTAssertNotNil(match,
            "⌥⌘I must be bound to .showBrowserDevToolsHint in builtin shortcuts")
    }

    private func isShowBrowserDevToolsHint(_ action: ShortcutAction) -> Bool {
        if case .showBrowserDevToolsHint = action { return true }
        return false
    }

    private func isOpenSettings(_ action: ShortcutAction) -> Bool {
        if case .openSettings = action { return true }
        return false
    }

    private func isToggleSidebarDensity(_ action: ShortcutAction) -> Bool {
        if case .toggleSidebarDensity = action { return true }
        return false
    }
}
