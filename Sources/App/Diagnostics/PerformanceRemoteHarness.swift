// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

@MainActor
final class PerformanceRemoteHarness {
    static let shared = PerformanceRemoteHarness()

    private var controller: RemoteController?

    func startIfRequested(environment: [String: String] = ProcessInfo.processInfo.environment) {
        #if DEBUG || PERFORMANCE_HARNESS
        guard controller == nil, environment["NUSTO_PERF_REMOTE"] == "fake-five" else { return }

        let socket = PerformanceHarnessWebSocket()
        let controller = RemoteController(
            client: PerformanceHarnessRemoteClient(socket: socket),
            sessionRegistry: Self.makeSessionRegistry(),
            screenPublishMode: .plainScreenReplace
        )
        var settings = SettingsModel.Remote.defaults
        settings.enabled = true
        settings.macDeviceId = "nusto-performance-harness"
        settings.macAccessToken = "local-fake-websocket"
        controller.apply(settings: settings)
        self.controller = controller
        #endif
    }

    static func makeSessionRegistry() -> RemoteSessionRegistry {
        let processes = (0..<5).flatMap { index in
            let shell = Int32(10_000 + index * 2)
            return [
                ProcInfo(pid: shell, ppid: 1, name: "zsh"),
                ProcInfo(pid: shell + 1, ppid: shell, name: "claude")
            ]
        }
        let registry = RemoteSessionRegistry(processSnapshot: { processes })
        for index in 0..<5 {
            let paneId = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index + 1))!
            let shell = Int32(10_000 + index * 2)
            let screenText: @MainActor () -> String = {
                let tick = Int(Date().timeIntervalSince1970)
                return "NUSTO_REMOTE_FAKE_\(index + 1)_\(tick)\n"
                    + String(repeating: "remote performance screen replace line\n", count: 80)
            }
            registry.upsertTerminal(RemoteTerminalHandle(
                paneId: paneId,
                title: "Performance Remote \(index + 1)",
                workspaceName: "Performance",
                tabName: { nil },
                foregroundPID: { shell },
                cwd: { "/tmp/nusto-performance" },
                visibleText: screenText,
                screenText: { _ in screenText() },
                vtScreenText: screenText,
                gridSize: { (cols: 120, rows: 40) },
                injectInput: { _ in }
            ))
        }
        return registry
    }
}

private final class PerformanceHarnessRemoteClient: RemoteClientProtocol, @unchecked Sendable {
    private let socket: PerformanceHarnessWebSocket

    init(socket: PerformanceHarnessWebSocket) {
        self.socket = socket
    }

    func register(baseURL: URL, deviceLabel: String) async throws -> RemoteRegisterResponse {
        RemoteRegisterResponse(
            macDeviceId: "nusto-performance-harness",
            macAccessToken: "local-fake-websocket",
            serverTime: "local"
        )
    }

    func createPairingChallenge(baseURL: URL, token: String) async throws -> RemoteCreatePairingChallengeResponse {
        throw RemoteClientError.invalidResponse
    }

    func approvePairing(
        baseURL: URL,
        token: String,
        challengeId: String,
        phoneDeviceId: String,
        label: String
    ) async throws -> RemoteApprovePairingResponse {
        throw RemoteClientError.invalidResponse
    }

    func rejectPairing(baseURL: URL, token: String, challengeId: String) async throws {}

    func connectMacWebSocket(baseURL: URL, token: String) -> any RemoteWebSocket {
        socket
    }
}

private final class PerformanceHarnessWebSocket: RemoteWebSocket, @unchecked Sendable {
    private let metrics = RemotePublishMetrics.shared

    func receive() async throws -> RemoteRawWebSocketEvent {
        try await Task.sleep(nanoseconds: UInt64.max)
        throw CancellationError()
    }

    func send<P: Codable & Equatable>(_ event: RemoteOutboundEvent<P>) async throws {
        do {
            let encodeMetric = metrics.begin(.encode)
            defer { metrics.end(encodeMetric) }
            _ = try JSONEncoder.remoteProtocol.encode(event)
        }
        let sendMetric = metrics.begin(.socketSend)
        metrics.end(sendMetric)
    }

    func sendPing() async throws {}
    func close() {}
}
