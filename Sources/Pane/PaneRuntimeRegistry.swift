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

/// Per-pane transient runtime state. Mirrors the role `PaneAIRegistry`
/// plays for AI session state, but for non-AI per-pane data that doesn't
/// belong on the persisted `Pane` struct.
///
/// State sets are intentionally per-feature: each ghostty action sink
/// updates exactly one map, and SwiftUI overlays subscribe by reading
/// the matching `xxxByPaneId[paneId]`. State is automatically reset on
/// `clear(paneId:)` (called when a pane is closed or restarted).
@MainActor
final class PaneRuntimeRegistry: ObservableObject {
    static let shared = PaneRuntimeRegistry()
    private init() {}

    /// Set when a pane's child process exits (ghostty's
    /// `GHOSTTY_ACTION_SHOW_CHILD_EXITED`). Cleared on restart / close.
    @Published private(set) var exitedStateByPaneId: [UUID: PaneExitState] = [:]

    /// Bumped on every pane restart. PaneTreeView keys its leaf identity off
    /// `\(pane.id)-\(restartToken(for:))` so SwiftUI tears down and rebuilds
    /// the leaf — including a fresh `TerminalPane` representable that calls
    /// makeNSView again to spawn a new surface.
    @Published private(set) var restartTokenByPaneId: [UUID: Int] = [:]

    /// Per-pane search overlay state. Created lazily on first access (i.e.
    /// the first ⌘F in this pane's lifetime) and held for the pane's
    /// lifetime.
    @Published private(set) var searchStateByPaneId: [UUID: PaneSearchState] = [:]

    /// Per-pane copy-mode state. True while ghostty has an "activate
    /// keyTable" with name matching "copy". The Pane border + COPY label
    /// overlay subscribes to this map.
    @Published private(set) var copyModeActiveByPaneId: [UUID: Bool] = [:]

    /// Per-pane OSC 9;4 progress state. Fed by ghostty's
    /// `PROGRESS_REPORT` action; `PaneProgressLine` reads it to render
    /// the cyan/red bar above the footer. Idle entries are removed so
    /// SwiftUI sees a clean dictionary diff.
    @Published private(set) var progressStateByPaneId: [UUID: PaneProgressState] = [:]

    func setProgressState(_ state: PaneProgressState, for paneId: UUID) {
        if state.kind == .idle {
            progressStateByPaneId.removeValue(forKey: paneId)
        } else {
            progressStateByPaneId[paneId] = state
        }
    }

    func progressState(for paneId: UUID) -> PaneProgressState {
        progressStateByPaneId[paneId] ?? .idle
    }

    func setCopyModeActive(_ active: Bool, for paneId: UUID) {
        if (copyModeActiveByPaneId[paneId] ?? false) == active { return }
        if active {
            copyModeActiveByPaneId[paneId] = true
        } else {
            copyModeActiveByPaneId.removeValue(forKey: paneId)
        }
    }

    func searchState(for paneId: UUID) -> PaneSearchState {
        if let s = searchStateByPaneId[paneId] { return s }
        let s = PaneSearchState()
        searchStateByPaneId[paneId] = s
        return s
    }

    func setExited(_ state: PaneExitState, for paneId: UUID) {
        exitedStateByPaneId[paneId] = state
    }

    func clearExited(for paneId: UUID) {
        exitedStateByPaneId.removeValue(forKey: paneId)
    }

    func exitedState(for paneId: UUID) -> PaneExitState? {
        exitedStateByPaneId[paneId]
    }

    func bumpRestartToken(for paneId: UUID) {
        restartTokenByPaneId[paneId, default: 0] += 1
    }

    func restartToken(for paneId: UUID) -> Int {
        restartTokenByPaneId[paneId] ?? 0
    }

    /// Drop all transient state for a pane. Called from
    /// `PaneTerminalRegistry.dispose(paneId:)` so a re-spawned pane id
    /// doesn't inherit a stale overlay.
    func clearAll(for paneId: UUID) {
        exitedStateByPaneId.removeValue(forKey: paneId)
        restartTokenByPaneId.removeValue(forKey: paneId)
        searchStateByPaneId.removeValue(forKey: paneId)
        copyModeActiveByPaneId.removeValue(forKey: paneId)
        progressStateByPaneId.removeValue(forKey: paneId)
    }
}
