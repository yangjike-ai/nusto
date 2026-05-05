import Foundation

struct HeartbeatRequest: Codable, Equatable {
    let protocolVersion: Int
    let installationId: String
    let macDeviceId: String?
    let appVersion: String
    let buildNumber: String?
    let platform: String
    let arch: String
    let channel: String
    let osVersion: String?
    let locale: String?
    let timezone: String?
    let features: HeartbeatFeatures?
    let metadata: [String: String]
}

struct HeartbeatFeatures: Codable, Equatable {
    let remotePairing: Bool
    let releaseCheck: Bool
}

struct HeartbeatResponse: Codable, Equatable {
    let serverTime: String
    let heartbeatIntervalSeconds: Int
    let update: HeartbeatUpdate
}

enum HeartbeatUpdate: Codable, Equatable {
    case noneAvailable
    case available(HeartbeatUpdateInfo)

    private enum CodingKeys: String, CodingKey {
        case updateAvailable
        case version
        case downloadUrl
        case sha256
        case mandatory
        case minSupportedVersion
        case notes
        case publishedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let available = try c.decode(Bool.self, forKey: .updateAvailable)
        guard available else {
            self = .noneAvailable
            return
        }
        do {
            self = .available(HeartbeatUpdateInfo(
                version: try c.decodeIfPresent(String.self, forKey: .version),
                downloadUrl: try c.decodeIfPresent(String.self, forKey: .downloadUrl),
                sha256: try c.decodeIfPresent(String.self, forKey: .sha256),
                mandatory: try c.decodeIfPresent(Bool.self, forKey: .mandatory) ?? false,
                minSupportedVersion: try c.decodeIfPresent(String.self, forKey: .minSupportedVersion),
                notes: try c.decodeIfPresent(String.self, forKey: .notes),
                publishedAt: try c.decodeIfPresent(String.self, forKey: .publishedAt)
            ))
        } catch {
            self = .noneAvailable
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .noneAvailable:
            try c.encode(false, forKey: .updateAvailable)
        case .available(let update):
            try c.encode(true, forKey: .updateAvailable)
            try c.encodeIfPresent(update.version, forKey: .version)
            try c.encodeIfPresent(update.downloadUrl, forKey: .downloadUrl)
            try c.encodeIfPresent(update.sha256, forKey: .sha256)
            try c.encode(update.mandatory, forKey: .mandatory)
            try c.encodeIfPresent(update.minSupportedVersion, forKey: .minSupportedVersion)
            try c.encodeIfPresent(update.notes, forKey: .notes)
            try c.encodeIfPresent(update.publishedAt, forKey: .publishedAt)
        }
    }
}

struct HeartbeatUpdateInfo: Codable, Equatable {
    let version: String?
    let downloadUrl: String?
    let sha256: String?
    let mandatory: Bool
    let minSupportedVersion: String?
    let notes: String?
    let publishedAt: String?
}

struct HeartbeatEnvironment: Equatable {
    let appVersion: String
    let buildNumber: String?
    let platform: String
    let arch: String
    let channel: String
    let osVersion: String?
    let locale: String?
    let timezone: String?

    static func live(bundle: Bundle = .main) -> HeartbeatEnvironment {
        let info = bundle.infoDictionary
        return HeartbeatEnvironment(
            appVersion: info?["CFBundleShortVersionString"] as? String ?? "dev",
            buildNumber: info?["CFBundleVersion"] as? String,
            platform: "macos",
            arch: RuntimeArchitecture.current,
            channel: info?["NustoReleaseChannel"] as? String ?? "stable",
            osVersion: ProcessInfo.processInfo.operatingSystemVersion.nustoDisplayString,
            locale: Locale.current.identifier,
            timezone: TimeZone.current.identifier
        )
    }
}

enum RuntimeArchitecture {
    static var current: String {
        #if arch(arm64)
        return protocolName(for: "arm64")
        #elseif arch(x86_64)
        return protocolName(for: "x86_64")
        #else
        return protocolName(for: "unknown")
        #endif
    }

    static func protocolName(for architecture: String) -> String {
        switch architecture.lowercased() {
        case "arm64":
            return "arm64"
        case "x86_64", "x64", "amd64":
            return "x64"
        case "universal":
            return "universal"
        default:
            return "universal"
        }
    }
}

private extension OperatingSystemVersion {
    var nustoDisplayString: String {
        "\(majorVersion).\(minorVersion).\(patchVersion)"
    }
}
