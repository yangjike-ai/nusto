import XCTest
@testable import Nusto

final class CodexUsageReaderTests: XCTestCase {
    var tempRoot: URL!

    override func setUp() {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-codex-\(UUID())")
        try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func testLoad_returnsNilWhenNoSessions() throws {
        let snapshot = try CodexUsageReader.load(rootURL: tempRoot)
        XCTAssertNil(snapshot)
    }

    func testLoad_parsesLegacyTopLevelSchema() throws {
        let dayDir = tempRoot.appendingPathComponent("2026-05-01")
        try FileManager.default.createDirectory(at: dayDir, withIntermediateDirectories: true)
        let rolloutURL = dayDir.appendingPathComponent("rollout-abc123.jsonl")

        let lines = [
            #"{"type":"thread_started","thread_id":"x"}"#,
            #"""
            {"type":"token_count","limits":[
              {"key":"weekly","label":"7d","used_percent":12.5,"left_percent":87.5,"window_minutes":10080,"resets_at":"2026-05-08T00:00:00Z"},
              {"key":"5h","label":"5h","used_percent":3,"left_percent":97,"window_minutes":300,"resets_at":"2026-05-01T15:00:00Z"}
            ]}
            """#
        ].joined(separator: "\n")
        try Data(lines.utf8).write(to: rolloutURL)

        let snapshot = try CodexUsageReader.load(rootURL: tempRoot)
        XCTAssertNotNil(snapshot)
        XCTAssertEqual(snapshot?.windows.count, 2)
        XCTAssertEqual(snapshot?.windows.first(where: { $0.key == "weekly" })?.usedPercentage, 12.5, accuracy: 0.01)
    }

    /// Current Codex CLI rollouts wrap token_count in an event_msg envelope
    /// and use `rate_limits.{primary, secondary}` instead of a `limits` array.
    func testLoad_parsesEventMsgEnvelopeWithRateLimits() throws {
        let dayDir = tempRoot.appendingPathComponent("2026-05-03")
        try FileManager.default.createDirectory(at: dayDir, withIntermediateDirectories: true)
        let rolloutURL = dayDir.appendingPathComponent("rollout-2026-05-03T11-14-19.jsonl")

        let lines = [
            #"{"type":"thread_started","thread_id":"x"}"#,
            #"""
            {"timestamp":"2026-05-03T16:57:22.136Z","type":"event_msg","payload":{
              "type":"token_count",
              "rate_limits":{
                "limit_id":"codex","limit_name":null,
                "primary":{"used_percent":2.0,"window_minutes":300,"resets_at":1777836041},
                "secondary":{"used_percent":16.0,"window_minutes":10080,"resets_at":1778243860},
                "credits":null,"plan_type":"pro","rate_limit_reached_type":null
              }
            }}
            """#
        ].joined(separator: "\n")
        try Data(lines.utf8).write(to: rolloutURL)

        let snapshot = try CodexUsageReader.load(rootURL: tempRoot)
        XCTAssertNotNil(snapshot)
        XCTAssertEqual(snapshot?.windows.count, 2,
            "Should parse exactly 2 windows from rate_limits.primary + secondary, ignoring scalar metadata")

        let primary = snapshot?.windows.first(where: { $0.key == "primary" })
        XCTAssertEqual(primary?.usedPercentage, 2.0, accuracy: 0.01)
        XCTAssertEqual(primary?.windowMinutes, 300)
        XCTAssertEqual(primary?.label, "5h")
        XCTAssertEqual(primary?.resetsAt, Date(timeIntervalSince1970: 1777836041))

        let secondary = snapshot?.windows.first(where: { $0.key == "secondary" })
        XCTAssertEqual(secondary?.usedPercentage, 16.0, accuracy: 0.01)
        XCTAssertEqual(secondary?.windowMinutes, 10080)
        XCTAssertEqual(secondary?.label, "weekly")
    }

    /// Latest token_count event in the file should win — earlier ones must be
    /// ignored even if newer ones appear later in the same JSONL file.
    func testLoad_picksLatestTokenCountInFile() throws {
        let dayDir = tempRoot.appendingPathComponent("2026-05-03")
        try FileManager.default.createDirectory(at: dayDir, withIntermediateDirectories: true)
        let rolloutURL = dayDir.appendingPathComponent("rollout-newest.jsonl")

        let lines = [
            #"""
            {"type":"event_msg","payload":{"type":"token_count","rate_limits":{
              "primary":{"used_percent":1.0,"window_minutes":300},
              "secondary":{"used_percent":5.0,"window_minutes":10080}
            }}}
            """#,
            #"""
            {"type":"event_msg","payload":{"type":"token_count","rate_limits":{
              "primary":{"used_percent":42.0,"window_minutes":300},
              "secondary":{"used_percent":77.0,"window_minutes":10080}
            }}}
            """#
        ].joined(separator: "\n")
        try Data(lines.utf8).write(to: rolloutURL)

        let snapshot = try CodexUsageReader.load(rootURL: tempRoot)
        XCTAssertEqual(snapshot?.windows.first(where: { $0.windowMinutes == 300 })?.usedPercentage, 42.0)
        XCTAssertEqual(snapshot?.windows.first(where: { $0.windowMinutes == 10080 })?.usedPercentage, 77.0)
    }
}
