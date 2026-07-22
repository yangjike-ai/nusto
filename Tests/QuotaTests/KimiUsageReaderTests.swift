import XCTest
@testable import Nusto

final class KimiUsageReaderTests: XCTestCase {
    private var tempDir: URL!
    private var credentialsURL: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-kimi-reader-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        credentialsURL = tempDir.appendingPathComponent("kimi-code.json")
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

    func testMissingCredentialsFile_returnsNil() async {
        let snapshot = await KimiUsageReader.load(credentialsURL: credentialsURL) { _ in
            Data(Self.validResponse.utf8)
        }
        XCTAssertNil(snapshot)
    }

    func testExpiredToken_returnsNilWithoutFetching() async throws {
        try writeCredentials(expiresAt: Date().addingTimeInterval(-3600))
        actor CallBox { var called = false; func mark() { called = true } }
        let box = CallBox()

        let snapshot = await KimiUsageReader.load(credentialsURL: credentialsURL) { _ in
            await box.mark()
            return Data(Self.validResponse.utf8)
        }

        XCTAssertNil(snapshot)
        let fetchCalled = await box.called
        XCTAssertFalse(fetchCalled, "expired token must not hit the API (no retry storm)")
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

    private func writeCredentials(expiresAt: Date) throws {
        let json = """
        {
          "access_token": "tok_test",
          "refresh_token": "ref_test",
          "expires_at": \(Int64(expiresAt.timeIntervalSince1970 * 1000)),
          "expires_in": 3600,
          "scope": "openid",
          "token_type": "Bearer"
        }
        """
        try Data(json.utf8).write(to: credentialsURL)
    }
}
