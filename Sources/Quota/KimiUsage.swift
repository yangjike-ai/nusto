// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

public struct KimiUsageWindow: Equatable, Codable, Sendable {
    public var usedPercentage: Double
    public var resetsAt: Date?

    public var roundedUsedPercentage: Int { Int(usedPercentage.rounded()) }

    public init(usedPercentage: Double, resetsAt: Date? = nil) {
        self.usedPercentage = usedPercentage
        self.resetsAt = resetsAt
    }
}

public struct KimiUsageSnapshot: Equatable, Codable, Sendable {
    public var fiveHour: KimiUsageWindow?
    public var sevenDay: KimiUsageWindow?
    public var cachedAt: Date?

    public var isEmpty: Bool { fiveHour == nil && sevenDay == nil }

    public init(fiveHour: KimiUsageWindow?, sevenDay: KimiUsageWindow?, cachedAt: Date? = nil) {
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.cachedAt = cachedAt
    }
}

/// Reads Kimi (kimi-code CLI) quota from the coding API.
///
/// Auth is the OAuth access token the CLI persists at
/// `~/.kimi-code/credentials/kimi-code.json`. The file is re-read on every
/// load so a token refreshed by the CLI is picked up without caching.
/// TODO(kimi-quota): when the token is expired, run the OAuth refresh flow
/// (POST refresh_token to the auth endpoint) instead of going unavailable.
public enum KimiUsageReader {
    public static let defaultCredentialsURL = FileManager.default
        .homeDirectoryForCurrentUser
        .appendingPathComponent(".kimi-code/credentials/kimi-code.json")

    public static let defaultUsagesURL = URL(string: "https://api.kimi.com/coding/v1/usages")!

    /// Same endpoint the CLI's `/usage` command calls. `KIMI_CODE_BASE_URL`
    /// (honoured by the CLI) overrides the host for dev/staging.
    static var usagesURL: URL {
        if let base = ProcessInfo.processInfo.environment["KIMI_CODE_BASE_URL"],
           let url = URL(string: base) {
            return url.appendingPathComponent("coding/v1/usages")
        }
        return defaultUsagesURL
    }

    struct Credentials: Decodable, Sendable {
        let accessToken: String
        /// Epoch SECONDS, as written by the CLI (e.g. 1784771117). The file
        /// also carries `expires_in` (seconds, e.g. 3600), which confirms
        /// the unit — an earlier revision of this reader compared against
        /// milliseconds and wrongly treated every token as expired.
        let expiresAt: Double?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case expiresAt = "expires_at"
        }

        func isExpired(at now: Date) -> Bool {
            guard let expiresAt else { return false }
            return now.timeIntervalSince1970 >= expiresAt
        }
    }

    /// Fetches the current usage snapshot. Returns nil (provider unavailable)
    /// on missing/malformed credentials, expired token, network error, or a
    /// non-200/unparseable response — never throws, so the quota pipeline
    /// treats Kimi as "no data" rather than "failed".
    ///
    /// - Parameter credentialsURL: credentials file, re-read on every call.
    public static func load(
        credentialsURL: URL = defaultCredentialsURL,
        now: Date = Date()
    ) async -> KimiUsageSnapshot? {
        await load(credentialsURL: credentialsURL, now: now, fetch: fetchUsages)
    }

    /// Test-injectable core: `fetch` is given the bearer token and returns
    /// the raw response body on HTTP 200, nil on any failure — so tests
    /// never touch the network.
    static func load(
        credentialsURL: URL,
        now: Date = Date(),
        fetch: (String) async -> Data?
    ) async -> KimiUsageSnapshot? {
        guard let data = try? Data(contentsOf: credentialsURL),
              let credentials = try? JSONDecoder().decode(Credentials.self, from: data),
              !credentials.isExpired(at: now),
              let body = await fetch(credentials.accessToken) else {
            return nil
        }
        return parse(body, cachedAt: now)
    }

    private static func fetchUsages(accessToken: String) async -> Data? {
        var request = URLRequest(url: usagesURL)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else {
            return nil
        }
        return data
    }

    // MARK: - Response parsing

    /// The API encodes all counters as strings ("100", "57"). `usage` is the
    /// weekly (7-day) quota; the 300-minute entry in `limits` is the 5-hour
    /// rolling window — mirroring Claude's sevenDay/fiveHour pair.
    private struct UsagesResponse: Decodable {
        struct Detail: Decodable {
            let limit: String?
            let used: String?
            let resetTime: String?
        }
        struct WindowedLimit: Decodable {
            struct Window: Decodable {
                let duration: Int?
                let timeUnit: String?
            }
            let window: Window?
            let detail: Detail?
        }
        let usage: Detail?
        let limits: [WindowedLimit]?
    }

    static func parse(_ data: Data, cachedAt: Date?) -> KimiUsageSnapshot? {
        guard let response = try? JSONDecoder().decode(UsagesResponse.self, from: data) else {
            return nil
        }
        let fiveHourDetail = response.limits?.first(where: {
            $0.window?.duration == 300 && $0.window?.timeUnit == "TIME_UNIT_MINUTE"
        })?.detail ?? response.limits?.first?.detail
        let snapshot = KimiUsageSnapshot(
            fiveHour: window(from: fiveHourDetail),
            sevenDay: window(from: response.usage),
            cachedAt: cachedAt
        )
        return snapshot.isEmpty ? nil : snapshot
    }

    private static func window(from detail: UsagesResponse.Detail?) -> KimiUsageWindow? {
        guard let detail,
              let used = detail.used.flatMap(Double.init),
              let limit = detail.limit.flatMap(Double.init),
              limit > 0 else { return nil }
        return KimiUsageWindow(
            usedPercentage: used / limit * 100,
            resetsAt: detail.resetTime.flatMap(iso8601Date)
        )
    }

    private static func iso8601Date(_ string: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: string) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: string)
    }
}
