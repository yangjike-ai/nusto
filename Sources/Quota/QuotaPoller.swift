// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation
import Combine

@MainActor
final class QuotaPoller: ObservableObject {
    @Published private(set) var snapshot: QuotaSnapshot = .empty

    // FSEventStreamRef and Timer are non-Sendable but safe to invalidate
    // from any thread; mark as nonisolated(unsafe) so the nonisolated deinit
    // can read them under Swift 6 strict concurrency.
    nonisolated(unsafe) private var fsStream: FSEventStreamRef?
    nonisolated(unsafe) private var pollTimer: Timer?

    init() {
        refresh()
        startWatching()
        startTimer()
    }

    deinit {
        if let s = fsStream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
        }
        pollTimer?.invalidate()
    }

    func refresh() {
        let claude = (try? ClaudeUsageReader.load()) ?? nil
        let codex = (try? CodexUsageReader.load()) ?? nil
        snapshot = QuotaSnapshot(claude: claude, codex: codex, capturedAt: Date())
    }

    private func startWatching() {
        let paths = [
            "/tmp",
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".codex/sessions").path
        ] as CFArray

        var ctx = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, count, _, _, _ in
            guard let info else { return }
            let unmanagedSelf = Unmanaged<QuotaPoller>.fromOpaque(info).takeUnretainedValue()
            Task { @MainActor in unmanagedSelf.refresh() }
        }

        let flags: UInt32 = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault, callback, &ctx,
            paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.5, flags
        ) else { return }

        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.fsStream = stream
    }

    private func startTimer() {
        pollTimer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }
}
