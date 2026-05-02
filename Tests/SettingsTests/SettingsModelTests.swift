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
@testable import nusto

final class SettingsModelTests: XCTestCase {
    func testDefaultSettings_hasReasonableValues() {
        let s = SettingsModel.defaults
        XCTAssertEqual(s.appearance.windowOpacity, 0.78, accuracy: 0.001)
        XCTAssertEqual(s.appearance.backgroundBlur, 20)
        XCTAssertTrue(s.appearance.sidebarInheritsBackground)
        XCTAssertFalse(s.appearance.reduceMotion)
    }

    func testSettings_codableRoundTrip() throws {
        var s = SettingsModel.defaults
        s.appearance.windowOpacity = 0.5
        s.appearance.backgroundBlur = 30
        let data = try JSONEncoder().encode(s)
        let decoded = try JSONDecoder().decode(SettingsModel.self, from: data)
        XCTAssertEqual(decoded.appearance.windowOpacity, 0.5, accuracy: 0.001)
        XCTAssertEqual(decoded.appearance.backgroundBlur, 30)
    }

    func testWindowOpacity_clampsTo0_1() {
        var s = SettingsModel.defaults
        s.appearance.windowOpacity = 1.5
        XCTAssertEqual(s.appearance.windowOpacity, 1.0, accuracy: 0.001)
        s.appearance.windowOpacity = -0.2
        XCTAssertEqual(s.appearance.windowOpacity, 0.0, accuracy: 0.001)
    }

    func testBackgroundBlur_clampsTo0_40() {
        var s = SettingsModel.defaults
        s.appearance.backgroundBlur = 50
        XCTAssertEqual(s.appearance.backgroundBlur, 40)
        s.appearance.backgroundBlur = -5
        XCTAssertEqual(s.appearance.backgroundBlur, 0)
    }
}
