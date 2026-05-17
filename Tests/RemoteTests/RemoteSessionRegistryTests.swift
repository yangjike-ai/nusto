import XCTest
@testable import Nusto

final class RemoteSessionRegistryTests: XCTestCase {
    @MainActor
    func testBuildSessions_includesAllTerminalPanes() {
        let registry = RemoteSessionRegistry(
            processSnapshot: {
                [
                    ProcInfo(pid: 10, ppid: 1, name: "zsh"),
                    ProcInfo(pid: 11, ppid: 10, name: "claude"),
                    ProcInfo(pid: 20, ppid: 1, name: "zsh")
                ]
            },
            now: { Date(timeIntervalSince1970: 1_777_831_200) }
        )
        let aiPane = UUID(uuidString: "00000000-0000-0000-0000-000000000011")!
        let shellPane = UUID(uuidString: "00000000-0000-0000-0000-000000000022")!

        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: aiPane,
            title: "Claude",
            foregroundPID: 10,
            visibleText: "claude screen"
        ))
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: shellPane,
            title: "Shell",
            foregroundPID: 20,
            visibleText: "shell screen"
        ))

        let sessions = registry.currentSessions()

        XCTAssertEqual(sessions.map(\.sessionId), [
            "pane_00000000-0000-0000-0000-000000000011",
            "pane_00000000-0000-0000-0000-000000000022"
        ])
        XCTAssertEqual(sessions.map(\.kind), [.claudeCode, .shell])
        XCTAssertEqual(sessions[0].capabilities, [.text, .enter, .escape])
        XCTAssertEqual(sessions[1].capabilities, [.text, .enter, .escape])
    }

    @MainActor
    func testBuildSessions_carriesWorkspaceAndAbbreviatesCwd() {
        let registry = RemoteSessionRegistry(
            processSnapshot: {
                [
                    ProcInfo(pid: 10, ppid: 1, name: "zsh"),
                    ProcInfo(pid: 11, ppid: 10, name: "claude")
                ]
            },
            now: { Date(timeIntervalSince1970: 1_777_831_200) }
        )
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-0000000000aa")!
        let absoluteCwd = NSHomeDirectory() + "/work/gitlab/nusto"

        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            workspaceName: "nusto",
            foregroundPID: 10,
            visibleText: "claude screen",
            cwd: absoluteCwd
        ))

        let session = registry.currentSessions().first
        XCTAssertEqual(session?.workspaceName, "nusto")
        XCTAssertEqual(session?.cwd, "~/work/gitlab/nusto")
    }

    @MainActor
    func testBuildSessions_leavesCwdNilWhenUnknown() {
        let registry = RemoteSessionRegistry(
            processSnapshot: {
                [
                    ProcInfo(pid: 10, ppid: 1, name: "zsh"),
                    ProcInfo(pid: 11, ppid: 10, name: "claude")
                ]
            },
            now: { Date(timeIntervalSince1970: 1_777_831_200) }
        )
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-0000000000bb")!

        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            workspaceName: "nusto-remote",
            foregroundPID: 10,
            visibleText: "claude screen",
            cwd: nil
        ))

        let session = registry.currentSessions().first
        XCTAssertEqual(session?.workspaceName, "nusto-remote")
        XCTAssertNil(session?.cwd)
    }

    @MainActor
    func testRemoteSessionSource_aiMapsToKindAndTitle() {
        let claude = RemoteSessionSource.ai(.claude)
        XCTAssertEqual(claude.sessionKind, .claudeCode)
        XCTAssertEqual(claude.defaultTitle, "Claude")
        XCTAssertTrue(claude.isAI)

        let codex = RemoteSessionSource.ai(.codex)
        XCTAssertEqual(codex.sessionKind, .codex)
        XCTAssertEqual(codex.defaultTitle, "Codex")
        XCTAssertTrue(codex.isAI)
    }

    @MainActor
    func testRemoteSessionSource_shellMapsToShellKindAndDefaultTitle() {
        let shell = RemoteSessionSource.shell
        XCTAssertEqual(shell.sessionKind, .shell)
        XCTAssertEqual(shell.defaultTitle, "shell")
        XCTAssertFalse(shell.isAI)
    }

    @MainActor
    func testHandleForSession_returnsHandleEvenWhenPaneIsPlainShell() {
        var snapshot = [
            ProcInfo(pid: 10, ppid: 1, name: "zsh"),
            ProcInfo(pid: 11, ppid: 10, name: "claude")
        ]
        let registry = RemoteSessionRegistry(processSnapshot: { snapshot })
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000033")!
        let handle = RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Claude",
            foregroundPID: 10,
            visibleText: ""
        )

        registry.upsertTerminal(handle)
        let sessionId = "pane_\(paneId.uuidString.lowercased())"
        XCTAssertNotNil(registry.handle(forSessionId: sessionId))

        // Pane transitions from Claude → plain shell. After the relaxation,
        // the handle still resolves so remote-web can keep showing it as a
        // kind=shell session.
        snapshot = [ProcInfo(pid: 10, ppid: 1, name: "zsh")]
        XCTAssertNotNil(registry.handle(forSessionId: sessionId))
    }

    @MainActor
    func testHandleForSession_returnsNilWhenPaneIsUnknown() {
        let registry = RemoteSessionRegistry(processSnapshot: { [] })
        XCTAssertNil(registry.handle(forSessionId: "pane_unknown"))
        XCTAssertNil(registry.handle(forSessionId: "not_a_session"))
    }
}
