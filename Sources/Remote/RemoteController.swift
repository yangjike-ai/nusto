import Combine
import Foundation

@MainActor
final class RemoteController: ObservableObject {
    @Published private(set) var snapshot: RemoteControllerSnapshot = .unregistered

    let sessionRegistry: RemoteSessionRegistry
    var onSettingsChange: ((SettingsModel.Remote) -> Void)?

    private let client: RemoteClientProtocol
    private let screenPublishMode: RemoteScreenPublishMode
    private let snapshotter = RemoteScreenSnapshotter()
    private lazy var inputRouter = RemoteInputRouter(sessionRegistry: sessionRegistry)
    private var settings: SettingsModel.Remote = .defaults
    private var websocket: (any RemoteWebSocket)?
    private var listenTask: Task<Void, Never>?
    private var publishTask: Task<Void, Never>?

    init(
        client: RemoteClientProtocol = RemoteClient(),
        sessionRegistry: RemoteSessionRegistry = RemoteSessionRegistry(),
        screenPublishMode: RemoteScreenPublishMode = .plainScreenReplace
    ) {
        self.client = client
        self.sessionRegistry = sessionRegistry
        self.screenPublishMode = screenPublishMode
    }

    func apply(settings: SettingsModel.Remote) {
        self.settings = settings
        if !isRegistered(settings) {
            stopConnection(state: .unregistered)
            return
        }
        if !settings.enabled {
            stopConnection(state: .disabled)
            return
        }
        startConnection()
    }

    func setEnabled(_ enabled: Bool) {
        var next = settings
        next.enabled = enabled
        onSettingsChange?(next)
        apply(settings: next)
    }

    func handleUnauthorized() {
        var next = settings
        next.macDeviceId = nil
        next.macAccessToken = nil
        onSettingsChange?(next)
        apply(settings: next)
    }

    func forget() {
        stopConnection(state: .unregistered)
        var next = settings
        next.macDeviceId = nil
        next.macAccessToken = nil
        next.enabled = false
        onSettingsChange?(next)
    }

    func register(settings: SettingsModel.Remote, inviteToken: String, deviceLabel: String) async throws {
        let normalizedInviteToken = inviteToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let baseURL = URL(string: ServerConfiguration.remoteServerBaseURL(remoteSettings: settings)) else {
            throw RemoteClientError.invalidBaseURL
        }
        let response = try await client.register(
            baseURL: baseURL,
            inviteToken: normalizedInviteToken,
            deviceLabel: deviceLabel
        )
        var next = settings
        next.deviceLabel = deviceLabel
        next.macDeviceId = response.macDeviceId
        next.macAccessToken = response.macAccessToken
        next.enabled = true
        next.show = true
        onSettingsChange?(next)
        apply(settings: next)
    }

    func createPairingChallenge() async {
        guard let baseURL = URL(string: ServerConfiguration.remoteServerBaseURL(remoteSettings: settings)),
              let token = settings.macAccessToken else { return }
        do {
            let response = try await client.createPairingChallenge(baseURL: baseURL, token: token)
            guard let url = URL(string: response.pairingUrl),
                  let expiresAt = Self.parseISO8601(response.expiresAt) else { return }
            snapshot.pairingChallenge = RemotePairingChallenge(
                challengeId: response.challengeId,
                pairingURL: url,
                expiresAt: expiresAt
            )
        } catch {
            snapshot.connectionState = .error(error.localizedDescription)
        }
    }

    func approve(_ request: RemotePairingRequest) async {
        guard let baseURL = URL(string: ServerConfiguration.remoteServerBaseURL(remoteSettings: settings)),
              let token = settings.macAccessToken else { return }
        do {
            _ = try await client.approvePairing(
                baseURL: baseURL,
                token: token,
                challengeId: request.challengeId,
                phoneDeviceId: request.phoneDeviceId,
                label: request.displayName
            )
            snapshot.pendingPairingRequests.removeAll { $0.id == request.id }
            if !snapshot.connectedDeviceNames.contains(request.displayName) {
                snapshot.connectedDeviceNames.append(request.displayName)
            }
        } catch {
            snapshot.connectionState = .error(error.localizedDescription)
        }
    }

    func reject(_ request: RemotePairingRequest) async {
        guard let baseURL = URL(string: ServerConfiguration.remoteServerBaseURL(remoteSettings: settings)),
              let token = settings.macAccessToken else { return }
        do {
            try await client.rejectPairing(baseURL: baseURL, token: token, challengeId: request.challengeId)
            snapshot.pendingPairingRequests.removeAll { $0.id == request.id }
        } catch {
            snapshot.connectionState = .error(error.localizedDescription)
        }
    }

