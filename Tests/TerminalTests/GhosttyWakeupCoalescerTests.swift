// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

@MainActor
final class GhosttyWakeupCoalescerTests: XCTestCase {
    func testBurstSchedulesOneTickForTheTurn() {
        let scheduler = TestScheduler()
        var ticks = 0
        let coalescer = GhosttyWakeupCoalescer(
            schedule: scheduler.schedule,
            tick: { ticks += 1 }
        )

        for _ in 0..<100 {
            coalescer.request()
        }

        XCTAssertEqual(scheduler.pendingCount, 1)
        scheduler.drainTurn()
        XCTAssertEqual(ticks, 1)
        XCTAssertEqual(scheduler.pendingCount, 0)
    }

    func testReentrantRequestSchedulesExactlyOneTickForNextTurn() {
        let scheduler = TestScheduler()
        var ticks = 0
        var coalescer: GhosttyWakeupCoalescer!
        coalescer = GhosttyWakeupCoalescer(
            schedule: scheduler.schedule,
            tick: {
                ticks += 1
                if ticks == 1 {
                    for _ in 0..<100 {
                        coalescer.request()
                    }
                }
            }
        )

        coalescer.request()
        scheduler.drainTurn()

        XCTAssertEqual(ticks, 1, "a reentrant wakeup must never tick recursively")
        XCTAssertEqual(scheduler.pendingCount, 1)

        scheduler.drainTurn()
        XCTAssertEqual(ticks, 2, "the reentrant wakeup must not be lost")
        XCTAssertEqual(scheduler.pendingCount, 0)
    }

    func testScheduledClosureDoesNothingAfterCoalescerDeallocation() {
        let scheduler = TestScheduler()
        var ticks = 0
        weak var weakCoalescer: GhosttyWakeupCoalescer?

        do {
            var coalescer: GhosttyWakeupCoalescer? = GhosttyWakeupCoalescer(
                schedule: scheduler.schedule,
                tick: { ticks += 1 }
            )
            weakCoalescer = coalescer
            coalescer?.request()
            coalescer = nil
        }

        XCTAssertNil(weakCoalescer, "the scheduled closure must not retain the coalescer")
        XCTAssertEqual(scheduler.pendingCount, 1)
        scheduler.drainTurn()
        XCTAssertEqual(ticks, 0)
    }
}

@MainActor
private final class TestScheduler {
    typealias Work = @MainActor @Sendable () -> Void
    private var pending: [Work] = []

    var pendingCount: Int { pending.count }

    func schedule(_ work: @escaping Work) {
        pending.append(work)
    }

    func drainTurn() {
        let currentTurn = pending
        pending.removeAll()
        currentTurn.forEach { $0() }
    }
}
