// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

/// Manages nusto's claude-code hook entries in `~/.claude/settings.json`.
///
/// Polling at 1.5 s already detects AI sessions starting / stopping in any
/// pane, but a hook fires within milliseconds of the actual event. With
/// the hook installed, the sidebar subtitle row + per-pane footer appear
/// the moment the user hits ⏎ on `claude`, instead of waiting up to 1.5 s
/// for the next poll tick.
///
/// Hook entries are tagged with `_nustoOwned: true` so uninstall removes
/// only what we added — other tools' hooks (statusline trackers,
/// open-island, etc.) are left intact.
final class ClaudeHookInstaller {
    static let ownerTag = "_nustoOwned"
    static let eventFilePath = "/tmp/nusto-cc-events.jsonl"
    /// UserDefaults key for the user's "real-time AI tracking" toggle.
    /// Stored outside SettingsModel because installation is a side-effect
    /// (writes to ~/.claude/settings.json) — UserDefaults makes the on/off
    /// state durable without changing the settings file format.
    static let prefKey = "nusto.quota.realtimeAITracking"
    /// Events we listen for. SessionStart/Stop bracket the session;
    /// Notification fires on permission prompts and other UI signals
    /// — useful for "AI is waiting on user" attention detection later.
    static let trackedEvents = ["SessionStart", "Stop", "Notification"]

    static var isEnabledByUser: Bool {
        UserDefaults.standard.bool(forKey: prefKey)
    }

    static func setEnabledPref(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: prefKey)
    }

    let claudeDir: URL
    let scriptDir: URL
    private let fileManager: FileManager

    init(claudeDir: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.claudeDir = claudeDir ?? fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude")
        self.scriptDir = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/nusto/bin")
    }

    var scriptURL: URL { scriptDir.appendingPathComponent("nusto-claude-hook") }
    var settingsURL: URL { claudeDir.appendingPathComponent("settings.json") }

    var isInstalled: Bool {
        guard fileManager.fileExists(atPath: scriptURL.path),
              let data = try? Data(contentsOf: settingsURL),
              let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = settings["hooks"] as? [String: Any]
        else { return false }
        for event in Self.trackedEvents {
            guard let entries = hooks[event] as? [[String: Any]] else { continue }
            if entries.contains(where: { $0[Self.ownerTag] as? Bool == true }) {
                return true
            }
        }
        return false
    }

    func install() throws {
        try writeScript()
        try modifySettings(install: true)
    }

    func uninstall() throws {
        try modifySettings(install: false)
        if fileManager.fileExists(atPath: scriptURL.path) {
            try fileManager.removeItem(at: scriptURL)
        }
    }

    // MARK: - Script

    private func writeScript() throws {
        try fileManager.createDirectory(at: scriptDir, withIntermediateDirectories: true)
        try Self.scriptBody.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
    }

    /// Tiny bridge: claude invokes us with the event name, we append a
    /// single JSON line to `/tmp/nusto-cc-events.jsonl`. nusto FSEvents
    /// that file and reacts. zsh-only because `tty` and `printf` are
    /// reliable across macOS shells; failures fall back to writing what
    /// we know without `tty`.
    static let scriptBody = """
    #!/bin/zsh
    # nusto-claude-hook — managed by nusto. Forwards claude code hook events
    # to /tmp/nusto-cc-events.jsonl so the sidebar can react in real time.
    set -u
    EVENT="${1:-unknown}"
    TS=$(date -u +%s)
    TTY=$(tty 2>/dev/null || echo "")
    INPUT=$(cat 2>/dev/null || echo "{}")
    # Single JSON line, append-only. nusto FSEvents this file.
    printf '{"event":"%s","ts":%s,"tty":"%s","payload":%s}\\n' \\
        "$EVENT" "$TS" "$TTY" "$INPUT" \\
        >> /tmp/nusto-cc-events.jsonl
    exit 0
    """

    // MARK: - Settings JSON

    private func modifySettings(install: Bool) throws {
        try fileManager.createDirectory(at: claudeDir, withIntermediateDirectories: true)

        var settings: [String: Any] = [:]
        if let data = try? Data(contentsOf: settingsURL),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            settings = parsed
        }

        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        for event in Self.trackedEvents {
            var entries = hooks[event] as? [[String: Any]] ?? []
            // Always strip our previous entries first; install path then
            // re-adds. Idempotent.
            entries.removeAll {
                ($0[Self.ownerTag] as? Bool) == true
            }
            if install {
                entries.append(nustoEntry(for: event))
            }
            if entries.isEmpty {
                hooks.removeValue(forKey: event)
            } else {
                hooks[event] = entries
            }
        }
        if hooks.isEmpty {
            settings.removeValue(forKey: "hooks")
        } else {
            settings["hooks"] = hooks
        }

        let data = try JSONSerialization.data(
            withJSONObject: settings,
            options: [.prettyPrinted, .sortedKeys]
        )
        try data.write(to: settingsURL, options: .atomic)
    }

    private func nustoEntry(for event: String) -> [String: Any] {
        // Match claude code's hook entry shape: an outer object with
        // "matcher" and a "hooks" list.
        [
            "matcher": "*",
            Self.ownerTag: true,
            "hooks": [[
                "type": "command",
                "command": "'\(scriptURL.path)' \(event)"
            ]]
        ]
    }
}
