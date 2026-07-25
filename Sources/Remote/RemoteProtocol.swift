import Foundation

extension JSONEncoder {
    static var remoteProtocol: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }
}

extension JSONDecoder {
    static var remoteProtocol: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
}

struct RemoteEnvelope<Data: Codable>: Codable {
    let ok: Bool
    let data: Data?
    let error: RemoteErrorEnvelope?
}

struct RemoteErrorEnvelope: Codable, Equatable {
    let code: String
    let message: String
    let requestId: String?
}

struct RemoteCapabilities: Codable, Equatable {
    let terminalSessions: Bool
    let inputActions: [RemoteInputCapability]
    let releaseCheck: Bool

    static let macDefaults = RemoteCapabilities(
        terminalSessions: true,
        inputActions: [.text, .enter, .stop, .escape, .arrowUp, .arrowDown, .arrowLeft, .arrowRight],
        releaseCheck: true
    )
}

struct RemoteRegisterRequest: Codable, Equatable {
    let deviceLabel: String
    let publicKey: String
    let capabilities: RemoteCapabilities
}

struct RemoteRegisterResponse: Codable, Equatable {
    let macDeviceId: String
    let macAccessToken: String
    let serverTime: String
}

struct RemoteCreatePairingChallengeRequest: Codable, Equatable {
    let ttlSeconds: Int
    let labelHint: String?
}

struct RemoteCreatePairingChallengeResponse: Codable, Equatable {
    let challengeId: String
    let pairingUrl: String
    let expiresAt: String
}

struct RemoteApprovePairingRequest: Codable, Equatable {
    let phoneDeviceId: String
    let label: String
}

struct RemoteApprovePairingResponse: Codable, Equatable {
    let bindingId: String
    let status: String
}

struct RemoteRejectPairingResponse: Codable, Equatable {
    let challengeId: String
    let status: String
}

struct RemoteOutboundEvent<Payload: Codable>: Codable, Equatable where Payload: Equatable {
    let type: String
    let requestId: String?
    let payload: Payload
}

struct RemoteInboundEvent<Payload: Codable>: Codable {
    let eventId: String?
    let sentAt: String?
    let type: String
    let requestId: String?
    let payload: Payload
}

struct RemoteSessionListReplace: Codable, Equatable {
    let sessions: [RemoteSessionDescriptor]
}

struct RemoteSessionDescriptor: Codable, Equatable {
    let sessionId: String
    let title: String
    let kind: RemoteSessionKind
    let status: RemoteSessionStatus
    let lastActiveAt: String
    let capabilities: [RemoteInputCapability]
    let workspaceName: String?
    let cwd: String?
}

struct RemoteSessionOutputAppend: Codable, Equatable, Sendable {
    let sessionId: String
    let seq: Int
    let stream: String
    let text: String
    let style: String
}

struct RemoteSessionScreenReplace: Codable, Equatable, Sendable {
    let sessionId: String
    let seq: Int
    let format: RemoteScreenFormat
    let data: String
    let cols: Int?
    let rows: Int?
}

enum RemoteScreenFormat: String, Codable, Equatable, Sendable {
    case vt
    case plain
}

struct RemotePairingRequestedPayload: Codable, Equatable {
    let challengeId: String
    let phoneDeviceId: String
    let displayName: String
    let userAgent: String
    let requestedAt: String
}

struct RemotePresenceUpdate: Codable, Equatable {
    let phones: [RemoteConnectedPhone]
}

struct RemoteServerHello: Codable, Equatable {
    let protocolVersion: Int
    let features: [String]
}

enum RemoteProtocolFeature {
    static let sessionScopedRefresh = "session_scoped_refresh"
    static let vtSnapshot = "vt_snapshot"
    static let quotaSnapshot = "quota_snapshot"
    static let refreshAck = "refresh_ack"

    static let all = [
        sessionScopedRefresh,
        vtSnapshot,
        quotaSnapshot,
        refreshAck,
    ]
}

