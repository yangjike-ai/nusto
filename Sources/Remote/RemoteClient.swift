import Foundation

protocol RemoteClientProtocol: Sendable {
    func register(baseURL: URL, deviceLabel: String) async throws -> RemoteRegisterResponse
    func createPairingChallenge(baseURL: URL, token: String) async throws -> RemoteCreatePairingChallengeResponse
    func approvePairing(baseURL: URL, token: String, challengeId: String, phoneDeviceId: String, label: String) async throws -> RemoteApprovePairingResponse
    func rejectPairing(baseURL: URL, token: String, challengeId: String) async throws
    func connectMacWebSocket(baseURL: URL, token: String) -> any RemoteWebSocket
}

protocol RemoteWebSocket: Sendable {
    func receive() async throws -> RemoteRawWebSocketEvent
    func send<P: Codable & Equatable>(_ event: RemoteOutboundEvent<P>) async throws
    /// Send a WebSocket-level ping. Throws if the underlying task can't
    /// deliver it or the pong doesn't come back in URLSession's window.
    /// The controller wraps this in `withTimeout` to fail fast on dead
    /// connections.
    func sendPing() async throws
    func close()
}

struct RemoteRawWebSocketEvent: Equatable {
    let type: String
    let requestId: String?
    let payload: Data
}

enum RemoteClientError: LocalizedError, Equatable {
    case invalidBaseURL
    case httpStatus(Int, String)
    case remoteError(String, String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            "Remote server URL is invalid."
        case .httpStatus(let status, let body):
            "Remote server returned HTTP \(status): \(body)"
        case .remoteError(let code, let message):
            "\(code): \(message)"
        case .invalidResponse:
            "Remote server response is invalid."
        }
    }
}

final class RemoteClient: RemoteClientProtocol, @unchecked Sendable {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func register(baseURL: URL, deviceLabel: String) async throws -> RemoteRegisterResponse {
        let body = RemoteRegisterRequest(
            deviceLabel: deviceLabel,
            publicKey: "nusto-v1-local",
            capabilities: .macDefaults
        )
        return try await post(
            baseURL: baseURL,
            path: "/api/v1/mac/register",
            token: nil,
            body: body,
            response: RemoteRegisterResponse.self
        )
    }

    func createPairingChallenge(baseURL: URL, token: String) async throws -> RemoteCreatePairingChallengeResponse {
        try await post(
            baseURL: baseURL,
            path: "/api/v1/mac/pairing-challenges",
            token: token,
            body: RemoteCreatePairingChallengeRequest(ttlSeconds: 300, labelHint: "nusto"),
            response: RemoteCreatePairingChallengeResponse.self
        )
    }

    func approvePairing(
        baseURL: URL,
        token: String,
        challengeId: String,
        phoneDeviceId: String,
        label: String
    ) async throws -> RemoteApprovePairingResponse {
        try await post(
            baseURL: baseURL,
            path: "/api/v1/mac/pairing-challenges/\(challengeId)/approve",
            token: token,
            body: RemoteApprovePairingRequest(phoneDeviceId: phoneDeviceId, label: label),
            response: RemoteApprovePairingResponse.self
        )
    }

    func rejectPairing(baseURL: URL, token: String, challengeId: String) async throws {
        let _: RemoteRejectPairingResponse = try await post(
            baseURL: baseURL,
            path: "/api/v1/mac/pairing-challenges/\(challengeId)/reject",
            token: token,
            body: EmptyRemoteRequest(),
            response: RemoteRejectPairingResponse.self
        )
    }

    func connectMacWebSocket(baseURL: URL, token: String) -> any RemoteWebSocket {
        RemoteURLSessionWebSocket(baseURL: baseURL, token: token, session: session)
    }

