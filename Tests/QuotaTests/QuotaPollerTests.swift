import Combine
import XCTest
@testable import Nusto

private final class ControllableQuotaFileSystem: QuotaFileSystem, @unchecked Sendable {
    var error: Error?

    func rolloutCandidates(rootURL: URL) throws -> [CodexUsageReader.RolloutCandidate] {
        if let error { throw error }
        return try CodexUsageReader.rolloutCandidates(rootURL: rootURL)
    }
}

private final class QuotaTestClock: @unchecked Sendable {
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

private actor SuspendedQuotaLoader: QuotaLoading {
    nonisolated let configuration: QuotaLoaderConfiguration
    private let first: QuotaLoadResult
    private let second: QuotaLoadResult
    private var callCount = 0
    private var firstContinuation: CheckedContinuation<QuotaLoadResult, Never>?

    init(
        configuration: QuotaLoaderConfiguration,
        first: QuotaSnapshot,
        second: QuotaLoadResult
    ) {
        self.configuration = configuration
        self.first = .value(first)
        self.second = second
    }

    func load(changedURLs: [URL], forceFullScan: Bool) async -> QuotaLoadResult {
        callCount += 1
        if callCount == 1 {
            return await withCheckedContinuation { firstContinuation = $0 }
        }
        return second
    }

    func freshness(at now: Date) -> QuotaFreshness { .fresh }
    func markUncertain() {}

    func waitForCallCount(_ expected: Int) async {
        while callCount < expected { await Task.yield() }
    }

    func observedCallCount() -> Int { callCount }

    func releaseFirst() {
        firstContinuation?.resume(returning: first)
        firstContinuation = nil
    }
}

final class QuotaPollerTests: XCTestCase {
    private var tempRoot: URL!
    private var primaryURL: URL!
    private var fallbackURL: URL!
    private var codexRootURL: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-quota-poller-\(UUID())", isDirectory: true)
        primaryURL = tempRoot.appendingPathComponent("nusto-rl.json")
        fallbackURL = tempRoot.appendingPathComponent("open-island-rl.json")
        codexRootURL = tempRoot.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: codexRootURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func testOnlyLoadingAndFailureAreUnknown() {
        XCTAssertTrue(QuotaLoadStatus.loading.isUnknown)
        XCTAssertTrue(QuotaLoadStatus.stale(message: "failed").isUnknown)
        XCTAssertFalse(QuotaLoadStatus.available.isUnknown)
        XCTAssertFalse(QuotaLoadStatus.unavailable.isUnknown)
    }

    func testEventFilterReturnsOnlyConfiguredQuotaPaths() {
        let config = configuration()
        let rollout = codexRootURL.appendingPathComponent("2026/07/12/rollout-good.jsonl")
        let outsideRollout = tempRoot.appendingPathComponent("rollout-outside.jsonl")
        let unrelated = tempRoot.appendingPathComponent("example")

        let result = QuotaEventFilter(configuration: config).relevantURLs(from: [
            unrelated, outsideRollout, primaryURL, fallbackURL, rollout,
        ])

        XCTAssertEqual(result.map(\.standardizedFileURL.path), [
            primaryURL.standardizedFileURL.path,
            fallbackURL.standardizedFileURL.path,
            rollout.standardizedFileURL.path,
        ])
    }

    func testEventFilterMarksOnlyWatchedParentsAsUncertain() {
        let filter = QuotaEventFilter(configuration: configuration())

        XCTAssertTrue(filter.hasParentOnlyEvent(in: [primaryURL.deletingLastPathComponent()]))
        XCTAssertTrue(filter.hasParentOnlyEvent(in: [codexRootURL]))
        XCTAssertFalse(filter.hasParentOnlyEvent(in: [tempRoot.appendingPathComponent("elsewhere")]))
    }

