import XCTest
@testable import Nusto

@MainActor
final class HeartbeatControllerTests: XCTestCase {
    func testRuntimeArchitectureUsesRemoteProtocolNames() {
        XCTAssertEqual(RuntimeArchitecture.protocolName(for: "arm64"), "arm64")
        XCTAssertEqual(RuntimeArchitecture.protocolName(for: "x86_64"), "x64")
        XCTAssertEqual(RuntimeArchitecture.protocolName(for: "x64"), "x64")
        XCTAssertEqual(RuntimeArchitecture.protocolName(for: "unknown"), "universal")
    }

    func testStartSchedulesImmediateHeartbeat() {
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(scheduler: scheduler)

        controller.start(settings: .fixture)

        XCTAssertEqual(scheduler.scheduledDelays, [0])
    }

    func testApplyBeforeStartDoesNotScheduleHeartbeat() {
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(scheduler: scheduler)

        controller.apply(settings: .fixture)

        XCTAssertEqual(scheduler.scheduledDelays, [])
    }

    func testApplySameSettingsAfterStartDoesNotRescheduleHeartbeat() {
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(scheduler: scheduler)

        controller.start(settings: .fixture)
        controller.apply(settings: .fixture)

        XCTAssertEqual(scheduler.scheduledDelays, [0])
    }

    func testDeinitCancelsScheduler() {
        let scheduler = FakeHeartbeatScheduler()
        var controller: HeartbeatController? = makeController(scheduler: scheduler)

        controller?.start(settings: .fixture)
        controller = nil

        XCTAssertEqual(scheduler.cancelCount, 1)
    }

    func testInFlightHeartbeatDoesNotRetainController() async {
        let client = SuspendedHeartbeatClient()
        let scheduler = FakeHeartbeatScheduler()
        var controller: HeartbeatController? = makeController(client: client, scheduler: scheduler)
        weak var weakController: HeartbeatController?
        weakController = controller

        controller?.start(settings: .fixture)
        scheduler.fireLast()
        await client.waitUntilStarted()

        controller = nil

        await waitUntil { weakController == nil && scheduler.cancelCount == 1 }
        let wasCancelled = await client.waitUntilCancelled()

        XCTAssertNil(weakController)
        XCTAssertEqual(scheduler.cancelCount, 1)
        XCTAssertTrue(wasCancelled)
    }

    func testHeartbeatBuildsAnonymousRequestAndReschedulesDefaultInterval() async throws {
        let client = FakeHeartbeatClient()
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)

        controller.start(settings: .fixture)
        scheduler.fireLast()
        await waitUntil { scheduler.scheduledDelays.count == 2 }