    private func post<Body: Encodable, Response: Codable>(
        baseURL: URL,
        path: String,
        token: String?,
        body: Body,
        response: Response.Type
    ) async throws -> Response {
        guard let url = URL(string: path, relativeTo: baseURL) else {
            throw RemoteClientError.invalidBaseURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        }
        request.httpBody = try JSONEncoder.remoteProtocol.encode(body)

        let (data, urlResponse) = try await session.data(for: request)
        guard let http = urlResponse as? HTTPURLResponse else {
            throw RemoteClientError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            if let envelope = try? JSONDecoder.remoteProtocol.decode(RemoteEnvelope<Response>.self, from: data),
               let error = envelope.error {
                throw RemoteClientError.remoteError(error.code, error.message)
            }
            throw RemoteClientError.httpStatus(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        let envelope = try JSONDecoder.remoteProtocol.decode(RemoteEnvelope<Response>.self, from: data)
        guard envelope.ok, let payload = envelope.data else {
            throw RemoteClientError.invalidResponse
        }
        return payload
    }
}

struct EmptyRemoteRequest: Codable, Equatable {}

final class RemoteURLSessionWebSocket: RemoteWebSocket, @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    private let metrics: RemotePublishMetrics

    init(
        baseURL: URL,
        token: String,
        session: URLSession,
        metrics: RemotePublishMetrics = .shared
    ) {
        let appVersion = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? "unknown"
        self.task = session.webSocketTask(with: Self.makeURL(
            baseURL: baseURL,
            token: token,
            appVersion: appVersion
        )!)
        self.metrics = metrics
        self.task.resume()
    }

    static func makeURL(
        baseURL: URL,
        token: String,
        appVersion: String
    ) -> URL? {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.scheme = baseURL.scheme == "https" ? "wss" : "ws"
        components?.path = "/ws/v1/mac"
        components?.queryItems = [
            URLQueryItem(name: "token", value: token),
            URLQueryItem(name: "app_version", value: appVersion),
            URLQueryItem(name: "protocol_version", value: "1"),
            URLQueryItem(
                name: "features",
                value: RemoteProtocolFeature.all.joined(separator: ",")
            )
        ]
        return components?.url
    }

    func receive() async throws -> RemoteRawWebSocketEvent {
        let message = try await task.receive()
        let data: Data
        switch message {
        case .data(let received):
            data = received
        case .string(let string):
            data = Data(string.utf8)
        @unknown default:
            throw RemoteClientError.invalidResponse
        }

        let object = try JSONSerialization.jsonObject(with: data)
        guard let raw = object as? [String: Any],
              let type = raw["type"] as? String else {
            throw RemoteClientError.invalidResponse
        }
        let payloadObject = raw["payload"] ?? [:]
        guard JSONSerialization.isValidJSONObject(payloadObject) else {
            throw RemoteClientError.invalidResponse
        }
        let payload = try JSONSerialization.data(withJSONObject: payloadObject)
        return RemoteRawWebSocketEvent(
            type: type,
            requestId: raw["request_id"] as? String,
            payload: payload
        )
    }

    func send<P: Codable & Equatable>(_ event: RemoteOutboundEvent<P>) async throws {
        let data: Data
        do {
            let encodeMetric = metrics.begin(.encode)
            defer { metrics.end(encodeMetric) }
            data = try JSONEncoder.remoteProtocol.encode(event)
        }
        let text = String(data: data, encoding: .utf8) ?? "{}"
        let sendMetric = metrics.begin(.socketSend)
        defer { metrics.end(sendMetric) }
        try await task.send(.string(text))
    }

    func sendPing() async throws {
        // URLSessionWebSocketTask.sendPing's completion handler can fire
        // more than once on socket teardown (system sleep / network drop):
        // once with the real abort error, then again during cleanup.
        // CheckedContinuation resuming twice is a fatal error, so gate it
        // through a one-shot box.
        final class Once: @unchecked Sendable {
            private let lock = NSLock()
            private var fired = false
            func claim() -> Bool {
                lock.lock(); defer { lock.unlock() }
                if fired { return false }
                fired = true
                return true
            }
        }
        let once = Once()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            task.sendPing { error in
                guard once.claim() else { return }
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume()
                }
            }
        }
    }

    func close() {
        task.cancel(with: .goingAway, reason: nil)
    }
}
