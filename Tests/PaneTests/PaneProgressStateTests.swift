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

final class PaneProgressStateTests: XCTestCase {
    func testApply_setProgressUpdatesFraction() {
        var s = PaneProgressState.idle
        s.apply(state: .setProgress, percent: 45)
        XCTAssertEqual(s.fraction, 0.45, accuracy: 0.001)
        XCTAssertEqual(s.kind, .running)
    }

    func testApply_removed_returnsToIdle() {
        var s = PaneProgressState(kind: .running, fraction: 0.4)
        s.apply(state: .removed, percent: 0)
        XCTAssertEqual(s.kind, .idle)
        XCTAssertEqual(s.fraction, 0)
    }

    func testApply_errored_setsErrorKind() {
        var s = PaneProgressState.idle
        s.apply(state: .errored, percent: 30)
        XCTAssertEqual(s.kind, .error)
        XCTAssertEqual(s.fraction, 0.3, accuracy: 0.001)
    }

    func testApply_indeterminate() {
        var s = PaneProgressState.idle
        s.apply(state: .indeterminate, percent: 0)
        XCTAssertEqual(s.kind, .indeterminate)
    }

    func testApply_setProgressClampsAt100() {
        var s = PaneProgressState.idle
        s.apply(state: .setProgress, percent: 200)
        XCTAssertEqual(s.fraction, 1.0, accuracy: 0.001)
    }
}
