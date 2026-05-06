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

final class BackgroundControllerTests: XCTestCase {
    @MainActor
    func testInit_pullsFromSettings() {
        var settings = SettingsModel.defaults
        settings.appearance.windowOpacity = 0.42
        settings.appearance.backgroundBlur = 33
        let bg = BackgroundController(settings: settings)
        XCTAssertEqual(bg.windowOpacity, 0.42, accuracy: 0.001)
        XCTAssertEqual(bg.blurRadius, 33)
    }

    @MainActor
    func testApplySettings_updatesPublishedValues() {
        let bg = BackgroundController(settings: .defaults)
        var newAppearance = SettingsModel.defaults.appearance
        newAppearance.windowOpacity = 0.10
        newAppearance.backgroundBlur = 55
        bg.applySettings(newAppearance)
        XCTAssertEqual(bg.windowOpacity, 0.10, accuracy: 0.001)
        XCTAssertEqual(bg.blurRadius, 55)
    }
}
