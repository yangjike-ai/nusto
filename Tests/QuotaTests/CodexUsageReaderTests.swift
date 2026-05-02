import XCTest
@testable import nusto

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

    func testLoad_parsesLatestSession() throws {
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
}
