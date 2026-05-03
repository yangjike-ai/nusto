import Foundation

enum RemoteConnectionState: Equatable {
    case unregistered
    case disabled
    case connecting
    case connected
    case disconnecting
    case error(String)
}

enum RemoteInputAction: String, Codable, Equatable, CaseIterable {
    case enter
    case escape
}

enum RemoteInputCapability: String, Codable, Equatable, CaseIterable {
    case text
    case enter
    case escape
}

enum RemoteInput: Equatable {
    case text(String)
    case action(RemoteInputAction)
}

enum RemoteSessionKind: String, Codable, Equatable {
    case claudeCode = "claude-code"
    case codex
    case shell
    case logs
    case other
}

enum RemoteSessionStatus: String, Codable, Equatable {
    case idle
    case running
    case waiting
    case error
    case closed
}

struct RemotePairingRequest: Identifiable, Equatable {
    var id: String { phoneDeviceId }
    let challengeId: String
    let phoneDeviceId: String
    let displayName: String
    let userAgent: String
    let requestedAt: Date
}

struct RemotePairingChallenge: Equatable {
    let challengeId: String
    let pairingURL: URL
    let expiresAt: Date

    var pairingCode: String {
        URLComponents(url: pairingURL, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "code" })?
            .value ?? ""
    }
}

struct RemoteControllerSnapshot: Equatable {
    var connectionState: RemoteConnectionState
    var connectedDeviceNames: [String]
    var aiSessionCount: Int
    var pairingChallenge: RemotePairingChallenge?
    var pendingPairingRequests: [RemotePairingRequest]

    static let unregistered = RemoteControllerSnapshot(
        connectionState: .unregistered,
        connectedDeviceNames: [],
        aiSessionCount: 0,
        pairingChallenge: nil,
        pendingPairingRequests: []
    )
}
