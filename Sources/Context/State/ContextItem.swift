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

struct ContextItem: Identifiable, Equatable {
    let id: UUID
    let category: ContextCategory
    var displayName: String
    var tokenCount: Int
    var cachedTokenCount: Int
    var sourcePath: String?
    var addedAtTurn: Int
    var lastTouchedAtTurn: Int

    var uncachedTokenCount: Int { max(0, tokenCount - cachedTokenCount) }

    init(
        id: UUID = UUID(),
        category: ContextCategory,
        displayName: String,
        tokenCount: Int,
        cachedTokenCount: Int = 0,
        sourcePath: String? = nil,
        addedAtTurn: Int = 0,
        lastTouchedAtTurn: Int = 0
    ) {
        self.id = id
        self.category = category
        self.displayName = displayName
        self.tokenCount = tokenCount
        self.cachedTokenCount = cachedTokenCount
        self.sourcePath = sourcePath
        self.addedAtTurn = addedAtTurn
        self.lastTouchedAtTurn = lastTouchedAtTurn
    }
}
