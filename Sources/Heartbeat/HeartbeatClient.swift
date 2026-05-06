import Foundation

protocol HeartbeatClientProtocol: Sendable {
    func sendHeartbeat(baseURL: URL, token: String?, request: HeartbeatRequest) async throws -> HeartbeatResponse
}

final class HeartbeatClient: HeartbeatClientProtocol, @unchecked Sendable {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func sendHeartbeat(baseURL: URL, token: String?, request body: HeartbeatRequest) async throws -> HeartbeatResponse {
        guard Self.allowsHeartbeatTransport(to: baseURL) else {
            throw RemoteClientError.invalidBaseURL
        }
        guard let url = URL(string: "/api/v1/mac/heartbeat", relativeTo: baseURL) else {
            throw RemoteClientError.invalidBaseURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        }
        request.httpBody = try JSONEncoder.remoteProtocol.encode(body)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw RemoteClientError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            if let envelope = try? JSONDecoder.remoteProtocol.decode(RemoteEnvelope<HeartbeatResponse>.self, from: data),
               let error = envelope.error {
                throw RemoteClientError.remoteError(error.code, error.message)
            }
            throw RemoteClientError.httpStatus(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        let envelope = try JSONDecoder.remoteProtocol.decode(RemoteEnvelope<HeartbeatResponse>.self, from: data)
        guard envelope.ok, let payload = envelope.data else {
            throw RemoteClientError.invalidResponse
        }
        return payload
    }

    static func allowsHeartbeatTransport(to baseURL: URL) -> Bool {
        guard let scheme = baseURL.scheme?.lowercased() else {
            return false
        }
        guard let host = baseURL.host?.lowercased(),
              !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        if scheme == "https" {
            return true
        }
        guard scheme == "http" else {
            return false
        }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }
}
