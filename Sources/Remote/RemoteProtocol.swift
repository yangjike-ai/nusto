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
        inputActions: [.text, .enter, .escape, .arrowUp, .arrowDown, .arrowLeft, .arrowRight],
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
