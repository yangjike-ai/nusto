// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Combine
import Foundation
import os

enum QuotaLoadStatus: Equatable, Sendable {
    case loading
    case available
    case unavailable
    case stale(message: String)

    var isUnknown: Bool {
        switch self {
        case .loading, .stale: true
        case .available, .unavailable: false
        }
    }
}

@MainActor
final class QuotaPoller: ObservableObject {
    @Published private(set) var snapshot: QuotaSnapshot = .empty
    @Published private(set) var status: QuotaLoadStatus = .loading
    private(set) var lastCheckedAt: Date?

    private enum RefreshTrigger: String {
        case initial, fsevents, timer
    }

    private static let log = Logger(subsystem: "app.nusto", category: "quota")
    private let loader: QuotaSnapshotLoader
    private let eventFilter: QuotaEventFilter

    nonisolated(unsafe) private var fsStream: FSEventStreamRef?
    nonisolated(unsafe) private var pollTimer: Timer?
    nonisolated(unsafe) private var refreshTask: Task<Void, Never>?

    init(
        loader: QuotaSnapshotLoader = QuotaSnapshotLoader(),
        startsAutomatically: Bool = true
    ) {
        self.loader = loader
        self.eventFilter = QuotaEventFilter(configuration: loader.configuration)
        guard startsAutomatically else { return }
        refresh(reason: .initial, changedURLs: [], forceFullScan: true)
        startWatching()
        startTimer()
    }

    deinit {
        refreshTask?.cancel()
        if let stream = fsStream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        pollTimer?.invalidate()
    }

    func refresh() {
        refresh(reason: .timer, changedURLs: [], forceFullScan: true)
    }

    func refreshNow(changedURLs: [URL], forceFullScan: Bool) async {
        await apply(
            loader.load(changedURLs: changedURLs, forceFullScan: forceFullScan),
            reason: forceFullScan ? .timer : .fsevents
        )
    }

    private func refresh(
        reason: RefreshTrigger,
        changedURLs: [URL],
        forceFullScan: Bool
    ) {
        refreshTask = Task { [weak self, loader] in
            let result = await loader.load(
                changedURLs: changedURLs,
                forceFullScan: forceFullScan
            )
            guard !Task.isCancelled else { return }
            self?.apply(result, reason: reason)
        }
    }

    private func apply(_ result: QuotaLoadResult, reason: RefreshTrigger) {
        lastCheckedAt = Date()
        switch result {
        case .unchanged:
            setStatus(snapshot.claude == nil && snapshot.codex == nil ? .unavailable : .available)
        case .value(let next):
            if !snapshot.hasSameQuotaValues(as: next) {
                snapshot = next
            }
            setStatus(.available)
        case .unavailable:
            if snapshot.claude != nil || snapshot.codex != nil {
                snapshot = QuotaSnapshot(claude: nil, codex: nil, capturedAt: Date())
            }
            setStatus(.unavailable)
        case .failed(let message):
            setStatus(.stale(message: message))
        }

        Self.log.debug(
            "refresh trigger=\(reason.rawValue, privacy: .public) result=\(String(describing: result), privacy: .public)"
        )
    }

    private func setStatus(_ next: QuotaLoadStatus) {
        if status != next { status = next }
    }

    private func startWatching() {
        let config = loader.configuration
        let paths = Array(Set([
            config.claudePrimaryURL.deletingLastPathComponent().path,
            config.claudeFallbackURL.deletingLastPathComponent().path,
            config.codexRootURL.path,
        ])) as CFArray

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, count, eventPaths, eventFlags, _ in
            guard let info else { return }
            let poller = Unmanaged<QuotaPoller>.fromOpaque(info).takeUnretainedValue()
            let rawPaths = eventPaths.assumingMemoryBound(to: UnsafePointer<CChar>?.self)
            let events: [(URL, FSEventStreamEventFlags)] = (0..<count).compactMap { index in
                guard let rawPath = rawPaths[index] else { return nil }
                return (URL(fileURLWithPath: String(cString: rawPath)), eventFlags[index])
            }
            Task { @MainActor in poller.handle(events: events) }
        }

        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            paths,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.5,
            flags
        ) else {
            Self.log.error("FSEventStreamCreate failed")
            return
        }

        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        fsStream = stream
    }

    private func handle(events: [(URL, FSEventStreamEventFlags)]) {
        let urls = events.map(\.0)
        let relevant = eventFilter.relevantURLs(from: urls)
        let directoryEvents = events.compactMap { url, flags in
            flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) != 0 ? url : nil
        }
        if eventFilter.hasParentOnlyEvent(in: directoryEvents) {
            Task { await loader.markUncertain() }
            Self.log.debug("parent-only quota event; deferring correctness scan to 60-second timer")
        }
        guard !relevant.isEmpty else { return }
        refresh(reason: .fsevents, changedURLs: relevant, forceFullScan: false)
    }

    private func startTimer() {
        pollTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh(reason: .timer, changedURLs: [], forceFullScan: true)
            }
        }
    }
}
