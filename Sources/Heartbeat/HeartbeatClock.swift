// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later. See LICENSE.

import Foundation

/// Abstraction over wall-clock and sleep, so tests can step time deterministically.
@MainActor
protocol HeartbeatClock: AnyObject {
    func now() -> Date
    func sleep(seconds: TimeInterval) async
}

@MainActor
final class LiveHeartbeatClock: HeartbeatClock {
    func now() -> Date { Date() }

    func sleep(seconds: TimeInterval) async {
        let nanos = max(0, seconds) * 1_000_000_000
        try? await Task.sleep(nanoseconds: UInt64(nanos))
    }
}
