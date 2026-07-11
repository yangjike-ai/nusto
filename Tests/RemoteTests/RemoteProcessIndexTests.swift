import XCTest
@testable import Nusto

final class RemoteProcessIndexTests: XCTestCase {
    func testClaudeWinsWhenClaudeAndCodexAreDescendants() {
        let index = RemoteProcessIndex(processes: [
            ProcInfo(pid: 10, ppid: 1, name: "zsh"),
            ProcInfo(pid: 11, ppid: 10, name: "codex"),
            ProcInfo(pid: 12, ppid: 10, name: "claude")
        ])

        XCTAssertEqual(index.detectAI(foregroundPID: 10), .claude)
    }

    func testDetectsNestedCodexCaseInsensitively() {
        let index = RemoteProcessIndex(processes: [
            ProcInfo(pid: 20, ppid: 1, name: "zsh"),
            ProcInfo(pid: 21, ppid: 20, name: "node"),
            ProcInfo(pid: 22, ppid: 21, name: "Codex")
        ])

        XCTAssertEqual(index.detectAI(foregroundPID: 20), .codex)
    }

    func testIgnoresAIProcessOutsideForegroundSubtree() {
        let index = RemoteProcessIndex(processes: [
            ProcInfo(pid: 30, ppid: 1, name: "zsh"),
            ProcInfo(pid: 31, ppid: 1, name: "claude")
        ])

        XCTAssertNil(index.detectAI(foregroundPID: 30))
    }
}
