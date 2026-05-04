// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation
import Combine

/// Live per-pane AI session state. The sidebar subtitle list and pane footer
/// both subscribe to this — when the poller (or future hook listener) updates
/// an entry, both UIs reflect it.
///
/// Separate from the persisted `Pane.aiKind` field: this registry tracks the
/// CURRENT foreground process inside each pane. Pane.aiKind is only set when
/// a pane is spawned with a known AI executable (e.g. demo inject), and
/// serves as a hint when the poller hasn't run yet or can't see the pane.
@MainActor
final class PaneAIRegistry: ObservableObject {
    static let shared = PaneAIRegistry()

    /// Detected AI flavor per pane. Absence of a key = pane has no detected
    /// AI session (running zsh, browser pane, etc.).
    @Published private(set) var aiKindByPaneId: [UUID: AIKind] = [:]
    /// Working directory of the AI process (or its parent shell) per pane.
    /// Falls back to nil; the subtitle row hides the path when missing.
    @Published private(set) var aiCwdByPaneId: [UUID: String] = [:]

    private init() {}

    /// Replaces the registry contents with a fresh snapshot. Atomic — sends
    /// a single `objectWillChange` for both maps.
    func updateAll(kinds: [UUID: AIKind], cwds: [UUID: String]) {
        objectWillChange.send()
        aiKindByPaneId = kinds
        aiCwdByPaneId = cwds
    }

    /// Read aiKind for a pane, falling back to the pane's persisted hint
    /// (set at spawn time for AI-native panes; the demo "Inject AI panes"
    /// menu uses this).
    func aiKind(for pane: Pane) -> AIKind? {
        aiKindByPaneId[pane.id] ?? pane.aiKind
    }

    func cwd(for pane: Pane) -> String? {
        aiCwdByPaneId[pane.id] ?? pane.cwd
    }
}
