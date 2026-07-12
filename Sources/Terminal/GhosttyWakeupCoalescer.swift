// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

@MainActor
final class GhosttyWakeupCoalescer {
    typealias Scheduler = (@escaping @MainActor @Sendable () -> Void) -> Void

    private var scheduled = false
    private let schedule: Scheduler
    private let tick: @MainActor () -> Void

    init(
        schedule: @escaping Scheduler = { work in
            DispatchQueue.main.async { work() }
        },
        tick: @escaping @MainActor () -> Void
    ) {
        self.schedule = schedule
        self.tick = tick
    }

    func request() {
        guard !scheduled else { return }
        scheduled = true
        schedule { [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.tick()
        }
    }
}
