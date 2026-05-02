import XCTest
@testable import nusto

final class ClaudeUsageReaderTests: XCTestCase {
    var tempDir: URL!
    var fileURL: URL!

    override func setUp() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-quota-\(UUID())")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        fileURL = tempDir.appendingPathComponent("rl.json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testLoad_returnsNilWhenFileMissing() throws {
        let snapshot = try ClaudeUsageReader.load(from: fileURL)
        XCTAssertNil(snapshot)
    }

    func testLoad_parsesValidJSON() throws {
        let json = """
        {
          "five_hour":  { "used_percentage": 8,  "resets_at": "2026-05-01T15:00:00Z" },
          "seven_day":  { "used_percentage": 0,  "resets_at": "2026-05-08T00:00:00Z" }
        }
        """
        try Data(json.utf8).write(to: fileURL)

        let snapshot = try ClaudeUsageReader.load(from: fileURL)
        XCTAssertNotNil(snapshot)
        XCTAssertEqual(snapshot?.fiveHour?.usedPercentage, 8, accuracy: 0.01)
        XCTAssertEqual(snapshot?.sevenDay?.usedPercentage, 0, accuracy: 0.01)
    }

    func testLoad_handlesMissingFiveHour() throws {
        let json = """
        { "seven_day": { "used_percentage": 5, "resets_at": "2026-05-08T00:00:00Z" } }
        """
        try Data(json.utf8).write(to: fileURL)

        let snapshot = try ClaudeUsageReader.load(from: fileURL)
        XCTAssertNotNil(snapshot)
        XCTAssertNil(snapshot?.fiveHour)
        XCTAssertEqual(snapshot?.sevenDay?.usedPercentage, 5, accuracy: 0.01)
    }

    func testLoad_returnsNilForMalformedJSON() throws {
        try Data("not json".utf8).write(to: fileURL)
        XCTAssertNil(try ClaudeUsageReader.load(from: fileURL))
    }

    func testLoad_supportsUtilizationKeyAlias() throws {
        let json = """
        { "five_hour": { "utilization": 42, "resets_at": "2026-05-01T15:00:00Z" } }
        """
        try Data(json.utf8).write(to: fileURL)

        let snapshot = try ClaudeUsageReader.load(from: fileURL)
        XCTAssertEqual(snapshot?.fiveHour?.usedPercentage, 42, accuracy: 0.01)
    }
}
