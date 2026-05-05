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

/// Observable state backing the per-pane search overlay. One instance
/// per pane, created lazily on the first ⌘F. The dispatcher pushes
/// ghostty's SEARCH_TOTAL / SEARCH_SELECTED into this object; the
/// overlay reads it.
@MainActor
final class PaneSearchState: ObservableObject {
    @Published var visible: Bool = false
    @Published var query: String = ""
    @Published var caseSensitive: Bool = false
    @Published var regex: Bool = false

    /// `.idle` while no query in flight, `.noMatch` when a query has run
    /// and returned zero, `.results(total:current:)` when matches are
    /// available (1-indexed for UI display).
    @Published var resultStatus: SearchResultStatus = .idle

    /// `true` while the search-bar's right-side spinner should display.
    /// Driven by a 100ms-armed timer outside this struct (so short
    /// queries don't cause a flash of spinner before the result lands).
    @Published var loading: Bool = false
}

enum SearchResultStatus: Equatable {
    case idle
    case noMatch
    case results(total: Int, current: Int)  // current is 1-indexed
}
