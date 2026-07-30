import Foundation
import XCTest
@testable import Nusto

final class GrokBillingControllerTests: XCTestCase {
    func testDisabledNeverStartsProbe() async throws {
        let probe = RecordingGrokBillingProbe(result: .unavailable)
        let controller = GrokBillingController(probe: probe)
        let home = makeHome()
        await controller.configure(enabled: false, home: home)

        let state = await controller.refresh()
        let callCount = await probe.callCount()
        XCTAssertEqual(state, .disabled)
        XCTAssertEqual(callCount, 0)
    }

    func testReenablingSameHomeTransitionsToLoadingAndDropsCache() async {
        let now = Date()
        let snapshot = sampleSnapshot(at: now)
        let probe = RecordingGrokBillingProbe(result: .value(snapshot))
        let controller = GrokBillingController(probe: probe)
        let home = makeHome()
        await controller.configure(enabled: true, home: home)
        _ = await controller.refresh()

        await controller.configure(enabled: false, home: home)
        let disabled = await controller.currentState()
        await controller.configure(enabled: true, home: home)
        let reenabled = await controller.currentState()
        _ = await controller.refresh()
        let callCount = await probe.callCount()

        XCTAssertEqual(disabled, .disabled)
        XCTAssertEqual(reenabled, .loading)
        XCTAssertEqual(callCount, 2, "turning the opt-in off must discard its memory cache")
    }

    func testConcurrentRefreshesShareSingleInFlightRequest() async throws {
        let now = Date()
        let snapshot = sampleSnapshot(at: now)
        let probe = RecordingGrokBillingProbe(
            result: .value(snapshot),
            delay: .milliseconds(80)
        )
        let controller = GrokBillingController(probe: probe)
        await controller.configure(enabled: true, home: makeHome())

        async let first = controller.refresh(force: true)
        async let second = controller.refresh(force: true)
        let states = await [first, second]

        XCTAssertEqual(states, [.available(snapshot), .available(snapshot)])
        let callCount = await probe.callCount()
        let maximumConcurrentCalls = await probe.maximumConcurrentCalls()
        XCTAssertEqual(callCount, 1)
        XCTAssertEqual(maximumConcurrentCalls, 1)
    }

    func testFreshCacheAvoidsProbeAndFailureUsesShortLivedStaleCache() async {
        let clock = MutableGrokBillingClock(Date())
        let first = sampleSnapshot(at: clock.value)
        let probe = SequencedGrokBillingProbe(results: [.value(first), .unavailable])
        let controller = GrokBillingController(
            probe: probe,
            policy: .init(hardTimeout: 1, freshTTL: 60, staleTTL: 300),
            now: { clock.value }
        )
        await controller.configure(enabled: true, home: makeHome())

        let firstRefresh = await controller.refresh()
        let cachedRefresh = await controller.refresh()
        let callCountAfterCache = await probe.callCount()
        XCTAssertEqual(firstRefresh, .available(first))
        XCTAssertEqual(cachedRefresh, .available(first))
        XCTAssertEqual(callCountAfterCache, 1)

        clock.value = clock.value.addingTimeInterval(61)
        let staleRefresh = await controller.refresh()
        let callCountAfterFailure = await probe.callCount()
        XCTAssertEqual(staleRefresh, .stale(first.markingStale()))
        XCTAssertEqual(callCountAfterFailure, 2)
    }

    func testHomeGenerationChangeCancelsAndDiscardsOldResult() async throws {
        let gate = GrokBillingProbeGate()
        let probe = GatedGrokBillingProbe(
            gate: gate,
            result: .value(sampleSnapshot(at: Date()))
        )
        let controller = GrokBillingController(probe: probe)
        let firstHome = makeHome(generation: UUID())
        let secondHome = makeHome(generation: UUID())
        await controller.configure(enabled: true, home: firstHome)

        let refresh = Task { await controller.refresh(force: true) }
        await gate.waitUntilStarted()
        await controller.configure(enabled: true, home: secondHome)
        await gate.release()
        _ = await refresh.value

        let currentState = await controller.currentState()
        let generations = await probe.generations()
        XCTAssertEqual(currentState, .loading)
        XCTAssertEqual(generations, [firstHome.generation])
    }

