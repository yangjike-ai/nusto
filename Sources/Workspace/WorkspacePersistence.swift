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

struct WorkspacePersistenceFile: Codable {
    var workspaces: [Workspace]
    var activeId: UUID?
}

final class WorkspacePersistence {

    private static let currentSchemaVersion = 2

    private struct EnvelopeV2: Codable {
        let schemaVersion: Int
        let workspaces: [Workspace]
        let activeId: UUID?
    }

    /// A workspace as it appeared in v1 — `paneTree` at the top level,
    /// no `tabs` / `activeTabId` / `tabGroups`. Used only for migration.
    private struct WorkspaceV1: Codable {
        let id: UUID
        let name: String
        let cwd: URL?
        let createdAt: Date
        let paneTree: PaneTreeV1
    }

    private struct EnvelopeV1: Codable {
        let activeId: UUID?
        let workspaces: [WorkspaceV1]
    }

    /// v1 PaneTree format: root is encoded as a keyed object with either
    /// a "leaf" key or a "split" key (not the current PaneNode format).
    private struct PaneTreeV1: Codable {
        let root: PaneNodeV1
        let focusedPaneId: UUID?

        func toPaneTree() -> PaneTree {
            var tree = PaneTree(root.toPaneNode())
            if let focused = focusedPaneId, tree.allPaneIds.contains(focused) {
                tree.focus(paneId: focused)
            }
            return tree
        }
    }

    /// v1 PaneNode — encoded as `{ "leaf": { "id": ..., "kind": ... } }`
    /// or `{ "split": { ... } }`. This differs from the current PaneNode
    /// encoding which uses `{ "kind": "leaf", "pane": { ... } }`.
    private indirect enum PaneNodeV1: Codable {
        case leaf(id: UUID, kind: Pane.Kind)
        case split(direction: SplitDirection, ratio: Double, left: PaneNodeV1, right: PaneNodeV1)

        private struct LeafPayload: Codable {
            let id: UUID
            let kind: Pane.Kind
        }

        private struct SplitPayload: Codable {
            let direction: SplitDirection
            let ratio: Double
            let left: PaneNodeV1
            let right: PaneNodeV1
        }

        private enum CodingKeys: String, CodingKey { case leaf, split }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let payload = try c.decodeIfPresent(LeafPayload.self, forKey: .leaf) {
                self = .leaf(id: payload.id, kind: payload.kind)
            } else {
                let payload = try c.decode(SplitPayload.self, forKey: .split)
                self = .split(
                    direction: payload.direction, ratio: payload.ratio,
                    left: payload.left, right: payload.right
                )
            }
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .leaf(let id, let kind):
                try c.encode(LeafPayload(id: id, kind: kind), forKey: .leaf)
            case .split(let direction, let ratio, let left, let right):
                try c.encode(
                    SplitPayload(direction: direction, ratio: ratio, left: left, right: right),
                    forKey: .split
                )
            }
        }

        func toPaneNode() -> PaneNode {
            switch self {
            case .leaf(let id, let kind):
                return .leaf(Pane(id: id, kind: kind))
            case .split(let direction, let ratio, let left, let right):
                return .split(
                    id: UUID(), direction: direction, ratio: ratio,
                    left: left.toPaneNode(), right: right.toPaneNode()
                )
            }
        }
    }

    private let fileURL: URL

    init(directory: URL) {
        self.fileURL = directory.appendingPathComponent("workspaces.json")
    }

    convenience init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.init(directory: home.appendingPathComponent(".config/nusto"))
    }

    func save(workspaces: [Workspace], activeId: UUID?) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let payload = EnvelopeV2(
            schemaVersion: Self.currentSchemaVersion,
            workspaces: workspaces,
            activeId: activeId
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(payload).write(to: fileURL, options: .atomic)
    }

    func load() throws -> WorkspacePersistenceFile {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return WorkspacePersistenceFile(workspaces: [], activeId: nil)
        }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        // Try v2 first. If the JSON has no `schemaVersion` field, fall back to v1.
        if let v2 = try? decoder.decode(EnvelopeV2.self, from: data),
           v2.schemaVersion == Self.currentSchemaVersion {
            return WorkspacePersistenceFile(workspaces: v2.workspaces, activeId: v2.activeId)
        }

        let v1 = try decoder.decode(EnvelopeV1.self, from: data)
        let migrated = v1.workspaces.map { legacy -> Workspace in
            let mainTab = WorkspaceTab(name: "main", paneTree: legacy.paneTree.toPaneTree())
            var ws = Workspace(
                id: legacy.id,
                name: legacy.name,
                cwd: legacy.cwd,
                createdAt: legacy.createdAt
            )
            ws.tabs = [mainTab]
            ws.activeTabId = mainTab.id
            return ws
        }
        return WorkspacePersistenceFile(workspaces: migrated, activeId: v1.activeId)
    }
}