    private func startConnection() {
        guard websocket == nil,
              let baseURL = URL(string: ServerConfiguration.remoteServerBaseURL(remoteSettings: settings)),
              let token = settings.macAccessToken else { return }
        snapshot.connectionState = .connecting
        let socket = client.connectMacWebSocket(baseURL: baseURL, token: token)
        websocket = socket
        snapshot.connectionState = .connected
        listenTask = Task { await listen(socket) }
        publishTask = Task { await publishLoop(socket) }
    }

    private func stopConnection(state: RemoteConnectionState) {
        listenTask?.cancel()
        publishTask?.cancel()
        websocket?.close()
        listenTask = nil
        publishTask = nil
        websocket = nil
        snapshot.connectionState = state
        snapshot.aiSessionCount = 0
    }

    private func listen(_ socket: any RemoteWebSocket) async {
        while !Task.isCancelled {
            do {
                let event = try await socket.receive()
                handle(event)
            } catch is CancellationError {
                return
            } catch {
                snapshot.connectionState = .error(error.localizedDescription)
                return
            }
        }
    }

    func handle(_ event: RemoteRawWebSocketEvent) {
        switch event.type {
        case "pairing.requested":
            if let payload = try? JSONDecoder.remoteProtocol.decode(RemotePairingRequestedPayload.self, from: event.payload) {
                let date = Self.parseISO8601(payload.requestedAt) ?? Date()
                snapshot.pendingPairingRequests.append(RemotePairingRequest(
                    challengeId: payload.challengeId,
                    phoneDeviceId: payload.phoneDeviceId,
                    displayName: payload.displayName,
                    userAgent: payload.userAgent,
                    requestedAt: date
                ))
            }
        case "presence.update":
            if let payload = try? JSONDecoder.remoteProtocol.decode(RemotePresenceUpdate.self, from: event.payload) {
                snapshot.connectedDeviceNames = payload.phones.map(\.displayName)
            }
        case "phone.input.submit":
            if let payload = try? JSONDecoder.remoteProtocol.decode(RemotePhoneInputSubmit.self, from: event.payload) {
                _ = inputRouter.route(payload, remoteEnabled: settings.enabled)
            }
        case "phone.refresh.request":
            Task { await self.forcePublishNow() }
        case "error":
            if let payload = try? JSONDecoder.remoteProtocol.decode(RemoteErrorEnvelope.self, from: event.payload),
               payload.code == "unauthorized" {
                handleUnauthorized()
            }
        default:
            break
        }
    }

    private func publishLoop(_ socket: any RemoteWebSocket) async {
        while !Task.isCancelled {
            await publishOnce(socket)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    func publishOnce(_ socket: any RemoteWebSocket, forceAll: Bool = false) async {
        let sessions = sessionRegistry.currentAISessions()
        snapshot.aiSessionCount = sessions.count
        try? await socket.send(RemoteOutboundEvent(
            type: "session.list.replace",
            requestId: "req_sessions_\(Date().timeIntervalSince1970)",
            payload: RemoteSessionListReplace(sessions: sessions)
        ))
        let active = Set(sessions.map(\.sessionId))
        snapshotter.prune(activeSessionIds: active)
        for session in sessions {
            guard let handle = sessionRegistry.handle(forSessionId: session.sessionId),
                  let snapshot = snapshotter.makeSnapshot(
                    sessionId: session.sessionId,
                    handle: handle,
                    mode: screenPublishMode,
                    force: forceAll
                  ) else {
                continue
            }
            switch snapshot {
            case .plainAppend(let output):
                try? await socket.send(RemoteOutboundEvent(
                    type: "session.output.append",
                    requestId: "req_output_\(session.sessionId)_\(output.seq)",
                    payload: output
                ))
            case .screenReplace(let screen):
                try? await socket.send(RemoteOutboundEvent(
                    type: "session.screen.replace",
                    requestId: "req_screen_\(session.sessionId)_\(screen.seq)",
                    payload: screen
                ))
            }
        }
    }

    private func forcePublishNow() async {
        guard let socket = websocket else { return }
        await publishOnce(socket, forceAll: true)
    }

    private func isRegistered(_ settings: SettingsModel.Remote) -> Bool {
        settings.macDeviceId?.isEmpty == false && settings.macAccessToken?.isEmpty == false
    }

    private static func parseISO8601(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) {
            return date
        }
        return ISO8601DateFormatter().date(from: value)
    }
}
