import XCTest
@testable import Nusto

final class KimiUsageReaderTests: XCTestCase {
    private var tempDir: URL!
    private var credentialsURL: URL!
    private var lockURL: URL!
    private var usagesURL: URL!
    private var tokenURL: URL!
    private let now = Date(timeIntervalSince1970: 1_784_944_800)

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-kimi-reader-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        credentialsURL = tempDir.appendingPathComponent("kimi-code.json")
        lockURL = tempDir.appendingPathComponent("oauth/kimi-code.lock")
        usagesURL = URL(string: "https://example.test/coding/v1/usages")!
        tokenURL = URL(string: "https://example.test/api/oauth/token")!
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    /// Verified live response shape: counters are STRINGS. `usage` is the
    /// weekly quota; the 300-minute `limits` entry is the 5-hour window.
    private static let validResponse = """
    {
      "user": { "userId": 42, "membership": { "level": "LEVEL_ADVANCED" } },
      "usage": { "limit": "100", "used": "57", "remaining": "43",
                 "resetTime": "2026-07-27T03:35:34.917092Z" },
      "limits": [
        {
          "window": { "duration": 300, "timeUnit": "TIME_UNIT_MINUTE" },
          "detail": { "limit": "100", "used": "20", "remaining": "80",
                      "resetTime": "2026-07-22T18:35:34Z" }
        }
      ],
      "parallel": { "limit": "30", "used": "1", "remaining": "29" }
    }
    """

    func testValidResponse_producesFiveHourAndSevenDayWindows() async throws {
        try writeCredentials(expiresAt: Date().addingTimeInterval(3600))

        let snapshot = await KimiUsageReader.load(credentialsURL: credentialsURL) { token in
            // The bearer token from the credentials file must reach the fetch.
            guard token == "tok_test" else { return nil }
            return Data(Self.validResponse.utf8)
        }

        let kimi = try XCTUnwrap(snapshot)
        XCTAssertEqual(kimi.fiveHour?.usedPercentage ?? -1, 20, accuracy: 0.001)
        XCTAssertEqual(kimi.sevenDay?.usedPercentage ?? -1, 57, accuracy: 0.001)
        XCTAssertNotNil(kimi.fiveHour?.resetsAt)
        XCTAssertNotNil(kimi.sevenDay?.resetsAt)
    }

    func testNonFiveHourLimit_isNotMislabelledAsFiveHourUsage() throws {
        let response = """
        {
          "usage": { "limit": "100", "used": "57" },
          "limits": [
            {
              "window": { "duration": 60, "timeUnit": "TIME_UNIT_MINUTE" },
              "detail": { "limit": "100", "used": "20" }
            }
          ]
        }
        """

        let snapshot = try XCTUnwrap(
            KimiUsageReader.parse(Data(response.utf8), cachedAt: now)
        )
        XCTAssertNil(snapshot.fiveHour)
        XCTAssertEqual(
            try XCTUnwrap(snapshot.sevenDay?.usedPercentage),
            57,
            accuracy: 0.001
        )
    }

    func testMissingCredentialsFile_returnsNil() async {
        let snapshot = await KimiUsageReader.load(credentialsURL: credentialsURL) { _ in
            Data(Self.validResponse.utf8)
        }
        XCTAssertNil(snapshot)
    }

    func testMissingCredentialsFile_isUnavailableWithoutNetworkRequest() async {
        let requests = KimiRequestRecorder(
            tokenURL: tokenURL,
            usagesURL: usagesURL,
            refreshBody: nil,
            usageBody: Self.validResponse
        )

        let result = await KimiUsageReader.loadResult(configuration: configuration {
            await requests.send($0)
        })

        XCTAssertEqual(result, .unavailable)
        let totalCount = await requests.totalCount
        XCTAssertEqual(totalCount, 0)
    }

