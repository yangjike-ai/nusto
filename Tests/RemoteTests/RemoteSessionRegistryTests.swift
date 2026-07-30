import XCTest
@testable import Nusto

final class RemoteSessionRegistryTests: XCTestCase {
    @MainActor
    func testBuildSessions_includesAllTerminalPanes() async {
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

        let sessions = await registry.currentSessions()

        XCTAssertEqual(sessions.map(\.sessionId), [
            "pane_00000000-0000-0000-0000-000000000011",
            "pane_00000000-0000-0000-0000-000000000022"
        ])
        XCTAssertEqual(sessions.map(\.kind), [.claudeCode, .shell])
        XCTAssertEqual(sessions[0].capabilities, [.text, .enter, .stop, .escape, .arrowUp, .arrowDown, .arrowLeft, .arrowRight])
        XCTAssertEqual(sessions[1].capabilities, [.text, .enter, .stop, .escape, .arrowUp, .arrowDown, .arrowLeft, .arrowRight])
    }

    @MainActor
    func testBuildSessions_carriesWorkspaceAndAbbreviatesCwd() async {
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

        let session = await registry.currentSessions().first
        XCTAssertEqual(session?.workspaceName, "nusto")
        XCTAssertEqual(session?.cwd, "~/work/gitlab/nusto")
    }

    @MainActor
    func testBuildSessions_leavesCwdNilWhenUnknown() async {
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

        let session = await registry.currentSessions().first
        XCTAssertEqual(session?.workspaceName, "nusto-remote")
        XCTAssertNil(session?.cwd)
    }

    @MainActor
    func testBuildSessions_buildsOneProcessIndexForFiveHandles() async {
        let snapshotter = CountingRemoteProcessSnapshotter(processes: [
            ProcInfo(pid: 10, ppid: 1, name: "zsh"),
            ProcInfo(pid: 11, ppid: 10, name: "claude")
        ])
        let registry = RemoteSessionRegistry(processSnapshotter: snapshotter)
        for index in 1...5 {
            let paneId = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!
            registry.upsertTerminal(RemoteTerminalHandle.fake(
                paneId: paneId,
                title: "Pane \(index)",
                foregroundPID: 10,
                visibleText: ""
            ))
        }

        let sessions = await registry.currentSessions()
        let buildCount = await snapshotter.buildCount

        XCTAssertEqual(sessions.count, 5)
        XCTAssertEqual(buildCount, 1)
    }

    @MainActor
    func testBuildSessions_excludesPaneRemovedWhileProcessSnapshotIsSuspended() async {
        let snapshotter = SuspendedRemoteProcessSnapshotter()
        let registry = RemoteSessionRegistry(processSnapshotter: snapshotter)
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-0000000000cc")!
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Closing",
            foregroundPID: 10,
            visibleText: ""
        ))

        let sessionsTask = Task { @MainActor in
            await registry.currentSessions()
        }
        await snapshotter.waitUntilStarted()
        registry.removeTerminal(paneId: paneId)
        await snapshotter.resume()

        let sessions = await sessionsTask.value
        XCTAssertTrue(sessions.isEmpty)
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
    func testHandleForSession_returnsHandleEvenWhenPaneIsPlainShell() async {
        let snapshotter = MutableRemoteProcessSnapshotter(processes: [
            ProcInfo(pid: 10, ppid: 1, name: "zsh"),
            ProcInfo(pid: 11, ppid: 10, name: "claude")
        ])
        let registry = RemoteSessionRegistry(processSnapshotter: snapshotter)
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
        await snapshotter.setProcesses([ProcInfo(pid: 10, ppid: 1, name: "zsh")])
        XCTAssertNotNil(registry.handle(forSessionId: sessionId))
    }

    @MainActor
    func testBuildSessions_resolvesTabNameDynamicallyOnEveryPublish() async {
        let registry = RemoteSessionRegistry(processSnapshot: {
            [ProcInfo(pid: 10, ppid: 1, name: "zsh")]
        })
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-0000000000dd")!
        var currentTabName: String? = "Tab One"
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Shell",
            tabName: { currentTabName },
            foregroundPID: 10,
            visibleText: ""
        ))

        var session = await registry.currentSessions().first
        XCTAssertEqual(session?.tabName, "Tab One")

        // Simulates a manual tab rename after the handle was registered:
        // the next publish tick must pick it up without re-registration.
        currentTabName = "Renamed Tab"
        session = await registry.currentSessions().first
        XCTAssertEqual(session?.tabName, "Renamed Tab")

        currentTabName = nil
        session = await registry.currentSessions().first
        XCTAssertNil(session?.tabName)
    }

    @MainActor
    func testHandleForSession_returnsNilWhenPaneIsUnknown() {
        let registry = RemoteSessionRegistry(processSnapshot: { [] })
        XCTAssertNil(registry.handle(forSessionId: "pane_unknown"))
        XCTAssertNil(registry.handle(forSessionId: "not_a_session"))
    }
}

private actor CountingRemoteProcessSnapshotter: RemoteProcessSnapshotting {
    private let processes: [ProcInfo]
    private(set) var buildCount = 0

    init(processes: [ProcInfo]) {
        self.processes = processes
    }

    func snapshotIndex() -> RemoteProcessIndex {
        buildCount += 1
        return RemoteProcessIndex(processes: processes)
    }
}

private actor MutableRemoteProcessSnapshotter: RemoteProcessSnapshotting {
    private var processes: [ProcInfo]

    init(processes: [ProcInfo]) {
        self.processes = processes
    }

    func setProcesses(_ processes: [ProcInfo]) {
        self.processes = processes
    }

    func snapshotIndex() -> RemoteProcessIndex {
        RemoteProcessIndex(processes: processes)
    }
}

actor SuspendedRemoteProcessSnapshotter: RemoteProcessSnapshotting {
    private var started = false
    private var continuation: CheckedContinuation<Void, Never>?

    func snapshotIndex() async -> RemoteProcessIndex {
        started = true
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
        return RemoteProcessIndex(processes: [])
    }

    func waitUntilStarted() async {
        while !started {
            await Task.yield()
        }
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }
}