        let call = try XCTUnwrap(client.calls.last)
        // URL comes from Info.plist NustoServerBaseURL, not settings —
        // in the Debug test host it resolves to "https://nusto-remote.alibaba-inc.com".
        XCTAssertFalse(call.baseURL.absoluteString.isEmpty)
        XCTAssertNil(call.token)
        XCTAssertEqual(call.request.protocolVersion, 1)
        XCTAssertEqual(call.request.installationId, "inst_fixture")
        XCTAssertNil(call.request.macDeviceId)
        XCTAssertEqual(call.request.appVersion, "0.1.0")
        XCTAssertEqual(call.request.buildNumber, "42")
        XCTAssertEqual(call.request.platform, "macos")
        XCTAssertEqual(call.request.arch, "arm64")
        XCTAssertEqual(call.request.channel, "stable")
        XCTAssertEqual(call.request.osVersion, "14.5")
        XCTAssertEqual(call.request.locale, "zh-Hans-CN")
        XCTAssertEqual(call.request.timezone, "Asia/Shanghai")
        XCTAssertEqual(call.request.features, HeartbeatFeatures(remotePairing: true, releaseCheck: true))
        XCTAssertEqual(call.request.metadata, [:])
        XCTAssertEqual(scheduler.scheduledDelays, [0, 3600])
    }

    func testHeartbeatUsesTokenAndMacDeviceIdWhenRegistered() async throws {
        let client = FakeHeartbeatClient()
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)
        var settings = SettingsModel.Remote.fixture
        settings.macAccessToken = "token_123"
        settings.macDeviceId = "mac_123"

        controller.start(settings: settings)
        scheduler.fireLast()
        await waitUntil { !client.calls.isEmpty }

        let call = try XCTUnwrap(client.calls.last)
        XCTAssertEqual(call.token, "token_123")
        XCTAssertEqual(call.request.macDeviceId, "mac_123")
    }

    func testUnauthorizedRegisteredHeartbeatRetriesAnonymouslyOnceAndBypassesRejectedCredentials() async throws {
        let client = SequencedHeartbeatClient(results: [
            .failure(RemoteClientError.remoteError("MAC_UNAUTHORIZED", "Bad token")),
            .success(.fixture)
        ])
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)
        var settings = SettingsModel.Remote.fixture
        settings.macAccessToken = "stale_token"
        settings.macDeviceId = "stale_mac"

        controller.start(settings: settings)
        scheduler.fireLast()
        await waitUntil { client.calls.count == 2 && controller.lastCheckedAt != nil }

        XCTAssertEqual(client.calls[0].token, "stale_token")
        XCTAssertEqual(client.calls[0].request.macDeviceId, "stale_mac")
        XCTAssertNil(client.calls[1].token)
        XCTAssertNil(client.calls[1].request.macDeviceId)
        XCTAssertNil(controller.latestError)

        scheduler.fireLast()
        await waitUntil { client.calls.count == 3 }

        XCTAssertNil(client.calls[2].token)
        XCTAssertNil(client.calls[2].request.macDeviceId)
    }

    func testRaw401RegisteredHeartbeatAlsoRetriesAnonymouslyOnce() async {
        let client = SequencedHeartbeatClient(results: [
            .failure(RemoteClientError.httpStatus(401, "unauthorized")),
            .success(.fixture)
        ])
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)
        var settings = SettingsModel.Remote.fixture
        settings.macAccessToken = "stale_token"
        settings.macDeviceId = "stale_mac"

        controller.start(settings: settings)
        scheduler.fireLast()
        await waitUntil { client.calls.count == 2 && controller.lastCheckedAt != nil }

        XCTAssertNil(client.calls[1].token)
        XCTAssertNil(client.calls[1].request.macDeviceId)
    }

    func testNonAuthorizationFailureDoesNotRetryAnonymously() async {
        let client = SequencedHeartbeatClient(results: [
            .failure(RemoteClientError.httpStatus(503, "unavailable"))
        ])
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)
        var settings = SettingsModel.Remote.fixture
        settings.macAccessToken = "valid_token"
        settings.macDeviceId = "valid_mac"

        controller.start(settings: settings)
        scheduler.fireLast()
        await waitUntil { controller.latestError != nil }

        XCTAssertEqual(client.calls.count, 1)
        XCTAssertEqual(scheduler.scheduledDelays.last, 60)
    }

    func testChangedCredentialsAreTriedAfterPreviousCredentialsWereRejected() async {
        let client = SequencedHeartbeatClient(results: [
            .failure(RemoteClientError.remoteError("MAC_UNAUTHORIZED", "Bad token")),
            .success(.fixture),
            .success(.fixture)
        ])
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)
        var stale = SettingsModel.Remote.fixture
        stale.macAccessToken = "stale_token"
        stale.macDeviceId = "stale_mac"

        controller.start(settings: stale)
        scheduler.fireLast()
        await waitUntil { client.calls.count == 2 && controller.lastCheckedAt != nil }

        var refreshed = stale
        refreshed.macAccessToken = "fresh_token"
        refreshed.macDeviceId = "fresh_mac"
        controller.apply(settings: refreshed)
        scheduler.fireLast()
        await waitUntil { client.calls.count == 3 }

        XCTAssertEqual(client.calls[2].token, "fresh_token")
        XCTAssertEqual(client.calls[2].request.macDeviceId, "fresh_mac")
    }

    func testApplyingChangedSettingsAfterStartSchedulesImmediateHeartbeatWithNewSettings() async throws {
        let client = FakeHeartbeatClient()
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)
        var updated = SettingsModel.Remote.fixture
        updated.macAccessToken = "token_456"
        updated.macDeviceId = "mac_456"

        controller.start(settings: .fixture)
        scheduler.fireLast()
        await waitUntil { client.calls.count == 1 && scheduler.scheduledDelays.count == 2 }

        controller.apply(settings: updated)
        scheduler.fireLast()
        await waitUntil { client.calls.count == 2 }

        XCTAssertEqual(scheduler.scheduledDelays, [0, 3600, 0, 3600])
        let call = try XCTUnwrap(client.calls.last)
        XCTAssertEqual(call.token, "token_456")
        XCTAssertEqual(call.request.macDeviceId, "mac_456")
    }

    func testApplyingChangedSettingsCancelsInFlightHeartbeat() async {
        let client = SuspendedHeartbeatClient()
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)
        var updated = SettingsModel.Remote.fixture
        updated.macAccessToken = "token_changed"

        controller.start(settings: .fixture)
        scheduler.fireLast()
        await client.waitUntilStarted()

        controller.apply(settings: updated)
        let wasCancelled = await client.waitUntilCancelled()

        XCTAssertTrue(wasCancelled)
        XCTAssertEqual(scheduler.scheduledDelays, [0, 0])
    }

    func testOldUnauthorizedHeartbeatCannotRejectCredentialsOrPublishAfterEndpointChange() async throws {
        let client = CancellationIgnoringHeartbeatClient()
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)
        var original = SettingsModel.Remote.fixture
        original.macAccessToken = "same_token"
        original.macDeviceId = "same_mac"

        controller.start(settings: original)
        scheduler.fireLast()
        await client.waitUntilCallCount(1)

        var switchedEndpoint = original
        switchedEndpoint.useDebugServer = true
        controller.apply(settings: switchedEndpoint)
        scheduler.fireLast()
        await client.waitUntilCallCount(2)
        await waitUntil { controller.latestServerTime == "new-endpoint" }

        await client.rejectFirstRequest()
        await client.waitForSettledTasks()

        var calls = await client.recordedCalls()
        XCTAssertEqual(calls.count, 2, "Superseded 401 must not start an anonymous fallback")
        XCTAssertEqual(controller.latestServerTime, "new-endpoint")
        XCTAssertNil(controller.latestError)
        XCTAssertNotEqual(calls[0].baseURL, calls[1].baseURL)

        scheduler.fireLast()
        await client.waitUntilCallCount(3)
        calls = await client.recordedCalls()

        XCTAssertEqual(calls[2].token, "same_token", "Superseded 401 must not latch the current credential as rejected")
        XCTAssertEqual(calls[2].request.macDeviceId, "same_mac")
    }

    func testHeartbeatSendsAnonymousRequestWhenOnlyTokenExists() async throws {
        let client = FakeHeartbeatClient()
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)
        var settings = SettingsModel.Remote.fixture
        settings.macAccessToken = "token_123"
        settings.macDeviceId = nil

        controller.start(settings: settings)
        scheduler.fireLast()
        await waitUntil { !client.calls.isEmpty }

        let call = try XCTUnwrap(client.calls.last)
        XCTAssertNil(call.token)
        XCTAssertNil(call.request.macDeviceId)
    }

    func testHeartbeatSendsAnonymousRequestWhenOnlyMacDeviceIdExists() async throws {
        let client = FakeHeartbeatClient()
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)
        var settings = SettingsModel.Remote.fixture
        settings.macAccessToken = nil
        settings.macDeviceId = "mac_123"

        controller.start(settings: settings)
        scheduler.fireLast()
        await waitUntil { !client.calls.isEmpty }

        let call = try XCTUnwrap(client.calls.last)
        XCTAssertNil(call.token)
        XCTAssertNil(call.request.macDeviceId)
    }

    func testHeartbeatAppliesServerInterval() async {
        let client = FakeHeartbeatClient()
        client.nextResponse = HeartbeatResponse(
            serverTime: "2026-05-05T10:00:00.000Z",
            heartbeatIntervalSeconds: 120,
            update: .noneAvailable
        )
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)

        controller.start(settings: .fixture)
        scheduler.fireLast()
        await waitUntil { scheduler.scheduledDelays.count == 2 }

        XCTAssertEqual(controller.latestIntervalSeconds, 120)
        XCTAssertEqual(scheduler.scheduledDelays, [0, 120])
    }

    func testHeartbeatPassesAvailableUpdateToSink() async throws {
        let update = HeartbeatUpdateInfo(
            version: "0.2.0",
            downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip",
            sha256: "abc123",
            mandatory: true,
            minSupportedVersion: "0.1.0",
            notes: "Release notes",
            publishedAt: "2026-05-05T09:00:00.000Z"
        )
        let client = FakeHeartbeatClient()
        client.nextResponse = HeartbeatResponse(
            serverTime: "2026-05-05T10:00:00.000Z",
            heartbeatIntervalSeconds: 3600,
            update: .available(update)
        )
        let scheduler = FakeHeartbeatScheduler()
        let sink = FakeHeartbeatUpdateSink()
        let controller = makeController(client: client, scheduler: scheduler, updateSink: sink)

        controller.start(settings: .fixture)
        scheduler.fireLast()
        await waitUntil { !sink.updates.isEmpty }

        XCTAssertEqual(sink.updates, [update])
    }

    func testTriggerNow_runsImmediately_whenStarted() async {
        let client = FakeHeartbeatClient()
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)

        controller.start(settings: .fixture)
        scheduler.fireLast()
        await waitUntil { client.calls.count == 1 }

        let callCountBefore = client.calls.count
        controller.triggerNow()
        scheduler.fireLast()
        await waitUntil { client.calls.count > callCountBefore }

        XCTAssertGreaterThan(client.calls.count, callCountBefore)
    }

    func testTriggerNow_isNoop_whenNotStarted() async {
        let client = FakeHeartbeatClient()
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)

        controller.triggerNow()

        XCTAssertEqual(scheduler.scheduledDelays, [])
        XCTAssertEqual(client.calls.count, 0)
    }

    func testInitialIsCheckingIsFalse() {
        let controller = makeController()
        XCTAssertFalse(controller.isChecking)
    }

    func testInitialLastCheckedAtIsNil() {
        let controller = makeController()
        XCTAssertNil(controller.lastCheckedAt)
        XCTAssertNil(controller.latestUpdateAvailable)
    }

    func testHeartbeatRecordsExplicitNoUpdateResult() async {
        let client = FakeHeartbeatClient()
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)

        controller.start(settings: .fixture)
        scheduler.fireLast()
        await waitUntil { controller.lastCheckedAt != nil }

        XCTAssertEqual(controller.latestUpdateAvailable, false)
    }

    func testHeartbeatRecordsAvailableUpdateResult() async {
        let client = FakeHeartbeatClient()
        client.nextResponse = HeartbeatResponse(
            serverTime: "2026-05-05T10:00:00.000Z",
            heartbeatIntervalSeconds: 3600,
            update: .available(HeartbeatUpdateInfo(
                version: "0.2.0",
                downloadUrl: "https://downloads.example.test/nusto.zip",
                sha256: "abc",
                mandatory: false,
                minSupportedVersion: nil,
                notes: nil,
                publishedAt: nil
            ))
        )
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)

        controller.start(settings: .fixture)
        scheduler.fireLast()
        await waitUntil { controller.latestUpdateAvailable == true }

        XCTAssertEqual(controller.latestUpdateAvailable, true)
    }

    func testTriggerNow_setsIsCheckingTrue() {
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(scheduler: scheduler)
        controller.start(settings: .fixture)

        controller.triggerNow(minimumVisibleDuration: 0.6)

        XCTAssertTrue(controller.isChecking)
    }

    func testTriggerNow_isReentrancyGuarded() {
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(scheduler: scheduler)
        controller.start(settings: .fixture)

        controller.triggerNow(minimumVisibleDuration: 0.6)
        let scheduledAfterFirst = scheduler.scheduledDelays.count
        controller.triggerNow(minimumVisibleDuration: 0.6)

        XCTAssertEqual(scheduler.scheduledDelays.count, scheduledAfterFirst,
                       "Second triggerNow while isChecking should be a no-op")
    }

    func testTriggerNow_isNoopWhenNotStarted_evenWithFloor() {
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(scheduler: scheduler)

        controller.triggerNow(minimumVisibleDuration: 0.6)

        XCTAssertFalse(controller.isChecking)
        XCTAssertEqual(scheduler.scheduledDelays, [])
    }

    func testHeartbeatSuccess_clearsIsCheckingAndSetsLastCheckedAt() async {
        let client = FakeHeartbeatClient()
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)

        controller.start(settings: .fixture)
        controller.triggerNow(minimumVisibleDuration: 0)   // floor 0 → no clock dependency
        scheduler.fireLast()
        await waitUntil { controller.isChecking == false }

        XCTAssertFalse(controller.isChecking)
        XCTAssertNotNil(controller.lastCheckedAt)
    }

    func testHeartbeatFailure_clearsIsCheckingButPreservesLastCheckedAt() async {
        let client = ThrowingHeartbeatClient()
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)

        controller.start(settings: .fixture)
        controller.triggerNow(minimumVisibleDuration: 0)
        scheduler.fireLast()
        await waitUntil { controller.isChecking == false }

        XCTAssertFalse(controller.isChecking)
        XCTAssertNil(controller.lastCheckedAt)   // never succeeded → still nil
    }

    func testHeartbeatChannel_defaultsToEnvironmentChannel() async throws {
        let client = FakeHeartbeatClient()
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)

        controller.start(settings: .fixture)
        scheduler.fireLast()
        await waitUntil { !client.calls.isEmpty }

        XCTAssertEqual(client.calls.last?.request.channel, "stable")
    }

    func testHeartbeatChannel_isBetaWhenOptedIn() async throws {
        let client = FakeHeartbeatClient()
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)

        controller.apply(acceptBetaUpdates: true)
        controller.start(settings: .fixture)
        scheduler.fireLast()
        await waitUntil { !client.calls.isEmpty }

        XCTAssertEqual(client.calls.last?.request.channel, "beta")
    }

    func testHeartbeatChannel_reflectsLatestToggleValueEachHeartbeat() async throws {
        let client = FakeHeartbeatClient()
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)

        controller.apply(acceptBetaUpdates: true)
        controller.start(settings: .fixture)
        scheduler.fireLast()
        await waitUntil { client.calls.count == 1 && scheduler.scheduledDelays.count == 2 }
        XCTAssertEqual(client.calls.last?.request.channel, "beta")

        // Toggle off mid-loop: the next (scheduled) heartbeat must report
        // the base channel again without restarting the controller.
        controller.apply(acceptBetaUpdates: false)
        scheduler.fireLast()
        await waitUntil { client.calls.count == 2 }
        XCTAssertEqual(client.calls.last?.request.channel, "stable")
    }

    func testFailureRetryDelay_progressionCapsAt300() {
        XCTAssertEqual(HeartbeatController.failureRetryDelay(consecutiveFailures: 1), 60)
        XCTAssertEqual(HeartbeatController.failureRetryDelay(consecutiveFailures: 2), 120)
        XCTAssertEqual(HeartbeatController.failureRetryDelay(consecutiveFailures: 3), 240)
        XCTAssertEqual(HeartbeatController.failureRetryDelay(consecutiveFailures: 4), 300)
        XCTAssertEqual(HeartbeatController.failureRetryDelay(consecutiveFailures: 9), 300)
    }

    func testHeartbeatFailure_reschedulesWithShortBackoffNotServerInterval() async {
        let client = ThrowingHeartbeatClient()
        let scheduler = FakeHeartbeatScheduler()
        let controller = makeController(client: client, scheduler: scheduler)

        controller.start(settings: .fixture)   // schedules after 0
        scheduler.fireLast()                   // first heartbeat fails
        await waitUntil { scheduler.scheduledDelays.count > 1 }

        // The old behaviour rescheduled after the server interval (3600s),
        // hiding an available update for a full hour when the launch-time
        // check failed. Now the first retry lands after 60s …
        XCTAssertEqual(scheduler.scheduledDelays.last, 60)

        scheduler.fireLast()                   // retry fails again
        await waitUntil { scheduler.scheduledDelays.count > 2 }
        // … and the backoff grows (120s) instead of pinning to the interval.
        XCTAssertEqual(scheduler.scheduledDelays.last, 120)
    }

    func testFloor_keepsIsCheckingVisibleUntilDeadline() async {
        let clock = FakeHeartbeatClock()
        let client = FakeHeartbeatClient()
        let scheduler = FakeHeartbeatScheduler()
        let controller = HeartbeatController(
            client: client,
            identityStore: InstallationIdentityStore(
                directory: makeTempIdentityDirectory(),
                idProvider: { "inst_fixture" }
            ),
            environmentProvider: { .fixture },
            scheduler: scheduler,
            clock: clock
        )
        controller.start(settings: .fixture)

        // Floor 0.6s. Heartbeat returns "instantly" (the response is wired through fakes),
        // but isChecking should stay true until clock.advance(by: 0.6).
        controller.triggerNow(minimumVisibleDuration: 0.6)
        scheduler.fireLast()
        await waitUntil { controller.lastCheckedAt != nil }   // success has landed
        XCTAssertTrue(controller.isChecking, "isChecking must remain true until the floor expires")

        clock.advance(by: 0.3)
        await Task.yield()
        XCTAssertTrue(controller.isChecking, "halfway through the floor — still checking")

        clock.advance(by: 0.4)
        await waitUntil { controller.isChecking == false }
        XCTAssertFalse(controller.isChecking, "clock advanced past floor — flag flipped")
    }

    private func makeController(
        client: HeartbeatClientProtocol = FakeHeartbeatClient(),
        scheduler: FakeHeartbeatScheduler = FakeHeartbeatScheduler(),
        updateSink: HeartbeatUpdateSink? = nil
    ) -> HeartbeatController {
        HeartbeatController(
            client: client,
            identityStore: InstallationIdentityStore(
                directory: makeTempIdentityDirectory(),
                idProvider: { "inst_fixture" }
            ),
            environmentProvider: { .fixture },
            scheduler: scheduler,
            updateSink: updateSink
        )
    }

    private func makeTempIdentityDirectory() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-heartbeat-controller-\(UUID())", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    private func waitUntil(_ predicate: @escaping @MainActor () -> Bool) async -> Bool {
        for _ in 0..<50 {
            if predicate() {
                return true
            }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return false
    }
}

