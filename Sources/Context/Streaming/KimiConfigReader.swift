// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

/// Reads the user's default kimi CLI settings from `~/.kimi-code/config.toml`.
///
/// Gives the footer a sensible default model + thinking effort to display
/// *immediately* when a kimi pane is detected — overridden by real data
/// from `KimiWireScanner` once `llm.request` events arrive. Also provides
/// each model's `max_context_size`, the only on-disk source for the CTX
/// bar's ceiling (kimi's wire.jsonl usage events don't carry it).
///
/// Like `CodexConfigReader`, we only handle a small slice of TOML:
/// top-level scalar `key = "value"` pairs (`default_model`), the
/// `[thinking]` section (`effort`), and `[models."<id>"]` sections
/// (`max_context_size`, plus `model` / `display_name` / `support_efforts`
/// / `default_effort` for the footer's switcher popovers). Everything
/// else (`[[hooks]]`, capabilities arrays, …) is skipped. Arrays are
/// only recognized on a single line.
enum KimiConfigReader {
    static let defaultURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".kimi-code/config.toml")

    /// Per-model metadata from a `[models."<id>"]` section, used by the
    /// footer's kimi model/effort switcher. `max_context_size` stays in
    /// `Defaults.maxContextByModel` (the CTX bar's consumer).
    struct ModelInfo: Equatable {
        /// Short model id from the section's `model` key ("k3") — what
        /// `llm.request` events report.
        var modelId: String?
        var displayName: String?
        /// Effort levels the model accepts (`support_efforts`), in
        /// declared order. Empty = effort switching not offered.
        var supportEfforts: [String] = []
        var defaultEffort: String?
    }

    struct Defaults: Equatable {
        var model: String?
        var effort: String?
        /// Context window per model alias ("kimi-code/k3" → 1048576).
        var maxContextByModel: [String: Int] = [:]
        /// Switcher metadata per model alias.
        var models: [String: ModelInfo] = [:]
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
        var maxContextByModel: [String: Int] = [:]
        var models: [String: ModelInfo] = [:]
        // Current section header ("" = top level, before the first header).
        var section = ""
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") { section = line; continue }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            var val = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            // Strip trailing inline comment.
            if let hash = val.firstIndex(of: "#") {
                val = String(val[..<hash]).trimmingCharacters(in: .whitespaces)
            }
            if section.isEmpty {
                if key == "default_model" { model = unquote(val) }
            } else if section == "[thinking]" {
                if key == "effort" { effort = unquote(val) }
            } else if section.hasPrefix("[models."), let id = modelSectionId(section) {
                if key == "max_context_size", let size = Int(val) {
                    maxContextByModel[id] = size
                }
                var info = models[id] ?? ModelInfo()
                switch key {
                case "model": info.modelId = unquote(val)
                case "display_name": info.displayName = unquote(val)
                case "default_effort": info.defaultEffort = unquote(val)
                case "support_efforts": info.supportEfforts = parseStringArray(val)
                default: break
                }
                models[id] = info
            }
        }
        return Defaults(
            model: model,
            effort: effort,
            maxContextByModel: maxContextByModel,
            models: models
        )
    }

    /// Strip surrounding double quotes, if present.
    private static func unquote(_ val: String) -> String {
        if val.count >= 2, val.hasPrefix("\""), val.hasSuffix("\"") {
            return String(val.dropFirst().dropLast())
        }
        return val
    }

    /// Parse a TOML string array on one line: `[ "low", "high" ]`.
    /// Non-array values yield an empty list.
    private static func parseStringArray(_ val: String) -> [String] {
        guard val.hasPrefix("["), val.hasSuffix("]") else { return [] }
        return val.dropFirst().dropLast()
            .components(separatedBy: ",")
            .map { unquote($0.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.isEmpty }
    }

    /// `[models."kimi-code/k3"]` → `kimi-code/k3`. Returns nil for
    /// unquoted or malformed section headers.
    private static func modelSectionId(_ section: String) -> String? {
        guard let first = section.firstIndex(of: "\""),
              let last = section.lastIndex(of: "\""),
              first < last
        else { return nil }
        return String(section[section.index(after: first)..<last])
    }
}
