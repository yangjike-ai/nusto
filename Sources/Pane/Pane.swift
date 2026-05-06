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

struct Pane: Identifiable, Equatable, Codable {
    let id: UUID
    var kind: Kind
    var title: String
    /// AI flavor for terminal panes spawned from a recognized AI CLI
    /// (claude-code, codex, gemini, …). `nil` for plain shells and for
    /// browser panes. Drives the per-space subtitle rows in the sidebar.
    var aiKind: AIKind?
    /// Working directory associated with this pane. Cached from the
    /// spawn-time `TerminalProcess.cwd` so the sidebar can show a path
    /// without holding a reference to the running process.
    var cwd: String?

    enum Kind: String, Codable {
        case terminal
        case browser
    }

    init(
        id: UUID = UUID(),
        kind: Kind,
        title: String = "",
        aiKind: AIKind? = nil,
        cwd: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title.isEmpty ? Self.defaultTitle(for: kind) : title
        self.aiKind = aiKind
        self.cwd = cwd
    }

    private static func defaultTitle(for kind: Kind) -> String {
        switch kind {
        case .terminal: "Terminal"
        case .browser: "Browser"
        }
    }
}