struct RemotePhoneRefreshRequest: Codable, Equatable {
    let bindingId: String
    let sessionId: String?
    let requestedBy: String?
}

struct RemoteRefreshAck: Codable, Equatable {
    enum Status: String, Codable, Equatable {
        case success
        case sessionMissing = "session_missing"
    }

    let status: Status
    let sessionId: String?
}

enum RemoteQuotaStatus: String, Codable, Equatable {
    case available
    case unavailable
    case stale
}

struct RemoteQuotaWindow: Codable, Equatable {
    let usedPercentage: Double
    let resetsAt: String?
}

struct RemoteQuotaProvider: Codable, Equatable {
    let fiveHour: RemoteQuotaWindow?
    let sevenDay: RemoteQuotaWindow?
    let stale: Bool?
}

struct RemoteQuotaProviders: Codable, Equatable {
    let claude: RemoteQuotaProvider?
    let codex: RemoteQuotaProvider?
    let kimi: RemoteQuotaProvider?
}

struct RemoteQuotaSnapshot: Codable, Equatable {
    let capturedAt: String
    let status: RemoteQuotaStatus
    let providers: RemoteQuotaProviders

    init(
        source: QuotaSnapshot,
        status: RemoteQuotaStatus,
        freshness: QuotaFreshness
    ) {
        capturedAt = Self.iso8601(source.capturedAt)
        self.status = status
        providers = RemoteQuotaProviders(
            claude: source.claude.map {
                RemoteQuotaProvider(
                    fiveHour: $0.fiveHour.map(Self.window),
                    sevenDay: $0.sevenDay.map(Self.window),
                    stale: nil
                )
            },
            codex: source.codex.map { snapshot in
                RemoteQuotaProvider(
                    fiveHour: snapshot.windows.first(where: { $0.windowMinutes == 300 }).map(Self.window),
                    sevenDay: snapshot.windows.first(where: { $0.windowMinutes == 10_080 }).map(Self.window),
                    stale: freshness.codexIsStale
                )
            },
            kimi: source.kimi.map {
                RemoteQuotaProvider(
                    fiveHour: $0.fiveHour.map(Self.window),
                    sevenDay: $0.sevenDay.map(Self.window),
                    stale: nil
                )
            }
        )
    }

    private static func window(_ value: ClaudeUsageWindow) -> RemoteQuotaWindow {
        RemoteQuotaWindow(
            usedPercentage: percentage(value.usedPercentage),
            resetsAt: value.resetsAt.map(iso8601)
        )
    }

    private static func window(_ value: CodexUsageWindow) -> RemoteQuotaWindow {
        RemoteQuotaWindow(
            usedPercentage: percentage(value.usedPercentage),
            resetsAt: value.resetsAt.map(iso8601)
        )
    }

    private static func window(_ value: KimiUsageWindow) -> RemoteQuotaWindow {
        RemoteQuotaWindow(
            usedPercentage: percentage(value.usedPercentage),
            resetsAt: value.resetsAt.map(iso8601)
        )
    }

    private static func percentage(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(100, max(0, value))
    }

    private static func iso8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}

struct RemoteConnectedPhone: Codable, Equatable {
    let bindingId: String
    let displayName: String
}

struct RemotePhoneInputSubmit: Codable, Equatable {
    let bindingId: String
    let sessionId: String
    let input: RemoteInput
}

extension RemoteInput: Codable {
    private enum CodingKeys: String, CodingKey { case kind, text, action }
    private enum Kind: String, Codable { case text, action }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(Kind.self, forKey: .kind)
        switch kind {
        case .text:
            self = .text(try c.decode(String.self, forKey: .text))
        case .action:
            self = .action(try c.decode(RemoteInputAction.self, forKey: .action))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let text):
            try c.encode(Kind.text, forKey: .kind)
            try c.encode(text, forKey: .text)
        case .action(let action):
            try c.encode(Kind.action, forKey: .kind)
            try c.encode(action, forKey: .action)
        }
    }
}
