// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

@MainActor
final class ContextStaleSchedulerTests: XCTestCase {
    func testScheduleFiresOnceAtDeadline() async {
        let scheduler = ContextStaleScheduler()
        var calls = 0
        scheduler.schedule(after: .milliseconds(20)) { calls += 1 }

        try? await Task.sleep(for: .milliseconds(60))

        XCTAssertEqual(calls, 1)
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(calls, 1, "deadline must not become a repeating heartbeat")
    }

    func testRescheduleCancelsOldDeadline() async {
        let scheduler = ContextStaleScheduler()
        var calls = 0
        scheduler.schedule(after: .milliseconds(20)) { calls += 1 }
        scheduler.schedule(after: .milliseconds(70)) { calls += 1 }

        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(calls, 0, "cancelled task must not call the stale closure")
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(calls, 1)
    }

    func testCancelPreventsCallback() async {
        let scheduler = ContextStaleScheduler()
        var calls = 0
        scheduler.schedule(after: .milliseconds(20)) { calls += 1 }
        scheduler.cancel()

        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(calls, 0)
    }

    func testDeinitImmediatelyCancelsDeadlineAndSuppressesCallback() async {
        var calls = 0
        weak var weakScheduler: ContextStaleScheduler?

        do {
            var scheduler: ContextStaleScheduler? = ContextStaleScheduler()
            weakScheduler = scheduler
            scheduler?.schedule(after: .seconds(10)) { calls += 1 }
            scheduler = nil
        }

        XCTAssertNil(weakScheduler, "the scheduled task must not retain its scheduler")
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(calls, 0)
    }
}
