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

    func testLoaderSkipsUnchangedStampUntilForcedCorrectnessScan() async throws {
        let rolloutURL = try writeRollout(name: "rollout-cache.jsonl", used: 10)
        let stableDate = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: stableDate], ofItemAtPath: rolloutURL.path)
        let loader = QuotaSnapshotLoader(configuration: loaderConfiguration(), kimiFetch: { nil })
        guard case .value(let initial) = await loader.load(changedURLs: [], forceFullScan: true) else {
            return XCTFail("expected initial value")
        }
        XCTAssertEqual(initial.codex?.windows.first?.usedPercentage, 10)

        try writeRollout(at: rolloutURL, used: 41)
        try FileManager.default.setAttributes([.modificationDate: stableDate], ofItemAtPath: rolloutURL.path)
        let cached = await loader.load(changedURLs: [rolloutURL], forceFullScan: false)
        XCTAssertEqual(cached, .unchanged)

        guard case .value(let repaired) = await loader.load(changedURLs: [], forceFullScan: true) else {
            return XCTFail("forced scan should repair a same-mtime missed change")
        }
        XCTAssertEqual(repaired.codex?.windows.first?.usedPercentage, 41)
    }

    func testLoaderDetectsAtomicReplacementEvenWhenMtimeMatches() async throws {
        let rolloutURL = try writeRollout(name: "rollout-replace.jsonl", used: 10)
        let loader = QuotaSnapshotLoader(configuration: loaderConfiguration(), kimiFetch: { nil })
        _ = await loader.load(changedURLs: [], forceFullScan: true)
        let originalDate = try modificationDate(of: rolloutURL)
        let replacement = rolloutURL.deletingLastPathComponent()
            .appendingPathComponent("replacement-\(UUID()).jsonl")
        try writeRollout(at: replacement, used: 32)
        try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: replacement.path)
        _ = try FileManager.default.replaceItemAt(rolloutURL, withItemAt: replacement)

        guard case .value(let replaced) = await loader.load(
            changedURLs: [rolloutURL], forceFullScan: false
        ) else {
            return XCTFail("expected atomic replacement to invalidate the cache")
        }
        XCTAssertEqual(replaced.codex?.windows.first?.usedPercentage, 32)
    }

    func testForcedScanFindsRolloutWhoseEventWasMissed() async throws {
        let loader = QuotaSnapshotLoader(configuration: loaderConfiguration(), kimiFetch: { nil })
        let initial = await loader.load(changedURLs: [], forceFullScan: true)
        XCTAssertEqual(initial, .unavailable)
        _ = try writeRollout(name: "rollout-missed.jsonl", used: 55)

        let beforeForcedScan = await loader.load(changedURLs: [], forceFullScan: false)
        XCTAssertEqual(beforeForcedScan, .unchanged)
        guard case .value(let repaired) = await loader.load(changedURLs: [], forceFullScan: true) else {
            return XCTFail("forced scan should discover a rollout missed by FSEvents")
        }
        XCTAssertEqual(repaired.codex?.windows.first?.usedPercentage, 55)
    }

    func testLoaderPreservesLatestValidRolloutPrecedence() async throws {
        let older = try writeRollout(name: "rollout-older.jsonl", used: 15)
        let newer = try writeRollout(name: "rollout-newer.jsonl", used: 72)
        let now = Date()
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-10)],
                                              ofItemAtPath: older.path)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: newer.path)
        let loader = QuotaSnapshotLoader(configuration: loaderConfiguration(), kimiFetch: { nil })

        guard case .value(let initial) = await loader.load(changedURLs: [], forceFullScan: true) else {
            return XCTFail("expected latest rollout value")
        }
        XCTAssertEqual(initial.codex?.windows.first?.usedPercentage, 72)

        try Data(#"{"type":"thread_started"}"#.utf8).write(to: newer)
        guard case .value(let fallbackToOlder) = await loader.load(
            changedURLs: [newer], forceFullScan: false
        ) else {
            return XCTFail("expected older valid rollout to remain the fallback")
        }
        XCTAssertEqual(fallbackToOlder.codex?.windows.first?.usedPercentage, 15)
    }

    func testLoaderSkipsUnreadableNewestRolloutForOlderValidRollout() async throws {
        let older = try writeRollout(name: "rollout-older-valid.jsonl", used: 27)
        let newer = tempRoot.appendingPathComponent("rollout-newer-invalid-utf8.jsonl")
        try Data([0xFF, 0xFE, 0xFD]).write(to: newer)
        let now = Date()
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-10)],
            ofItemAtPath: older.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: now],
            ofItemAtPath: newer.path
        )
        let loader = QuotaSnapshotLoader(configuration: loaderConfiguration(), kimiFetch: { nil })

        guard case .value(let snapshot) = await loader.load(
            changedURLs: [],
            forceFullScan: true
        ) else {
            return XCTFail("an unreadable newest candidate must not hide an older valid rollout")
        }
        XCTAssertEqual(snapshot.codex?.windows.first?.usedPercentage, 27)
    }

    func testFailedForcedReparseCannotResurrectCachedWinner() async throws {
        let older = try writeRollout(name: "rollout-older-fallback.jsonl", used: 15)
        let newer = try writeRollout(name: "rollout-newer-cached.jsonl", used: 72)
        let now = Date()
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-10)],
            ofItemAtPath: older.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: now],
            ofItemAtPath: newer.path
        )
        let validNewerData = try Data(contentsOf: newer)
        let loader = QuotaSnapshotLoader(configuration: loaderConfiguration(), kimiFetch: { nil })
        guard case .value(let initial) = await loader.load(
            changedURLs: [],
            forceFullScan: true
        ) else {
            return XCTFail("expected the newer rollout to win initially")
        }
        XCTAssertEqual(initial.codex?.windows.first?.usedPercentage, 72)

        try Data(repeating: 0xFF, count: validNewerData.count).write(to: newer)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: newer.path)
        guard case .value(let fallback) = await loader.load(
            changedURLs: [],
            forceFullScan: true
        ) else {
            return XCTFail("a failed forced reparse should fall back to the older valid rollout")
        }
        XCTAssertEqual(fallback.codex?.windows.first?.usedPercentage, 15)

        let afterUnrelatedEvent = await loader.load(
            changedURLs: [older],
            forceFullScan: false
        )
        XCTAssertEqual(
            afterUnrelatedEvent,
            .unchanged,
            "an unrelated event must not resurrect the failed candidate's cached value"
        )

        try validNewerData.write(to: newer)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: newer.path)
        guard case .value(let recovered) = await loader.load(
            changedURLs: [newer],
            forceFullScan: false
        ) else {
            return XCTFail("the newer rollout may win again only after a successful reparse")
        }
        XCTAssertEqual(recovered.codex?.windows.first?.usedPercentage, 72)
    }

    func testLoaderUsesClaudePrimaryBeforeOpenIslandFallback() async throws {
        let config = loaderConfiguration()
        try Data(#"{"five_hour":{"used_percentage":18}}"#.utf8)
            .write(to: config.claudeFallbackURL)
        try Data(#"{"five_hour":{"used_percentage":84}}"#.utf8)
            .write(to: config.claudePrimaryURL)
        let loader = QuotaSnapshotLoader(configuration: config, kimiFetch: { nil })

        guard case .value(let primary) = await loader.load(changedURLs: [], forceFullScan: true) else {
            return XCTFail("expected Claude value")
        }
        XCTAssertEqual(primary.claude?.fiveHour?.usedPercentage, 84)

        try FileManager.default.removeItem(at: config.claudePrimaryURL)
        guard case .value(let fallback) = await loader.load(
            changedURLs: [config.claudePrimaryURL], forceFullScan: false
        ) else {
            return XCTFail("expected OpenIsland fallback after primary deletion")
        }
        XCTAssertEqual(fallback.claude?.fiveHour?.usedPercentage, 18)
    }

    func testLoaderDoesNotReadFallbackWhilePrimaryExists() async throws {
        let config = loaderConfiguration()
        try Data(#"{"five_hour":{"used_percentage":84}}"#.utf8)
            .write(to: config.claudePrimaryURL)
        try Data(#"{"five_hour":{"used_percentage":18}}"#.utf8)
            .write(to: config.claudeFallbackURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0],
            ofItemAtPath: config.claudeFallbackURL.path
        )
        let loader = QuotaSnapshotLoader(configuration: config, kimiFetch: { nil })

        guard case .value(let primary) = await loader.load(
            changedURLs: [],
            forceFullScan: true
        ) else {
            return XCTFail("an unreadable fallback must not poison an available primary")
        }
        XCTAssertEqual(primary.claude?.fiveHour?.usedPercentage, 84)
    }

    private func loaderConfiguration() -> QuotaLoaderConfiguration {
        QuotaLoaderConfiguration(
            claudePrimaryURL: tempRoot.appendingPathComponent("claude-primary-\(UUID()).json"),
            claudeFallbackURL: tempRoot.appendingPathComponent("claude-fallback-\(UUID()).json"),
            codexRootURL: tempRoot
        )
    }

    @discardableResult
    private func writeRollout(name: String, used: Double) throws -> URL {
        let url = tempRoot.appendingPathComponent(name)
        try writeRollout(at: url, used: used)
        return url
    }

    private func writeRollout(at url: URL, used: Double) throws {
        let json = #"{"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":\#(used),"window_minutes":300}}}}"#
        try Data((json + "\n").utf8).write(to: url)
    }

    private func modificationDate(of url: URL) throws -> Date {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attrs[.modificationDate] as? Date)
    }
}
