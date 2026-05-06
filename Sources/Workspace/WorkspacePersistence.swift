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
        let payload = WorkspacePersistenceFile(workspaces: workspaces, activeId: activeId)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(payload)
        try data.write(to: fileURL, options: .atomic)
    }

    func load() throws -> WorkspacePersistenceFile {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return WorkspacePersistenceFile(workspaces: [], activeId: nil)
        }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(WorkspacePersistenceFile.self, from: data)
    }
}
