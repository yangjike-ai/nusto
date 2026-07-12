// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

@MainActor
final class ContextStaleScheduler {
    private var task: Task<Void, Never>?
    #if PERFORMANCE_HARNESS
    private(set) var performanceDeadlineFireCount = 0
    #endif

    func schedule(
        after duration: Duration = .seconds(5),
        markStale: @escaping @MainActor () -> Void
    ) {
        task?.cancel()
        task = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: duration)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.task = nil
            #if PERFORMANCE_HARNESS
            self?.performanceDeadlineFireCount = min(
                (self?.performanceDeadlineFireCount ?? 0) + 1,
                16
            )
            #endif
            markStale()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    deinit {
        task?.cancel()
    }
}
