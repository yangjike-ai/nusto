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

import XCTest
@testable import Nusto

final class AtlasRefreshCoordinatorTests: XCTestCase {
    func testOneHundredRequestsRunCurrentPlusOneCoalescedRerun() async {
        let coordinator = AtlasRefreshCoordinator(debounce: .zero)
        let gate = SuspendedFirstOperation()

        let first = Task {
            await coordinator.request(generation: 0) { generation in
                await gate.run(generation: generation)
            }
        }
        await gate.waitUntilExecutionCount(1)

        for generation in 1..<100 {
            await coordinator.request(generation: UInt64(generation)) { requestedGeneration in
                await gate.run(generation: requestedGeneration)
            }
        }

        await gate.releaseFirst()
        _ = await first.value

        let executionCount = await gate.executionCount
        let generations = await gate.generations
        XCTAssertEqual(executionCount, 2)
        XCTAssertEqual(generations, [0, 99])
    }

    func testCancellingLeadingRequesterDoesNotLoseCoalescedRerun() async {
        let coordinator = AtlasRefreshCoordinator(debounce: .zero)
        let gate = SuspendedFirstOperation()

        let first = Task {
            await coordinator.request(generation: 1) { generation in
                await gate.run(generation: generation)
            }
        }
        await gate.waitUntilExecutionCount(1)
        first.cancel()

        await coordinator.request(generation: 2) { generation in
            await gate.run(generation: generation)
        }
        await gate.releaseFirst()
        _ = await first.value

        let executionCount = await gate.executionCount
        let generations = await gate.generations
        let cancellationStates = await gate.cancellationStates
        XCTAssertEqual(executionCount, 2)
        XCTAssertEqual(generations, [1, 2])
        XCTAssertEqual(cancellationStates, [false, false])
    }

    func testOlderPendingGenerationCannotReplaceNewerPendingGeneration() async {
        let coordinator = AtlasRefreshCoordinator(debounce: .zero)
        let gate = SuspendedFirstOperation()

        let first = Task {
            await coordinator.request(generation: 0) { generation in
                await gate.run(generation: generation)
            }
        }
        await gate.waitUntilExecutionCount(1)

        await coordinator.request(generation: 2) { generation in
            await gate.run(generation: generation)
        }
        await coordinator.request(generation: 1) { generation in
            await gate.run(generation: generation)
        }

        await gate.releaseFirst()
        _ = await first.value

        let generations = await gate.generations
        XCTAssertEqual(generations, [0, 2])
    }

    func testOlderGenerationCannotQueueBehindNewerActiveGeneration() async {
        let coordinator = AtlasRefreshCoordinator(debounce: .zero)
        let gate = SuspendedFirstOperation()

        let first = Task {
            await coordinator.request(generation: 2) { generation in
                await gate.run(generation: generation)
            }
        }
        await gate.waitUntilExecutionCount(1)

        await coordinator.request(generation: 1) { generation in
            await gate.run(generation: generation)
        }
        await gate.releaseFirst()
        _ = await first.value

        let generations = await gate.generations
        XCTAssertEqual(generations, [2])
    }

    func testEqualGenerationQueuesOneSameScopeRerun() async {
        let coordinator = AtlasRefreshCoordinator(debounce: .zero)
        let gate = SuspendedFirstOperation()

        let first = Task {
            await coordinator.request(generation: 2) { generation in
                await gate.run(generation: generation)
            }
        }
        await gate.waitUntilExecutionCount(1)

        await coordinator.request(generation: 2) { generation in
            await gate.run(generation: generation)
        }
        await gate.releaseFirst()
        _ = await first.value

        let generations = await gate.generations
        XCTAssertEqual(generations, [2, 2])
    }

    func testRejectedStaleIdleRequestCanFinishRefreshActivity() async {
        let coordinator = AtlasRefreshCoordinator(debounce: .zero)
        let gate = SuspendedFirstOperation()
        var activity = AtlasRefreshActivity()

        let acceptedRequest = activity.beginRequest()
        let first = Task {
            await coordinator.request(generation: 2) { generation in
                await gate.run(generation: generation)
            }
        }
        await gate.waitUntilExecutionCount(1)
        await gate.releaseFirst()
        _ = await first.value
        activity.markProcessed(acceptedRequest)

        let rejectedRequest = activity.beginRequest()
        let result = await coordinator.request(generation: 1) { generation in
            await gate.run(generation: generation)
        }

        XCTAssertEqual(result, .rejected)
        activity.markProcessed(rejectedRequest)
        let isIdle = await coordinator.isIdle()
        let executionCount = await gate.executionCount
        XCTAssertTrue(activity.shouldClearScanning(didDrain: isIdle))
        XCTAssertEqual(executionCount, 1)
    }
}

