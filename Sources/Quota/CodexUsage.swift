// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.
//
// Adapted for nusto from manaflow-ai/open-vibe-island CodexUsage.swift.
// Original license: AGPL-3.0+ — preserved.

import Darwin
import Foundation

public struct CodexUsageWindow: Equatable, Codable, Sendable {
    public var key: String
    public var label: String
    public var usedPercentage: Double
    public var leftPercentage: Double
    public var windowMinutes: Int
    public var resetsAt: Date?

    public var roundedUsedPercentage: Int { Int(usedPercentage.rounded()) }
}

public struct CodexUsageSnapshot: Equatable, Codable, Sendable {
    public var sourceFilePath: String
    public var capturedAt: Date?
    public var windows: [CodexUsageWindow]
    public var limitID: String? = nil
    public var limitName: String? = nil

    public var isEmpty: Bool { windows.isEmpty }

    /// Rollout fallback data becomes informational after the shortest tracked
    /// window (5h). App-server snapshots are normally refreshed every minute,
    /// while an immediate probe failure is tracked separately by the loader.
    public var isStale: Bool {
        isStale(at: Date())
    }

    func isStale(at now: Date) -> Bool {
        guard let capturedAt else { return false }
        return capturedAt.timeIntervalSince(now) < -5 * 60 * 60
    }
}

public enum CodexUsageReader {
    struct RolloutCandidate {
        let url: URL
        let modificationDate: Date
    }

    public static let defaultRootURL = FileManager.default
        .homeDirectoryForCurrentUser
        .appendingPathComponent(".codex/sessions", isDirectory: true)

    public static func load(rootURL: URL = defaultRootURL,
                            fileManager: FileManager = .default) throws -> CodexUsageSnapshot? {
        let candidates = try rolloutCandidates(rootURL: rootURL, fileManager: fileManager)
        var canonicalWinner: CodexUsageSnapshot?
        var legacyFallback: CodexUsageSnapshot?
        for candidate in candidates {
            if let capturedAt = canonicalWinner?.capturedAt,
               candidate.modificationDate < capturedAt {
                break
            }
            if let snapshot = try? loadRollout(
                at: candidate.url,
                modificationDate: candidate.modificationDate
            ) {
                if snapshot.limitID == "codex" {
                    if canonicalWinner == nil
                        || (snapshot.capturedAt ?? candidate.modificationDate)
                            > (canonicalWinner?.capturedAt ?? .distantPast) {
                        canonicalWinner = snapshot
                    }
                }
                if snapshot.limitID == nil,
                   legacyFallback == nil
                    || (snapshot.capturedAt ?? candidate.modificationDate)
                        > (legacyFallback?.capturedAt ?? .distantPast) {
                    legacyFallback = snapshot
                }
            }
        }
        return canonicalWinner ?? legacyFallback
    }

