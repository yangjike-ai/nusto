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

struct LayoutPersistence {
    private let fileURL: URL

    init(directory: URL? = nil) {
        let dir = directory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/nusto")
        self.fileURL = dir.appendingPathComponent("atlas-layout.json")
    }

    func save(_ positions: [UUID: CGPoint]) throws {
        let dict = positions.mapValues { ["x": $0.x, "y": $0.y] }
        let serializable = Dictionary(uniqueKeysWithValues: dict.map { ($0.key.uuidString, $0.value) })
        let data = try JSONSerialization.data(withJSONObject: serializable, options: .prettyPrinted)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }

    func load() throws -> [UUID: CGPoint] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [:] }
        let data = try Data(contentsOf: fileURL)
        guard let raw = try JSONSerialization.jsonObject(with: data) as? [String: [String: CGFloat]] else {
            return [:]
        }
        var result: [UUID: CGPoint] = [:]
        for (k, v) in raw {
            if let id = UUID(uuidString: k), let x = v["x"], let y = v["y"] {
                result[id] = CGPoint(x: x, y: y)
            }
        }
        return result
    }
}
