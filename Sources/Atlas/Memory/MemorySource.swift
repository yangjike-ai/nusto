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

import SwiftUI

enum MemorySource: String, Codable, CaseIterable, Sendable {
    case global             // ~/.claude/CLAUDE.md
    case userClaudeMd       // <project>/CLAUDE.md
    case autoMemory         // ~/.claude/projects/*/memory/*.md
    case grokMemory         // $GROK_HOME/memory/MEMORY.md + */MEMORY.md
    case agentsMd           // <project>/AGENTS.md (Codex + universal AGENTS convention)
    case geminiMd           // <project>/GEMINI.md, ~/.gemini/*.md
    case cursorRules        // <project>/.cursor/rules/*.md, .cursorrules
    case aiderHistory       // <project>/.aider.chat.history.md (default OFF)
    case obsidianVault      // user-configured vault path → all *.md
    case customPath         // user-added arbitrary directory
    case cmuxFork           // legacy

    var color: Color {
        switch self {
        case .global:         Palette.success
        case .userClaudeMd:   Palette.blueCodex
        case .autoMemory:     Palette.purpleClaude
        case .grokMemory:     Color(red: 0.70, green: 0.82, blue: 0.95)
        case .agentsMd:       Palette.cyan
        case .geminiMd:       Color(red: 0.55, green: 0.78, blue: 0.95)
        case .cursorRules:    Color(red: 1.00, green: 0.72, blue: 0.42)
        case .aiderHistory:   Color(red: 0.92, green: 0.62, blue: 0.32)
        case .obsidianVault:  Color(red: 0.78, green: 0.55, blue: 0.97)
        case .customPath:     Palette.subtleText
        case .cmuxFork:       Palette.cyan
        }
    }

    var label: String {
        switch self {
        case .global:         "global"
        case .userClaudeMd:   "CLAUDE.md"
        case .autoMemory:     "auto-memory"
        case .grokMemory:     "Grok memory"
        case .agentsMd:       "AGENTS.md"
        case .geminiMd:       "GEMINI"
        case .cursorRules:    "cursor"
        case .aiderHistory:   "aider"
        case .obsidianVault:  "obsidian"
        case .customPath:     "custom"
        case .cmuxFork:       "cmux"
        }
    }

    /// One-line description shown in Settings next to the toggle.
    var settingsBlurb: String {
        switch self {
        case .global:         "~/.claude/CLAUDE.md, ~/.kimi-code/AGENTS.md"
        case .userClaudeMd:   "<workspace>/CLAUDE.md (per-project Claude instructions)"
        case .autoMemory:     "~/.claude/projects/*/memory/*.md"
        case .grokMemory:     "$GROK_HOME/memory/MEMORY.md and workspace MEMORY.md files"
        case .agentsMd:       "<workspace>/AGENTS.md (Codex + universal convention)"
        case .geminiMd:       "<workspace>/GEMINI.md, ~/.gemini/*.md"
        case .cursorRules:    "<workspace>/.cursor/rules/*.md, .cursorrules"
        case .aiderHistory:   "<workspace>/.aider.chat.history.md (often huge — off by default)"
        case .obsidianVault:  "All *.md under a configured Obsidian vault path"
        case .customPath:     "User-added directories (any *.md)"
        case .cmuxFork:       "(legacy)"
        }
    }

    /// Default for whether this source is enabled out of the box.
    var defaultEnabled: Bool {
        switch self {
        case .aiderHistory, .obsidianVault, .customPath, .cmuxFork: false
        default: true
        }
    }
}
