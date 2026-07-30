// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

final class ProcUtilsTests: XCTestCase {
    /// `launchd` (PID 1) on macOS always has children. The exact set varies,
    /// but it must be non-empty on a running system.
    func testChildPIDs_launchd_isNonEmpty() {
        let kids = ProcUtils.childPIDs(of: 1)
        XCTAssertFalse(kids.isEmpty, "launchd should have at least one child")
    }

    /// PID 0 is reserved (kernel) and never has reported children.
    /// We just check the helper doesn't crash.
    func testChildPIDs_zero_doesNotCrash() {
        _ = ProcUtils.childPIDs(of: 0)
    }

    /// Bogus negative PID — buffer probe should return zero count.
    func testChildPIDs_invalidPID_returnsEmpty() {
        let kids = ProcUtils.childPIDs(of: -1)
        XCTAssertTrue(kids.isEmpty)
    }

    func testDecodeProcArgs_wellFormedArgv() {
        var data = Data()
        var argc: Int32 = 3
        withUnsafeBytes(of: &argc) { data.append(contentsOf: $0) }
        data.append("node\0/path/to/claude\0--debug\0".data(using: .utf8)!)
        data.append(contentsOf: [0, 0, 0])     // pad
        data.append("PATH=/usr/bin\0".data(using: .utf8)!)  // env (must be ignored)

        XCTAssertEqual(
            ProcUtils.decodeProcArgs(data),
            ["node", "/path/to/claude", "--debug"]
        )
    }

    func testDecodeProcArgs_argcLargerThanBuffer_returnsWhatExists() {
        var data = Data()
        var argc: Int32 = 99            // claims 99 args but buffer only has 1
        withUnsafeBytes(of: &argc) { data.append(contentsOf: $0) }
        data.append("solo\0".data(using: .utf8)!)
        XCTAssertEqual(ProcUtils.decodeProcArgs(data), ["solo"])
    }

    func testDecodeProcArgs_emptyOrMalformed_returnsEmpty() {
        XCTAssertEqual(ProcUtils.decodeProcArgs(Data()), [])
        XCTAssertEqual(ProcUtils.decodeProcArgs(Data([0x01])), [])  // too short for argc
    }
}