private final class FakeHeartbeatClient: HeartbeatClientProtocol, @unchecked Sendable {
    struct Call: Equatable {
        let baseURL: URL
        let token: String?
        let request: HeartbeatRequest
    }

    var calls: [Call] = []
    var nextResponse = HeartbeatResponse(
        serverTime: "2026-05-05T10:00:00.000Z",
        heartbeatIntervalSeconds: 3600,
        update: .noneAvailable
    )

    func sendHeartbeat(baseURL: URL, token: String?, request: HeartbeatRequest) async throws -> HeartbeatResponse {
        calls.append(Call(baseURL: baseURL, token: token, request: request))
        return nextResponse
    }
}

private final class SequencedHeartbeatClient: HeartbeatClientProtocol, @unchecked Sendable {
    typealias Call = FakeHeartbeatClient.Call

    private var results: [Result<HeartbeatResponse, Error>]
    private(set) var calls: [Call] = []

    init(results: [Result<HeartbeatResponse, Error>]) {
        self.results = results
    }

    func sendHeartbeat(baseURL: URL, token: String?, request: HeartbeatRequest) async throws -> HeartbeatResponse {
        calls.append(Call(baseURL: baseURL, token: token, request: request))
        guard !results.isEmpty else {
            return .fixture
        }
        return try results.removeFirst().get()
    }
}

