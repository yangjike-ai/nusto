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

/// Persists which memory nodes the user has pinned. Keyed on
/// filePath + sectionPath (not UUID — UUIDs are regenerated each scan,
/// and not contentHash — pinning a section shouldn't break when the
/// file is edited).
final class PinnedMemoryStore {
    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = "atlas.pinnedMemoryKeys") {
        self.defaults = defaults
        self.key = key
    }

    static func nodeKey(_ node: MemoryNode) -> String {
        if let section = node.sectionPath, !section.isEmpty {
            return node.filePath + "#" + section.joined(separator: "/")
        }
        return node.filePath
    }

    func load() -> Set<String> {
        let arr = defaults.stringArray(forKey: key) ?? []
        return Set(arr)
    }

    func save(_ keys: Set<String>) {
        defaults.set(Array(keys).sorted(), forKey: key)
    }

    func toggle(_ node: MemoryNode) -> Set<String> {
        var current = load()
        let k = Self.nodeKey(node)
        if current.contains(k) { current.remove(k) } else { current.insert(k) }
        save(current)
        return current
    }
}
