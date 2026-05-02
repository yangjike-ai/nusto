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
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  obj["type"] as? String == "token_count",
                  let limits = obj["limits"] as? [[String: Any]],
                  !limits.isEmpty else { continue }

            let windows: [CodexUsageWindow] = limits.compactMap { dict in
                guard let key = dict["key"] as? String,
                      let used = (dict["used_percent"] as? NSNumber)?.doubleValue
                else { return nil }
                let label = dict["label"] as? String ?? key
                let left = (dict["left_percent"] as? NSNumber)?.doubleValue ?? (100 - used)
                let mins = (dict["window_minutes"] as? NSNumber)?.intValue ?? 0
                var resets: Date?
                if let s = dict["resets_at"] as? String {
                    let f = ISO8601DateFormatter()
                    resets = f.date(from: s)
                }
                return CodexUsageWindow(
                    key: key, label: label,
                    usedPercentage: used, leftPercentage: left,
                    windowMinutes: mins, resetsAt: resets
                )
            }
            return CodexUsageSnapshot(
                sourceFilePath: url.path,
                capturedAt: mtime,
                windows: windows
            )
        }
        return nil
    }
}
