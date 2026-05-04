// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation
import Combine
import os

@MainActor
final class QuotaPoller: ObservableObject {
    @Published private(set) var snapshot: QuotaSnapshot = .empty

    /// Reasons we'd kick off a `refresh()`. Used only by the diagnostic log
    /// so we can tell from Console why the snapshot did/didn't update.
    private enum RefreshTrigger: String {
        case initial, fsevents, timer
    }

    private static let log = Logger(subsystem: "app.nusto", category: "quota")

    // FSEventStreamRef and Timer are non-Sendable but safe to invalidate
    // from any thread; mark as nonisolated(unsafe) so the nonisolated deinit
    // can read them under Swift 6 strict concurrency.
    nonisolated(unsafe) private var fsStream: FSEventStreamRef?
    nonisolated(unsafe) private var pollTimer: Timer?

    init() {
        refresh(reason: .initial)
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

    func refresh() { refresh(reason: .timer) }

    private func refresh(reason: RefreshTrigger) {
        let claudePath = ClaudeUsageReader.defaultCacheURL.path
        let claudeFallbackPath = ClaudeUsageReader.openIslandFallbackURL.path
        let codexRoot = CodexUsageReader.defaultRootURL.path
        let fm = FileManager.default
        let claudeExists = fm.fileExists(atPath: claudePath)
        let claudeFallbackExists = fm.fileExists(atPath: claudeFallbackPath)
        let codexExists = fm.fileExists(atPath: codexRoot)

        var claude: ClaudeUsageSnapshot? = nil
        var claudeError: Error? = nil
        do { claude = try ClaudeUsageReader.load() } catch { claudeError = error }

        var codex: CodexUsageSnapshot? = nil
        var codexError: Error? = nil
        do { codex = try CodexUsageReader.load() } catch { codexError = error }

        let next = QuotaSnapshot(claude: claude, codex: codex, capturedAt: Date())
        let changed = next != snapshot
        snapshot = next

        Self.log.debug(
            """
            refresh trigger=\(reason.rawValue, privacy: .public) \
            claudeFile=\(claudeExists ? "yes" : (claudeFallbackExists ? "fallback" : "missing"), privacy: .public) \
            claudeLoaded=\(claude != nil ? "yes" : "no", privacy: .public) \
            claudeErr=\(claudeError.map { "\($0)" } ?? "-", privacy: .public) \
            codexDir=\(codexExists ? "yes" : "missing", privacy: .public) \
            codexLoaded=\(codex != nil ? "yes" : "no", privacy: .public) \
            codexErr=\(codexError.map { "\($0)" } ?? "-", privacy: .public) \
            snapshotChanged=\(changed ? "yes" : "no", privacy: .public)
            """
        )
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
            QuotaPoller.log.debug("fsevents fired count=\(count, privacy: .public)")
            Task { @MainActor in unmanagedSelf.refresh(reason: .fsevents) }
        }

        let flags: UInt32 = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault, callback, &ctx,
            paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.5, flags
        ) else {
            Self.log.error("FSEventStreamCreate failed")
            return
        }

        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.fsStream = stream
        Self.log.debug("fsevents watching /tmp + ~/.codex/sessions")
    }

    private func startTimer() {
        pollTimer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh(reason: .timer) }
        }
    }
}
