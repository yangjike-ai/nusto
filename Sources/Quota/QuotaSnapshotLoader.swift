// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

protocol QuotaFileSystem: Sendable {
    func rolloutCandidates(rootURL: URL) throws -> [CodexUsageReader.RolloutCandidate]
}

struct SystemQuotaFileSystem: QuotaFileSystem {
    func rolloutCandidates(rootURL: URL) throws -> [CodexUsageReader.RolloutCandidate] {
        try CodexUsageReader.rolloutCandidates(rootURL: rootURL)
    }
}

enum QuotaLoadResult: Equatable, Sendable {
    case unchanged
    case value(QuotaSnapshot)
    case unavailable
    case failed(message: String)
}

struct QuotaFreshness: Equatable, Sendable {
    let codexIsStale: Bool
    let kimiIsStale: Bool

    init(codexIsStale: Bool, kimiIsStale: Bool = false) {
        self.codexIsStale = codexIsStale
        self.kimiIsStale = kimiIsStale
    }

    static let fresh = QuotaFreshness(codexIsStale: false, kimiIsStale: false)
}

protocol KimiQuotaCaching: Sendable {
    func load() async -> KimiUsageSnapshot?
    func save(_ snapshot: KimiUsageSnapshot) async
    func clear() async
}

actor KimiMemoryQuotaCache: KimiQuotaCaching {
    private var snapshot: KimiUsageSnapshot?

    init(snapshot: KimiUsageSnapshot? = nil) {
        self.snapshot = snapshot
    }

    func load() -> KimiUsageSnapshot? { snapshot }
    func save(_ snapshot: KimiUsageSnapshot) { self.snapshot = snapshot }
    func clear() { snapshot = nil }
}

actor KimiFileQuotaCache: KimiQuotaCaching {
    private let fileURL: URL

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/nusto/kimi-quota-cache.json")
    }

    func load() -> KimiUsageSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(KimiUsageSnapshot.self, from: data)
    }

    func save(_ snapshot: KimiUsageSnapshot) {
        do {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(snapshot)
            try data.write(to: fileURL, options: [.atomic])
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: fileURL.path
            )
        } catch {
            // Cache persistence is best effort; the in-memory snapshot remains
            // authoritative for this process.
        }
    }

    func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}

extension Calendar {
    static var kimiQuotaShanghai: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }
}

protocol QuotaLoading: Sendable {
    var configuration: QuotaLoaderConfiguration { get }
    func load(changedURLs: [URL], forceFullScan: Bool) async -> QuotaLoadResult
    func freshness(at now: Date) async -> QuotaFreshness
    func markUncertain() async
}

