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

/// Debounces Atlas refreshes and keeps at most one current build plus one
/// latest coalesced rerun. The actor owns all burst state, so callers never
/// start overlapping scans.
actor AtlasRefreshCoordinator {
    typealias Operation = @Sendable (UInt64) async -> Void

    private let debounce: Duration
    private var running = false
    private var pending: (generation: UInt64, operation: Operation)?

    init(debounce: Duration = .milliseconds(300)) {
        self.debounce = debounce
    }

    /// Returns `true` to the request that drained the run. Requests folded
    /// into an active run return `false` after replacing the pending rerun.
    @discardableResult
    func request(generation: UInt64, operation: @escaping Operation) async -> Bool {
        if running {
            pending = (generation, operation)
            return false
        }

        running = true
        var next = (generation, operation)
        repeat {
            pending = nil
            // Cancellation of the caller must not strand actor state or
            // discard an already-coalesced rerun.
            try? await Task<Never, Never>.sleep(for: debounce)
            await next.1(next.0)
            guard let rerun = pending else { break }
            next = rerun
        } while true
        running = false
        return true
    }
}
