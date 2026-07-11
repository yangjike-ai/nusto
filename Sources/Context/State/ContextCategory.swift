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

enum ContextCategory: String, CaseIterable, Codable, Hashable {
    case system, memory, files, turns, toolResults, toolUseInput
    case codexInputFresh
    case codexInputCached

    var label: String {
        switch self {
        case .system: "System"
        case .memory: "Memory"
        case .files: "Files"
        case .turns: "Turns"
        case .toolResults: "Tool Results"
        case .toolUseInput: "Tool Input"
        case .codexInputFresh: "Input · fresh"
        case .codexInputCached: "Input · cached"
        }
    }

    var color: Color {
        switch self {
        case .system: Palette.purpleClaude
        case .memory: Palette.warning
        case .files: Palette.blueCodex
        case .turns: Palette.success
        case .toolResults: Palette.subtleText
        case .toolUseInput: Palette.subtleText.opacity(0.65)
        case .codexInputFresh: Palette.blueCodex
        case .codexInputCached: Palette.cyan.opacity(0.65)
        }
    }
}
