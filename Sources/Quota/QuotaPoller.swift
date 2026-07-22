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
    @Published private(set) var freshness: QuotaFreshness = .fresh
    private(set) var lastCheckedAt: Date?

    private enum RefreshTrigger: String {
        case initial, fsevents, timer
    }

    private static let log = Logger(subsystem: "app.nusto", category: "quota")
    private let loader: any QuotaLoading
    private let eventFilter: QuotaEventFilter
    private let now: @MainActor () -> Date

    private struct RefreshRequest {
        var reason: RefreshTrigger
        var changedURLs: [URL]
        var forceFullScan: Bool
        var completions: [CheckedContinuation<Void, Never>]

        mutating func merge(_ newer: RefreshRequest) {
            forceFullScan = forceFullScan || newer.forceFullScan
            reason = forceFullScan ? .timer : newer.reason
            let paths = Set(changedURLs.map(\.standardizedFileURL.path))
            changedURLs += newer.changedURLs.filter {
                !paths.contains($0.standardizedFileURL.path)
            }
            completions += newer.completions
        }
    }

    private var pendingRefresh: RefreshRequest?

    nonisolated(unsafe) private var fsStream: FSEventStreamRef?
    nonisolated(unsafe) private var pollTimer: Timer?
    private var refreshTask: Task<Void, Never>?

    #if DEBUG
    var _test_hasBackgroundScheduling: Bool {
        refreshTask != nil || fsStream != nil || pollTimer != nil
    }
    #endif

    init(
        loader: any QuotaLoading = QuotaSnapshotLoader(),
        startsAutomatically: Bool = true,
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.loader = loader
        self.eventFilter = QuotaEventFilter(configuration: loader.configuration)
        self.now = now
        guard startsAutomatically else { return }
        enqueueRefresh(reason: .initial, changedURLs: [], forceFullScan: true)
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
        enqueueRefresh(reason: .timer, changedURLs: [], forceFullScan: true)
    }

    func refreshNow(changedURLs: [URL], forceFullScan: Bool) async {
        await withCheckedContinuation { continuation in
            enqueueRefresh(
                reason: forceFullScan ? .timer : .fsevents,
                changedURLs: changedURLs,
                forceFullScan: forceFullScan,
                completion: continuation
            )
        }
    }

    private func enqueueRefresh(
        reason: RefreshTrigger,
        changedURLs: [URL],
        forceFullScan: Bool,
        completion: CheckedContinuation<Void, Never>? = nil
    ) {
        let request = RefreshRequest(
            reason: reason,
            changedURLs: changedURLs,
            forceFullScan: forceFullScan,
            completions: completion.map { [$0] } ?? []
        )
        guard refreshTask == nil else {
            if pendingRefresh == nil {
                pendingRefresh = request
            } else {
                pendingRefresh?.merge(request)
            }
            return
        }

        refreshTask = Task { [weak self, loader] in
            var current = request
            while !Task.isCancelled {
                let result = await loader.load(
                    changedURLs: current.changedURLs,
                    forceFullScan: current.forceFullScan
                )
                let checkedAt = await self?.currentDate() ?? Date()
                let nextFreshness = await loader.freshness(at: checkedAt)
                guard !Task.isCancelled else { break }
                guard let owner = self else {
                    current.completions.forEach { $0.resume() }
                    return
                }
                owner.apply(result, freshness: nextFreshness, reason: current.reason)
                current.completions.forEach { $0.resume() }
                guard let next = owner.takePendingRefresh() else {
                    owner.refreshTask = nil
                    return
                }
                current = next
            }
            current.completions.forEach { $0.resume() }
            if let owner = self {
                owner.cancelPendingRefreshes()
                owner.refreshTask = nil
            }
        }
    }

    private func currentDate() -> Date { now() }

    private func takePendingRefresh() -> RefreshRequest? {
        defer { pendingRefresh = nil }
        return pendingRefresh
    }

    private func cancelPendingRefreshes() {
        pendingRefresh?.completions.forEach { $0.resume() }
        pendingRefresh = nil
    }

    private func apply(
        _ result: QuotaLoadResult,
        freshness nextFreshness: QuotaFreshness,
        reason: RefreshTrigger
    ) {
        lastCheckedAt = now()
        if freshness != nextFreshness { freshness = nextFreshness }
        switch result {
        case .unchanged:
            setStatus(snapshot.claude == nil && snapshot.codex == nil && snapshot.kimi == nil ? .unavailable : .available)
        case .value(let next):
            if !snapshot.hasSameQuotaValues(as: next) {
                snapshot = next
            }
            setStatus(.available)
        case .unavailable:
            if snapshot.claude != nil || snapshot.codex != nil || snapshot.kimi != nil {
                snapshot = QuotaSnapshot(claude: nil, codex: nil, kimi: nil, capturedAt: Date())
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
        enqueueRefresh(reason: .fsevents, changedURLs: relevant, forceFullScan: false)
    }

    private func startTimer() {
        pollTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.enqueueRefresh(reason: .timer, changedURLs: [], forceFullScan: true)
            }
        }
    }
}
