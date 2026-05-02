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
import SwiftUI
@testable import nusto

final class PaletteTests: XCTestCase {
    func testPalette_hasAllRequiredColors() {
        XCTAssertNotNil(Palette.background)
        XCTAssertNotNil(Palette.surface)
        XCTAssertNotNil(Palette.foreground)
        XCTAssertNotNil(Palette.subtleText)
        XCTAssertNotNil(Palette.cyan)
        XCTAssertNotNil(Palette.alertRed)
        XCTAssertNotNil(Palette.success)
        XCTAssertNotNil(Palette.warning)
        XCTAssertNotNil(Palette.purpleClaude)
        XCTAssertNotNil(Palette.blueCodex)
    }

    func testPalette_cyanMatchesSpecHex() {
        // Spec §5.1.1: #7dcfff
        let cyan = Palette.cyan
        let nsColor = NSColor(cyan)
        let inSrgb = nsColor.usingColorSpace(.sRGB)!
        XCTAssertEqual(inSrgb.redComponent, 0x7d / 255.0, accuracy: 0.01)
        XCTAssertEqual(inSrgb.greenComponent, 0xcf / 255.0, accuracy: 0.01)
        XCTAssertEqual(inSrgb.blueComponent, 0xff / 255.0, accuracy: 0.01)
    }
}
