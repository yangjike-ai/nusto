// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation
import Darwin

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

enum KimiHTTPResult: Equatable, Sendable {
    case response(statusCode: Int, data: Data)
    case transportFailure
}

enum KimiUsageLoadResult: Equatable, Sendable {
    case value(KimiUsageSnapshot)
    /// DNS, connection, timeout, rate-limit and server-side failures may use
    /// a same-day snapshot without pretending credentials are still valid.
    case transientFailure
    /// Missing/revoked credentials and authentication rejection must not use
    /// a cached value.
    case unavailable
}

protocol KimiUsageFileSystem: Sendable {
    func read(_ url: URL) throws -> Data
    func createDirectory(_ url: URL, permissions: Int) throws
    func createDirectoryExclusively(_ url: URL, permissions: Int) throws
    func remove(_ url: URL) throws
    func metadata(_ url: URL) throws -> (modificationDate: Date, fileNumber: UInt64)?
    func touch(_ url: URL, at date: Date) throws
    func writeCredentialsAtomically(_ data: Data, to url: URL) throws
}

struct SystemKimiUsageFileSystem: KimiUsageFileSystem {
    func read(_ url: URL) throws -> Data {
        try Data(contentsOf: url)
    }

    func createDirectory(_ url: URL, permissions: Int) throws {
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: permissions]
        )
    }

    func createDirectoryExclusively(_ url: URL, permissions: Int) throws {
        guard Darwin.mkdir(url.path, mode_t(permissions)) == 0 else {
            throw Self.posixError()
        }
    }

    func remove(_ url: URL) throws {
        try FileManager.default.removeItem(at: url)
    }

    func metadata(_ url: URL) throws -> (modificationDate: Date, fileNumber: UInt64)? {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            return (
                attributes[.modificationDate] as? Date ?? .distantPast,
                (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
            )
        } catch let error as CocoaError
            where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    func touch(_ url: URL, at date: Date) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: date],
            ofItemAtPath: url.path
        )
    }

    /// Mirrors kimi-code's token storage contract: sibling temp file, 0600,
    /// fsync, then an atomic POSIX rename over the credential file.
    func writeCredentialsAtomically(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try createDirectory(directory, permissions: 0o700)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directory.path
        )

        let temporary = directory.appendingPathComponent(
            "\(url.lastPathComponent).tmp.\(getpid()).\(UUID().uuidString)"
        )
        let descriptor = Darwin.open(
            temporary.path,
            O_WRONLY | O_CREAT | O_EXCL,
            mode_t(S_IRUSR | S_IWUSR)
        )
        guard descriptor >= 0 else { throw Self.posixError() }

        var writeError: Error?
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < rawBuffer.count {
                let written = Darwin.write(
                    descriptor,
                    base.advanced(by: offset),
                    rawBuffer.count - offset
                )
                if written < 0 {
                    writeError = Self.posixError()
                    return
                }
                offset += written
            }
        }
        if writeError == nil, Darwin.fsync(descriptor) != 0 {
            writeError = Self.posixError()
        }
        if writeError == nil, Darwin.fchmod(descriptor, mode_t(S_IRUSR | S_IWUSR)) != 0 {
            writeError = Self.posixError()
        }
        if Darwin.close(descriptor) != 0, writeError == nil {
            writeError = Self.posixError()
        }
        if let writeError {
            _ = Darwin.unlink(temporary.path)
            throw writeError
        }
        guard Darwin.rename(temporary.path, url.path) == 0 else {
            let error = Self.posixError()
            _ = Darwin.unlink(temporary.path)
            throw error
        }
    }

    private static func posixError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
}

/// Reads Kimi quota and shares the CLI's OAuth credential lifecycle.
///
/// The CLI persists rotating tokens in
/// `~/.kimi-code/credentials/kimi-code.json`. Refresh is serialized with the
/// same `~/.kimi-code/oauth/kimi-code.lock` directory used by kimi-code, and
/// credentials are re-read after the lock is acquired so a concurrent CLI
/// refresh wins without a second refresh-token rotation.
public enum KimiUsageReader {
    private static let clientID = "17e5f671-d194-4dfb-9706-5516cb48c098"
    private static let minRefreshThreshold: TimeInterval = 5 * 60

    public static let defaultCredentialsURL = FileManager.default
        .homeDirectoryForCurrentUser
        .appendingPathComponent(".kimi-code/credentials/kimi-code.json")

    public static let defaultUsagesURL = URL(string: "https://api.kimi.com/coding/v1/usages")!

    /// Same endpoint the CLI's `/usage` command calls. `KIMI_CODE_BASE_URL`
    /// (honoured by the CLI) overrides the host for dev/staging.
    static var usagesURL: URL {
        if let base = ProcessInfo.processInfo.environment["KIMI_CODE_BASE_URL"],
           let url = URL(string: base) {
            return url.appendingPathComponent("usages")
        }
        return defaultUsagesURL
    }

