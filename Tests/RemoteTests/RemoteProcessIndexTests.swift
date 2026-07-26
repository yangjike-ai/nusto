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

    func testDetectsNestedKimi() {
        let index = RemoteProcessIndex(processes: [
            ProcInfo(pid: 40, ppid: 1, name: "zsh"),
            ProcInfo(pid: 41, ppid: 40, name: "kimi")
        ])

        XCTAssertEqual(index.detectAI(foregroundPID: 40), .kimi)
        XCTAssertEqual(RemoteAIProcessKind.kimi.sessionKind, .kimi)
        XCTAssertEqual(RemoteAIProcessKind.kimi.title, "Kimi")
        XCTAssertTrue(RemoteSessionKind.kimi.isAI)
    }

    func testDetectsKimiCodeExecutableAlias() {
        let index = RemoteProcessIndex(processes: [
            ProcInfo(pid: 45, ppid: 1, name: "zsh"),
            ProcInfo(pid: 46, ppid: 45, name: "kimi-code")
        ])

        XCTAssertEqual(index.detectAI(foregroundPID: 45), .kimi)
    }

    func testClaudeWinsOverKimiWhenBothAreDescendants() {
        let index = RemoteProcessIndex(processes: [
            ProcInfo(pid: 50, ppid: 1, name: "zsh"),
            ProcInfo(pid: 51, ppid: 50, name: "kimi"),
            ProcInfo(pid: 52, ppid: 50, name: "claude")
        ])

        XCTAssertEqual(index.detectAI(foregroundPID: 50), .claude)
    }

    func testCodexWinsOverKimiWhenBothAreDescendants() {
        // Mirrors the codex arm: kimi, like codex, is deferred until the
        // whole subtree is scanned, and codex keeps priority.
        let index = RemoteProcessIndex(processes: [
            ProcInfo(pid: 60, ppid: 1, name: "zsh"),
            ProcInfo(pid: 61, ppid: 60, name: "kimi"),
            ProcInfo(pid: 62, ppid: 60, name: "codex")
        ])

        XCTAssertEqual(index.detectAI(foregroundPID: 60), .codex)
    }

    func testDetectsGrokLauncherAndOfficialArtifacts() {
        for (offset, name) in [
            "grok",
            "grok-macos-aarch64",
            "grok-macos-aarc",
            "xai-grok-pager",
        ].enumerated() {
            let root = Int32(70 + offset * 10)
            let index = RemoteProcessIndex(processes: [
                ProcInfo(pid: root, ppid: 1, name: "zsh"),
                ProcInfo(pid: root + 1, ppid: root, name: name),
            ])

            XCTAssertEqual(index.detectAI(foregroundPID: root), .grok, name)
        }
        XCTAssertEqual(RemoteAIProcessKind.grok.sessionKind, .grok)
        XCTAssertEqual(RemoteAIProcessKind.grok.title, "Grok")
        XCTAssertTrue(RemoteSessionKind.grok.isAI)
        let lookalike = RemoteProcessIndex(processes: [
            ProcInfo(pid: 120, ppid: 1, name: "zsh"),
            ProcInfo(pid: 121, ppid: 120, name: "grok-macos-helper"),
        ])
        XCTAssertNil(lookalike.detectAI(foregroundPID: 120))
    }
}
