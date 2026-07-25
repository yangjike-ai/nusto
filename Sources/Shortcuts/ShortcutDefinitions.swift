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

enum ShortcutAction {
    case newWorkspace
    case newPaneInWorkspace
    case newBrowserPane
    case splitRight
    case splitDown
    case closePane
    case closeWorkspace
    case switchWorkspace(index: Int)
    case switchTab(index: Int)
    case nextTab
    case prevTab
    case nextWorkspace
    case prevWorkspace
    case toggleSidebarDensity
    case openPalette
    case toggleAtlasFullMode
    case openSettings
    case clearScrollback
    case newWindow
    case insertMemoryAtCursor
    case openFindBar
    case toggleCopyMode
    case showBrowserDevToolsHint
}

struct ShortcutBinding {
    let key: String
    let modifiers: NSEvent.ModifierFlags
    let action: ShortcutAction
}

enum ShortcutDefinitions {
    /// User-overridable bindings, loaded from
    /// `~/.config/nusto/shortcuts.json` if present, falling back to
    /// `builtin`. AppDelegate reads this once at launch — restart for
    /// edits to take effect (Settings UI hints this).
    static let all: [ShortcutBinding] = ShortcutPersistence.loadBindings()

    static let builtin: [ShortcutBinding] = [
        .init(key: "n", modifiers: [.command], action: .newWorkspace),
        .init(key: "t", modifiers: [.command], action: .newPaneInWorkspace),
        .init(key: "d", modifiers: [.command], action: .splitRight),
        .init(key: "d", modifiers: [.command, .shift], action: .splitDown),
        .init(key: "w", modifiers: [.command], action: .closePane),
        .init(key: "w", modifiers: [.command, .shift], action: .closeWorkspace),
        .init(key: "b", modifiers: [.command], action: .newBrowserPane),
        .init(key: "b", modifiers: [.command, .shift], action: .toggleSidebarDensity),
        .init(key: "k", modifiers: [.command], action: .openPalette),
        .init(key: "k", modifiers: [.command, .shift], action: .clearScrollback),
        .init(key: "m", modifiers: [.command, .shift], action: .toggleAtlasFullMode),
        .init(key: ",", modifiers: [.command], action: .openSettings),
        .init(key: "n", modifiers: [.command, .shift], action: .newWindow),
        .init(key: "i", modifiers: [.command, .shift], action: .insertMemoryAtCursor),
        .init(key: "f", modifiers: [.command], action: .openFindBar),
        .init(key: "j", modifiers: [.command, .shift], action: .toggleCopyMode),
        // ⌥⌘I — DevTools discovery shortcut for browser panes. Programmatic
        // Web Inspector toggle requires private WebKit API; we ship
        // `isInspectable = true` (BrowserPane.swift) so right-click →
        // Inspect Element works. ⌥⌘I logs a Console hint so users probing
        // the standard DevTools shortcut get a breadcrumb.
        .init(key: "i", modifiers: [.command, .option], action: .showBrowserDevToolsHint),
        // Tab cycle: ⌃Tab / ⌃⇧Tab — browser convention for next/prev tab.
        // NSEvent.characters for Tab is "\t" (U+0009).
        .init(key: "\t", modifiers: [.control], action: .nextTab),
        .init(key: "\t", modifiers: [.control, .shift], action: .prevTab),
        // Workspace cycle: ⌘⌥→ / ⌘⌥← .
        // NSEvent.characters for arrow keys uses the macOS private-use-area
        // scalars: right = U+F703, left = U+F702 (NSRightArrowFunctionKey /
        // NSLeftArrowFunctionKey). The matches() function compares characters
        // lowercased, which leaves these PUA scalars unchanged.
        .init(key: "\u{F703}", modifiers: [.command, .option], action: .nextWorkspace),
        .init(key: "\u{F702}", modifiers: [.command, .option], action: .prevWorkspace),
    ]
    // Tab switch: ⌘1..9 — switch to tab by position in the active workspace.
    + (1...9).map {
        .init(key: "\($0)", modifiers: [.command], action: .switchTab(index: $0 - 1))
    }
    // Workspace switch: ⌘⌥1..9 — moved here from the old ⌘1..9 binding.
    + (1...9).map {
        .init(key: "\($0)", modifiers: [.command, .option], action: .switchWorkspace(index: $0 - 1))
    }
    // Browser-pane entry points stay unbound while the feature is gated
    // off. The actions themselves remain in `ShortcutAction` so existing
    // user shortcuts.json keeps parsing.
    .filter { binding in
        if FeatureFlags.browserPane { return true }
        switch binding.action {
        case .newBrowserPane, .showBrowserDevToolsHint: return false
        default: return true
        }
    }
}
