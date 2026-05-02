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

@MainActor
enum EvictionAdvisor {
    static func advise(for store: ContextInventoryStore) -> EvictionCommand {
        if let candidate = topEvictCandidate(in: store) {
            let path = candidate.sourcePath ?? candidate.displayName
            return EvictionCommand(
                summary: "Evict \(path)",
                bashCommand: clearAndAvoidCommand(skip: path),
                estimatedSavings: candidate.tokenCount
            )
        }
        return EvictionCommand(
            summary: "Clear conversation and start fresh",
            bashCommand: "/clear",
            estimatedSavings: store.totalTokens - store.tokens(in: .system)
        )
    }

    private static func topEvictCandidate(in store: ContextInventoryStore) -> ContextItem? {
        store.items(in: .files).max { lhs, rhs in
            let lhsCold = (store.currentTurn - lhs.lastTouchedAtTurn) + 1
            let rhsCold = (store.currentTurn - rhs.lastTouchedAtTurn) + 1
            return (lhs.tokenCount * lhsCold) < (rhs.tokenCount * rhsCold)
        }
    }

    private static func clearAndAvoidCommand(skip path: String) -> String {
        """
        # Run /clear, then ask claude not to re-read this file.
        # Copy + paste:
        /clear
        # Then on next turn:
        # "Don't read \(path) again unless I explicitly ask."
        """
    }
}
