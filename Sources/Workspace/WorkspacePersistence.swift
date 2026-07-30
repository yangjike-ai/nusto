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
    /// The v1 paneTree encoding is identical to the live PaneTree Codable
    /// (both use `{"kind":"leaf","pane":{...}}`), so we decode directly.
    private struct WorkspaceV1: Codable {
        let id: UUID
        let name: String
        let cwd: URL?
        let createdAt: Date
        let paneTree: PaneTree
    }

    private struct EnvelopeV1: Codable {
        let activeId: UUID?
        let workspaces: [WorkspaceV1]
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
            let mainTab = WorkspaceTab(name: "main", paneTree: legacy.paneTree)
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
