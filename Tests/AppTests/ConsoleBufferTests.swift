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

/// The injection script runs inside `WKUserScript`; here we just lock
/// in the surface area it advertises so a copy/paste regression that
/// drops `__nustoConsole` or any console level would fail CI.
final class ConsoleBufferTests: XCTestCase {
    func testInjectionScriptDeclaresWindowProperty() {
        XCTAssertTrue(ConsoleBuffer.injectionScript.contains("__nustoConsole"))
    }

    func testInjectionScriptCoversAllConsoleLevels() {
        for level in ["log", "warn", "error", "info", "debug"] {
            XCTAssertTrue(
                ConsoleBuffer.injectionScript.contains("'\(level)'"),
                "expected console level \(level) wrapped in injection script"
            )
        }
    }

    func testInjectionScriptIsIdempotent() {
        // Early-return guard so re-injection on the same page is a no-op.
        XCTAssertTrue(ConsoleBuffer.injectionScript.contains("if (window.__nustoConsole) return"))
    }

    func testInjectionScriptCapsBufferAtThousand() {
        XCTAssertTrue(ConsoleBuffer.injectionScript.contains("> 1000"))
    }
}
