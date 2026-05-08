// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.
//
// Adapted for nusto from manaflow-ai/open-vibe-island installer pattern.
// Original license: AGPL-3.0+ — preserved.

import Foundation

final class ClaudeStatusLineInstaller {
    static let originalCommandKey = "_nustoOriginalStatusLine"

    let claudeDir: URL
    private let fileManager: FileManager

    init(claudeDir: URL? = nil, fileManager: FileManager = .default) {
        self.claudeDir = claudeDir ?? fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude")
        self.fileManager = fileManager
    }

    var scriptDirURL: URL { claudeDir.appendingPathComponent("scripts") }
    var scriptURL: URL { scriptDirURL.appendingPathComponent(StatusLineScript.scriptName) }
    var wrappedScriptURL: URL { scriptDirURL.appendingPathComponent(StatusLineScript.wrappedScriptName) }
    var settingsURL: URL { claudeDir.appendingPathComponent("settings.json") }

    func install() throws {
        try writeScript()
        try writeSettings()
    }

    /// Silently refresh `~/.claude/scripts/nusto-statusline` when the on-disk
    /// content differs from the compiled `StatusLineScript.body`. Used at
    /// app launch so users who installed an older nusto version pick up
    /// script changes (new event emissions, bug fixes) without needing to
    /// click Uninstall + Install in Settings.
    ///
    /// No-op when the script doesn't exist (user never installed → nothing
    /// to refresh; the install prompt path handles fresh installs). Doesn't
    /// touch `settings.json`: the wrapper command points at the same script
    /// path, so updating the script body is sufficient.
    func refreshScriptIfStale() throws {
        guard fileManager.fileExists(atPath: scriptURL.path) else { return }
        let onDisk = try? String(contentsOf: scriptURL, encoding: .utf8)
        guard onDisk != StatusLineScript.body else { return }
        try fileManager.createDirectory(at: scriptDirURL, withIntermediateDirectories: true)
        try StatusLineScript.body.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
    }

    func uninstall() throws {
        if fileManager.fileExists(atPath: scriptURL.path) {
            try fileManager.removeItem(at: scriptURL)
        }
        if fileManager.fileExists(atPath: wrappedScriptURL.path) {
            try fileManager.removeItem(at: wrappedScriptURL)
        }
        try restoreSettings()
    }

    private func writeScript() throws {
        try fileManager.createDirectory(at: scriptDirURL, withIntermediateDirectories: true)
        try StatusLineScript.body.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
    }

    private func writeSettings() throws {
        try fileManager.createDirectory(at: claudeDir, withIntermediateDirectories: true)

        var settings: [String: Any] = [:]
        if let data = try? Data(contentsOf: settingsURL),
           let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
            settings = parsed
        }

        // Capture (or re-capture) the upstream statusLine command so we
        // can restore it on uninstall and forward to it at runtime. The
        // earlier version only set this when `originalCommandKey` was
        // nil — that meant if a third party (claude-hud, another
        // wrapper, etc.) replaced the statusLine while nusto's
        // integration was off, re-enabling nusto would forward to a
        // stale value instead of the current one. Always refresh from
        // whatever's there now, as long as it isn't already pointing
        // back at our own script (which would create an infinite
        // wrap loop).
        if let existing = settings["statusLine"] as? [String: Any],
           let cmd = existing["command"] as? String,
           !cmd.contains(StatusLineScript.scriptName) {
            settings[Self.originalCommandKey] = cmd
        }

        // Stash the upstream command into a side-car .sh so the wrapper
        // can `bash` it without shell-escaping any single quotes — claude-hud's
        // statusLine command, for instance, embeds `'\"'\"'` quoting that
        // breaks if you try to pass it through an env var.
        let original = settings[Self.originalCommandKey] as? String ?? ""
        try original.write(to: wrappedScriptURL, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrappedScriptURL.path)

        // claude's settings schema validates `type: "command"`; without
        // it, the whole settings.json gets discarded. Preserve `padding`
        // from any prior config so visual layout stays consistent (the
        // user sees the same indent claude-hud expected).
        var newStatusLine: [String: Any] = [
            "type": "command",
            "command": "bash \(scriptURL.path)"
        ]
        if let prev = settings["statusLine"] as? [String: Any],
           let padding = prev["padding"] {
            newStatusLine["padding"] = padding
        }
        settings["statusLine"] = newStatusLine

        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: settingsURL, options: .atomic)
    }

    private func restoreSettings() throws {
        guard let data = try? Data(contentsOf: settingsURL),
              var settings = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }

        if let original = settings[Self.originalCommandKey] as? String {
            // Preserve `padding` if the current (nusto-managed) statusLine
            // had one — the user may have customized it and we don't want
            // uninstall to reset the layout. `type: "command"` is required
            // by claude's schema, otherwise the whole settings.json gets
            // discarded with a "Settings Error" prompt at startup.
            var restored: [String: Any] = ["type": "command", "command": original]
            if let prev = settings["statusLine"] as? [String: Any],
               let padding = prev["padding"] {
                restored["padding"] = padding
            }
            settings["statusLine"] = restored
            settings.removeValue(forKey: Self.originalCommandKey)
        } else {
            settings.removeValue(forKey: "statusLine")
        }

        let outData = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
        try outData.write(to: settingsURL, options: .atomic)
    }
}
