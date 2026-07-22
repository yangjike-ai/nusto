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
    var tabs: [WorkspaceTab]
    var activeTabId: UUID
    var tabGroups: [WorkspaceTabGroup]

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

    init(id: UUID = UUID(),
         name: String,
         cwd: URL? = nil,
         createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.cwd = cwd
        self.createdAt = createdAt
        let mainTab = WorkspaceTab(
            name: "main",
            paneTree: PaneTree(.leaf(Pane(kind: .terminal, cwd: cwd?.path)))
        )
        self.tabs = [mainTab]
        self.activeTabId = mainTab.id
        self.tabGroups = []
    }

    /// The tab matching `activeTabId`. Returns nil only if persistence
    /// somehow points to a missing tab; callers should treat that as a
    /// recoverable bug and fall back to `tabs.first`.
    var activeTab: WorkspaceTab? {
        tabs.first(where: { $0.id == activeTabId })
    }

    static func validateName(_ name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { throw NameError.empty }
        if trimmed.count > maxNameLength {
            throw NameError.tooLong(maxLength: maxNameLength)
        }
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

struct PaneItem: Identifiable, Equatable {
    let pane: Pane
    let aiKind: AIKind?
    let cwd: String?
    var id: UUID { pane.id }
}

extension Workspace {
    /// Walks the given tab's pane tree in left-to-right order. The sidebar
    /// calls this for EVERY tab (not just the active one) to derive the
    /// per-tab type icons.
    @MainActor
    func paneItems(for tab: WorkspaceTab, using registry: PaneAIRegistry = .shared) -> [PaneItem] {
        let tree = tab.paneTree
        guard !tree.isEmpty else { return [] }
        var out: [PaneItem] = []
        Self.walkLeaves(node: tree.root) { pane in
            let ai = pane.kind == .terminal ? registry.aiKind(for: pane) : nil
            let cwd = registry.cwd(for: pane)
            out.append(PaneItem(pane: pane, aiKind: ai, cwd: cwd))
        }
        return out
    }

    /// Walks the active tab's pane tree in left-to-right order. Mirrors
    /// the pre-tabs behaviour: when the user closes the last pane we keep
    /// `root` as an undo placeholder but mark the tree empty.
    @MainActor
    func paneItems(using registry: PaneAIRegistry = .shared) -> [PaneItem] {
        guard let tab = activeTab else { return [] }
        return paneItems(for: tab, using: registry)
    }

    /// Leaf count of the active tab. Used by sidebar to hide chevrons.
    var leafCount: Int { activeTab?.paneTree.leafCount ?? 0 }
}
