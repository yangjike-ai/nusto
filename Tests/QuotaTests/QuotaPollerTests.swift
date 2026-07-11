import Combine
import XCTest
@testable import Nusto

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
        let loader = QuotaSnapshotLoader(configuration: configuration())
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
        let loader = QuotaSnapshotLoader(configuration: configuration())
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
        let loader = QuotaSnapshotLoader(configuration: configuration())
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
            loader: QuotaSnapshotLoader(configuration: configuration()),
            startsAutomatically: false
        )

        await poller.refreshNow(changedURLs: [], forceFullScan: true)

        XCTAssertEqual(poller.status, .unavailable)
        XCTAssertNil(poller.snapshot.claude)
        XCTAssertNil(poller.snapshot.codex)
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
}
