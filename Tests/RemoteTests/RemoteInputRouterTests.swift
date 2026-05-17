import XCTest
@testable import Nusto

final class RemoteInputRouterTests: XCTestCase {
    @MainActor
    func testRouterInjectsAllowedInputIntoAIPane() {
        var injected: [RemoteInput] = []
        let registry = RemoteSessionRegistry(
            processSnapshot: {
                [
                    ProcInfo(pid: 10, ppid: 1, name: "zsh"),
                    ProcInfo(pid: 11, ppid: 10, name: "codex")
                ]
            }
        )
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000055")!
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Codex",
            foregroundPID: 10,
            visibleText: "",
            injected: { injected.append($0) }
        ))
        let router = RemoteInputRouter(sessionRegistry: registry)

        let result = router.route(
            RemotePhoneInputSubmit(
                bindingId: "bind_1",
                sessionId: RemoteSessionRegistry.sessionId(for: paneId),
                input: .action(.enter)
            ),
            remoteEnabled: true
        )

        XCTAssertEqual(result, .executed)
        XCTAssertEqual(injected, [.action(.enter)])
    }

    @MainActor
    func testRouterRejectsInputWhenRemoteDisabled() {
        var injected: [RemoteInput] = []
        let registry = RemoteSessionRegistry(
            processSnapshot: { [ProcInfo(pid: 10, ppid: 1, name: "zsh")] }
        )
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000066")!
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Shell",
            foregroundPID: 10,
            visibleText: "",
            injected: { injected.append($0) }
        ))
        let router = RemoteInputRouter(sessionRegistry: registry)
        let payload = RemotePhoneInputSubmit(
            bindingId: "bind_1",
            sessionId: RemoteSessionRegistry.sessionId(for: paneId),
            input: .text("continue")
        )

        XCTAssertEqual(router.route(payload, remoteEnabled: false), .rejected(.remoteDisabled))
        XCTAssertTrue(injected.isEmpty)
    }

    @MainActor
    func testRouterInjectsInputIntoShellPaneWhenRemoteEnabled() {
        var injected: [RemoteInput] = []
        let registry = RemoteSessionRegistry(
            processSnapshot: { [ProcInfo(pid: 10, ppid: 1, name: "zsh")] }
        )
        let paneId = UUID(uuidString: "00000000-0000-0000-0000-000000000077")!
        registry.upsertTerminal(RemoteTerminalHandle.fake(
            paneId: paneId,
            title: "Shell",
            foregroundPID: 10,
            visibleText: "",
            injected: { injected.append($0) }
        ))
        let router = RemoteInputRouter(sessionRegistry: registry)
        let payload = RemotePhoneInputSubmit(
            bindingId: "bind_1",
            sessionId: RemoteSessionRegistry.sessionId(for: paneId),
            input: .text("ls")
        )

        XCTAssertEqual(router.route(payload, remoteEnabled: true), .executed)
        XCTAssertEqual(injected, [.text("ls")])
    }

    @MainActor
    func testRouterRejectsUnknownSessionId() {
        let registry = RemoteSessionRegistry(
            processSnapshot: { [ProcInfo(pid: 10, ppid: 1, name: "zsh")] }
        )
        let router = RemoteInputRouter(sessionRegistry: registry)
        let payload = RemotePhoneInputSubmit(
            bindingId: "bind_1",
            sessionId: "pane_00000000-0000-0000-0000-000000000099",  // never registered
            input: .text("hi")
        )

        XCTAssertEqual(router.route(payload, remoteEnabled: true), .rejected(.sessionUnavailable))
    }
}
