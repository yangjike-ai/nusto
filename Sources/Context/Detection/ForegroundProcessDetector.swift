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

import Foundation

enum AICliKind: String {
    case claude, codex, none

    static func detect(processName: String) -> AICliKind {
        let lower = processName.lowercased()
        if lower == "claude" { return .claude }
        if lower == "codex" { return .codex }
        return .none
    }
}

@MainActor
final class ForegroundProcessDetector {
    func foregroundProcess(forPaneId paneId: UUID,
                           ghosttyView: GhosttyTerminalView) -> (name: String, kind: AICliKind) {
        let name = ghosttyView.foregroundProcessName() ?? "zsh"
        return (name, AICliKind.detect(processName: name))
    }
}

extension GhosttyTerminalView {
    func foregroundProcessName() -> String? {
        return nil  // PLAN 1 FOLLOWUP — wire ghostty_surface_command_name when available
    }
}
