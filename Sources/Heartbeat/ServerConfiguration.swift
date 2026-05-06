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
    private static let debugFallbackURL = "http://localhost:3000"

    /// Resolves the server base URL the app should use right now.
    /// - In Release builds: ALWAYS returns NustoServerBaseURL from Info.plist.
    ///   Missing/invalid → preconditionFailure (fail-fast; should never happen
    ///   if Info.plist + project.yml are wired correctly).
    /// - In Debug builds: respects `useDebugServer`. If true, returns
    ///   NustoDebugServerBaseURL; if false, returns NustoServerBaseURL.
    /// - `infoDictionary` is injectable for tests; production caller passes
    ///   `Bundle.main.infoDictionary ?? [:]`.
    static func remoteServerBaseURL(
        infoDictionary: [String: Any],
        useDebugServer: Bool
    ) -> String {
        let release = (infoDictionary["NustoServerBaseURL"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let debug = (infoDictionary["NustoDebugServerBaseURL"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let configuration = (infoDictionary["NustoBuildConfiguration"] as? String) ?? "Debug"

        if configuration == "Release" {
            guard !release.isEmpty else {
                preconditionFailure(ServerConfigurationError.missingReleaseServerBaseURL.localizedDescription)
            }
            guard isValidReleaseServerBaseURL(release) else {
                preconditionFailure(ServerConfigurationError.insecureReleaseServerBaseURL.localizedDescription)
            }
            return release
        }

        // Debug
        if useDebugServer {
            return debug.isEmpty ? debugFallbackURL : debug
        }
        return release.isEmpty ? debugFallbackURL : release
    }

    /// Production convenience overload reading from Bundle.main.
    static func remoteServerBaseURL(remoteSettings: SettingsModel.Remote, bundle: Bundle = .main) -> String {
        remoteServerBaseURL(
            infoDictionary: bundle.infoDictionary ?? [:],
            useDebugServer: remoteSettings.useDebugServer
        )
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
}