@MainActor
final class MemoryStoreGenerationTests: XCTestCase {
    func testOldDrainCompletionCannotClearScanningAfterNewDrainStarts() {
        var activity = AtlasRefreshActivity()
        let oldRequest = activity.beginRequest()
        activity.markProcessed(oldRequest)

        let newRequest = activity.beginRequest()

        XCTAssertFalse(activity.shouldClearScanning(didDrain: true))
        activity.markProcessed(newRequest)
        XCTAssertTrue(activity.shouldClearScanning(didDrain: true))
    }

    func testLatestFoldedRerunAllowsDrainLeaderToClearScanning() {
        var activity = AtlasRefreshActivity()
        let leader = activity.beginRequest()
        let foldedRerun = activity.beginRequest()

        activity.markProcessed(leader)
        activity.markProcessed(foldedRerun)

        XCTAssertTrue(activity.shouldClearScanning(didDrain: true))
    }

    func testScopeChangeRejectsCompletedOldGeneration() async {
        let gate = SuspendedScanner()
        let layoutDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-atlas-layout-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: layoutDirectory) }
        let store = MemoryStore(
            scanOperation: { scope in await gate.scan(scope: scope) },
            layoutStore: LayoutPersistence(directory: layoutDirectory),
            startsBackgroundServices: false
        )
        store.seedFromDemo()
        let trustedNodeCount = store.nodes.count
        XCTAssertGreaterThan(trustedNodeCount, 0)

        let first = Task { await store.refresh() }
        await gate.waitUntilExecutionCount(1)

        var nextScope = store.scope
        nextScope.enabledSources[.global] = false
        store.scope = nextScope
        let second = Task { await store.refresh() }
        await second.value

        await gate.releaseFirst()
        await gate.waitUntilExecutionCount(2)

        XCTAssertEqual(store.nodes.count, trustedNodeCount)

        await gate.releaseSecond()
        await first.value
        XCTAssertTrue(store.nodes.isEmpty)
        XCTAssertFalse(store.isScanning)
    }
}

private actor SuspendedFirstOperation {
    private(set) var executionCount = 0
    private(set) var generations: [UInt64] = []
    private(set) var cancellationStates: [Bool] = []
    private var firstRelease: CheckedContinuation<Void, Never>?
    private var countWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func run(generation: UInt64) async {
        executionCount += 1
        generations.append(generation)
        cancellationStates.append(Task.isCancelled)
        resumeSatisfiedCountWaiters()
        guard executionCount == 1 else { return }
        await withCheckedContinuation { continuation in
            firstRelease = continuation
        }
    }

    func waitUntilExecutionCount(_ expected: Int) async {
        if executionCount >= expected { return }
        await withCheckedContinuation { continuation in
            countWaiters.append((expected, continuation))
        }
    }

    func releaseFirst() {
        firstRelease?.resume()
        firstRelease = nil
    }

    private func resumeSatisfiedCountWaiters() {
        let ready = countWaiters.filter { executionCount >= $0.0 }
        countWaiters.removeAll { executionCount >= $0.0 }
        ready.forEach { $0.1.resume() }
    }
}

private actor SuspendedScanner {
    private var executionCount = 0
    private var releases: [Int: CheckedContinuation<Void, Never>] = [:]
    private var countWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func scan(scope: AtlasScanInput) async -> [MemoryNode] {
        executionCount += 1
        let current = executionCount
        resumeSatisfiedCountWaiters()
        await withCheckedContinuation { continuation in
            releases[current] = continuation
        }
        return []
    }

    func waitUntilExecutionCount(_ expected: Int) async {
        if executionCount >= expected { return }
        await withCheckedContinuation { continuation in
            countWaiters.append((expected, continuation))
        }
    }

    func releaseFirst() {
        releases.removeValue(forKey: 1)?.resume()
    }

    func releaseSecond() {
        releases.removeValue(forKey: 2)?.resume()
    }

    private func resumeSatisfiedCountWaiters() {
        let ready = countWaiters.filter { executionCount >= $0.0 }
        countWaiters.removeAll { executionCount >= $0.0 }
        ready.forEach { $0.1.resume() }
    }
}
