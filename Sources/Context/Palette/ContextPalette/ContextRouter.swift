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

struct ContextSearchHit: Identifiable {
    let id: UUID
    var item: ContextItem
    var rankScore: Double
}

@MainActor
enum ContextRouter {
    static func search(query: String, in store: ContextInventoryStore) -> [ContextSearchHit] {
        let q = query.lowercased()
        guard !q.isEmpty else { return [] }
        return store.allItems.compactMap { item in
            let name = item.displayName.lowercased()
            let path = item.sourcePath?.lowercased() ?? ""
            let nameRank = name.contains(q) ? 1.0 : 0
            let pathRank = path.contains(q) ? 0.7 : 0
            let score = max(nameRank, pathRank)
            return score > 0
                ? ContextSearchHit(id: item.id, item: item, rankScore: score)
                : nil
        }
        .sorted { $0.rankScore > $1.rankScore }
    }
}
