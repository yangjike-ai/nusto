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

struct MemorySearchHit: Identifiable {
    let id: UUID
    var node: MemoryNode
    var rankScore: Double
}

@MainActor
enum MemoryPaletteRouter {
    static func search(query: String, in store: MemoryStore) -> [MemorySearchHit] {
        let q = query.lowercased()
        guard !q.isEmpty else {
            return store.nodes.prefix(20).map {
                MemorySearchHit(id: $0.id, node: $0, rankScore: 0)
            }
        }
        return store.nodes.compactMap { node in
            let nameMatch = node.displayName.lowercased().contains(q)
            let contentMatch = node.content.lowercased().contains(q)
            let score: Double
            switch (nameMatch, contentMatch) {
            case (true, _): score = 1.0
            case (false, true): score = 0.6
            default: return nil
            }
            return MemorySearchHit(id: node.id, node: node, rankScore: score)
        }
        .sorted { $0.rankScore > $1.rankScore }
        .prefix(40)
        .map { $0 }
    }
}
