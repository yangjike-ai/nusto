// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

/// Reads the user's Claude Code settings from `~/.claude/settings.json`.
///
/// Claude's transcript schema only carries the model on `assistant` turns,
/// so the per-pane footer can't show model+effort until the user has sent
/// at least one message. Settings.json gives us a fallback for the
/// reasoning effort (`effortLevel`) — set by `/effort` slash command,
/// claude-hud, or directly — so a freshly-started claude pane can at
/// least display the configured effort right away. Real per-turn data
/// (model name, refined effort) still wins via the transcript scanner.
///
/// We deliberately don't try to seed a default model: claude has no
/// equivalent of codex's `~/.codex/config.toml model` key. ANTHROPIC_MODEL
/// is a runtime env var, not persisted, and the on-disk settings file
/// doesn't carry a model preference.
enum ClaudeConfigReader {
    static let defaultURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/settings.json")

    struct Defaults: Equatable {
        var effortLevel: String?
    }

    static func load(from url: URL = defaultURL) -> Defaults {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return Defaults() }
        return Defaults(effortLevel: json["effortLevel"] as? String)
    }
}
