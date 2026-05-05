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

final class PaneExitStateTests: XCTestCase {
    func testFormat_zeroExit_neutralCopy() {
        let s = PaneExitState(exitCode: 0, runtimeMs: 2_400, finishedAt: Date())
        XCTAssertFalse(s.isFailure)
        XCTAssertEqual(s.codeText, "code 0")
    }

    func testFormat_signal2_interruptedCopy() {
        let s = PaneExitState(exitCode: 130, runtimeMs: 0, finishedAt: Date())
        XCTAssertTrue(s.isFailure)
        XCTAssertEqual(s.codeText, "code 130 · interrupted")
    }

    func testFormat_signal9_killedCopy() {
        let s = PaneExitState(exitCode: 137, runtimeMs: 0, finishedAt: Date())
        XCTAssertTrue(s.isFailure)
        XCTAssertEqual(s.codeText, "code 137 · killed")
    }

    func testFormat_signal15_terminatedCopy() {
        let s = PaneExitState(exitCode: 143, runtimeMs: 0, finishedAt: Date())
        XCTAssertTrue(s.isFailure)
        XCTAssertEqual(s.codeText, "code 143 · terminated")
    }

    func testFormat_genericNonzero() {
        let s = PaneExitState(exitCode: 1, runtimeMs: 0, finishedAt: Date())
        XCTAssertTrue(s.isFailure)
        XCTAssertEqual(s.codeText, "code 1")
    }
}
