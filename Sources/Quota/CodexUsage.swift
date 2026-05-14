// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.
//
// Adapted for nusto from manaflow-ai/open-vibe-island CodexUsage.swift.
// Original license: AGPL-3.0+ — preserved.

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

    public var isEmpty: Bool { windows.isEmpty }

    /// True when the rollout file is older than the shortest tracked window
    /// (5h). Codex CLI only writes `rate_limits` while it runs, so a quiet
    /// stretch leaves the 5h `resets_at` long past — we have no fresh
    /// data, and any window state we expose is informational at best.
    public var isStale: Bool {
        guard let capturedAt else { return false }
        return capturedAt.timeIntervalSinceNow < -5 * 60 * 60
    }
}

public enum CodexUsageReader {
    public static let defaultRootURL = FileManager.default
        .homeDirectoryForCurrentUser
        .appendingPathComponent(".codex/sessions", isDirectory: true)

    public static func load(rootURL: URL = defaultRootURL,
                            fileManager: FileManager = .default) throws -> CodexUsageSnapshot? {
        guard fileManager.fileExists(atPath: rootURL.path),
              let enumerator = fileManager.enumerator(
                at: rootURL,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles])
        else { return nil }

        var candidates: [(URL, Date)] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.lastPathComponent.hasPrefix("rollout-"),
                  fileURL.pathExtension == "jsonl",
                  let resVals = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  resVals.isRegularFile == true else { continue }
            candidates.append((fileURL, resVals.contentModificationDate ?? .distantPast))
        }
        let sorted = candidates.sorted { $0.1 > $1.1 }

        for (url, mtime) in sorted {
            if let snapshot = parseLatest(in: url, mtime: mtime) {
                return snapshot
            }
        }
        return nil
    }

    private static func parseLatest(in url: URL, mtime: Date) -> CodexUsageSnapshot? {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else { return nil }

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
                let windows = windowsFromRateLimits(rateLimits)
                if !windows.isEmpty {
                    return CodexUsageSnapshot(
                        sourceFilePath: url.path, capturedAt: mtime, windows: windows
                    )
                }
                continue
            }

            // Legacy format: top-level token_count event with `limits` array.
            if obj["type"] as? String == "token_count",
               let limits = obj["limits"] as? [[String: Any]],
               !limits.isEmpty {
                let windows = windowsFromLegacyLimits(limits)
                if !windows.isEmpty {
                    return CodexUsageSnapshot(
                        sourceFilePath: url.path, capturedAt: mtime, windows: windows
                    )
                }
            }
        }
        return nil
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

    private static func labelFor(windowMinutes: Int, fallbackKey: String) -> String {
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
