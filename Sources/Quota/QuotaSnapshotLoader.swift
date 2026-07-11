// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

enum QuotaLoadResult: Equatable, Sendable {
    case unchanged
    case value(QuotaSnapshot)
    case unavailable
    case failed(message: String)
}

actor QuotaSnapshotLoader {
    nonisolated let configuration: QuotaLoaderConfiguration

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
    private var lastSuccessfulSnapshot: QuotaSnapshot?
    private var codexWinnerPath: String?
    private var uncertain = false

    init(configuration: QuotaLoaderConfiguration = .defaults) {
        self.configuration = configuration
    }

    func markUncertain() {
        uncertain = true
    }

    func load(changedURLs: [URL], forceFullScan: Bool) -> QuotaLoadResult {
        guard forceFullScan || !changedURLs.isEmpty else { return .unchanged }

        do {
            if forceFullScan {
                try refreshAll()
                uncertain = false
            } else {
                try refreshChanged(changedURLs)
            }
            return assembleResult()
        } catch {
            return .failed(message: error.localizedDescription)
        }
    }

    private func refreshAll() throws {
        try refreshClaude(at: configuration.claudePrimaryURL, force: true)
        let primaryPath = configuration.claudePrimaryURL.standardizedFileURL.path
        if claudeCache[primaryPath] == nil {
            try refreshClaude(at: configuration.claudeFallbackURL, force: true)
        }

        let previousWinner = codexWinnerPath
        let candidates = try CodexUsageReader.rolloutCandidates(rootURL: configuration.codexRootURL)
        let candidatePaths = Set(candidates.map { $0.url.standardizedFileURL.path })
        codexCache = codexCache.filter { candidatePaths.contains($0.key) }
        var reparsedPaths: Set<String> = []
        for candidate in candidates {
            _ = try updateCodexMetadata(at: candidate.url)
        }
        if let previousWinner, let winner = codexCache[previousWinner] {
            try parseCodex(winner)
            reparsedPaths.insert(previousWinner)
        }
        try resolveCodexWinner(reparsedPaths: reparsedPaths)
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
                if changed, let changedEntry = codexCache[url.path] {
                    try parseCodex(changedEntry)
                }
                var reparsed = changed ? Set([url.path]) : []
                if codexCache[url.path] == nil { reparsed.remove(url.path) }
                if previousWinner == url.path, codexCache[url.path] == nil {
                    codexWinnerPath = nil
                }
                try resolveCodexWinner(reparsedPaths: reparsed)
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

    private func resolveCodexWinner(reparsedPaths: Set<String>) throws {
        let previousWinner = codexWinnerPath
        codexWinnerPath = nil
        for cached in sortedCodexCache() {
            let path = cached.url.standardizedFileURL.path
            var current = cached
            if current.parsed == nil
                || path != previousWinner && !reparsedPaths.contains(path) {
                try parseCodex(current)
                guard let updated = codexCache[path] else { continue }
                current = updated
            }
            if case .value? = current.parsed {
                codexWinnerPath = path
                return
            }
        }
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

        let claude: ClaudeUsageSnapshot?
        if let primary = claudeCache[primaryPath] {
            guard case .value(let value)? = primary.parsed else {
                return .failed(message: "Claude quota cache contains no valid quota data")
            }
            claude = value
        } else if let fallback = claudeCache[fallbackPath] {
            guard case .value(let value)? = fallback.parsed else {
                return .failed(message: "Claude fallback cache contains no valid quota data")
            }
            claude = value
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
            return .failed(message: "Codex rollout files contain no valid quota data")
        }

        guard claude != nil || codex != nil else {
            lastSuccessfulSnapshot = nil
            return .unavailable
        }

        let next = QuotaSnapshot(claude: claude, codex: codex, capturedAt: Date())
        if let previous = lastSuccessfulSnapshot,
           previous.hasSameQuotaValues(as: next) {
            return .unchanged
        }
        lastSuccessfulSnapshot = next
        return .value(next)
    }

    private func fileStamp(at url: URL) throws -> FileStamp? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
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
