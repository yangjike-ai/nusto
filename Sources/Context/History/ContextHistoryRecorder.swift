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
import Combine

@MainActor
final class ContextHistoryRecorder: ObservableObject {
    @Published private(set) var samples: [Sample] = []

    struct Sample: Equatable {
        let turn: Int
        let fillPercent: Int
        let tokens: Int
        let event: Event?
    }

    enum Event: String { case clear, evict }

    private var lastTurn: Int = -1

    func record(store: ContextInventoryStore, event: Event? = nil) {
        let turn = store.currentTurn
        if turn == lastTurn && event == nil { return }
        samples.append(.init(
            turn: turn,
            fillPercent: store.fillPercent,
            tokens: store.totalTokens,
            event: event
        ))
        lastTurn = turn
        if samples.count > 200 {
            samples.removeFirst(samples.count - 200)
        }
    }
}