    func testHomeChangeDrainsCancellationResistantProbeBeforeStartingNext() async throws {
        let gate = GrokBillingProbeGate()
        let snapshot = sampleSnapshot(at: Date())
        let probe = GatedGrokBillingProbe(gate: gate, result: .value(snapshot))
        let controller = GrokBillingController(probe: probe)
        let firstHome = makeHome(generation: UUID())
        let secondHome = makeHome(generation: UUID())
        await controller.configure(enabled: true, home: firstHome)

        let firstRefresh = Task { await controller.refresh(force: true) }
        await gate.waitUntilStarted()
        await controller.configure(enabled: true, home: secondHome)
        let secondRefresh = Task { await controller.refresh(force: true) }
        try await Task.sleep(for: .milliseconds(50))

        let generationsBeforeRelease = await probe.generations()
        let maximumBeforeRelease = await probe.maximumConcurrentCalls()
        XCTAssertEqual(generationsBeforeRelease, [firstHome.generation])
        XCTAssertEqual(maximumBeforeRelease, 1)

        await gate.release()
        _ = await firstRefresh.value
        let secondState = await secondRefresh.value
        let generations = await probe.generations()
        let maximumConcurrentCalls = await probe.maximumConcurrentCalls()
        XCTAssertEqual(secondState, .available(snapshot))
        XCTAssertEqual(
            generations,
            [firstHome.generation, secondHome.generation]
        )
        XCTAssertEqual(maximumConcurrentCalls, 1)
    }

    func testTypedFailureStatesDoNotExposeRawDetails() async {
        for (result, expected) in [
            (GrokBillingProbeResult.unauthenticated, GrokBillingLoadState.unauthenticated),
            (.unsupported, .unsupported),
            (.unavailable, .unavailable),
        ] {
            let controller = GrokBillingController(
                probe: RecordingGrokBillingProbe(result: result)
            )
            await controller.configure(enabled: true, home: makeHome())
            let state = await controller.refresh()
            XCTAssertEqual(state, expected)
        }
    }

    private func makeHome(generation: UUID = UUID()) -> GrokHomeSelection {
        GrokHomeSelection(
            url: URL(fileURLWithPath: "/private/tmp/nusto-grok-test-home"),
            source: .settingsOverride,
            generation: generation
        )
    }

    private func sampleSnapshot(at date: Date) -> GrokBillingSnapshot {
        GrokBillingSnapshot(
            periods: [
                GrokBillingPeriod(
                    kind: "weekly",
                    usedPercentage: 42,
                    startsAt: date.addingTimeInterval(-60),
                    resetsAt: date.addingTimeInterval(60)
                ),
            ],
            observedAt: date,
            isStale: false
        )
    }
}

private actor RecordingGrokBillingProbe: GrokBillingProbing {
    let result: GrokBillingProbeResult
    let delay: Duration?
    private var calls = 0
    private var active = 0
    private var maximumActive = 0

    init(result: GrokBillingProbeResult, delay: Duration? = nil) {
        self.result = result
        self.delay = delay
    }

    func fetch(home: GrokHomeSelection, timeout: TimeInterval) async throws
        -> GrokBillingProbeResult {
        calls += 1
        active += 1
        maximumActive = max(maximumActive, active)
        defer { active -= 1 }
        if let delay {
            try await Task.sleep(for: delay)
        }
        return result
    }

    func callCount() -> Int { calls }
    func maximumConcurrentCalls() -> Int { maximumActive }
}

private actor SequencedGrokBillingProbe: GrokBillingProbing {
    private var results: [GrokBillingProbeResult]
    private var calls = 0

    init(results: [GrokBillingProbeResult]) {
        self.results = results
    }

    func fetch(home: GrokHomeSelection, timeout: TimeInterval) async throws
        -> GrokBillingProbeResult {
        calls += 1
        return results.removeFirst()
    }

    func callCount() -> Int { calls }
}

private final class MutableGrokBillingClock: @unchecked Sendable {
    var value: Date
    init(_ value: Date) { self.value = value }
}

private actor GrokBillingProbeGate {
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

private actor GatedGrokBillingProbe: GrokBillingProbing {
    let gate: GrokBillingProbeGate
    let result: GrokBillingProbeResult
    private var observedGenerations: [UUID] = []
    private var active = 0
    private var maximumActive = 0

    init(gate: GrokBillingProbeGate, result: GrokBillingProbeResult) {
        self.gate = gate
        self.result = result
    }

    func fetch(home: GrokHomeSelection, timeout: TimeInterval) async throws
        -> GrokBillingProbeResult {
        observedGenerations.append(home.generation)
        active += 1
        maximumActive = max(maximumActive, active)
        defer { active -= 1 }
        await gate.markStartedAndWait()
        return result
    }

    func generations() -> [UUID] { observedGenerations }
    func maximumConcurrentCalls() -> Int { maximumActive }
}
