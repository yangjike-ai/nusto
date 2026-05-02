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

struct MemoryNode: Identifiable, Equatable, Codable {
    let id: UUID
    var filePath: String
    var sectionPath: [String]?
    var displayName: String
    var content: String
    var contentHash: String
    var source: MemorySource
    var projectCwd: String?
    var charCount: Int
    var hitCount: Int
    var lastHitAt: Date?
    var pinned: Bool
    var createdAt: Date
    var modifiedAt: Date

    init(
        id: UUID = UUID(),
        filePath: String,
        sectionPath: [String]? = nil,
        displayName: String,
        content: String,
        source: MemorySource,
        projectCwd: String? = nil,
        modifiedAt: Date = Date()
    ) {
        self.id = id
        self.filePath = filePath
        self.sectionPath = sectionPath
        self.displayName = displayName
        self.content = content
        self.contentHash = Self.hash(content)
        self.source = source
        self.projectCwd = projectCwd
        self.charCount = content.count
        self.hitCount = 0
        self.lastHitAt = nil
        self.pinned = false
        self.createdAt = modifiedAt
        self.modifiedAt = modifiedAt
    }

    static func hash(_ s: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in s.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}
