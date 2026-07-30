// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
// Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import AppKit

/// Reads / writes the user's shortcut overrides at
/// `~/.config/nusto/shortcuts.json`. Each entry is `{ key, modifiers,
/// action }` where `modifiers` is an array of strings drawn from
/// {cmd, shift, opt, ctrl}, and `action` is one of the cases of
/// `ShortcutAction` (with `switchWorkspace` written as `switchWorkspace:N`,
/// `switchTab` written as `switchTab:N`).
enum ShortcutPersistence {
    static var fileURL: URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/nusto")
        return dir.appendingPathComponent("shortcuts.json")
    }

    /// Default JSON the user sees in the editor when no overrides exist.
    static var defaultsJSON: String {
        let entries = ShortcutDefinitions.builtin.map { encode($0) }
        let data = try! JSONSerialization.data(
            withJSONObject: entries, options: [.prettyPrinted, .sortedKeys]
        )
        return String(data: data, encoding: .utf8) ?? "[]"
    }

    /// Load merged bindings: built-ins overridden by anything in the
    /// user's file. Bad / missing file → built-ins.
    ///
    /// Merge strategy: start from `ShortcutDefinitions.builtin`, then for
    /// each entry in the user file remove any built-in with the same
    /// `(key, modifiers)` pair and append the user entry. This means new
    /// built-in shortcuts added in future releases appear automatically
    /// unless the user has explicitly bound that same key combo themselves.
    static func loadBindings() -> [ShortcutBinding] {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL) else {
            return ShortcutDefinitions.builtin
        }
        do {
            let userBindings = try parse(data: data)
            var merged = ShortcutDefinitions.builtin
            for userBinding in userBindings {
                merged.removeAll {
                    $0.key == userBinding.key && $0.modifiers == userBinding.modifiers
                }
                merged.append(userBinding)
            }
            return merged
        } catch {
            // Fall back silently — Settings UI surfaces the error when
            // the user is editing.
            return ShortcutDefinitions.builtin
        }
    }

    /// Validate + persist. Throws on parse error so Settings can surface it.
    static func save(jsonText: String) throws {
        guard let data = jsonText.data(using: .utf8) else {
            throw NSError(domain: "nusto.shortcuts", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Not valid UTF-8"])
        }
        _ = try parse(data: data)  // validates
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: fileURL, options: .atomic)
    }

    /// Read user's file as raw text (for the editor pre-populated state).
    static func currentText() -> String {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let s = try? String(contentsOf: fileURL) else {
            return defaultsJSON
        }
        return s
    }

    static func parseActionForTesting(_ serialized: String) throws -> ShortcutAction {
        try parseAction(serialized, idx: 0)
    }

    // MARK: - Codec

    private static func encode(_ b: ShortcutBinding) -> [String: Any] {
        var mods: [String] = []
        if b.modifiers.contains(.command)  { mods.append("cmd") }
        if b.modifiers.contains(.shift)    { mods.append("shift") }
        if b.modifiers.contains(.option)   { mods.append("opt") }
        if b.modifiers.contains(.control)  { mods.append("ctrl") }
        return [
            "key": b.key,
            "modifiers": mods,
            "action": encode(b.action),
        ]
    }

    private static func encode(_ a: ShortcutAction) -> String {
        switch a {
        case .newWorkspace:           "newWorkspace"
        case .newPaneInWorkspace:     "newPaneInWorkspace"
        case .newBrowserPane:         "newBrowserPane"
        case .splitRight:             "splitRight"
        case .splitDown:              "splitDown"
        case .closePane:              "closePane"
        case .closeWorkspace:         "closeWorkspace"
        case .switchWorkspace(let i): "switchWorkspace:\(i)"
        case .switchTab(let i):       "switchTab:\(i)"
        case .nextTab:                "nextTab"
        case .prevTab:                "prevTab"
        case .nextWorkspace:          "nextWorkspace"
        case .prevWorkspace:          "prevWorkspace"
        // Keep the legacy serialized name so existing shortcuts.json files
        // remain byte-compatible even though the action now switches density.
        case .toggleSidebarDensity:   "toggleSidebarPin"
        case .openPalette:            "openPalette"
        case .toggleAtlasFullMode:    "toggleAtlasFullMode"
        case .openSettings:           "openSettings"
        case .clearScrollback:        "clearScrollback"
        case .newWindow:              "newWindow"
        case .insertMemoryAtCursor:   "insertMemoryAtCursor"
        case .openFindBar:            "openFindBar"
        case .toggleCopyMode:         "toggleCopyMode"
        case .showBrowserDevToolsHint: "showBrowserDevToolsHint"
        }
    }

    private static func parse(data: Data) throws -> [ShortcutBinding] {
        guard let arr = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw NSError(domain: "nusto.shortcuts", code: 2,
                          userInfo: [NSLocalizedDescriptionKey:
                            "Top-level value must be an array of binding objects"])
        }
        return try arr.enumerated().map { idx, dict -> ShortcutBinding in
            guard let key = dict["key"] as? String, !key.isEmpty else {
                throw NSError(domain: "nusto.shortcuts", code: 3,
                              userInfo: [NSLocalizedDescriptionKey:
                                "Entry #\(idx + 1): missing or empty `key`"])
            }
            let modsArr = (dict["modifiers"] as? [String]) ?? []
            var mods: NSEvent.ModifierFlags = []
            for m in modsArr {
                switch m.lowercased() {
                case "cmd", "command":  mods.insert(.command)
                case "shift":           mods.insert(.shift)
                case "opt", "option", "alt": mods.insert(.option)
                case "ctrl", "control": mods.insert(.control)
                default:
                    throw NSError(domain: "nusto.shortcuts", code: 4,
                                  userInfo: [NSLocalizedDescriptionKey:
                                    "Entry #\(idx + 1): unknown modifier `\(m)`"])
                }
            }
            guard let actionStr = dict["action"] as? String else {
                throw NSError(domain: "nusto.shortcuts", code: 5,
                              userInfo: [NSLocalizedDescriptionKey:
                                "Entry #\(idx + 1): missing `action`"])
            }
            let action = try parseAction(actionStr, idx: idx)
            return ShortcutBinding(key: key, modifiers: mods, action: action)
        }
    }

    private static func parseAction(_ s: String, idx: Int) throws -> ShortcutAction {
        if s.hasPrefix("switchWorkspace:") {
            let n = Int(s.dropFirst("switchWorkspace:".count)) ?? -1
            guard (0..<9).contains(n) else {
                throw NSError(domain: "nusto.shortcuts", code: 6,
                              userInfo: [NSLocalizedDescriptionKey:
                                "Entry #\(idx + 1): switchWorkspace index must be 0-8"])
            }
            return .switchWorkspace(index: n)
        }
        if s.hasPrefix("switchTab:") {
            let n = Int(s.dropFirst("switchTab:".count)) ?? -1
            guard (0..<9).contains(n) else {
                throw NSError(domain: "nusto.shortcuts", code: 6,
                              userInfo: [NSLocalizedDescriptionKey:
                                "Entry #\(idx + 1): switchTab index must be 0-8"])
            }
            return .switchTab(index: n)
        }
        switch s {
        case "newWorkspace":         return .newWorkspace
        case "newPaneInWorkspace":   return .newPaneInWorkspace
        case "newBrowserPane":       return .newBrowserPane
        case "splitRight":           return .splitRight
        case "splitDown":            return .splitDown
        case "closePane":            return .closePane
        case "closeWorkspace":       return .closeWorkspace
        case "nextTab":              return .nextTab
        case "prevTab":              return .prevTab
        case "nextWorkspace":        return .nextWorkspace
        case "prevWorkspace":        return .prevWorkspace
        case "toggleSidebarPin", "toggleSidebarDensity":
            return .toggleSidebarDensity
        case "openPalette":          return .openPalette
        case "toggleAtlasFullMode":  return .toggleAtlasFullMode
        case "openSettings":         return .openSettings
        case "clearScrollback":      return .clearScrollback
        case "newWindow":            return .newWindow
        case "insertMemoryAtCursor": return .insertMemoryAtCursor
        case "openFindBar":          return .openFindBar
        case "toggleCopyMode":       return .toggleCopyMode
        case "showBrowserDevToolsHint": return .showBrowserDevToolsHint
        default:
            throw NSError(domain: "nusto.shortcuts", code: 7,
                          userInfo: [NSLocalizedDescriptionKey:
                            "Entry #\(idx + 1): unknown action `\(s)`"])
        }
    }
}
