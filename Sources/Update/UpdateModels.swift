import Foundation

struct UpdateSemanticVersion: Comparable, Equatable {
    private let parts: [Int]
    private let valid: Bool

    init(_ raw: String) {
        let split = raw.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let parsed = split.map(Int.init)
        self.valid = Self.isValidNumericDotVersion(raw)
        var values = parsed.map { $0 ?? 0 }
        while values.count < 3 {
            values.append(0)
        }
        self.parts = values
    }

    static func < (lhs: UpdateSemanticVersion, rhs: UpdateSemanticVersion) -> Bool {
        if lhs.valid != rhs.valid {
            return !lhs.valid && rhs.valid
        }
        return lhs.parts.lexicographicallyPrecedes(rhs.parts)
    }

    static func isValidNumericDotVersion(_ raw: String) -> Bool {
        let components = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard !components.isEmpty else {
            return false
        }

        return components.allSatisfy { component in
            !component.isEmpty
                && component.utf8.allSatisfy { byte in (48...57).contains(byte) }
                && Int(component) != nil
        }
    }
}

enum UpdateState: Equatable {
    case idle
    case downloading(version: String)
    case verifying(version: String)
    case readyToInstall(UpdateReady)
    case installing(version: String)
    case failed(UpdateFailure)
}

struct UpdateReady: Equatable {
    let currentVersion: String
    let targetVersion: String
    let notes: String?
    let mandatory: Bool
    let minSupportedVersion: String?
    let stagedAppURL: URL
    let publishedAt: String?
}

enum UpdateFailure: LocalizedError, Equatable {
    case missingVersion
    case invalidVersion
    case invalidDownloadURL
    case missingSHA256
    case sha256Mismatch
    case downloadFailed(String)
    case extractionFailed(String)
    case bundleIDMismatch
    case bundleVersionMismatch
    case invalidBundle
    case missingSigningRequirement
    case signatureMismatch
    case installRecoveryRequired
    case localStateBlocked
    case installFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingVersion:
            "Update response did not include a version."
        case .invalidVersion:
            "Update response included an invalid version."
        case .invalidDownloadURL:
            "Update download URL must be a valid HTTPS URL."
        case .missingSHA256:
            "Update response did not include a SHA-256 checksum."
        case .sha256Mismatch:
            "Downloaded update checksum did not match the expected SHA-256."
        case .downloadFailed(let message):
            "Update download failed: \(message)"
        case .extractionFailed(let message):
            "Update archive extraction failed: \(message)"
        case .bundleIDMismatch:
            "Downloaded update bundle identifier did not match Nusto."
        case .bundleVersionMismatch:
            "Downloaded update version did not match the advertised update version."
        case .invalidBundle:
            "Downloaded update did not contain a valid app bundle."
        case .missingSigningRequirement:
            "Current app is not signed with a Team ID or certificate name. Use a signed build to test app updates."
        case .signatureMismatch:
            "Downloaded update signature did not match the expected signing identity."
        case .installRecoveryRequired:
            "The previous update could not be recovered automatically. Restart Nusto or reinstall the latest version."
        case .localStateBlocked:
            "An update is available, but the local update state needs repair. Restart Nusto or reinstall the latest version."
        case .installFailed(let message):
            "Update install failed: \(message)"
        }
    }
}

struct UpdateSigningRequirement: Equatable {
    let teamID: String?
    let commonName: String?
}