    @MainActor
    func testUnchangedSemanticValueDoesNotPublishSnapshotAgain() async throws {
        try writeClaude(used: 12)
        let loader = QuotaSnapshotLoader(configuration: configuration(), kimiFetch: { nil })
        let poller = QuotaPoller(loader: loader, startsAutomatically: false)
        var published: [QuotaSnapshot] = []
        let cancellable = poller.$snapshot.dropFirst().sink { published.append($0) }

        await poller.refreshNow(changedURLs: [], forceFullScan: true)
        await poller.refreshNow(changedURLs: [], forceFullScan: true)

        XCTAssertEqual(published.count, 1)
        XCTAssertEqual(published.first?.claude?.fiveHour?.usedPercentage, 12)
        XCTAssertEqual(poller.status, .available)
        withExtendedLifetime(cancellable) {}
    }

    @MainActor
    func testMtimeOnlyChangeDoesNotPublishSnapshotAgain() async throws {
        try writeClaude(used: 12)
        let loader = QuotaSnapshotLoader(configuration: configuration(), kimiFetch: { nil })
        let poller = QuotaPoller(loader: loader, startsAutomatically: false)
        var publishCount = 0
        let cancellable = poller.$snapshot.dropFirst().sink { _ in publishCount += 1 }
        await poller.refreshNow(changedURLs: [], forceFullScan: true)

        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(5)],
            ofItemAtPath: primaryURL.path
        )
        await poller.refreshNow(changedURLs: [primaryURL], forceFullScan: false)

