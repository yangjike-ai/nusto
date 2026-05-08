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
        self.paneTree = PaneTree(.leaf(Pane(kind: .terminal, cwd: cwd?.path)))
    }

    static func validateName(_ name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { throw NameError.empty }
        if trimmed.count > maxNameLength {
            throw NameError.tooLong(maxLength: maxNameLength)
        }
    }

    /// Walks the pane tree in left-to-right order and returns AI session
    /// info for each leaf where either the runtime registry has detected
    /// an AI process OR the pane was spawned with a persisted aiKind hint
    /// (the "Inject demo AI panes" menu item uses the latter). Plain
    /// terminals and browser panes are excluded.
    @MainActor
    func aiSessions(using registry: PaneAIRegistry = .shared) -> [AISessionInfo] {
        var out: [AISessionInfo] = []
        Self.walkLeaves(node: paneTree.root) { pane in
            guard let kind = registry.aiKind(for: pane) else { return }
            let cwd = registry.cwd(for: pane)
            out.append(AISessionInfo(pane: pane, kind: kind, cwd: cwd))
        }
        return out
    }

    private static func walkLeaves(node: PaneNode, _ visit: (Pane) -> Void) {
        switch node {
        case .leaf(let p): visit(p)
        case .split(_, _, _, let l, let r):
            walkLeaves(node: l, visit)
            walkLeaves(node: r, visit)
        }
    }
}

struct AISessionInfo: Identifiable, Equatable {
    let pane: Pane
    let kind: AIKind
    let cwd: String?
    var id: UUID { pane.id }
}

struct PaneItem: Identifiable, Equatable {
    let pane: Pane
    /// Non-nil only for terminal panes that the registry has classified
    /// as an AI session OR whose `pane.aiKind` was seeded at spawn time.
    /// Browser panes are always nil here.
    let aiKind: AIKind?
    let cwd: String?
    var id: UUID { pane.id }
}

extension Workspace {
    /// Walks the pane tree in left-to-right order and returns one
    /// `PaneItem` per leaf, with `aiKind` populated only for terminal
    /// panes the registry recognizes (or that were spawned with an
    /// `aiKind` hint). Browser panes always carry `aiKind == nil`.
    @MainActor
    func paneItems(using registry: PaneAIRegistry = .shared) -> [PaneItem] {
        var out: [PaneItem] = []
        Self.walkLeaves(node: paneTree.root) { pane in
            let ai = pane.kind == .terminal ? registry.aiKind(for: pane) : nil
            let cwd = registry.cwd(for: pane)
            out.append(PaneItem(pane: pane, aiKind: ai, cwd: cwd))
        }
        return out
    }

    /// Number of leaf panes in this workspace. Used by the sidebar to
    /// hide the fold chevron on single-pane workspaces.
    var leafCount: Int { paneTree.leafCount }
}
