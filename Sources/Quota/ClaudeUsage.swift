// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.
//
// Adapted for nusto from manaflow-ai/open-vibe-island ClaudeUsage.swift.
// Original license: AGPL-3.0+ — preserved.

import Foundation

public struct ClaudeUsageWindow: Equatable, Codable, Sendable {
    public var usedPercentage: Double
    public var resetsAt: Date?

    public var roundedUsedPercentage: Int { Int(usedPercentage.rounded()) }

    public init(usedPercentage: Double, resetsAt: Date? = nil) {
        self.usedPercentage = usedPercentage
        self.resetsAt = resetsAt
    }
}

public struct ClaudeUsageSnapshot: Equatable, Codable, Sendable {
    public var fiveHour: ClaudeUsageWindow?
    public var sevenDay: ClaudeUsageWindow?
    public var cachedAt: Date?

    public var isEmpty: Bool { fiveHour == nil && sevenDay == nil }

    public init(fiveHour: ClaudeUsageWindow?, sevenDay: ClaudeUsageWindow?, cachedAt: Date? = nil) {
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.cachedAt = cachedAt
    }
}

public enum ClaudeUsageReader {
    public static let defaultCacheURL = URL(fileURLWithPath: "/tmp/nusto-rl.json")
    /// Same JSON shape as our own cache; written by users who installed
    /// open-vibe-island's statusline first. We fall back to it so quota
    /// shows up immediately even when nusto's own statusline hook hasn't
    /// fired yet (Claude only invokes it while it's running).
    public static let openIslandFallbackURL = URL(fileURLWithPath: "/tmp/open-island-rl.json")

    public static func load(
        from url: URL = defaultCacheURL,
        fallback: URL? = openIslandFallbackURL
    ) throws -> ClaudeUsageSnapshot? {
        let resolvedURL: URL
        if FileManager.default.fileExists(atPath: url.path) {
            resolvedURL = url
        } else if let fallback, FileManager.default.fileExists(atPath: fallback.path) {
            resolvedURL = fallback
        } else {
            return nil
        }

        let data = try Data(contentsOf: resolvedURL)
        guard let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: resolvedURL.path)
        let cachedAt = attrs?[.modificationDate] as? Date

        let snapshot = ClaudeUsageSnapshot(
            fiveHour: window(from: payload["five_hour"]),
            sevenDay: window(from: payload["seven_day"]),
            cachedAt: cachedAt
        )
        return snapshot.isEmpty ? nil : snapshot
    }

    private static func window(from any: Any?) -> ClaudeUsageWindow? {
        guard let dict = any as? [String: Any] else { return nil }
        let pct = number(from: dict["used_percentage"]) ?? number(from: dict["utilization"])
        guard let pct else { return nil }
        return ClaudeUsageWindow(usedPercentage: pct, resetsAt: date(from: dict["resets_at"]))
    }

    private static func number(from value: Any?) -> Double? {
        switch value {
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }

    private static func date(from value: Any?) -> Date? {
        switch value {
        case let n as NSNumber: return Date(timeIntervalSince1970: n.doubleValue)
        case let s as String:
            if let secs = Double(s) { return Date(timeIntervalSince1970: secs) }
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f.date(from: s) { return d }
            f.formatOptions = [.withInternetDateTime]
            return f.date(from: s)
        default: return nil
        }
    }
}