        XCTAssertEqual(publishCount, 1)
        XCTAssertEqual(poller.snapshot.claude?.fiveHour?.usedPercentage, 12)
        withExtendedLifetime(cancellable) {}
    }

    @MainActor
    func testFailedRefreshRetainsLastTrustedSnapshotAndMarksStale() async throws {
        try writeClaude(used: 12)
        let loader = QuotaSnapshotLoader(configuration: configuration(), kimiFetch: { nil })
        let poller = QuotaPoller(loader: loader, startsAutomatically: false)
        await poller.refreshNow(changedURLs: [], forceFullScan: true)
        let trusted = poller.snapshot

        try Data("not-json".utf8).write(to: primaryURL)
        await poller.refreshNow(changedURLs: [primaryURL], forceFullScan: false)

        XCTAssertEqual(poller.snapshot, trusted)
        guard case .stale(let message) = poller.status else {
            return XCTFail("expected stale status, got \(poller.status)")
        }
        XCTAssertFalse(message.isEmpty)
    }

    @MainActor
    func testUnavailableIsDistinctFromFailed() async {
        let poller = QuotaPoller(
            loader: QuotaSnapshotLoader(configuration: configuration(), kimiFetch: { nil }),
            startsAutomatically: false
        )

        await poller.refreshNow(changedURLs: [], forceFullScan: true)

        XCTAssertEqual(poller.status, .unavailable)
        XCTAssertNil(poller.snapshot.claude)
        XCTAssertNil(poller.snapshot.codex)
    }

    @MainActor
    func testIncompleteCodexScanRetainsTrustedSnapshotAndReportsFailure() async throws {
        let rollout = codexRootURL.appendingPathComponent("rollout-valid.jsonl")
        try writeRollout(at: rollout, used: 33)
        let fileSystem = ControllableQuotaFileSystem()
        let loader = QuotaSnapshotLoader(
            configuration: configuration(),
            fileSystem: fileSystem,
            kimiFetch: { nil }
        )
        let poller = QuotaPoller(loader: loader, startsAutomatically: false)
        await poller.refreshNow(changedURLs: [], forceFullScan: true)
        let trusted = poller.snapshot

        fileSystem.error = CocoaError(.fileReadUnknown)
        await poller.refreshNow(changedURLs: [], forceFullScan: true)

        XCTAssertEqual(poller.snapshot, trusted)
        guard case .stale = poller.status else {
            return XCTFail("an incomplete scan must be failed, not unavailable")
        }
    }

    @MainActor
    func testEqualValuedNewerWinnerClearsCodexStaleWithoutRepublishingQuota() async throws {
        let old = codexRootURL.appendingPathComponent("rollout-old.jsonl")
        try writeRollout(at: old, used: 33)
        let now = Date()
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-6 * 60 * 60)],
            ofItemAtPath: old.path
        )
        let loader = QuotaSnapshotLoader(configuration: configuration(), kimiFetch: { nil })
        let poller = QuotaPoller(loader: loader, startsAutomatically: false, now: { now })
        var snapshotPublications = 0
        let cancellable = poller.$snapshot.dropFirst().sink { _ in snapshotPublications += 1 }
        await poller.refreshNow(changedURLs: [], forceFullScan: true)
        XCTAssertTrue(poller.freshness.codexIsStale)

        let newer = codexRootURL.appendingPathComponent("rollout-newer.jsonl")
        try writeRollout(at: newer, used: 33)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: newer.path)
        await poller.refreshNow(changedURLs: [newer], forceFullScan: false)

        XCTAssertEqual(snapshotPublications, 1, "equal quota values remain semantically deduplicated")
        XCTAssertFalse(poller.freshness.codexIsStale)
        withExtendedLifetime(cancellable) {}
    }

    @MainActor
    func testTimerCheckPublishesCodexStaleDeadlineWithoutQuotaValueChange() async throws {
        let rollout = codexRootURL.appendingPathComponent("rollout-deadline.jsonl")
        try writeRollout(at: rollout, used: 33)
        let capturedAt = Date()
        try FileManager.default.setAttributes([.modificationDate: capturedAt], ofItemAtPath: rollout.path)
        var now = capturedAt.addingTimeInterval(5 * 60 * 60 - 1)
        let loader = QuotaSnapshotLoader(configuration: configuration(), kimiFetch: { nil })
        let poller = QuotaPoller(loader: loader, startsAutomatically: false, now: { now })
        var snapshotPublications = 0
        var freshnessPublications: [QuotaFreshness] = []
        let snapshotCancellable = poller.$snapshot.dropFirst().sink { _ in snapshotPublications += 1 }
        let freshnessCancellable = poller.$freshness.dropFirst().sink { freshnessPublications.append($0) }
        await poller.refreshNow(changedURLs: [], forceFullScan: true)
        XCTAssertFalse(poller.freshness.codexIsStale)

        now = capturedAt.addingTimeInterval(5 * 60 * 60 + 1)
        await poller.refreshNow(changedURLs: [], forceFullScan: true)

        XCTAssertEqual(snapshotPublications, 1)
        XCTAssertTrue(poller.freshness.codexIsStale)
        XCTAssertEqual(
            freshnessPublications.last,
            QuotaFreshness(codexIsStale: true, kimiIsStale: false)
        )
        withExtendedLifetime((snapshotCancellable, freshnessCancellable)) {}
    }

    @MainActor
    func testOverlappingRefreshesAreSerializedBeforeApplyingResults() async {
        let older = snapshot(claudeUsed: 10)
        let newer = snapshot(claudeUsed: 90)
        let loader = SuspendedQuotaLoader(
            configuration: configuration(),
            first: older,
            second: .value(newer)
        )
        let poller = QuotaPoller(loader: loader, startsAutomatically: false)

        let first = Task { await poller.refreshNow(changedURLs: [], forceFullScan: true) }
        await loader.waitForCallCount(1)
        let second = Task { await poller.refreshNow(changedURLs: [], forceFullScan: true) }
        for _ in 0..<20 { await Task.yield() }

        let callsWhileFirstIsSuspended = await loader.observedCallCount()
        XCTAssertEqual(callsWhileFirstIsSuspended, 1, "the second load must wait for apply of the first")
        await loader.releaseFirst()
        await first.value
        await second.value

        XCTAssertEqual(poller.snapshot.claude?.fiveHour?.usedPercentage, 90)
    }

    @MainActor
    func testBurstRefreshesCoalesceIntoOnePendingRun() async {
        let snapshot = snapshot(claudeUsed: 40)
        let loader = SuspendedQuotaLoader(
            configuration: configuration(),
            first: snapshot,
            second: .unchanged
        )
        let poller = QuotaPoller(loader: loader, startsAutomatically: false)
        poller.refresh()
        await loader.waitForCallCount(1)

        for _ in 0..<100 { poller.refresh() }
        await loader.releaseFirst()
        await loader.waitForCallCount(2)
        for _ in 0..<20 { await Task.yield() }

        let finalCallCount = await loader.observedCallCount()
        XCTAssertEqual(finalCallCount, 2)
        XCTAssertEqual(poller.snapshot.claude?.fiveHour?.usedPercentage, 40)
    }

    @MainActor
    func testKimiFetchIsThrottledToFiveMinutes() async throws {
        try writeClaude(used: 12)
        actor FetchCounter { var count = 0; func bump() { count += 1 } }
        let counter = FetchCounter()
        let clock = QuotaTestClock(Date())
        let loader = QuotaSnapshotLoader(
            configuration: configuration(),
            kimiFetch: {
                await counter.bump()
                return KimiUsageSnapshot(fiveHour: KimiUsageWindow(usedPercentage: 20), sevenDay: nil)
            },
            now: { clock.now() }
        )
        let poller = QuotaPoller(loader: loader, startsAutomatically: false)

        await poller.refreshNow(changedURLs: [], forceFullScan: true)
        await poller.refreshNow(changedURLs: [], forceFullScan: true)
        var fetchCount = await counter.count
        XCTAssertEqual(fetchCount, 1, "a refresh within 5 min must not refetch Kimi")
        XCTAssertEqual(poller.snapshot.kimi?.fiveHour?.usedPercentage, 20)

        clock.advance(by: 6 * 60)
        await poller.refreshNow(changedURLs: [], forceFullScan: true)
        fetchCount = await counter.count
        XCTAssertEqual(fetchCount, 2, "Kimi refetches once the 5-minute guard expires")
    }

    @MainActor
    func testKimiTransientFailureKeepsSameShanghaiDaySnapshotAndMarksItStale() async {
        let start = Date(timeIntervalSince1970: 1_784_944_800)
        let clock = QuotaTestClock(start)
        let sequence = KimiLoadSequence([
            .value(KimiUsageSnapshot(
                fiveHour: KimiUsageWindow(usedPercentage: 22),
                sevenDay: nil,
                cachedAt: start
            )),
            .transientFailure,
        ])
        let cache = TestKimiQuotaCache()
        let loader = QuotaSnapshotLoader(
            configuration: configuration(),
            kimiLoad: { await sequence.next() },
            kimiCache: cache,
            now: { clock.now() },
            kimiCalendar: .kimiQuotaShanghai
        )

        _ = await loader.load(changedURLs: [], forceFullScan: true)
        clock.advance(by: 6 * 60)
        guard case .unchanged = await loader.load(changedURLs: [], forceFullScan: true) else {
            return XCTFail("same-day fallback should retain equal quota values")
        }

        let freshness = await loader.freshness(at: clock.now())
        let cachedPercentage = await cache.snapshot?.fiveHour?.usedPercentage
        XCTAssertTrue(freshness.kimiIsStale)
        XCTAssertEqual(cachedPercentage, 22)
    }

    @MainActor
    func testKimiPersistedSameDayCacheSurvivesLoaderRestartOnTransientFailure() async {
        let now = Date(timeIntervalSince1970: 1_784_944_800)
        let cached = KimiUsageSnapshot(
            fiveHour: KimiUsageWindow(usedPercentage: 31),
            sevenDay: nil,
            cachedAt: now.addingTimeInterval(-60)
        )
        let cache = TestKimiQuotaCache(snapshot: cached)
        let loader = QuotaSnapshotLoader(
            configuration: configuration(),
            kimiLoad: { .transientFailure },
            kimiCache: cache,
            now: { now },
            kimiCalendar: .kimiQuotaShanghai
        )

        guard case .value(let snapshot) = await loader.load(
            changedURLs: [],
            forceFullScan: true
        ) else {
            return XCTFail("same-day disk cache should hydrate a restarted loader")
        }
        XCTAssertEqual(snapshot.kimi?.fiveHour?.usedPercentage, 31)
        let freshness = await loader.freshness(at: now)
        XCTAssertTrue(freshness.kimiIsStale)
    }

    @MainActor
    func testKimiTransientFailureDropsPreviousDayCache() async {
        let cachedAt = Date(timeIntervalSince1970: 1_784_994_600)
        let nextDay = cachedAt.addingTimeInterval(20 * 60)
        let cache = TestKimiQuotaCache(snapshot: KimiUsageSnapshot(
            fiveHour: KimiUsageWindow(usedPercentage: 44),
            sevenDay: nil,
            cachedAt: cachedAt
        ))
        let loader = QuotaSnapshotLoader(
            configuration: configuration(),
            kimiLoad: { .transientFailure },
            kimiCache: cache,
            now: { nextDay },
            kimiCalendar: .kimiQuotaShanghai
        )

        let result = await loader.load(changedURLs: [], forceFullScan: true)
        XCTAssertEqual(result, .unavailable)
        let persisted = await cache.snapshot
        let freshness = await loader.freshness(at: nextDay)
        XCTAssertNil(persisted)
        XCTAssertFalse(freshness.kimiIsStale)
    }

    @MainActor
    func testKimiUnavailableClearsSameDayFallbackForLogoutOrRejectedCredentials() async {
        let now = Date(timeIntervalSince1970: 1_784_944_800)
        let cache = TestKimiQuotaCache(snapshot: KimiUsageSnapshot(
            fiveHour: KimiUsageWindow(usedPercentage: 55),
            sevenDay: nil,
            cachedAt: now
        ))
        let loader = QuotaSnapshotLoader(
            configuration: configuration(),
            kimiLoad: { .unavailable },
            kimiCache: cache,
            now: { now },
            kimiCalendar: .kimiQuotaShanghai
        )

        let result = await loader.load(changedURLs: [], forceFullScan: true)
        XCTAssertEqual(result, .unavailable)
        let persisted = await cache.snapshot
        let freshness = await loader.freshness(at: now)
        XCTAssertNil(persisted)
        XCTAssertFalse(freshness.kimiIsStale)
    }

    private func configuration() -> QuotaLoaderConfiguration {
        QuotaLoaderConfiguration(
            claudePrimaryURL: primaryURL,
            claudeFallbackURL: fallbackURL,
            codexRootURL: codexRootURL
        )
    }

    private func writeClaude(used: Double) throws {
        let json = #"{"five_hour":{"used_percentage":\#(used)}}"#
        try Data(json.utf8).write(to: primaryURL)
    }

    private func writeRollout(at url: URL, used: Double) throws {
        let json = #"{"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":\#(used),"window_minutes":300}}}}"#
        try Data((json + "\n").utf8).write(to: url)
    }

    private func snapshot(claudeUsed: Double) -> QuotaSnapshot {
        QuotaSnapshot(
            claude: ClaudeUsageSnapshot(
                fiveHour: ClaudeUsageWindow(usedPercentage: claudeUsed),
                sevenDay: nil
            ),
            codex: nil,
            capturedAt: Date()
        )
    }
}

private actor KimiLoadSequence {
    private var values: [KimiUsageLoadResult]

    init(_ values: [KimiUsageLoadResult]) {
        self.values = values
    }

    func next() -> KimiUsageLoadResult {
        values.isEmpty ? .transientFailure : values.removeFirst()
    }
}

private actor TestKimiQuotaCache: KimiQuotaCaching {
    private(set) var snapshot: KimiUsageSnapshot?

    init(snapshot: KimiUsageSnapshot? = nil) {
        self.snapshot = snapshot
    }

    func load() -> KimiUsageSnapshot? { snapshot }
    func save(_ snapshot: KimiUsageSnapshot) { self.snapshot = snapshot }
    func clear() { snapshot = nil }
}
