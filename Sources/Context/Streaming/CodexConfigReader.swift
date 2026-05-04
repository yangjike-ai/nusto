// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

/// Reads the user's default codex CLI settings from `~/.codex/config.toml`.
///
/// Codex CLI v0.128+ stores its session state in SQLite (state_5.sqlite)
/// rather than streaming a `rollout-*.jsonl` like the older Codex Desktop /
/// VSCode integration does. That makes our `CodexRolloutScanner` blind to
/// freshly-started npm CLI sessions until the user sends the first message
/// (and even then, the npm CLI doesn't actively write JSONL during the
/// session). Reading the config gives the footer a sensible default
/// model + reasoning_effort to display *immediately* when a codex pane is
/// detected — overridden by real data from the scanner once it arrives.
///
/// We only handle a small slice of TOML: top-level scalar `key = "value"`
/// pairs above the first section header. That's enough for `model` and
/// `model_reasoning_effort`, which sit at the top of the file.
enum CodexConfigReader {
    static let defaultURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".codex/config.toml")

    struct Defaults: Equatable {
        var model: String?
        var reasoningEffort: String?
    }

    static func load(from url: URL = defaultURL) -> Defaults {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return Defaults()
        }
        return parse(text)
    }

    static func parse(_ text: String) -> Defaults {
        var model: String?
        var effort: String?
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            // First section header ([features], [marketplaces.…], etc.)
            // ends the top-level scalar region.
            if line.hasPrefix("[") { break }
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            var val = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            // Strip trailing inline comment.
            if let hash = val.firstIndex(of: "#") {
                val = String(val[..<hash]).trimmingCharacters(in: .whitespaces)
            }
            // Strip surrounding double quotes.
            if val.count >= 2, val.hasPrefix("\""), val.hasSuffix("\"") {
                val = String(val.dropFirst().dropLast())
            }
            switch key {
            case "model": model = val
            case "model_reasoning_effort": effort = val
            default: break
            }
        }
        return Defaults(model: model, reasoningEffort: effort)
    }
}
