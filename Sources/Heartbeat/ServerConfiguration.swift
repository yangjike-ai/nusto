import Foundation

enum ServerConfigurationError: LocalizedError, Equatable {
    case missingReleaseServerBaseURL

    var errorDescription: String? {
        switch self {
        case .missingReleaseServerBaseURL:
            "NUSTO_SERVER_BASE_URL must be set for Release builds."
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
        } catch {
            preconditionFailure(error.localizedDescription)
        }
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
