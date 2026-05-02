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
    var settingsURL: URL { claudeDir.appendingPathComponent("settings.json") }

    func install() throws {
        try writeScript()
        try writeSettings()
    }

    func uninstall() throws {
        if fileManager.fileExists(atPath: scriptURL.path) {
            try fileManager.removeItem(at: scriptURL)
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

        if let existing = settings["statusLine"] as? [String: Any],
           let cmd = existing["command"] as? String,
           !cmd.contains(StatusLineScript.scriptName),
           settings[Self.originalCommandKey] == nil {
            settings[Self.originalCommandKey] = cmd
        }

        settings["statusLine"] = [
            "command": "_NUSTO_WRAPPED_STATUSLINE='\(settings[Self.originalCommandKey] as? String ?? "")' bash \(scriptURL.path)"
        ]

        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: settingsURL, options: .atomic)
    }

    private func restoreSettings() throws {
        guard let data = try? Data(contentsOf: settingsURL),
              var settings = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }

        if let original = settings[Self.originalCommandKey] as? String {
            settings["statusLine"] = ["command": original]
            settings.removeValue(forKey: Self.originalCommandKey)
        } else {
            settings.removeValue(forKey: "statusLine")
        }

        let outData = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
        try outData.write(to: settingsURL, options: .atomic)
    }
}