    static func rolloutCandidates(
        rootURL: URL,
        fileManager: FileManager = .default
    ) throws -> [RolloutCandidate] {
        do {
            let attributes = try fileManager.attributesOfItem(atPath: rootURL.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                throw CocoaError(.fileReadUnknown)
            }
        } catch let error as CocoaError {
            switch error.code {
            case .fileNoSuchFile, .fileReadNoSuchFile:
                return []
            default:
                throw error
            }
        }
        var enumerationError: Error?
        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles],
            errorHandler: { _, error in
                enumerationError = error
                return false
            }
        ) else {
            throw CocoaError(.fileReadUnknown)
        }

        var candidates: [RolloutCandidate] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.lastPathComponent.hasPrefix("rollout-"),
                  fileURL.pathExtension == "jsonl" else { continue }
            let values = try fileURL.resourceValues(
                forKeys: [.contentModificationDateKey, .isRegularFileKey]
            )
            guard
                  values.isRegularFile == true else { continue }
            candidates.append(RolloutCandidate(
                url: fileURL,
                modificationDate: values.contentModificationDate ?? .distantPast
            ))
        }
        if let enumerationError { throw enumerationError }
        return candidates.sorted { $0.modificationDate > $1.modificationDate }
    }

    static func loadRollout(
        at url: URL,
        modificationDate: Date
    ) throws -> CodexUsageSnapshot? {
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }

        // Collect JSON entry candidates: each non-empty line, plus any accumulated
        // multi-line block (for JSONL files where an entry spans several lines).
        var entries: [String] = []
        var accumulator = ""
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let s = String(line)
            if accumulator.isEmpty {
                accumulator = s
            } else {
                accumulator += " " + s
            }
            if let d = accumulator.data(using: .utf8),
               (try? JSONSerialization.jsonObject(with: d)) != nil {
                entries.append(accumulator)
                accumulator = ""
            }
        }
        if !accumulator.isEmpty { entries.append(accumulator) }

        let fractionalTimestampFormatter = ISO8601DateFormatter()
        fractionalTimestampFormatter.formatOptions = [
            .withInternetDateTime,
            .withFractionalSeconds,
        ]
        let timestampFormatter = ISO8601DateFormatter()
        var legacyFallback: CodexUsageSnapshot?
        var modelFallback: CodexUsageSnapshot?
        for line in entries.reversed() {
            guard let lineData = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any]
            else { continue }

            // Current Codex CLI format: event_msg envelope with token_count payload.
            //   { "type":"event_msg", "payload": { "type":"token_count",
            //     "rate_limits": { "primary": {...}, "secondary": {...}, "limit_id":... } } }
            if let payload = obj["payload"] as? [String: Any],
               payload["type"] as? String == "token_count",
               let rateLimits = payload["rate_limits"] as? [String: Any] {
                let limitID = rateLimits["limit_id"] as? String
                switch limitID {
                case "codex":
                    break
                case nil where legacyFallback == nil:
                    break
                case nil:
                    continue
                case .some where modelFallback == nil:
                    break
                default:
                    continue
                }
                let windows = windowsFromRateLimits(rateLimits)
                if !windows.isEmpty {
                    let snapshot = CodexUsageSnapshot(
                        sourceFilePath: url.path,
                        capturedAt: eventTimestamp(
                            obj["timestamp"],
                            fractional: fractionalTimestampFormatter,
                            standard: timestampFormatter
                        ) ?? modificationDate,
                        windows: windows,
                        limitID: limitID,
                        limitName: rateLimits["limit_name"] as? String
                    )
                    switch snapshot.limitID {
                    case "codex":
                        return snapshot
                    case nil:
                        if legacyFallback == nil { legacyFallback = snapshot }
                    default:
                        if modelFallback == nil { modelFallback = snapshot }
                    }
                }
                continue
            }

            // Legacy format: top-level token_count event with `limits` array.
            if obj["type"] as? String == "token_count",
               legacyFallback == nil,
               let limits = obj["limits"] as? [[String: Any]],
               !limits.isEmpty {
               let windows = windowsFromLegacyLimits(limits)
                if !windows.isEmpty {
                    let snapshot = CodexUsageSnapshot(
                        sourceFilePath: url.path,
                        capturedAt: eventTimestamp(
                            obj["timestamp"],
                            fractional: fractionalTimestampFormatter,
                            standard: timestampFormatter
                        ) ?? modificationDate,
                        windows: windows
                    )
                    legacyFallback = snapshot
                }
            }
        }
        return legacyFallback ?? modelFallback
    }

    /// rate_limits is a heterogeneous dict — some keys map to per-window dicts
    /// (primary, secondary, ...), others to scalar metadata (limit_id, plan_type,
    /// rate_limit_reached_type, credits, limit_name). Only the dict-valued ones
    /// with `used_percent` are real windows.
    private static func windowsFromRateLimits(_ dict: [String: Any]) -> [CodexUsageWindow] {
        dict.compactMap { (key, value) -> CodexUsageWindow? in
            guard let entry = value as? [String: Any],
                  let used = (entry["used_percent"] as? NSNumber)?.doubleValue
            else { return nil }
            let mins = (entry["window_minutes"] as? NSNumber)?.intValue ?? 0
            let left = (entry["left_percent"] as? NSNumber)?.doubleValue ?? (100 - used)
            return CodexUsageWindow(
                key: key,
                label: labelFor(windowMinutes: mins, fallbackKey: key),
                usedPercentage: used,
                leftPercentage: left,
                windowMinutes: mins,
                resetsAt: parseResetsAt(entry["resets_at"])
            )
        }
    }

    private static func windowsFromLegacyLimits(_ limits: [[String: Any]]) -> [CodexUsageWindow] {
        limits.compactMap { dict in
            guard let key = dict["key"] as? String,
                  let used = (dict["used_percent"] as? NSNumber)?.doubleValue
            else { return nil }
            let label = dict["label"] as? String ?? key
            let left = (dict["left_percent"] as? NSNumber)?.doubleValue ?? (100 - used)
            let mins = (dict["window_minutes"] as? NSNumber)?.intValue ?? 0
            return CodexUsageWindow(
                key: key, label: label,
                usedPercentage: used, leftPercentage: left,
                windowMinutes: mins,
                resetsAt: parseResetsAt(dict["resets_at"])
            )
        }
    }

    private static func parseResetsAt(_ raw: Any?) -> Date? {
        // Newer rollouts use epoch seconds (Number); legacy used ISO8601 strings.
        if let n = (raw as? NSNumber)?.doubleValue {
            return Date(timeIntervalSince1970: n)
        }
        if let s = raw as? String {
            return ISO8601DateFormatter().date(from: s)
        }
        return nil
    }

    private static func eventTimestamp(
        _ raw: Any?,
        fractional: ISO8601DateFormatter,
        standard: ISO8601DateFormatter
    ) -> Date? {
        guard let value = raw as? String else { return nil }
        return fractional.date(from: value) ?? standard.date(from: value)
    }

    static func labelFor(windowMinutes: Int, fallbackKey: String) -> String {
        switch windowMinutes {
        case 300: return "5h"
        case 10080: return "weekly"
        default:
            if windowMinutes > 0, windowMinutes % 60 == 0 {
                return "\(windowMinutes / 60)h"
            }
            return fallbackKey
        }
    }
}

