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

struct Workspace: Identifiable, Equatable, Codable {
    let id: UUID
    var name: String
    var cwd: URL?
    var createdAt: Date
    var paneTree: PaneTree

    enum NameError: LocalizedError {
        case empty
        case tooLong(maxLength: Int)

        var errorDescription: String? {
            switch self {
            case .empty: "Workspace name cannot be empty."
            case .tooLong(let max): "Workspace name must be \(max) characters or fewer."
            }
        }
    }

    static let maxNameLength = 40

    init(id: UUID = UUID(), name: String, cwd: URL? = nil, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.cwd = cwd
        self.createdAt = createdAt
        self.paneTree = PaneTree(.leaf(Pane(kind: .terminal)))
    }

    static func validateName(_ name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { throw NameError.empty }
        if trimmed.count > maxNameLength {
            throw NameError.tooLong(maxLength: maxNameLength)
        }
    }

    /// Walks the pane tree in left-to-right order and returns every leaf
    /// pane whose `aiKind` is set. Plain terminals and browser panes are
    /// excluded — only AI sessions surface in the sidebar subtitle list.
    var aiSessions: [Pane] {
        Self.aiSessions(in: paneTree.root)
    }

    private static func aiSessions(in node: PaneNode) -> [Pane] {
        switch node {
        case .leaf(let p):
            return p.aiKind != nil ? [p] : []
        case .split(_, _, let l, let r):
            return aiSessions(in: l) + aiSessions(in: r)
        }
    }
}
