// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

/// Manages nusto's kimi-code hook entries in `~/.kimi-code/config.toml`.
///
/// Kimi supports the same hook event names as claude (`SessionStart`,
/// `UserPromptSubmit`, `Stop`, `Notification`) but registers them as
/// `[[hooks]]` array-of-tables blocks in its TOML config instead of a
/// JSON settings file. Each nusto block points at the same style of
/// TTY-resolving zsh bridge script as `ClaudeHookInstaller`; the script
/// appends to the shared `/tmp/nusto-cc-events.jsonl` with a
/// `"source":"kimi"` tag so `NustoClaudeEventListener` can tell the two
/// providers' events apart (claude lines carry no `source` field).
///
/// TOML has no place for claude's `_nustoOwned` JSON tag, so ownership
/// is identified by the command referencing our script path — uninstall
/// removes only blocks that mention it; other tools' hooks
/// (OpenIsland, etc.) are left intact.
final class KimiHookInstaller {
    /// Script basename doubles as the ownership marker inside config.toml.
    static let scriptName = "nusto-kimi-hook"
    static let eventFilePath = ClaudeHookInstaller.eventFilePath
    /// UserDefaults key for the kimi variant of the "real-time AI
    /// tracking" toggle (see ClaudeHookInstaller.prefKey).
    static let prefKey = "nusto.quota.realtimeAITracking.kimi"
    /// Same bracketing rationale as the claude hook: UserPromptSubmit/Stop
    /// bracket each turn; SessionStart/Notification feed attention.
    static let trackedEvents = ClaudeHookInstaller.trackedEvents

    static var isEnabledByUser: Bool {
        UserDefaults.standard.bool(forKey: prefKey)
    }

    static func setEnabledPref(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: prefKey)
    }

    let kimiDir: URL
    let scriptDir: URL
    private let fileManager: FileManager

    init(kimiDir: URL? = nil, scriptDir: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.kimiDir = kimiDir ?? fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".kimi-code")
        self.scriptDir = scriptDir ?? fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/nusto/bin")
    }

    var scriptURL: URL { scriptDir.appendingPathComponent(Self.scriptName) }
    var configURL: URL { kimiDir.appendingPathComponent("config.toml") }

    var isInstalled: Bool {
        guard fileManager.fileExists(atPath: scriptURL.path),
              let text = try? String(contentsOf: configURL, encoding: .utf8)
        else { return false }
        return Self.hasNustoBlocks(in: text)
    }

    func install() throws {
        try writeScript()
        try modifyConfig(install: true)
    }

    func uninstall() throws {
        try modifyConfig(install: false)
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

    /// Same bridge as the claude hook (kimi pipes the hook payload JSON to
    /// stdin and setsid()s the hook subprocess, so the tty walk is
    /// identical), with two differences: lines are tagged
    /// `"source":"kimi"`, and an empty stdin is normalized to `{}` so the
    /// emitted JSON stays valid even if kimi's stdin contract diverges
    /// from claude's.
    static let scriptBody = #"""
    #!/bin/zsh
    # nusto-kimi-hook — managed by nusto. Forwards kimi code hook events
    # to /tmp/nusto-cc-events.jsonl so the sidebar can react in real time.
    set -u
    EVENT="${1:-unknown}"
    TS=$(date -u +%s)
    INPUT=$(cat 2>/dev/null || true)
    [ -z "$INPUT" ] && INPUT='{}'

    resolve_tty() {
        local pid=$$
        local depth=0
        while [ "$depth" -lt 8 ] && [ -n "$pid" ] && [ "$pid" != "1" ]; do
            local t
            t=$(ps -o tty= -p "$pid" 2>/dev/null | tr -d ' \n' || true)
            case "$t" in
                ttys*) printf '/dev/%s' "$t"; return 0 ;;
            esac
            pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' \n' || true)
            depth=$((depth + 1))
        done
        return 1
    }
    TTY=$(resolve_tty || true)

    # Single JSON line, append-only. nusto FSEvents this file.
    printf '{"event":"%s","source":"kimi","ts":%s,"tty":"%s","payload":%s}\n' \
        "$EVENT" "$TS" "$TTY" "$INPUT" \
        >> /tmp/nusto-cc-events.jsonl
    exit 0
    """#

    // MARK: - config.toml

    private func modifyConfig(install: Bool) throws {
        try fileManager.createDirectory(at: kimiDir, withIntermediateDirectories: true)
        var text = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        text = Self.strippingNustoBlocks(from: text)
        if install {
            if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
            if !text.isEmpty { text += "\n" }
            text += Self.nustoBlocks(scriptPath: scriptURL.path)
        }
        try text.write(to: configURL, atomically: true, encoding: .utf8)
    }

    /// The four `[[hooks]]` blocks we manage, in the same key order the
    /// kimi CLI itself writes (event, command, timeout; no matcher = all).
    static func nustoBlocks(scriptPath: String) -> String {
        trackedEvents.map { event in
            """
            [[hooks]]
            event = "\(event)"
            command = "'\(scriptPath)' \(event)"
            timeout = 5

            """
        }.joined(separator: "\n")
    }

    /// True when any `[[hooks]]` block references our script — that block
    /// can only have been written by us.
    static func hasNustoBlocks(in text: String) -> Bool {
        hookBlocks(in: text).contains { $0.contains(scriptName) }
    }

    /// Remove every `[[hooks]]` block referencing our script, leaving all
    /// other content byte-identical. Idempotent install relies on this.
    static func strippingNustoBlocks(from text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            if lines[i].trimmingCharacters(in: .whitespaces) == "[[hooks]]" {
                var end = i + 1
                while end < lines.count,
                      !lines[end].trimmingCharacters(in: .whitespaces).hasPrefix("[") {
                    end += 1
                }
                let block = lines[i..<end].joined(separator: "\n")
                if block.contains(scriptName) {
                    lines.removeSubrange(i..<end)
                    continue
                }
                i = end
            } else {
                i += 1
            }
        }
        // Collapse the blank runs a removal can leave behind.
        var out: [String] = []
        var blanks = 0
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                blanks += 1
                if blanks > 1 { continue }
            } else {
                blanks = 0
            }
            out.append(line)
        }
        while out.first?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            out.removeFirst()
        }
        while out.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            out.removeLast()
        }
        return out.isEmpty ? "" : out.joined(separator: "\n") + "\n"
    }

    /// Every `[[hooks]] …` block (header line through the line before the
    /// next section header), for inspection.
    private static func hookBlocks(in text: String) -> [String] {
        var blocks: [String] = []
        let lines = text.components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            if lines[i].trimmingCharacters(in: .whitespaces) == "[[hooks]]" {
                var end = i + 1
                while end < lines.count,
                      !lines[end].trimmingCharacters(in: .whitespaces).hasPrefix("[") {
                    end += 1
                }
                blocks.append(lines[i..<end].joined(separator: "\n"))
                i = end
            } else {
                i += 1
            }
        }
        return blocks
    }
}