    struct Configuration: Sendable {
        let credentialsURL: URL
        let lockURL: URL
        let usagesURL: URL
        let tokenURL: URL
        let now: @Sendable () -> Date
        let transport: @Sendable (URLRequest) async -> KimiHTTPResult
        let fileSystem: any KimiUsageFileSystem
        let sleep: @Sendable (TimeInterval) async -> Void
        let lockRetryDelay: TimeInterval
        let lockTimeout: TimeInterval
        let lockStaleInterval: TimeInterval
        let refreshHeaders: [String: String]

        init(
            credentialsURL: URL,
            lockURL: URL,
            usagesURL: URL,
            tokenURL: URL,
            now: @escaping @Sendable () -> Date = { Date() },
            transport: @escaping @Sendable (URLRequest) async -> KimiHTTPResult,
            fileSystem: any KimiUsageFileSystem = SystemKimiUsageFileSystem(),
            sleep: @escaping @Sendable (TimeInterval) async -> Void = {
                guard $0 > 0 else { return }
                try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000))
            },
            lockRetryDelay: TimeInterval = 0.5,
            lockTimeout: TimeInterval = 60,
            lockStaleInterval: TimeInterval = 5,
            refreshHeaders: [String: String] = [:]
        ) {
            self.credentialsURL = credentialsURL
            self.lockURL = lockURL
            self.usagesURL = usagesURL
            self.tokenURL = tokenURL
            self.now = now
            self.transport = transport
            self.fileSystem = fileSystem
            self.sleep = sleep
            self.lockRetryDelay = lockRetryDelay
            self.lockTimeout = lockTimeout
            self.lockStaleInterval = lockStaleInterval
            self.refreshHeaders = refreshHeaders
        }

        static func live(
            credentialsURL: URL = KimiUsageReader.defaultCredentialsURL,
            now: @escaping @Sendable () -> Date = { Date() }
        ) -> Configuration {
            let kimiHome = credentialsURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            let oauthBase = ProcessInfo.processInfo.environment["KIMI_CODE_OAUTH_HOST"]
                ?? ProcessInfo.processInfo.environment["KIMI_OAUTH_HOST"]
                ?? "https://auth.kimi.com"
            let tokenURL = URL(string: oauthBase)!
                .appendingPathComponent("api/oauth/token")
            return Configuration(
                credentialsURL: credentialsURL,
                lockURL: kimiHome.appendingPathComponent("oauth/kimi-code.lock"),
                usagesURL: KimiUsageReader.usagesURL,
                tokenURL: tokenURL,
                now: now,
                transport: { await KimiUsageReader.send($0) },
                refreshHeaders: KimiUsageReader.identityHeaders(kimiHome: kimiHome)
            )
        }
    }

    struct Credentials: Codable, Sendable {
        let accessToken: String
        let refreshToken: String
        let expiresAt: Double?
        let expiresIn: Double?
        let scope: String
        let tokenType: String

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case expiresAt = "expires_at"
            case expiresIn = "expires_in"
            case scope
            case tokenType = "token_type"
        }

        init(
            accessToken: String,
            refreshToken: String,
            expiresAt: Double?,
            expiresIn: Double?,
            scope: String,
            tokenType: String
        ) {
            self.accessToken = accessToken
            self.refreshToken = refreshToken
            self.expiresAt = expiresAt
            self.expiresIn = expiresIn
            self.scope = scope
            self.tokenType = tokenType
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            accessToken = (try? container.decode(String.self, forKey: .accessToken)) ?? ""
            refreshToken = (try? container.decode(String.self, forKey: .refreshToken)) ?? ""
            expiresAt = try? container.decode(Double.self, forKey: .expiresAt)
            expiresIn = try? container.decode(Double.self, forKey: .expiresIn)
            scope = (try? container.decode(String.self, forKey: .scope)) ?? ""
            tokenType = (try? container.decode(String.self, forKey: .tokenType)) ?? "Bearer"
        }

        var isRevoked: Bool {
            accessToken.isEmpty && refreshToken.isEmpty
        }

        func needsRefresh(at now: Date) -> Bool {
            guard let expiresAt, expiresAt > 0 else { return false }
            let threshold = max(
                KimiUsageReader.minRefreshThreshold,
                (expiresIn ?? 0) * 0.5
            )
            return expiresAt - now.timeIntervalSince1970 < threshold
        }

        func refreshTokenIsExpired(at now: Date) -> Bool {
            guard let expiration = KimiUsageReader.jwtExpiration(refreshToken) else {
                return false
            }
            return now.timeIntervalSince1970 >= expiration
        }

        func revoked() -> Credentials {
            Credentials(
                accessToken: "",
                refreshToken: "",
                expiresAt: 0,
                expiresIn: 0,
                scope: scope,
                tokenType: tokenType
            )
        }
    }

    public static func load(
        credentialsURL: URL = defaultCredentialsURL,
        now: Date = Date()
    ) async -> KimiUsageSnapshot? {
        let result = await loadResult(configuration: .live(
            credentialsURL: credentialsURL,
            now: { now }
        ))
        guard case .value(let snapshot) = result else { return nil }
        return snapshot
    }

    static func loadResult(
        configuration: Configuration = .live()
    ) async -> KimiUsageLoadResult {
        guard let initial = readCredentials(configuration),
              !initial.isRevoked,
              !initial.accessToken.isEmpty else {
            return .unavailable
        }

        let credentials: Credentials
        if initial.needsRefresh(at: configuration.now()) {
            guard !initial.refreshToken.isEmpty,
                  !initial.refreshTokenIsExpired(at: configuration.now()) else {
                return .unavailable
            }
            guard let resolved = await withRefreshLock(
                configuration: configuration,
                operation: {
                    await resolveCredentialsUnderLock(configuration)
                }
            ) else {
                return .transientFailure
            }
            switch resolved {
            case .credentials(let value):
                credentials = value
            case .transientFailure:
                return .transientFailure
            case .unavailable:
                return .unavailable
            }
        } else {
            credentials = initial
        }

        return await fetchUsage(
            accessToken: credentials.accessToken,
            configuration: configuration
        )
    }

    /// Lightweight compatibility hook for parsing/unit tests that provide a
    /// valid access token and stub only the usages endpoint.
    static func load(
        credentialsURL: URL,
        now: Date = Date(),
        fetch: (String) async -> Data?
    ) async -> KimiUsageSnapshot? {
        guard let data = try? Data(contentsOf: credentialsURL),
              let credentials = try? JSONDecoder().decode(Credentials.self, from: data),
              !credentials.isRevoked,
              !credentials.needsRefresh(at: now),
              let body = await fetch(credentials.accessToken) else {
            return nil
        }
        return parse(body, cachedAt: now)
    }

    private enum CredentialResolution: Sendable {
        case credentials(Credentials)
        case transientFailure
        case unavailable
    }

    private struct RefreshResponse: Decodable {
        let accessToken: String
        let refreshToken: String
        let expiresIn: Double
        let scope: String?
        let tokenType: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case expiresIn = "expires_in"
            case scope
            case tokenType = "token_type"
        }
    }

    private struct OAuthErrorResponse: Decodable {
        let error: String?
    }

    private static func resolveCredentialsUnderLock(
        _ configuration: Configuration
    ) async -> CredentialResolution {
        guard let current = readCredentials(configuration),
              !current.isRevoked,
              !current.accessToken.isEmpty else {
            return .unavailable
        }
        let now = configuration.now()
        if !current.needsRefresh(at: now) {
            return .credentials(current)
        }
        guard !current.refreshToken.isEmpty,
              !current.refreshTokenIsExpired(at: now) else {
            return .unavailable
        }

        var request = URLRequest(url: configuration.tokenURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue(
            "application/x-www-form-urlencoded",
            forHTTPHeaderField: "Content-Type"
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (name, value) in configuration.refreshHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: current.refreshToken),
        ]
        request.httpBody = form.percentEncodedQuery?.data(using: .utf8)

        let maxAttempts = 3
        for attempt in 0..<maxAttempts {
            switch await configuration.transport(request) {
            case .transportFailure:
                if attempt + 1 < maxAttempts {
                    await configuration.sleep(pow(2, Double(attempt)))
                    continue
                }
                return .transientFailure
            case .response(let statusCode, let data):
                if statusCode == 401 || statusCode == 403
                    || oauthError(in: data) == "invalid_grant" {
                    try? persist(current.revoked(), configuration: configuration)
                    return .unavailable
                }
                if statusCode == 408 || statusCode == 425 || statusCode == 429
                    || statusCode >= 500 {
                    if attempt + 1 < maxAttempts {
                        await configuration.sleep(pow(2, Double(attempt)))
                        continue
                    }
                    return .transientFailure
                }
                guard statusCode == 200 else { return .unavailable }
                guard let response = try? JSONDecoder().decode(
                        RefreshResponse.self,
                        from: data
                      ),
                      !response.accessToken.isEmpty,
                      !response.refreshToken.isEmpty,
                      response.expiresIn > 0 else {
                    return .transientFailure
                }
                let refreshed = Credentials(
                    accessToken: response.accessToken,
                    refreshToken: response.refreshToken,
                    expiresAt: floor(now.timeIntervalSince1970) + response.expiresIn,
                    expiresIn: response.expiresIn,
                    scope: response.scope ?? "",
                    tokenType: response.tokenType ?? "Bearer"
                )
                do {
                    try persist(refreshed, configuration: configuration)
                    return .credentials(refreshed)
                } catch {
                    return .transientFailure
                }
            }
        }
        return .transientFailure
    }

    private static func fetchUsage(
        accessToken: String,
        configuration: Configuration
    ) async -> KimiUsageLoadResult {
        var request = URLRequest(url: configuration.usagesURL)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10
        switch await configuration.transport(request) {
        case .transportFailure:
            return .transientFailure
        case .response(let statusCode, let data):
            if statusCode == 401 || statusCode == 403 {
                return .unavailable
            }
            if statusCode == 408 || statusCode == 425 || statusCode == 429
                || statusCode >= 500 {
                return .transientFailure
            }
            guard statusCode == 200,
                  let snapshot = parse(data, cachedAt: configuration.now()) else {
                return .unavailable
            }
            return .value(snapshot)
        }
    }

    private static func send(_ request: URLRequest) async -> KimiHTTPResult {
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .transportFailure
            }
            return .response(statusCode: http.statusCode, data: data)
        } catch {
            return .transportFailure
        }
    }

    private static func readCredentials(
        _ configuration: Configuration
    ) -> Credentials? {
        guard let data = try? configuration.fileSystem.read(configuration.credentialsURL)
        else { return nil }
        return try? JSONDecoder().decode(Credentials.self, from: data)
    }

    private static func persist(
        _ credentials: Credentials,
        configuration: Configuration
    ) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(credentials)
        data.append(0x0A)
        try configuration.fileSystem.writeCredentialsAtomically(
            data,
            to: configuration.credentialsURL
        )
    }

    private static func oauthError(in data: Data) -> String? {
        try? JSONDecoder().decode(OAuthErrorResponse.self, from: data).error
    }

    private static func jwtExpiration(_ token: String) -> Double? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var encoded = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = encoded.count % 4
        if remainder > 0 {
            encoded += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: encoded),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        if let number = object["exp"] as? NSNumber { return number.doubleValue }
        return (object["exp"] as? String).flatMap(Double.init)
    }

    private static func withRefreshLock<T: Sendable>(
        configuration: Configuration,
        operation: @escaping @Sendable () async -> T
    ) async -> T? {
        guard let fileNumber = await acquireRefreshLock(configuration) else {
            return nil
        }
        let heartbeat = Task.detached {
            while !Task.isCancelled {
                await configuration.sleep(max(1, configuration.lockStaleInterval / 2))
                guard !Task.isCancelled else { return }
                guard let metadata = try? configuration.fileSystem.metadata(
                    configuration.lockURL
                ), metadata.fileNumber == fileNumber else { return }
                try? configuration.fileSystem.touch(configuration.lockURL, at: Date())
            }
        }
        let value = await operation()
        heartbeat.cancel()
        _ = await heartbeat.result
        if let metadata = try? configuration.fileSystem.metadata(configuration.lockURL),
           metadata.fileNumber == fileNumber {
            try? configuration.fileSystem.remove(configuration.lockURL)
        }
        return value
    }

    private static func acquireRefreshLock(
        _ configuration: Configuration
    ) async -> UInt64? {
        let parent = configuration.lockURL.deletingLastPathComponent()
        try? configuration.fileSystem.createDirectory(parent, permissions: 0o700)
        let delay = max(0.01, configuration.lockRetryDelay)
        let attempts = max(1, Int(ceil(configuration.lockTimeout / delay)))

        for attempt in 0..<attempts {
            do {
                try configuration.fileSystem.createDirectoryExclusively(
                    configuration.lockURL,
                    permissions: 0o700
                )
                return try configuration.fileSystem.metadata(
                    configuration.lockURL
                )?.fileNumber
            } catch {
                if let metadata = try? configuration.fileSystem.metadata(
                    configuration.lockURL
                ),
                   Date().timeIntervalSince(metadata.modificationDate)
                    > configuration.lockStaleInterval {
                    try? configuration.fileSystem.remove(configuration.lockURL)
                    continue
                }
                if attempt + 1 < attempts {
                    await configuration.sleep(delay)
                }
            }
        }
        return nil
    }

    private static func identityHeaders(kimiHome: URL) -> [String: String] {
        var headers = ["X-Msh-Platform": "kimi_code_cli"]
        if let data = try? Data(contentsOf: kimiHome.appendingPathComponent("device_id")),
           let deviceID = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !deviceID.isEmpty {
            headers["X-Msh-Device-Id"] = deviceID
        }
        let installURL = kimiHome.appendingPathComponent("updates/install.json")
        if let data = try? Data(contentsOf: installURL),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let success = object["lastSuccess"] as? [String: Any],
           let version = success["version"] as? String,
           !version.isEmpty {
            headers["X-Msh-Version"] = version
        }
        return headers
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
        })?.detail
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
