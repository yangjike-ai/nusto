// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

struct GrokBillingPeriod: Equatable, Sendable {
    let kind: String
    let usedPercentage: Double
    let startsAt: Date?
    let resetsAt: Date?
}

struct GrokBillingSnapshot: Equatable, Sendable {
    let periods: [GrokBillingPeriod]
    let observedAt: Date
    let isStale: Bool

    func markingStale() -> GrokBillingSnapshot {
        GrokBillingSnapshot(
            periods: periods,
            observedAt: observedAt,
            isStale: true
        )
    }
}

enum GrokBillingLoadState: Equatable, Sendable {
    case disabled
    case loading
    case available(GrokBillingSnapshot)
    case unauthenticated
    case unsupported
    case unavailable
    case stale(GrokBillingSnapshot)
}

enum GrokBillingProbeResult: Equatable, Sendable {
    case value(GrokBillingSnapshot)
    case unauthenticated
    case unsupported
    case unavailable
}

protocol GrokBillingProbing: Sendable {
    /// Implementations must use only the effective home for this generation
    /// and return a privacy-normalized projection (never a raw RPC object).
    func fetch(
        home: GrokHomeSelection,
        timeout: TimeInterval
    ) async throws -> GrokBillingProbeResult
}

/// Opt-in controller around the experimental Grok billing RPC.
///
/// It keeps at most one request in flight, caches only the normalized
/// percentage/period projection in memory, and discards any result whose home
/// generation changed while the request was running.
actor GrokBillingController {
    struct Policy: Equatable, Sendable {
        let hardTimeout: TimeInterval
        let freshTTL: TimeInterval
        let staleTTL: TimeInterval

        static let `default` = Policy(
            hardTimeout: 8,
            freshTTL: 5 * 60,
            staleTTL: 30 * 60
        )
    }

    private struct Cached {
        let generation: UUID
        let snapshot: GrokBillingSnapshot
    }

    private struct RetiringRequest {
        let id: UUID
        let task: Task<RequestResult, Never>
    }

    private enum RequestResult: Sendable {
        case probe(GrokBillingProbeResult)
        case cancelled
    }

    private let probe: any GrokBillingProbing
    private let policy: Policy
    private let now: @Sendable () -> Date

    private var enabled = false
    private var home: GrokHomeSelection?
    private var state: GrokBillingLoadState = .disabled
    private var cache: Cached?
    private var requestID: UUID?
    private var inFlight: Task<RequestResult, Never>?
    private var retiringRequest: RetiringRequest?

    init(
        probe: any GrokBillingProbing = GrokStdioBillingProbe(),
        policy: Policy = .default,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.probe = probe
        self.policy = policy
        self.now = now
    }

    func configure(enabled: Bool, home: GrokHomeSelection?) {
        let generationChanged = self.home?.generation != home?.generation
        let enabledChanged = self.enabled != enabled
        if generationChanged || enabledChanged {
            retireInFlightRequest()
        }
        if generationChanged {
            cache = nil
        }

        self.enabled = enabled
        self.home = home
        if !enabled {
            cache = nil
            state = .disabled
        } else if home == nil {
            state = .unavailable
        } else if generationChanged || enabledChanged {
            state = .loading
        }
    }

    func currentState() -> GrokBillingLoadState {
        state
    }

    @discardableResult
    func refresh(force: Bool = false) async -> GrokBillingLoadState {
        await drainRetiringRequests()
        guard !Task.isCancelled else { return state }
        guard enabled else {
            state = .disabled
            return state
        }
        guard let home else {
            state = .unavailable
            return state
        }

        if !force,
           let cache,
           cache.generation == home.generation,
           now().timeIntervalSince(cache.snapshot.observedAt) < policy.freshTTL {
            state = .available(cache.snapshot)
            return state
        }

        if let inFlight, let requestID {
            let result = await inFlight.value
            return finish(
                result,
                requestID: requestID,
                generation: home.generation
            )
        }

        state = .loading
        let nextRequestID = UUID()
        requestID = nextRequestID
        let timeout = policy.hardTimeout
        let task = Task<RequestResult, Never> { [probe] in
            do {
                return RequestResult.probe(
                    try await probe.fetch(home: home, timeout: timeout)
                )
            } catch is CancellationError {
                return RequestResult.cancelled
            } catch {
                return RequestResult.probe(.unavailable)
            }
        }
        inFlight = task
        let result = await task.value
        return finish(
            result,
            requestID: nextRequestID,
            generation: home.generation
        )
    }

    func cancel() async {
        retireInFlightRequest()
        await drainRetiringRequests()
        if enabled {
            if let generation = home?.generation,
               let cached = staleCandidate(for: generation) {
                state = .stale(cached)
            } else {
                cache = nil
                state = .unavailable
            }
        }
    }

    private func retireInFlightRequest() {
        guard let task = inFlight, let id = requestID else {
            inFlight = nil
            requestID = nil
            return
        }
        task.cancel()
        let previousBarrier = retiringRequest
        let retirement = Task<RequestResult, Never> {
            if let previousBarrier {
                _ = await previousBarrier.task.value
            }
            return await task.value
        }
        retiringRequest = RetiringRequest(id: id, task: retirement)
        inFlight = nil
        requestID = nil
    }

    private func drainRetiringRequests() async {
        while let retirement = retiringRequest {
            _ = await retirement.task.value
            if retiringRequest?.id == retirement.id {
                retiringRequest = nil
            }
        }
    }

    private func finish(
        _ result: RequestResult,
        requestID completedRequestID: UUID,
        generation: UUID
    ) -> GrokBillingLoadState {
        guard requestID == completedRequestID else { return state }
        inFlight = nil
        requestID = nil
        guard enabled, home?.generation == generation else { return state }

        switch result {
        case .cancelled:
            return state
        case .probe(.value(let snapshot)):
            let fresh = GrokBillingSnapshot(
                periods: snapshot.periods,
                observedAt: snapshot.observedAt,
                isStale: false
            )
            cache = Cached(generation: generation, snapshot: fresh)
            state = .available(fresh)
        case .probe(.unauthenticated):
            cache = nil
            state = .unauthenticated
        case .probe(.unsupported):
            cache = nil
            state = .unsupported
        case .probe(.unavailable):
            if let cached = staleCandidate(for: generation) {
                state = .stale(cached)
            } else {
                cache = nil
                state = .unavailable
            }
        }
        return state
    }

    private func staleCandidate(for generation: UUID) -> GrokBillingSnapshot? {
        guard let cache,
              cache.generation == generation,
              now().timeIntervalSince(cache.snapshot.observedAt) <= policy.staleTTL
        else { return nil }
        return cache.snapshot.markingStale()
    }
}
