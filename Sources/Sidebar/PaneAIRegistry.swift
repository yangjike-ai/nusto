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
    /// Model id ("claude-opus-4-7", "gpt-5", …) extracted from the most
    /// recent transcript turn. Drives the per-pane footer's model label.
    /// Source: `message.model` in claude transcripts; `turn_context.model`
    /// in codex rollouts.
    @Published private(set) var aiModelByPaneId: [UUID: String] = [:]
    /// Reasoning effort ("xhigh", "high", …) for panes whose backing CLI
    /// surfaces it. Codex publishes this in `turn_context.payload
    /// .collaboration_mode.settings.reasoning_effort`. Claude's transcript
    /// schema doesn't expose a per-message effort level, so claude panes
    /// stay nil here.
    @Published private(set) var aiEffortByPaneId: [UUID: String] = [:]

    /// User-configured defaults for codex panes, applied when the live
    /// scanner hasn't seen a model/effort for a pane yet. Sourced from
    /// `~/.codex/config.toml` at app launch. The npm-installed codex CLI
    /// keeps its active session state in SQLite (not in a streaming
    /// JSONL), so without this default the footer falls back to the
    /// generic `kind.displayName` until the user actually sends a turn.
    var codexDefaultModel: String?
    var codexDefaultEffort: String?

    /// User-configured default effort for claude panes, sourced from
    /// `~/.claude/settings.json`'s `effortLevel`. Claude has no on-disk
    /// default *model*, so we don't carry a `claudeDefaultModel` —
    /// claude panes show `kind.displayName` until the first assistant
    /// turn lands.
    var claudeDefaultEffort: String?

    private init() {}

    /// Replaces the registry contents with a fresh snapshot. Atomic — sends
    /// a single `objectWillChange` for both maps. Also applies codex
    /// config defaults to any newly-seen codex pane that doesn't already
    /// have explicit model/effort from the rollout scanner — real
    /// transcript data still wins via `setModel` / `setEffort`.
    func updateAll(kinds: [UUID: AIKind], cwds: [UUID: String]) {
        objectWillChange.send()
        aiKindByPaneId = kinds
        aiCwdByPaneId = cwds
        for (paneId, kind) in kinds {
            switch kind {
            case .codex:
                if aiModelByPaneId[paneId] == nil, let m = codexDefaultModel {
                    aiModelByPaneId[paneId] = m
                }
                if aiEffortByPaneId[paneId] == nil, let e = codexDefaultEffort {
                    aiEffortByPaneId[paneId] = e
                }
            case .claudeCode:
                if aiEffortByPaneId[paneId] == nil, let e = claudeDefaultEffort {
                    aiEffortByPaneId[paneId] = e
                }
            default:
                break
            }
        }
    }

    /// Per-pane model update from the transcript scanner. Called separately
    /// from updateAll because it's keyed by cwd-matching, not by the live
    /// process scan, and we don't want to wipe known models when the
    /// process scan reports no AI (mid-restart).
    func setModel(_ model: String, for paneId: UUID) {
        guard aiModelByPaneId[paneId] != model else { return }
        aiModelByPaneId[paneId] = model
    }

    /// Per-pane reasoning-effort update. Same lifecycle reasoning as
    /// `setModel`. Currently only set by `CodexRolloutScanner`.
    func setEffort(_ effort: String, for paneId: UUID) {
        guard aiEffortByPaneId[paneId] != effort else { return }
        aiEffortByPaneId[paneId] = effort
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
