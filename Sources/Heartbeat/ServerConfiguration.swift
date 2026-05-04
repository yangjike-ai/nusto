import Foundation

enum ServerConfigurationError: LocalizedError, Equatable {
    case missingReleaseServerBaseURL
    case insecureReleaseServerBaseURL

    var errorDescription: String? {
        switch self {
        case .missingReleaseServerBaseURL:
            "NUSTO_SERVER_BASE_URL must be set for Release builds."
        case .insecureReleaseServerBaseURL:
            "NUSTO_SERVER_BASE_URL must use https:// for Release builds."
        }
    }
}

enum ServerConfiguration {
    private static let debugServerBaseURL = "http://localhost:3000"

    static func defaultRemoteServerBaseURL(
        infoDictionaryValue: String?,
        configurationName: String
    ) throws -> String {
        let injected = (infoDictionaryValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !injected.isEmpty {
            if configurationName == "Release" && !isValidReleaseServerBaseURL(injected) {
                throw ServerConfigurationError.insecureReleaseServerBaseURL
            }
            return injected
        }
        if configurationName == "Release" {
            throw ServerConfigurationError.missingReleaseServerBaseURL
        }
        return debugServerBaseURL
    }

    static func defaultRemoteServerBaseURL(
        infoDictionaryValue: String?,
        configurationName: String,
        handleMissingReleaseServerBaseURL: (ServerConfigurationError) -> String
    ) -> String {
        do {
            return try defaultRemoteServerBaseURL(
                infoDictionaryValue: infoDictionaryValue,
                configurationName: configurationName
            )
        } catch ServerConfigurationError.missingReleaseServerBaseURL {
            return handleMissingReleaseServerBaseURL(.missingReleaseServerBaseURL)
        } catch ServerConfigurationError.insecureReleaseServerBaseURL {
            preconditionFailure(ServerConfigurationError.insecureReleaseServerBaseURL.localizedDescription)
        } catch {
            preconditionFailure(error.localizedDescription)
        }
    }

    private static func isValidReleaseServerBaseURL(_ raw: String) -> Bool {
        guard let components = URLComponents(string: raw),
              components.scheme?.lowercased() == "https",
              let host = components.host,
              !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return true
    }

    static func defaultRemoteServerBaseURL(bundle: Bundle = .main) -> String {
        let raw = bundle.object(forInfoDictionaryKey: "NustoServerBaseURL") as? String
        let configuration = bundle.object(forInfoDictionaryKey: "NustoBuildConfiguration") as? String
            ?? "Debug"
        return defaultRemoteServerBaseURL(
            infoDictionaryValue: raw,
            configurationName: configuration,
            handleMissingReleaseServerBaseURL: { error in
                preconditionFailure(error.localizedDescription)
            }
        )
    }
}
