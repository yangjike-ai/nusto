import XCTest
@testable import Nusto

final class RemoteSessionRegistryTests: XCTestCase {
    @MainActor
    func testBuildSessions_includesOnlyAIPanes() {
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

        let sessions = registry.currentAISessions()

        XCTAssertEqual(sessions.map(\.sessionId), ["pane_00000000-0000-0000-0000-000000000011"])
        XCTAssertEqual(sessions.first?.kind, .claudeCode)
        XCTAssertEqual(sessions.first?.capabilities, [.text, .enter, .escape])
    }

    @MainActor
    func testHandleForSession_returnsNilWhenPaneStopsBeingAI() {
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
        XCTAssertNotNil(registry.handle(forSessionId: "pane_\(paneId.uuidString.lowercased())"))

        snapshot = [ProcInfo(pid: 10, ppid: 1, name: "zsh")]
        XCTAssertNil(registry.handle(forSessionId: "pane_\(paneId.uuidString.lowercased())"))
    }
}
