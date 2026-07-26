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
        XCTAssertEqual(snapshot?.limitID, "codex")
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

    func testLoadSkipsNewerModelBucketForOlderCanonicalBucket() throws {
        let older = try writeRollout(
            name: "rollout-canonical.jsonl",
            used: 61,
            limitID: "codex"
        )
        let newer = try writeRollout(
            name: "rollout-model.jsonl",
            used: 0,
            limitID: "codex_bengalfox"
        )
        let now = Date()
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-10)],
            ofItemAtPath: older.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: now],
            ofItemAtPath: newer.path
        )

        let snapshot = try CodexUsageReader.load(rootURL: tempRoot)

        XCTAssertEqual(snapshot?.limitID, "codex")
        XCTAssertEqual(snapshot?.windows.first?.usedPercentage, 61)
    }

    func testLoadDoesNotExposeModelBucketAsGenericCodexQuota() throws {
        let url = try writeRollout(
            name: "rollout-model-only.jsonl",
            used: 0,
            limitID: "codex_bengalfox"
        )
        let parsed = try CodexUsageReader.loadRollout(
            at: url,
            modificationDate: try modificationDate(of: url)
        )

        XCTAssertEqual(parsed?.limitID, "codex_bengalfox")
        XCTAssertNil(try CodexUsageReader.load(rootURL: tempRoot))
    }

    func testLoadKeepsLegacyRolloutWithoutLimitIDAsFallback() throws {
        _ = try writeRollout(name: "rollout-legacy.jsonl", used: 33)

        let snapshot = try CodexUsageReader.load(rootURL: tempRoot)

        XCTAssertNil(snapshot?.limitID)
        XCTAssertEqual(snapshot?.windows.first?.usedPercentage, 33)
    }

    func testLoadPrefersOlderCanonicalEventWithinMixedBucketFile() throws {
        _ = try writeRollout(
            name: "rollout-mixed-buckets.jsonl",
            jsonLines: [
                #"{"timestamp":"2026-07-26T10:00:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":61,"window_minutes":10080}}}}"#,
                #"{"timestamp":"2026-07-26T13:00:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex_bengalfox","primary":{"used_percent":0,"window_minutes":10080}}}}"#,
            ]
        )

        let snapshot = try CodexUsageReader.load(rootURL: tempRoot)

        XCTAssertEqual(snapshot?.limitID, "codex")
        XCTAssertEqual(snapshot?.windows.first?.usedPercentage, 61)
        XCTAssertEqual(
            snapshot?.capturedAt,
            ISO8601DateFormatter.fractional.date(from: "2026-07-26T10:00:00.000Z")
        )
    }

    func testLoadPrefersCanonicalEventOverNewerLegacyEventInSameFile() throws {
        _ = try writeRollout(
            name: "rollout-canonical-and-legacy.jsonl",
            jsonLines: [
                #"{"timestamp":"2026-07-26T10:00:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":61,"window_minutes":10080}}}}"#,
                #"{"timestamp":"2026-07-26T13:00:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":72,"window_minutes":10080}}}}"#,
            ]
        )

        let snapshot = try CodexUsageReader.load(rootURL: tempRoot)

        XCTAssertEqual(snapshot?.limitID, "codex")
        XCTAssertEqual(snapshot?.windows.first?.usedPercentage, 61)
    }

    func testAppServerDecoderProjectsOnlyCanonicalCodexBucket() throws {
        let observedAt = Date(timeIntervalSince1970: 123)
        let response = Data(
            """
            {
              "id":2,
              "result":{
                "rateLimits":{
                  "limitId":"codex_bengalfox",
                  "limitName":"GPT-5.3-Codex-Spark",
                  "primary":{"usedPercent":0,"windowDurationMins":10080}
                },
                "rateLimitsByLimitId":{
                  "codex_bengalfox":{
                    "limitId":"codex_bengalfox",
                    "limitName":"GPT-5.3-Codex-Spark",
                    "primary":{"usedPercent":0,"windowDurationMins":10080}
                  },
                  "codex":{
                    "limitId":"codex",
                    "primary":{"usedPercent":61,"windowDurationMins":10080,"resetsAt":456}
                  }
                },
                "rateLimitResetCredits":{"availableCount":3,"credits":[{"id":"PRIVATE"}]}
              }
            }
            """.utf8
        )

        guard case .value(let snapshot) = CodexRateLimitsWireDecoder.decode(
            response,
            observedAt: observedAt
        ) else {
            return XCTFail("expected canonical Codex quota")
        }
        XCTAssertEqual(snapshot.sourceFilePath, "codex-app-server")
        XCTAssertEqual(snapshot.capturedAt, observedAt)
        XCTAssertEqual(snapshot.limitID, "codex")
        XCTAssertNil(snapshot.limitName)
        XCTAssertEqual(snapshot.windows.first?.usedPercentage, 61)
        XCTAssertEqual(snapshot.windows.first?.windowMinutes, 10_080)
        XCTAssertEqual(snapshot.windows.first?.resetsAt, Date(timeIntervalSince1970: 456))
    }

    func testAppServerDecoderRejectsModelOnlyResponse() {
        let response = Data(
            """
            {
              "id":2,
              "result":{
                "rateLimits":{
                  "limitId":"codex_bengalfox",
                  "primary":{"usedPercent":0,"windowDurationMins":10080}
                },
                "rateLimitsByLimitId":{
                  "codex_bengalfox":{
                    "limitId":"codex_bengalfox",
                    "primary":{"usedPercent":0,"windowDurationMins":10080}
                  }
                }
              }
            }
            """.utf8
        )

        XCTAssertEqual(
            CodexRateLimitsWireDecoder.decode(response, observedAt: Date()),
            .unavailable
        )
    }

    func testAppServerDecoderRejectsInvalidOrIncompleteCanonicalWindows() {
        for window in [
            #"{"usedPercent":-1,"windowDurationMins":10080}"#,
            #"{"usedPercent":101,"windowDurationMins":10080}"#,
            #"{"usedPercent":20}"#,
            #"{"usedPercent":20,"windowDurationMins":0}"#,
        ] {
            let response = Data(
                #"{"id":2,"result":{"rateLimits":{"limitId":"codex","primary":\#(window)}}}"#
                    .utf8
            )
            XCTAssertEqual(
                CodexRateLimitsWireDecoder.decode(response, observedAt: Date()),
                .unavailable
            )
        }
    }

    func testStdioProbeUsesOfficialHandshakeAndCanonicalProjection() async throws {
        let fixture = try makeFakeCodex(
            initializeResponse: #"{"id":1,"result":{"userAgent":"PRIVATE","codexHome":"PRIVATE"}}"#,
            rateLimitsResponse: #"{"id":2,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":17,"windowDurationMins":10080}},"rateLimitsByLimitId":{"codex_bengalfox":{"limitId":"codex_bengalfox","primary":{"usedPercent":0,"windowDurationMins":10080}},"codex":{"limitId":"codex","primary":{"usedPercent":17,"windowDurationMins":10080}}}}}"#
        )
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let probe = CodexStdioRateLimitsProbe(
            executableURL: fixture.executableURL,
            now: { Date(timeIntervalSince1970: 20) }
        )

        guard case .value(let snapshot) = try await probe.fetch(timeout: 2) else {
            return XCTFail("expected fake app-server quota")
        }

        XCTAssertEqual(snapshot.limitID, "codex")
        XCTAssertEqual(snapshot.windows.first?.usedPercentage, 17)
        let requests = try String(contentsOf: fixture.requestsURL, encoding: .utf8)
            .split(separator: "\n")
        XCTAssertEqual(requests.count, 3)
        XCTAssertTrue(requests[0].contains(#""method":"initialize""#))
        XCTAssertTrue(requests[1].contains(#""method":"initialized""#))
        XCTAssertTrue(requests[2].contains(#""method":"account/rateLimits/read""#))
        XCTAssertTrue(requests[2].contains(#""params":null"#))
    }

    func testStdioProbeMapsEarlyExitToUnavailable() async throws {
        let fixture = try makeFakeCodex(scriptBody: "exit 0\n")
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let result = try await CodexStdioRateLimitsProbe(
            executableURL: fixture.executableURL
        ).fetch(timeout: 1)

        XCTAssertEqual(result, .unavailable)
    }

    func testStdioProbeEnforcesHardTimeout() async throws {
        let fixture = try makeFakeCodex(scriptBody: "read request\nsleep 60\n")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let startedAt = Date()

        let result = try await CodexStdioRateLimitsProbe(
            executableURL: fixture.executableURL
        ).fetch(timeout: 0.15)

        XCTAssertEqual(result, .unavailable)
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 2)
    }

    func testControllerUsesSixtySecondTTLAndMarksLastCanonicalValueStale() async {
        let start = Date(timeIntervalSince1970: 1_000)
        let clock = MutableCodexQuotaClock(start)
        let snapshot = canonicalSnapshot(used: 61, capturedAt: start)
        let probe = CodexRateLimitsProbeSequence([.value(snapshot), .unavailable])
        let controller = CodexRateLimitsController(
            probe: probe,
            policy: .init(hardTimeout: 8, freshTTL: 60),
            now: { clock.now() }
        )

        let first = await controller.refresh()
        let cached = await controller.refresh()
        let firstCallCount = await probe.callCount()
        XCTAssertEqual(first, .available(snapshot))
        XCTAssertEqual(cached, .available(snapshot))
        XCTAssertEqual(firstCallCount, 1)

        clock.advance(by: 61)
        let stale = await controller.refresh()
        let finalCallCount = await probe.callCount()
        XCTAssertEqual(stale, .stale(snapshot))
        XCTAssertEqual(finalCallCount, 2)
    }

    func testControllerCoalescesConcurrentRefreshes() async {
        let snapshot = canonicalSnapshot(used: 23, capturedAt: Date())
        let gate = CodexRateLimitsProbeGate()
        let probe = GatedCodexRateLimitsProbe(gate: gate, result: .value(snapshot))
        let controller = CodexRateLimitsController(probe: probe)

        async let first = controller.refresh()
        await gate.waitUntilStarted()
        async let second = controller.refresh()
        await Task.yield()
        await gate.release()

        let values = await [first, second]
        let callCount = await probe.callCount()
        XCTAssertEqual(values, [.available(snapshot), .available(snapshot)])
        XCTAssertEqual(callCount, 1)
    }

    func testControllerCancellationCancelsOwnedProbe() async {
        let probe = CancellationAwareCodexRateLimitsProbe()
        let controller = CodexRateLimitsController(probe: probe)
        let request = Task { await controller.refresh() }
        await probe.waitUntilStarted()

        request.cancel()
        let state = await request.value
        await probe.waitUntilCancelled()

        let callCount = await probe.callCount()
        XCTAssertEqual(state, .unavailable)
        XCTAssertEqual(callCount, 1)
    }

    func testLoaderPrefersAppServerAndPreservesFailedRefreshAsStale() async throws {
        _ = try writeRollout(
            name: "rollout-live-loses-to-app-server.jsonl",
            used: 10,
            limitID: "codex"
        )
        let start = Date(timeIntervalSince1970: 1_000)
        let clock = MutableCodexQuotaClock(start)
        let live = canonicalSnapshot(used: 61, capturedAt: start)
        let probe = CodexRateLimitsProbeSequence([.value(live), .unavailable])
        let controller = CodexRateLimitsController(
            probe: probe,
            policy: .init(hardTimeout: 8, freshTTL: 60),
            now: { clock.now() }
        )
        let loader = QuotaSnapshotLoader(
            configuration: loaderConfiguration(),
            codexRateLimits: controller,
            kimiFetch: { nil },
            now: { clock.now() }
        )

        guard case .value(let initial) = await loader.load(
            changedURLs: [],
            forceFullScan: true
        ) else {
            return XCTFail("expected app-server quota")
        }
        XCTAssertEqual(initial.codex?.windows.first?.usedPercentage, 61)
        let initialFreshness = await loader.freshness(at: clock.now())
        XCTAssertFalse(initialFreshness.codexIsStale)

        clock.advance(by: 61)
        let failedRefresh = await loader.load(changedURLs: [], forceFullScan: true)
        let staleFreshness = await loader.freshness(at: clock.now())
        let callCount = await probe.callCount()
        XCTAssertEqual(failedRefresh, .unchanged)
        XCTAssertTrue(staleFreshness.codexIsStale)
        XCTAssertEqual(callCount, 2)
    }

    func testLoaderPublishesFreshLiveQuotaWhenRolloutScanFails() async {
        let now = Date(timeIntervalSince1970: 1_000)
        let live = canonicalSnapshot(used: 41, capturedAt: now)
        let controller = CodexRateLimitsController(
            probe: CodexRateLimitsProbeSequence([.value(live)]),
            now: { now }
        )
        let fileSystem = CodexQuotaTestFileSystem()
        fileSystem.error = ExpectedCodexQuotaFileError()
        let loader = QuotaSnapshotLoader(
            configuration: loaderConfiguration(),
            fileSystem: fileSystem,
            codexRateLimits: controller,
            kimiFetch: { nil },
            now: { now }
        )

        guard case .value(let snapshot) = await loader.load(
            changedURLs: [],
            forceFullScan: true
        ) else {
            return XCTFail("live canonical quota must not be hidden by rollout failure")
        }
        let freshness = await loader.freshness(at: now)
        XCTAssertEqual(snapshot.codex?.windows.first?.usedPercentage, 41)
        XCTAssertFalse(freshness.codexIsStale)
    }

    func testLoaderFailsWhenClaudePrimaryReadFailsEvenWithLiveCodex() async throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let clock = MutableCodexQuotaClock(start)
        let config = loaderConfiguration()
        try Data(#"{"five_hour":{"used_percentage":18}}"#.utf8)
            .write(to: config.claudePrimaryURL)
        let controller = CodexRateLimitsController(
            probe: CodexRateLimitsProbeSequence([
                .value(canonicalSnapshot(used: 41, capturedAt: start)),
                .unavailable,
                .value(canonicalSnapshot(
                    used: 55,
                    capturedAt: start.addingTimeInterval(122)
                )),
            ]),
            policy: .init(hardTimeout: 8, freshTTL: 60),
            now: { clock.now() }
        )
        let fileSystem = CodexQuotaTestFileSystem()
        let loader = QuotaSnapshotLoader(
            configuration: config,
            fileSystem: fileSystem,
            codexRateLimits: controller,
            kimiFetch: { nil },
            now: { clock.now() }
        )
        guard case .value(let initial) = await loader.load(
            changedURLs: [],
            forceFullScan: true
        ) else {
            return XCTFail("expected initial Claude and live Codex quota")
        }
        XCTAssertEqual(initial.claude?.fiveHour?.usedPercentage, 18)

        clock.advance(by: 61)
        let staleRefresh = await loader.load(changedURLs: [], forceFullScan: true)
        let staleFreshness = await loader.freshness(at: clock.now())
        XCTAssertEqual(staleRefresh, .unchanged)
        XCTAssertTrue(staleFreshness.codexIsStale)

        try Data(#"{"five_hour":{"used_percentage":84}}"#.utf8)
            .write(to: config.claudePrimaryURL)
        fileSystem.claudeError = ExpectedClaudeQuotaFileError()
        clock.advance(by: 61)
        guard case .failed = await loader.load(
            changedURLs: [],
            forceFullScan: true
        ) else {
            return XCTFail("a Claude read error must not be hidden by live Codex")
        }
        let failedFreshness = await loader.freshness(at: clock.now())
        XCTAssertTrue(
            failedFreshness.codexIsStale,
            "a failed transaction must not publish the new live Codex freshness"
        )

        fileSystem.claudeError = nil
        guard case .value(let recovered) = await loader.load(
            changedURLs: [],
            forceFullScan: true
        ) else {
            return XCTFail("expected the unread Claude update after recovery")
        }
        let recoveredFreshness = await loader.freshness(at: clock.now())
        XCTAssertEqual(recovered.claude?.fiveHour?.usedPercentage, 84)
        XCTAssertEqual(recovered.codex?.windows.first?.usedPercentage, 55)
        XCTAssertFalse(recoveredFreshness.codexIsStale)
    }

    func testLoaderKeepsStaleLiveQuotaWhenRolloutScanAlsoFails() async {
        let start = Date(timeIntervalSince1970: 1_000)
        let clock = MutableCodexQuotaClock(start)
        let live = canonicalSnapshot(used: 41, capturedAt: start)
        let controller = CodexRateLimitsController(
            probe: CodexRateLimitsProbeSequence([.value(live), .unavailable]),
            policy: .init(hardTimeout: 8, freshTTL: 60),
            now: { clock.now() }
        )
        let fileSystem = CodexQuotaTestFileSystem()
        let loader = QuotaSnapshotLoader(
            configuration: loaderConfiguration(),
            fileSystem: fileSystem,
            codexRateLimits: controller,
            kimiFetch: { nil },
            now: { clock.now() }
        )
        guard case .value = await loader.load(changedURLs: [], forceFullScan: true) else {
            return XCTFail("expected initial live quota")
        }

        clock.advance(by: 61)
        fileSystem.error = ExpectedCodexQuotaFileError()
        let result = await loader.load(changedURLs: [], forceFullScan: true)
        let freshness = await loader.freshness(at: clock.now())

        XCTAssertEqual(result, .unchanged)
        XCTAssertTrue(freshness.codexIsStale)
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

    func testLoaderFallbackSkipsNewerModelBucketForCanonicalRollout() async throws {
        let older = try writeRollout(
            name: "rollout-canonical-fallback.jsonl",
            used: 61,
            limitID: "codex"
        )
        let newer = try writeRollout(
            name: "rollout-model-fallback.jsonl",
            used: 0,
            limitID: "codex_bengalfox"
        )
        let now = Date()
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-10)],
            ofItemAtPath: older.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: now],
            ofItemAtPath: newer.path
        )
        let loader = QuotaSnapshotLoader(
            configuration: loaderConfiguration(),
            kimiFetch: { nil }
        )

        guard case .value(let snapshot) = await loader.load(
            changedURLs: [],
            forceFullScan: true
        ) else {
            return XCTFail("expected canonical rollout fallback")
        }
        XCTAssertEqual(snapshot.codex?.limitID, "codex")
        XCTAssertEqual(snapshot.codex?.windows.first?.usedPercentage, 61)
    }

    func testLoaderFallbackPrefersCanonicalWithinMixedBucketFile() async throws {
        _ = try writeRollout(
            name: "rollout-loader-mixed-buckets.jsonl",
            jsonLines: [
                #"{"timestamp":"2026-07-26T10:00:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":61,"window_minutes":10080}}}}"#,
                #"{"timestamp":"2026-07-26T13:00:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex_bengalfox","primary":{"used_percent":0,"window_minutes":10080}}}}"#,
            ]
        )
        let loader = QuotaSnapshotLoader(
            configuration: loaderConfiguration(),
            kimiFetch: { nil }
        )

        guard case .value(let snapshot) = await loader.load(
            changedURLs: [],
            forceFullScan: true
        ) else {
            return XCTFail("expected canonical event from mixed rollout fallback")
        }
        XCTAssertEqual(snapshot.codex?.limitID, "codex")
        XCTAssertEqual(snapshot.codex?.windows.first?.usedPercentage, 61)
    }

    func testLoaderRanksCanonicalFilesByMatchedEventTimestampNotFileMtime() async throws {
        let newerFile = try writeRollout(
            name: "rollout-newer-file-older-canonical.jsonl",
            jsonLines: [
                #"{"timestamp":"2026-07-26T10:00:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":40,"window_minutes":10080}}}}"#,
                #"{"timestamp":"2026-07-26T13:00:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex_bengalfox","primary":{"used_percent":0,"window_minutes":10080}}}}"#,
            ]
        )
        let olderFile = try writeRollout(
            name: "rollout-older-file-newer-canonical.jsonl",
            jsonLines: [
                #"{"timestamp":"2026-07-26T12:30:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":62,"window_minutes":10080}}}}"#,
            ]
        )
        try FileManager.default.setAttributes(
            [.modificationDate: try XCTUnwrap(
                ISO8601DateFormatter.fractional.date(from: "2026-07-26T14:00:00.000Z")
            )],
            ofItemAtPath: newerFile.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: try XCTUnwrap(
                ISO8601DateFormatter.fractional.date(from: "2026-07-26T13:30:00.000Z")
            )],
            ofItemAtPath: olderFile.path
        )
        let loader = QuotaSnapshotLoader(
            configuration: loaderConfiguration(),
            kimiFetch: { nil }
        )

        guard case .value(let snapshot) = await loader.load(
            changedURLs: [],
            forceFullScan: true
        ) else {
            return XCTFail("expected canonical rollout fallback")
        }
        XCTAssertEqual(snapshot.codex?.windows.first?.usedPercentage, 62)
        XCTAssertEqual(
            snapshot.codex?.capturedAt,
            ISO8601DateFormatter.fractional.date(from: "2026-07-26T12:30:00.000Z")
        )
    }

    func testLoaderTreatsModelOnlyRolloutAsUnavailable() async throws {
        _ = try writeRollout(
            name: "rollout-model-only-fallback.jsonl",
            used: 0,
            limitID: "codex_bengalfox"
        )
        let loader = QuotaSnapshotLoader(
            configuration: loaderConfiguration(),
            kimiFetch: { nil }
        )

        let result = await loader.load(changedURLs: [], forceFullScan: true)
        XCTAssertEqual(result, .unavailable)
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
    private func writeRollout(
        name: String,
        used: Double,
        limitID: String? = nil
    ) throws -> URL {
        let url = tempRoot.appendingPathComponent(name)
        try writeRollout(at: url, used: used, limitID: limitID)
        return url
    }

    private func writeRollout(
        at url: URL,
        used: Double,
        limitID: String? = nil
    ) throws {
        let identity = limitID.map { #""limit_id":"\#($0)","# } ?? ""
        let json = #"{"type":"event_msg","payload":{"type":"token_count","rate_limits":{\#(identity)"primary":{"used_percent":\#(used),"window_minutes":300}}}}"#
        try Data((json + "\n").utf8).write(to: url)
    }

    @discardableResult
    private func writeRollout(
        name: String,
        jsonLines: [String]
    ) throws -> URL {
        let url = tempRoot.appendingPathComponent(name)
        try Data((jsonLines.joined(separator: "\n") + "\n").utf8).write(to: url)
        return url
    }

    private func modificationDate(of url: URL) throws -> Date {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attrs[.modificationDate] as? Date)
    }

    private func canonicalSnapshot(
        used: Double,
        capturedAt: Date
    ) -> CodexUsageSnapshot {
        CodexUsageSnapshot(
            sourceFilePath: "codex-app-server",
            capturedAt: capturedAt,
            windows: [
                CodexUsageWindow(
                    key: "primary",
                    label: "weekly",
                    usedPercentage: used,
                    leftPercentage: 100 - used,
                    windowMinutes: 10_080,
                    resetsAt: nil
                ),
            ],
            limitID: "codex"
        )
    }

    private func makeFakeCodex(
        initializeResponse: String,
        rateLimitsResponse: String
    ) throws -> (root: URL, executableURL: URL, requestsURL: URL) {
        let root = tempRoot.appendingPathComponent("fake-codex-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let requestsURL = root.appendingPathComponent("requests.jsonl")
        let executableURL = root.appendingPathComponent("codex")
        let script = """
        #!/bin/zsh
        read initialize
        print -r -- "$initialize" >> \(shellQuote(requestsURL.path))
        print -r -- \(shellQuote(initializeResponse))
        read initialized
        print -r -- "$initialized" >> \(shellQuote(requestsURL.path))
        read rate_limits
        print -r -- "$rate_limits" >> \(shellQuote(requestsURL.path))
        print -r -- \(shellQuote(rateLimitsResponse))
        """
        try script.write(to: executableURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: executableURL.path
        )
        return (root, executableURL, requestsURL)
    }

    private func makeFakeCodex(
        scriptBody: String
    ) throws -> (root: URL, executableURL: URL, requestsURL: URL) {
        let root = tempRoot.appendingPathComponent("fake-codex-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let requestsURL = root.appendingPathComponent("requests.jsonl")
        let executableURL = root.appendingPathComponent("codex")
        let script = "#!/bin/zsh\n" + scriptBody
        try script.write(to: executableURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: executableURL.path
        )
        return (root, executableURL, requestsURL)
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

private actor CodexRateLimitsProbeSequence: CodexRateLimitsProbing {
    private var results: [CodexRateLimitsProbeResult]
    private var calls = 0

    init(_ results: [CodexRateLimitsProbeResult]) {
        self.results = results
    }

    func fetch(timeout: TimeInterval) async throws -> CodexRateLimitsProbeResult {
        calls += 1
        return results.isEmpty ? .unavailable : results.removeFirst()
    }

    func callCount() -> Int { calls }
}

private final class MutableCodexQuotaClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date

    init(_ date: Date) {
        self.date = date
    }

    func now() -> Date {
        lock.withLock { date }
    }

    func advance(by interval: TimeInterval) {
        lock.withLock { date = date.addingTimeInterval(interval) }
    }
}

private actor CodexRateLimitsProbeGate {
    private var started = false
    private var released = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func markStartedAndWait() async {
        started = true
        startWaiters.forEach { $0.resume() }
        startWaiters.removeAll()
        if released { return }
        await withCheckedContinuation { releaseWaiters.append($0) }
    }

    func release() {
        released = true
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters.removeAll()
    }
}

private actor GatedCodexRateLimitsProbe: CodexRateLimitsProbing {
    let gate: CodexRateLimitsProbeGate
    let result: CodexRateLimitsProbeResult
    private var calls = 0

    init(gate: CodexRateLimitsProbeGate, result: CodexRateLimitsProbeResult) {
        self.gate = gate
        self.result = result
    }

    func fetch(timeout: TimeInterval) async throws -> CodexRateLimitsProbeResult {
        calls += 1
        await gate.markStartedAndWait()
        return result
    }

    func callCount() -> Int { calls }
}

private actor CancellationAwareCodexRateLimitsProbe: CodexRateLimitsProbing {
    private var calls = 0
    private var started = false
    private var cancelled = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var cancellationWaiters: [CheckedContinuation<Void, Never>] = []

    func fetch(timeout: TimeInterval) async throws -> CodexRateLimitsProbeResult {
        calls += 1
        started = true
        startWaiters.forEach { $0.resume() }
        startWaiters.removeAll()
        do {
            try await Task.sleep(nanoseconds: 60_000_000_000)
            return .unavailable
        } catch is CancellationError {
            cancelled = true
            cancellationWaiters.forEach { $0.resume() }
            cancellationWaiters.removeAll()
            throw CancellationError()
        }
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func waitUntilCancelled() async {
        if cancelled { return }
        await withCheckedContinuation { cancellationWaiters.append($0) }
    }

    func callCount() -> Int { calls }
}

private struct ExpectedCodexQuotaFileError: Error {}
private struct ExpectedClaudeQuotaFileError: Error {}

private final class CodexQuotaTestFileSystem: QuotaFileSystem, @unchecked Sendable {
    var error: Error?
    var claudeError: Error?

    func rolloutCandidates(
        rootURL: URL
    ) throws -> [CodexUsageReader.RolloutCandidate] {
        if let error { throw error }
        return try CodexUsageReader.rolloutCandidates(rootURL: rootURL)
    }

    func loadClaude(from url: URL) throws -> ClaudeUsageSnapshot? {
        if let claudeError { throw claudeError }
        return try ClaudeUsageReader.load(from: url, fallback: nil)
    }
}

private extension ISO8601DateFormatter {
    static var fractional: ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }
}