actor QuotaSnapshotLoader: QuotaLoading {
    nonisolated let configuration: QuotaLoaderConfiguration
    private let fileSystem: any QuotaFileSystem
    private let kimiLoad: @Sendable () async -> KimiUsageLoadResult
    private let kimiCache: any KimiQuotaCaching
    private let now: @Sendable () -> Date
    private let kimiCalendar: Calendar

    private struct FileStamp: Equatable {
        let modificationDate: Date
        let size: UInt64
        let fileNumber: UInt64
    }

    private enum Parsed<Value> {
        case value(Value)
        case noQuota
    }

    private struct CachedFile<Value> {
        let url: URL
        let stamp: FileStamp
        let parsed: Parsed<Value>?
    }

    private var claudeCache: [String: CachedFile<ClaudeUsageSnapshot>] = [:]
    private var codexCache: [String: CachedFile<CodexUsageSnapshot>] = [:]
    private var kimiSnapshot: KimiUsageSnapshot?
    private var kimiIsStale = false
    private var lastKimiFetchAt: Date?
    private var lastSuccessfulSnapshot: QuotaSnapshot?
    private var codexWinnerPath: String?
    private var uncertain = false

    /// Claude/Codex data is file-watcher driven; Kimi is HTTP and must not
    /// be hammered. Every `load` (the poller's 60s timer tick included)
    /// passes through this guard, so Kimi refetches at most once per 5 min.
    private static let kimiMinFetchInterval: TimeInterval = 5 * 60

    init(
        configuration: QuotaLoaderConfiguration = .defaults,
        fileSystem: any QuotaFileSystem = SystemQuotaFileSystem(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.configuration = configuration
        self.fileSystem = fileSystem
        self.kimiLoad = { await KimiUsageReader.loadResult() }
        self.kimiCache = KimiFileQuotaCache()
        self.now = now
        self.kimiCalendar = .kimiQuotaShanghai
    }

    /// Compatibility initializer for tests and diagnostics that only care
    /// about a successful value vs. provider unavailability.
    init(
        configuration: QuotaLoaderConfiguration = .defaults,
        fileSystem: any QuotaFileSystem = SystemQuotaFileSystem(),
        kimiFetch: @escaping @Sendable () async -> KimiUsageSnapshot?,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.configuration = configuration
        self.fileSystem = fileSystem
        self.kimiLoad = {
            guard let snapshot = await kimiFetch() else { return .unavailable }
            return .value(snapshot)
        }
        self.kimiCache = KimiMemoryQuotaCache()
        self.now = now
        self.kimiCalendar = .kimiQuotaShanghai
    }

    init(
        configuration: QuotaLoaderConfiguration = .defaults,
        fileSystem: any QuotaFileSystem = SystemQuotaFileSystem(),
        kimiLoad: @escaping @Sendable () async -> KimiUsageLoadResult,
        kimiCache: any KimiQuotaCaching = KimiMemoryQuotaCache(),
        now: @escaping @Sendable () -> Date = { Date() },
        kimiCalendar: Calendar = .kimiQuotaShanghai
    ) {
        self.configuration = configuration
        self.fileSystem = fileSystem
        self.kimiLoad = kimiLoad
        self.kimiCache = kimiCache
        self.now = now
        self.kimiCalendar = kimiCalendar
    }

    func markUncertain() {
        uncertain = true
    }

    func freshness(at now: Date) -> QuotaFreshness {
        QuotaFreshness(
            codexIsStale: lastSuccessfulSnapshot?.codex?.isStale(at: now) ?? false,
            kimiIsStale: kimiIsStale
        )
    }

    func load(changedURLs: [URL], forceFullScan: Bool) async -> QuotaLoadResult {
        guard forceFullScan || !changedURLs.isEmpty else { return .unchanged }

        await refreshKimiIfNeeded()

        let savedClaudeCache = claudeCache
        let savedCodexCache = codexCache
        let savedSnapshot = lastSuccessfulSnapshot
        let savedWinnerPath = codexWinnerPath

        do {
            if forceFullScan {
                try refreshAll()
                uncertain = false
            } else {
                try refreshChanged(changedURLs)
            }
            return assembleResult()
        } catch {
            claudeCache = savedClaudeCache
            codexCache = savedCodexCache
            lastSuccessfulSnapshot = savedSnapshot
            codexWinnerPath = savedWinnerPath
            return .failed(message: error.localizedDescription)
        }
    }

    /// Refetch Kimi when the last fetch is ≥ `kimiMinFetchInterval` old.
    /// Only transient failures may use the last successful snapshot from the
    /// same Asia/Shanghai calendar day. Authentication failures clear both
    /// memory and disk immediately.
    private func refreshKimiIfNeeded() async {
        if kimiIsStale, !isSameKimiDay(kimiSnapshot?.cachedAt, as: now()) {
            kimiSnapshot = nil
            kimiIsStale = false
            await kimiCache.clear()
        }
        if let lastKimiFetchAt,
           now().timeIntervalSince(lastKimiFetchAt) < Self.kimiMinFetchInterval {
            return
        }
        lastKimiFetchAt = now()
        switch await kimiLoad() {
        case .value(var snapshot):
            if snapshot.cachedAt == nil { snapshot.cachedAt = now() }
            kimiSnapshot = snapshot
            kimiIsStale = false
            await kimiCache.save(snapshot)
        case .transientFailure:
            let candidate: KimiUsageSnapshot?
            if isSameKimiDay(kimiSnapshot?.cachedAt, as: now()) {
                candidate = kimiSnapshot
            } else {
                candidate = await kimiCache.load()
            }
            if let candidate, isSameKimiDay(candidate.cachedAt, as: now()) {
                kimiSnapshot = candidate
                kimiIsStale = true
            } else {
                kimiSnapshot = nil
                kimiIsStale = false
                await kimiCache.clear()
            }
        case .unavailable:
            kimiSnapshot = nil
            kimiIsStale = false
            await kimiCache.clear()
        }
    }

    private func isSameKimiDay(_ date: Date?, as reference: Date) -> Bool {
        guard let date else { return false }
        return kimiCalendar.isDate(date, inSameDayAs: reference)
    }

    private func refreshAll() throws {
        try refreshClaude(at: configuration.claudePrimaryURL, force: true)
        let primaryPath = configuration.claudePrimaryURL.standardizedFileURL.path
        if claudeCache[primaryPath] == nil {
            try refreshClaude(at: configuration.claudeFallbackURL, force: true)
        }

        let previousWinner = codexWinnerPath
        let candidates = try fileSystem.rolloutCandidates(rootURL: configuration.codexRootURL)
        let candidatePaths = Set(candidates.map { $0.url.standardizedFileURL.path })
        codexCache = codexCache.filter { candidatePaths.contains($0.key) }
        for candidate in candidates {
            _ = try updateCodexMetadata(at: candidate.url)
        }
        var forceReparsePaths: Set<String> = []
        for cached in sortedCodexCache() {
            let path = cached.url.standardizedFileURL.path
            forceReparsePaths.insert(path)
            if path == previousWinner { break }
        }
        try resolveCodexWinner(forceReparsePaths: forceReparsePaths)
    }

    private func refreshChanged(_ changedURLs: [URL]) throws {
        let primaryPath = configuration.claudePrimaryURL.standardizedFileURL.path
        let fallbackPath = configuration.claudeFallbackURL.standardizedFileURL.path
        let codexRoot = configuration.codexRootURL.standardizedFileURL.path + "/"

        for url in changedURLs.map(\.standardizedFileURL) {
            switch url.path {
            case primaryPath:
                try refreshClaude(at: url, force: false)
                if claudeCache[primaryPath] == nil {
                    try refreshClaude(at: configuration.claudeFallbackURL, force: true)
                }
            case fallbackPath:
                if claudeCache[primaryPath] == nil {
                    try refreshClaude(at: url, force: false)
                }
            default:
                guard url.path.hasPrefix(codexRoot),
                      url.lastPathComponent.hasPrefix("rollout-"),
                      url.pathExtension == "jsonl" else { continue }
                let previousWinner = codexWinnerPath
                let changed = try updateCodexMetadata(at: url)
                var forceReparsePaths = changed ? Set([url.path]) : []
                if codexCache[url.path] == nil { forceReparsePaths.remove(url.path) }
                if previousWinner == url.path, codexCache[url.path] == nil {
                    codexWinnerPath = nil
                }
                try resolveCodexWinner(forceReparsePaths: forceReparsePaths)
            }
        }
    }

    private func refreshClaude(at url: URL, force: Bool) throws {
        let path = url.standardizedFileURL.path
        guard let stamp = try fileStamp(at: url) else {
            claudeCache.removeValue(forKey: path)
            return
        }
        if !force, claudeCache[path]?.stamp == stamp { return }
        let value = try ClaudeUsageReader.load(from: url, fallback: nil)
        claudeCache[path] = CachedFile(
            url: url,
            stamp: stamp,
            parsed: value.map(Parsed.value) ?? .noQuota
        )
    }

    @discardableResult
    private func updateCodexMetadata(at url: URL) throws -> Bool {
        let path = url.standardizedFileURL.path
        guard let stamp = try fileStamp(at: url) else {
            return codexCache.removeValue(forKey: path) != nil
        }
        if codexCache[path]?.stamp == stamp { return false }
        codexCache[path] = CachedFile(
            url: url,
            stamp: stamp,
            parsed: nil
        )
        return true
    }

    private func parseCodex(_ cached: CachedFile<CodexUsageSnapshot>) throws {
        let path = cached.url.standardizedFileURL.path
        let value = try CodexUsageReader.loadRollout(
            at: cached.url,
            modificationDate: cached.stamp.modificationDate
        )
        codexCache[path] = CachedFile(
            url: cached.url,
            stamp: cached.stamp,
            parsed: value.map(Parsed.value) ?? .noQuota
        )
    }

    private func resolveCodexWinner(forceReparsePaths: Set<String>) throws {
        codexWinnerPath = nil
        var firstReadError: Error?
        for cached in sortedCodexCache() {
            let path = cached.url.standardizedFileURL.path
            var current = cached
            if current.parsed == nil || forceReparsePaths.contains(path) {
                do {
                    try parseCodex(current)
                } catch {
                    codexCache[path] = CachedFile(
                        url: current.url,
                        stamp: current.stamp,
                        parsed: nil
                    )
                    if firstReadError == nil { firstReadError = error }
                    continue
                }
                guard let updated = codexCache[path] else { continue }
                current = updated
            }
            if case .value? = current.parsed {
                codexWinnerPath = path
                return
            }
        }
        if let firstReadError { throw firstReadError }
    }

    private func sortedCodexCache() -> [CachedFile<CodexUsageSnapshot>] {
        codexCache.values.sorted {
            if $0.stamp.modificationDate == $1.stamp.modificationDate {
                return $0.url.path > $1.url.path
            }
            return $0.stamp.modificationDate > $1.stamp.modificationDate
        }
    }

    private func assembleResult() -> QuotaLoadResult {
        let primaryPath = configuration.claudePrimaryURL.standardizedFileURL.path
        let fallbackPath = configuration.claudeFallbackURL.standardizedFileURL.path

        // Per-provider degrade: a broken/empty cache for ONE provider must
        // not mask the others (a claude cache of nulls previously failed
        // the whole load, hiding codex/kimi data behind a stale error).
        // The failure message survives only when NOTHING has data.
        var degradedMessage: String?

        let claude: ClaudeUsageSnapshot?
        if let primary = claudeCache[primaryPath] {
            if case .value(let value)? = primary.parsed {
                claude = value
            } else {
                claude = nil
                degradedMessage = "Claude quota cache contains no valid quota data"
            }
        } else if let fallback = claudeCache[fallbackPath] {
            if case .value(let value)? = fallback.parsed {
                claude = value
            } else {
                claude = nil
                degradedMessage = "Claude fallback cache contains no valid quota data"
            }
        } else {
            claude = nil
        }

        let codex = codexWinnerPath
            .flatMap { codexCache[$0] }
            .flatMap { entry -> CodexUsageSnapshot? in
                guard case .value(let value)? = entry.parsed else { return nil }
                return value
            }
        if !codexCache.isEmpty, codex == nil {
            degradedMessage = degradedMessage ?? "Codex rollout files contain no valid quota data"
        }

        guard claude != nil || codex != nil || kimiSnapshot != nil else {
            lastSuccessfulSnapshot = nil
            if let degradedMessage {
                return .failed(message: degradedMessage)
            }
            return .unavailable
        }

        let next = QuotaSnapshot(claude: claude, codex: codex, kimi: kimiSnapshot, capturedAt: Date())
        if let previous = lastSuccessfulSnapshot,
           previous.hasSameQuotaValues(as: next) {
            lastSuccessfulSnapshot = next
            return .unchanged
        }
        lastSuccessfulSnapshot = next
        return .value(next)
    }

    private func fileStamp(at url: URL) throws -> FileStamp? {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
            return FileStamp(
                modificationDate: attributes[.modificationDate] as? Date ?? .distantPast,
                size: (attributes[.size] as? NSNumber)?.uint64Value ?? 0,
                fileNumber: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
            )
        } catch let error as CocoaError {
            switch error.code {
            case .fileNoSuchFile, .fileReadNoSuchFile:
                return nil
            default:
                throw error
            }
        }
    }
}
