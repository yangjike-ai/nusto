// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
// Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import Foundation

/// MainActor-owned request/processing epochs for `MemoryStore.isScanning`.
/// A drain leader may clear the flag only after the newest requested operation
/// has actually run; a newer drain therefore invalidates an older completion.
struct AtlasRefreshActivity {
    private var nextRequestID: UInt64 = 0
    private var latestRequestedID: UInt64 = 0
    private var latestProcessedID: UInt64 = 0

    mutating func beginRequest() -> UInt64 {
        nextRequestID &+= 1
        latestRequestedID = nextRequestID
        return nextRequestID
    }

    mutating func markProcessed(_ requestID: UInt64) {
        latestProcessedID = max(latestProcessedID, requestID)
    }

    func shouldClearScanning(didDrain: Bool) -> Bool {
        didDrain && latestProcessedID == latestRequestedID
    }
}

enum AtlasRefreshRequestResult: Equatable {
    case drained
    case coalesced
    case rejected
}

/// Debounces Atlas refreshes and keeps at most one current build plus one
/// latest coalesced rerun. The actor owns all burst state, so callers never
/// start overlapping scans.
actor AtlasRefreshCoordinator {
    typealias Operation = @Sendable (UInt64) async -> Void

    private let debounce: Duration
    private var drainTask: Task<Void, Never>?
    private var pending: (generation: UInt64, operation: Operation)?
    private var highestAcceptedGeneration: UInt64?

    init(debounce: Duration = .milliseconds(300)) {
        self.debounce = debounce
    }

    /// Reports whether this request drained, joined, or was rejected by the
    /// monotonic generation guard.
    @discardableResult
    func request(
        generation: UInt64,
        operation: @escaping Operation
    ) async -> AtlasRefreshRequestResult {
        if let highestAcceptedGeneration, generation < highestAcceptedGeneration {
            return .rejected
        }
        highestAcceptedGeneration = generation

        if drainTask != nil {
            if let pending, generation < pending.generation { return .rejected }
            pending = (generation, operation)
            return .coalesced
        }

        pending = (generation, operation)
        let task = Task { await self.drain() }
        drainTask = task
        await task.value
        return .drained
    }

    func isIdle() -> Bool { drainTask == nil }

    /// The coordinator owns this unstructured task so cancellation of the
    /// request that started a run cannot poison a later coalesced operation.
    private func drain() async {
        while let next = pending {
            pending = nil
            // Cancellation of the caller must not strand actor state or
            // discard an already-coalesced rerun.
            try? await Task<Never, Never>.sleep(for: debounce)
            await next.1(next.0)
        }
        drainTask = nil
    }
}
