import Foundation

enum RemoteConnectionState: Equatable {
    case unregistered
    case disabled
    case connecting
    case connected
    case disconnecting
    case error(String)

    /// Auto-reconnect in flight; surfaces an inline countdown banner.
    /// `nextRetryAt == .distantFuture` means "paused" (network down or Mac
    /// asleep) — the controller will wake it on observer events.
    case reconnecting(attempt: Int, nextRetryAt: Date)
    /// Cloud removed this device's permission. No retries; user must re-pair.
    case revoked
    /// Device deleted from cloud. Credentials cleared; user must re-register.
    case deviceRemoved
    /// Server asked us to slow down. `until` is the absolute next-retry time.
    case rateLimited(until: Date)
    /// nusto build is too old for the current cloud protocol. User must update.
    case versionMismatch
}

enum RemoteInputAction: String, Codable, Equatable, CaseIterable {
    case enter
    case stop
    case escape
    case arrowUp = "arrow_up"
    case arrowDown = "arrow_down"
    case arrowLeft = "arrow_left"
    case arrowRight = "arrow_right"
}

enum RemoteInputCapability: String, Codable, Equatable, CaseIterable {
    case text
    case enter
    case stop
    case escape
    case arrowUp = "arrow_up"
    case arrowDown = "arrow_down"
    case arrowLeft = "arrow_left"
    case arrowRight = "arrow_right"
}

enum RemoteInput: Equatable {
    case text(String)
    case action(RemoteInputAction)
}

enum RemoteSessionKind: String, Codable, Equatable {
    case claudeCode = "claude-code"
    case codex
    case kimi
    case grok
    case shell
    case logs
    case other
}

extension RemoteSessionKind {
    var isAI: Bool {
        switch self {
        case .claudeCode, .codex, .kimi, .grok: true
        case .shell, .logs, .other: false
        }
    }

    /// Tolerate kinds added by newer servers: an unknown raw value decodes
    /// as `.other` instead of throwing, so a server-side rollout can't
    /// break session list decoding on older clients. Encoding is
    /// unaffected (synthesized raw-value encode).
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = RemoteSessionKind(rawValue: raw) ?? .other
    }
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
    /// Mirror of `SettingsModel.Remote.keepAlive` — surfaced here so the
    /// popover toggle can bind through the snapshot stream the controller
    /// already publishes. Updated whenever `apply(settings:)` runs.
    var keepAlive: Bool

    static let unregistered = RemoteControllerSnapshot(
        connectionState: .unregistered,
        connectedDeviceNames: [],
        aiSessionCount: 0,
        pairingChallenge: nil,
        pendingPairingRequests: [],
        keepAlive: true
    )
}