enum CodexRateLimitsProbeResult: Equatable, Sendable {
    case value(CodexUsageSnapshot)
    case unavailable
}

protocol CodexRateLimitsProbing: Sendable {
    func fetch(timeout: TimeInterval) async throws -> CodexRateLimitsProbeResult
}

/// Read-only probe for the official Codex app-server quota API.
///
/// Only the canonical `codex` bucket is decoded. Account details, credits,
/// plan metadata, and model-specific buckets never leave the wire decoder.
struct CodexStdioRateLimitsProbe: CodexRateLimitsProbing {
    private let executableURL: URL?
    private let now: @Sendable () -> Date

    init(
        executableURL: URL? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.executableURL = executableURL
        self.now = now
    }

    func fetch(timeout: TimeInterval) async throws -> CodexRateLimitsProbeResult {
        let observedAt = now()
        let executableURL = executableURL ?? Self.resolveExecutable()
        let worker = Task.detached(priority: .utility) {
            try Self.runBlocking(
                executableURL: executableURL,
                timeout: timeout,
                observedAt: observedAt
            )
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func runBlocking(
        executableURL: URL?,
        timeout: TimeInterval,
        observedAt: Date
    ) throws -> CodexRateLimitsProbeResult {
        try Task.checkCancellation()
        guard timeout > 0, let executableURL else { return .unavailable }

        let process = Process()
        let standardInput = Pipe()
        let standardOutput = Pipe()
        process.executableURL = executableURL
        process.arguments = ["app-server", "--stdio"]
        process.standardInput = standardInput
        process.standardOutput = standardOutput
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return .unavailable
        }
        let processGroupID = process.processIdentifier
        guard processGroupID > 1,
              processGroupID != Darwin.getpgrp(),
              Darwin.getpgid(processGroupID) == processGroupID
        else {
            stopLeader(process)
            return .unavailable
        }
        defer {
            try? standardInput.fileHandleForWriting.close()
            GrokStdioBillingProbe.stop(process, processGroupID: processGroupID)
        }

        let deadline = Date().addingTimeInterval(timeout)
        let reader = BlockingJSONLineReader(
            fileDescriptor: standardOutput.fileHandleForReading.fileDescriptor
        )
        do {
            try GrokStdioBillingProbe.write(
                initializeRequest,
                to: standardInput.fileHandleForWriting
            )
            let initializeResponse = try reader.readResponse(id: 1, deadline: deadline)
            guard CodexRateLimitsWireDecoder.isInitialized(initializeResponse) else {
                return .unavailable
            }

            try Task.checkCancellation()
            try GrokStdioBillingProbe.write(
                initializedNotification,
                to: standardInput.fileHandleForWriting
            )
            try GrokStdioBillingProbe.write(
                rateLimitsRequest,
                to: standardInput.fileHandleForWriting
            )
            let rateLimitsResponse = try reader.readResponse(id: 2, deadline: deadline)
            return CodexRateLimitsWireDecoder.decode(
                rateLimitsResponse,
                observedAt: observedAt
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .unavailable
        }
    }

    private static let initializeRequest = Data(
        """
        {"id":1,"method":"initialize","params":{"clientInfo":{"name":"nusto","version":"1"},"capabilities":{}}}

        """.utf8
    )

    private static let initializedNotification = Data(
        """
        {"method":"initialized"}

        """.utf8
    )

    private static let rateLimitsRequest = Data(
        """
        {"id":2,"method":"account/rateLimits/read","params":null}

        """.utf8
    )

    private static func resolveExecutable() -> URL? {
        let fileManager = FileManager.default
        let pathEntries = ProcessInfo.processInfo.environment["PATH"]?
            .split(separator: ":")
            .map(String.init) ?? []
        let candidates = pathEntries + [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
        ]
        for directory in candidates {
            guard directory.hasPrefix("/") else { continue }
            let candidate = URL(fileURLWithPath: directory, isDirectory: true)
                .appendingPathComponent("codex")
            if fileManager.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    private static func stopLeader(_ process: Process) {
        guard process.isRunning else {
            process.waitUntilExit()
            return
        }
        process.terminate()
        let deadline = Date().addingTimeInterval(0.25)
        while process.isRunning, Date() < deadline {
            usleep(10_000)
        }
        if process.isRunning {
            _ = Darwin.kill(process.processIdentifier, SIGKILL)
        }
        process.waitUntilExit()
    }
}

enum CodexRateLimitsWireDecoder {
    static func isInitialized(_ data: Data) -> Bool {
        guard let response = try? JSONDecoder().decode(InitializeResponse.self, from: data)
        else { return false }
        return response.error == nil && response.result != nil
    }

    static func decode(
        _ data: Data,
        observedAt: Date
    ) -> CodexRateLimitsProbeResult {
        guard let response = try? JSONDecoder().decode(RateLimitsResponse.self, from: data),
              response.error == nil,
              let result = response.result
        else { return .unavailable }

        let canonical: RateLimitBucket?
        if let bucket = result.rateLimitsByLimitID?["codex"] {
            canonical = bucket.limitID == nil || bucket.limitID == "codex" ? bucket : nil
        } else if let bucket = result.rateLimits,
                  bucket.limitID == nil || bucket.limitID == "codex" {
            canonical = bucket
        } else {
            canonical = nil
        }
        guard let canonical else { return .unavailable }

        let windows = [
            window(canonical.primary, key: "primary"),
            window(canonical.secondary, key: "secondary"),
        ].compactMap { $0 }
        guard !windows.isEmpty else { return .unavailable }

        return .value(CodexUsageSnapshot(
            sourceFilePath: "codex-app-server",
            capturedAt: observedAt,
            windows: windows,
            limitID: "codex",
            limitName: canonical.limitName
        ))
    }

    private static func window(
        _ value: RateLimitWindow?,
        key: String
    ) -> CodexUsageWindow? {
        guard let value,
              value.usedPercent.isFinite,
              (0 ... 100).contains(value.usedPercent),
              let minutes = value.windowDurationMins,
              minutes > 0
        else { return nil }
        return CodexUsageWindow(
            key: key,
            label: CodexUsageReader.labelFor(
                windowMinutes: minutes,
                fallbackKey: key
            ),
            usedPercentage: value.usedPercent,
            leftPercentage: 100 - value.usedPercent,
            windowMinutes: minutes,
            resetsAt: value.resetsAt.map {
                Date(timeIntervalSince1970: TimeInterval($0))
            }
        )
    }

    private struct InitializeResponse: Decodable {
        let result: EmptyObject?
        let error: RPCError?
    }

    private struct EmptyObject: Decodable {}

    private struct RateLimitsResponse: Decodable {
        let result: RateLimitsResult?
        let error: RPCError?
    }

    private struct RateLimitsResult: Decodable {
        let rateLimits: RateLimitBucket?
        let rateLimitsByLimitID: [String: RateLimitBucket]?

        private enum CodingKeys: String, CodingKey {
            case rateLimits
            case rateLimitsByLimitID = "rateLimitsByLimitId"
        }
    }

    private struct RateLimitBucket: Decodable {
        let limitID: String?
        let limitName: String?
        let primary: RateLimitWindow?
        let secondary: RateLimitWindow?

        private enum CodingKeys: String, CodingKey {
            case limitID = "limitId"
            case limitName
            case primary
            case secondary
        }
    }

    private struct RateLimitWindow: Decodable {
        let usedPercent: Double
        let windowDurationMins: Int?
        let resetsAt: Int64?
    }

    private struct RPCError: Decodable {
        let code: Int
        // Message/data are deliberately not decoded: app-server may include
        // account-specific provider text that quota display never needs.
    }
}

enum CodexRateLimitsLoadState: Equatable, Sendable {
    case available(CodexUsageSnapshot)
    case stale(CodexUsageSnapshot)
    case unavailable
}

protocol CodexRateLimitsLoading: Sendable {
    func refresh() async -> CodexRateLimitsLoadState
}

struct UnavailableCodexRateLimitsLoader: CodexRateLimitsLoading {
    func refresh() async -> CodexRateLimitsLoadState { .unavailable }
}

actor CodexRateLimitsController: CodexRateLimitsLoading {
    struct Policy: Equatable, Sendable {
        let hardTimeout: TimeInterval
        let freshTTL: TimeInterval

        static let `default` = Policy(hardTimeout: 8, freshTTL: 60)
    }

    private let probe: any CodexRateLimitsProbing
    private let policy: Policy
    private let now: @Sendable () -> Date
    private var cache: CodexUsageSnapshot?

    private enum RequestResult: Sendable {
        case probe(CodexRateLimitsProbeResult)
        case cancelled
    }

    private struct InFlight {
        let id: UUID
        let task: Task<RequestResult, Never>
    }

    private var inFlight: InFlight?

    init(
        probe: any CodexRateLimitsProbing = CodexStdioRateLimitsProbe(),
        policy: Policy = .default,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.probe = probe
        self.policy = policy
        self.now = now
    }

    func refresh() async -> CodexRateLimitsLoadState {
        if let cache,
           let capturedAt = cache.capturedAt,
           now().timeIntervalSince(capturedAt) < policy.freshTTL {
            return .available(cache)
        }

        if let inFlight {
            return finish(await inFlight.task.value, requestID: inFlight.id)
        }

        let timeout = policy.hardTimeout
        let requestID = UUID()
        let task = Task<RequestResult, Never> { [probe] in
            do {
                return .probe(try await probe.fetch(timeout: timeout))
            } catch is CancellationError {
                return .cancelled
            } catch {
                return .probe(.unavailable)
            }
        }
        inFlight = InFlight(id: requestID, task: task)
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        return finish(result, requestID: requestID)
    }

    private func finish(
        _ result: RequestResult,
        requestID: UUID
    ) -> CodexRateLimitsLoadState {
        guard inFlight?.id == requestID else {
            return cachedState()
        }
        inFlight = nil
        switch result {
        case .cancelled:
            return cachedState()
        case .probe(.value(let snapshot)):
            cache = snapshot
            return .available(snapshot)
        case .probe(.unavailable):
            if let cache {
                return .stale(cache)
            }
            return .unavailable
        }
    }

    private func cachedState() -> CodexRateLimitsLoadState {
        guard let cache else { return .unavailable }
        if let capturedAt = cache.capturedAt,
           now().timeIntervalSince(capturedAt) < policy.freshTTL {
            return .available(cache)
        }
        return .stale(cache)
    }
}
