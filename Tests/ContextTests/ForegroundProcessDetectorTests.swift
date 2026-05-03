// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import nusto

@MainActor
final class ForegroundProcessDetectorTests: XCTestCase {
    /// Helper to build a synthetic process tree.
    private func detector(rootPID: Int32 = 1000,
                          processes: [ProcInfo]) -> ForegroundProcessDetector {
        ForegroundProcessDetector(rootPID: rootPID, processes: { processes })
    }

    func testDetect_noDescendants_returnsNone() {
        let det = detector(processes: [
            ProcInfo(pid: 1000, ppid: 1, name: "nusto"),
            ProcInfo(pid: 2000, ppid: 1, name: "Finder")
        ])
        XCTAssertEqual(det.computeUncached(), .none)
    }

    func testDetect_zshChildOnly_returnsNone() {
        // nusto → zsh, no claude/codex.
        let det = detector(processes: [
            ProcInfo(pid: 1000, ppid: 1, name: "nusto"),
            ProcInfo(pid: 1001, ppid: 1000, name: "zsh")
        ])
        XCTAssertEqual(det.computeUncached(), .none)
    }

    func testDetect_claudeGrandchild_returnsClaude() {
        // nusto → zsh → claude
        let det = detector(processes: [
            ProcInfo(pid: 1000, ppid: 1, name: "nusto"),
            ProcInfo(pid: 1001, ppid: 1000, name: "zsh"),
            ProcInfo(pid: 1002, ppid: 1001, name: "claude")
        ])
        XCTAssertEqual(det.computeUncached(), .claude)
    }

    func testDetect_codexChild_returnsCodex() {
        let det = detector(processes: [
            ProcInfo(pid: 1000, ppid: 1, name: "nusto"),
            ProcInfo(pid: 1001, ppid: 1000, name: "codex")
        ])
        XCTAssertEqual(det.computeUncached(), .codex)
    }

    func testDetect_claudeAndCodex_claudeWins() {
        let det = detector(processes: [
            ProcInfo(pid: 1000, ppid: 1, name: "nusto"),
            ProcInfo(pid: 1001, ppid: 1000, name: "zsh"),
            ProcInfo(pid: 1002, ppid: 1001, name: "claude"),
            ProcInfo(pid: 1003, ppid: 1001, name: "codex")
        ])
        XCTAssertEqual(det.computeUncached(), .claude)
    }

    func testDetect_unrelatedClaudeOutsideTree_isIgnored() {
        // A claude process outside nusto's descendant tree must NOT count.
        let det = detector(processes: [
            ProcInfo(pid: 1000, ppid: 1, name: "nusto"),
            ProcInfo(pid: 9999, ppid: 1, name: "claude")  // sibling, not descendant
        ])
        XCTAssertEqual(det.computeUncached(), .none)
    }

    func testDetect_caseInsensitive() {
        let det = detector(processes: [
            ProcInfo(pid: 1000, ppid: 1, name: "nusto"),
            ProcInfo(pid: 1001, ppid: 1000, name: "Claude")
        ])
        XCTAssertEqual(det.computeUncached(), .claude)
    }

    func testCache_returnsSameValueWithinLifetime() {
        var calls = 0
        let det = ForegroundProcessDetector(
            rootPID: 1000,
            processes: {
                calls += 1
                return [
                    ProcInfo(pid: 1000, ppid: 1, name: "nusto"),
                    ProcInfo(pid: 1001, ppid: 1000, name: "claude")
                ]
            }
        )
        XCTAssertEqual(det.detect(), .claude)
        XCTAssertEqual(det.detect(), .claude)
        XCTAssertEqual(det.detect(), .claude)
        XCTAssertEqual(calls, 1, "Cache should suppress repeat sysctl scans")
    }
}
