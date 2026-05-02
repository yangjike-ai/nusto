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

enum MemorySource: String, Codable, CaseIterable {
    case userClaudeMd
    case autoMemory
    case global
    case cmuxFork

    var color: Color {
        switch self {
        case .userClaudeMd: Palette.blueCodex
        case .autoMemory:   Palette.purpleClaude
        case .global:       Palette.success
        case .cmuxFork:     Palette.cyan
        }
    }

    var label: String {
        switch self {
        case .userClaudeMd: "CLAUDE.md"
        case .autoMemory:   "auto-memory"
        case .global:       "global"
        case .cmuxFork:     "cmux"
        }
    }
}
