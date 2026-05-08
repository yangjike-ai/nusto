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
@testable import Nusto

final class SessionHueTests: XCTestCase {
    func testStableForSameSessionId() {
        let id = UUID()
        XCTAssertEqual(SessionHue.paletteIndex(for: id), SessionHue.paletteIndex(for: id))
    }

    func testPaletteCycles() {
        // Ten distinct sessions should still produce at most 6 different palette indices.
        let ids = (0..<10).map { _ in UUID() }
        let indices = Set(ids.map(SessionHue.paletteIndex(for:)))
        XCTAssertLessThanOrEqual(indices.count, SessionHue.palette.count)
    }

    func testPaletteHasSixColors() {
        XCTAssertEqual(SessionHue.palette.count, 6)
    }
}