private final class SuspendedHeartbeatClient: HeartbeatClientProtocol, @unchecked Sendable {
    private let state = SuspendedHeartbeatClientState()

    func waitUntilStarted() async {
        await state.waitUntilStarted()
    }

    func waitUntilCancelled() async -> Bool {
        await state.waitUntilCancelled()
    }

    func sendHeartbeat(baseURL: URL, token: String?, request: HeartbeatRequest) async throws -> HeartbeatResponse {
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Task {
                    await self.state.markStarted(continuation: continuation)
                }
            }
        } onCancel: {
            Task {
                await self.state.markCancelled()
            }
        }
    }
}

private actor SuspendedHeartbeatClientState {
    private var started = false
    private var cancelled = false
    private var pendingContinuation: CheckedContinuation<HeartbeatResponse, Error>?
    private var startedWaiters: [CheckedContinuation<Void, Never>] = []

    func markStarted(continuation: CheckedContinuation<HeartbeatResponse, Error>) {
        pendingContinuation = continuation
        started = true
        startedWaiters.forEach { $0.resume() }
        startedWaiters.removeAll()
    }

    func markCancelled() {
        cancelled = true
        pendingContinuation?.resume(throwing: CancellationError())
        pendingContinuation = nil
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { continuation in
            startedWaiters.append(continuation)
        }
    }

    func waitUntilCancelled() async -> Bool {
        for _ in 0..<50 {
            if cancelled {
                return true
            }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return cancelled
    }
}

private final class CancellationIgnoringHeartbeatClient: HeartbeatClientProtocol, @unchecked Sendable {
    private let state = CancellationIgnoringHeartbeatClientState()

    func sendHeartbeat(baseURL: URL, token: String?, request: HeartbeatRequest) async throws -> HeartbeatResponse {
        try await state.sendHeartbeat(
            call: FakeHeartbeatClient.Call(baseURL: baseURL, token: token, request: request)
        )
    }

    func waitUntilCallCount(_ expectedCount: Int) async {
        await state.waitUntilCallCount(expectedCount)
    }

    func rejectFirstRequest() async {
        await state.rejectFirstRequest()
    }

    func recordedCalls() async -> [FakeHeartbeatClient.Call] {
        await state.recordedCalls()
    }

    func waitForSettledTasks() async {
        for _ in 0..<20 {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
    }
}

private actor CancellationIgnoringHeartbeatClientState {
    private var calls: [FakeHeartbeatClient.Call] = []
    private var firstContinuation: CheckedContinuation<HeartbeatResponse, Error>?

    func sendHeartbeat(call: FakeHeartbeatClient.Call) async throws -> HeartbeatResponse {
        calls.append(call)
        if calls.count == 1 {
            return try await withCheckedThrowingContinuation { continuation in
                firstContinuation = continuation
            }
        }
        return HeartbeatResponse(
            serverTime: call.token == nil ? "old-fallback" : "new-endpoint",
            heartbeatIntervalSeconds: 3600,
            update: .noneAvailable
        )
    }

    func waitUntilCallCount(_ expectedCount: Int) async {
        for _ in 0..<50 {
            if calls.count >= expectedCount {
                return
            }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    func rejectFirstRequest() {
        firstContinuation?.resume(
            throwing: RemoteClientError.remoteError("MAC_UNAUTHORIZED", "Bad token")
        )
        firstContinuation = nil
    }

    func recordedCalls() -> [FakeHeartbeatClient.Call] {
        calls
    }
}

@MainActor
private final class FakeHeartbeatScheduler: HeartbeatScheduling {
    private var actions: [@MainActor @Sendable () -> Void] = []
    private(set) var scheduledDelays: [TimeInterval] = []
    private(set) var cancelCount = 0

    func schedule(after delay: TimeInterval, action: @escaping @MainActor @Sendable () -> Void) {
        scheduledDelays.append(delay)
        actions.append(action)
    }

    func cancel() {
        cancelCount += 1
        actions.removeAll()
    }

    func fireLast() {
        actions.last?()
    }
}

private final class ThrowingHeartbeatClient: HeartbeatClientProtocol, @unchecked Sendable {
    struct Failure: Error {}
    func sendHeartbeat(baseURL: URL, token: String?, request: HeartbeatRequest) async throws -> HeartbeatResponse {
        throw Failure()
    }
}

private final class FakeHeartbeatUpdateSink: HeartbeatUpdateSink {
    private(set) var updates: [HeartbeatUpdateInfo] = []

    func heartbeatDidFindUpdate(_ update: HeartbeatUpdateInfo) {
        updates.append(update)
    }
}

private extension HeartbeatEnvironment {
    static let fixture = HeartbeatEnvironment(
        appVersion: "0.1.0",
        buildNumber: "42",
        platform: "macos",
        arch: "arm64",
        channel: "stable",
        osVersion: "14.5",
        locale: "zh-Hans-CN",
        timezone: "Asia/Shanghai"
    )
}

private extension HeartbeatResponse {
    static let fixture = HeartbeatResponse(
        serverTime: "2026-05-05T10:00:00.000Z",
        heartbeatIntervalSeconds: 3600,
        update: .noneAvailable
    )
}

private extension SettingsModel.Remote {
    static var fixture: SettingsModel.Remote {
        SettingsModel.Remote(
            enabled: true,
            show: false,
            useDebugServer: false,
            deviceLabel: "Test Mac",
            macDeviceId: nil,
            macAccessToken: nil
        )
    }
}