    func testExpiredAccessToken_refreshesRotatesAndAtomicallyPersistsCredentials() async throws {
        try writeCredentials(
            accessToken: "access_old",
            refreshToken: jwt(expiresAt: now.addingTimeInterval(30 * 24 * 60 * 60)),
            expiresAt: now.addingTimeInterval(-60)
        )
        let requests = KimiRequestRecorder(
            tokenURL: tokenURL,
            usagesURL: usagesURL,
            refreshBody: """
            {
              "access_token": "access_new",
              "refresh_token": "refresh_rotated",
              "expires_in": 900,
              "scope": "kimi-code",
              "token_type": "Bearer"
            }
            """,
            usageBody: Self.validResponse
        )

        let result = await KimiUsageReader.loadResult(configuration: configuration {
            await requests.send($0)
        })

        guard case .value(let snapshot) = result else {
            return XCTFail("expected refreshed usage, got \(result)")
        }
        XCTAssertEqual(snapshot.fiveHour?.usedPercentage, 20)
        let refreshCount = await requests.refreshCount
        let usageCount = await requests.usageCount
        XCTAssertEqual(refreshCount, 1)
        XCTAssertEqual(usageCount, 1)
        let persisted = try JSONDecoder().decode(
            KimiUsageReader.Credentials.self,
            from: Data(contentsOf: credentialsURL)
        )
        XCTAssertEqual(persisted.accessToken, "access_new")
        XCTAssertEqual(persisted.refreshToken, "refresh_rotated")
        XCTAssertEqual(persisted.expiresAt, now.addingTimeInterval(900).timeIntervalSince1970)
        let permissions = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: credentialsURL.path)[.posixPermissions]
                as? NSNumber
        )
        XCTAssertEqual(permissions.intValue & 0o777, 0o600)
        let leftovers = try FileManager.default.contentsOfDirectory(
            at: credentialsURL.deletingLastPathComponent(),
            includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.contains(".tmp.") }
        XCTAssertTrue(leftovers.isEmpty)
    }

    func testRefreshLock_rereadsCredentialsWrittenByOtherProcess() async throws {
        try writeCredentials(
            accessToken: "access_old",
            refreshToken: jwt(expiresAt: now.addingTimeInterval(30 * 24 * 60 * 60)),
            expiresAt: now.addingTimeInterval(-60)
        )
        try FileManager.default.createDirectory(
            at: lockURL,
            withIntermediateDirectories: true
        )
        let requests = KimiRequestRecorder(
            tokenURL: tokenURL,
            usagesURL: usagesURL,
            refreshBody: nil,
            usageBody: Self.validResponse
        )

        let cliCredentials = credentialsData(
            accessToken: "access_from_cli",
            refreshToken: "refresh_from_cli",
            expiresAt: now.addingTimeInterval(900),
            expiresIn: 900
        )
        let credentialsURL = try XCTUnwrap(credentialsURL)
        let lockURL = try XCTUnwrap(lockURL)
        let otherProcess = Task {
            try await Task.sleep(for: .milliseconds(80))
            try cliCredentials.write(to: credentialsURL)
            try FileManager.default.removeItem(at: lockURL)
        }
        let result = await KimiUsageReader.loadResult(configuration: configuration(
            lockRetryDelay: 0.01,
            lockTimeout: 1
        ) {
            await requests.send($0)
        })
        _ = try await otherProcess.value

        guard case .value = result else {
            return XCTFail("expected usage from credentials refreshed under the lock")
        }
        let refreshCount = await requests.refreshCount
        let usageTokens = await requests.usageTokens
        XCTAssertEqual(refreshCount, 0)
        XCTAssertEqual(usageTokens, ["access_from_cli"])
    }

    func testRefreshInvalidGrant_revokesCredentialsAndDoesNotReturnFallbackEligibleFailure() async throws {
        try writeCredentials(
            accessToken: "access_old",
            refreshToken: jwt(expiresAt: now.addingTimeInterval(30 * 24 * 60 * 60)),
            expiresAt: now.addingTimeInterval(-60)
        )
        let requests = KimiRequestRecorder(
            tokenURL: tokenURL,
            usagesURL: usagesURL,
            refreshStatus: 400,
            refreshBody: #"{"error":"invalid_grant"}"#,
            usageBody: Self.validResponse
        )

        let result = await KimiUsageReader.loadResult(configuration: configuration {
            await requests.send($0)
        })

        XCTAssertEqual(result, .unavailable)
        let persisted = try JSONDecoder().decode(
            KimiUsageReader.Credentials.self,
            from: Data(contentsOf: credentialsURL)
        )
        XCTAssertTrue(persisted.accessToken.isEmpty)
        XCTAssertTrue(persisted.refreshToken.isEmpty)
        let usageCount = await requests.usageCount
        XCTAssertEqual(usageCount, 0)
    }

    func testExpiredRefreshToken_returnsUnavailableWithoutNetworkRequest() async throws {
        try writeCredentials(
            accessToken: "access_old",
            refreshToken: jwt(expiresAt: now.addingTimeInterval(-60)),
            expiresAt: now.addingTimeInterval(-60)
        )
        let requests = KimiRequestRecorder(
            tokenURL: tokenURL,
            usagesURL: usagesURL,
            refreshBody: nil,
            usageBody: Self.validResponse
        )

        let result = await KimiUsageReader.loadResult(configuration: configuration {
            await requests.send($0)
        })

        XCTAssertEqual(result, .unavailable)
        let totalCount = await requests.totalCount
        XCTAssertEqual(totalCount, 0)
    }

    func testUsageTransportFailure_isTransientButUnauthorizedIsUnavailable() async throws {
        try writeCredentials(expiresAt: now.addingTimeInterval(3600))
        let transient = await KimiUsageReader.loadResult(configuration: configuration { _ in
            .transportFailure
        })
        let serverFailure = await KimiUsageReader.loadResult(configuration: configuration { _ in
            .response(statusCode: 503, data: Data())
        })
        let unauthorized = await KimiUsageReader.loadResult(configuration: configuration { _ in
            .response(statusCode: 401, data: Data())
        })

        XCTAssertEqual(transient, .transientFailure)
        XCTAssertEqual(serverFailure, .transientFailure)
        XCTAssertEqual(unauthorized, .unavailable)
    }

    func testMalformedCredentials_returnsNil() async throws {
        try Data("not-json".utf8).write(to: credentialsURL)

        let snapshot = await KimiUsageReader.load(credentialsURL: credentialsURL) { _ in
            Data(Self.validResponse.utf8)
        }
        XCTAssertNil(snapshot)
    }

    func testMalformedResponseBody_returnsNil() async throws {
        try writeCredentials(expiresAt: Date().addingTimeInterval(3600))

        let snapshot = await KimiUsageReader.load(credentialsURL: credentialsURL) { _ in
            Data("garbage".utf8)
        }
        XCTAssertNil(snapshot)
    }

    func testFetchFailure_returnsNil() async throws {
        try writeCredentials(expiresAt: Date().addingTimeInterval(3600))

        let snapshot = await KimiUsageReader.load(credentialsURL: credentialsURL) { _ in nil }
        XCTAssertNil(snapshot)
    }

    private func configuration(
        lockRetryDelay: TimeInterval = 0.01,
        lockTimeout: TimeInterval = 1,
        transport: @escaping @Sendable (URLRequest) async -> KimiHTTPResult
    ) -> KimiUsageReader.Configuration {
        let fixedNow = now
        return KimiUsageReader.Configuration(
            credentialsURL: credentialsURL,
            lockURL: lockURL,
            usagesURL: usagesURL,
            tokenURL: tokenURL,
            now: { fixedNow },
            transport: transport,
            lockRetryDelay: lockRetryDelay,
            lockTimeout: lockTimeout
        )
    }

    private func writeCredentials(
        accessToken: String = "tok_test",
        refreshToken: String = "ref_test",
        expiresAt: Date
    ) throws {
        try credentialsData(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: expiresAt
        ).write(to: credentialsURL)
    }

    private func credentialsData(
        accessToken: String,
        refreshToken: String,
        expiresAt: Date,
        expiresIn: TimeInterval = 3600
    ) -> Data {
        Data("""
        {
          "access_token": "\(accessToken)",
          "refresh_token": "\(refreshToken)",
          "expires_at": \(Int64(expiresAt.timeIntervalSince1970)),
          "expires_in": \(Int64(expiresIn)),
          "scope": "openid",
          "token_type": "Bearer"
        }
        """.utf8)
    }

    private func jwt(expiresAt: Date) -> String {
        let payload = try! JSONSerialization.data(
            withJSONObject: ["exp": Int64(expiresAt.timeIntervalSince1970)]
        )
        return "header.\(payload.base64URLEncodedString()).signature"
    }
}

private actor KimiRequestRecorder {
    let tokenURL: URL
    let usagesURL: URL
    let refreshStatus: Int
    let refreshBody: String?
    let usageBody: String
    private(set) var refreshCount = 0
    private(set) var usageCount = 0
    private(set) var usageTokens: [String] = []
    var totalCount: Int { refreshCount + usageCount }

    init(
        tokenURL: URL,
        usagesURL: URL,
        refreshStatus: Int = 200,
        refreshBody: String?,
        usageBody: String
    ) {
        self.tokenURL = tokenURL
        self.usagesURL = usagesURL
        self.refreshStatus = refreshStatus
        self.refreshBody = refreshBody
        self.usageBody = usageBody
    }

    func send(_ request: URLRequest) -> KimiHTTPResult {
        if request.url == tokenURL {
            refreshCount += 1
            return .response(
                statusCode: refreshStatus,
                data: Data((refreshBody ?? "").utf8)
            )
        }
        if request.url == usagesURL {
            usageCount += 1
            let bearer = request.value(forHTTPHeaderField: "Authorization") ?? ""
            usageTokens.append(String(bearer.dropFirst("Bearer ".count)))
            return .response(statusCode: 200, data: Data(usageBody.utf8))
        }
        return .transportFailure
    }
}

private extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
