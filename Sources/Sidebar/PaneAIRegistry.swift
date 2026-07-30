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

    /// Fallback values applied at *display* time when a pane has no
    /// explicit model/effort yet. Read by `PaneFooterBar.modelLabel`,
    /// not copied into the per-pane maps — that way changes here flow
    /// through to every footer without manual cache invalidation.
    /// Codex defaults come from `~/.codex/config.toml`. Claude effort
    /// comes from `~/.claude/settings.json`'s `effortLevel`. Claude
    /// model has no on-disk surface, so it's seeded by the transcript
    /// scanner from the most recently observed `assistant.message.model`
    /// — gives newly-spawned claude panes the right model immediately
    /// after the user has used claude at least once before.
    @Published var codexDefaultModel: String?
    @Published var codexDefaultEffort: String?
    @Published var claudeDefaultModel: String?
    @Published var claudeDefaultEffort: String?
    /// Kimi defaults come from `~/.kimi-code/config.toml` (`default_model`,
    /// `[thinking].effort`), re-read on the same 5s config reload timer.
    @Published var kimiDefaultModel: String?
    @Published var kimiDefaultEffort: String?
    /// Kimi model catalog from the `[models."<id>"]` sections of
    /// `~/.kimi-code/config.toml` — drives the footer's kimi model/effort
    /// switcher popovers. Re-read on the same config reload timer.
    @Published var kimiModelOptions: [String: KimiConfigReader.ModelInfo] = [:]

    /// Pane is currently running a task. For AI panes, that means the AI
    /// process has spawned a non-AI child (tool use). The PaneAIPoller
    /// recomputes this each tick.
    @Published private(set) var busyByPaneId: [UUID: Bool] = [:]
    /// Grok's hook/update lifecycle is richer than a boolean: Stop only
    /// enters `.finishing`, and the durable matching turn-completed record
    /// is the sole transition back to `.idle`.
    @Published private(set) var grokPhaseByPaneId: [UUID: GrokTurnPhase] = [:]

    /// Per-pane subagent run history (CC's Task tool / kimi's Agent tool
    /// dispatches). Lifetime: cleared on session boundary (new transcript
    /// file).
    @Published private(set) var subagentStores: [UUID: SubagentRunStore] = [:]

    /// Panes that need attention (a task finished while the user was
    /// looking somewhere else). Cleared when the pane gains focus.
    @Published private(set) var attentionByPaneId: Set<UUID> = []

    /// Globally-focused pane id (= active workspace's `paneTree.focusedPaneId`).
    /// Used by `applyBusy` to skip raising attention when the user is
    /// already looking at the pane that just went idle.
    private var focusedPaneId: UUID?

    private init() {}

    /// Apply a per-tick poller scan. `livePIDs` is the set of panes that
    /// still have a foreground process (regardless of whether the poller
    /// could classify them). For panes in `livePIDs` AND `kinds`, the
    /// poller's classification wins. For panes in `livePIDs` but NOT in
    /// `kinds`, the existing entry is preserved — that's how async
    /// signals (hook event, status-line event) survive a poller tick that
    /// failed to classify (e.g., node-shimmed claude). For panes NOT in
    /// `livePIDs` (process exit), the entry is cleared — the next async
    /// signal will refill it on the next session.
    ///
    /// `exited` is the set of panes whose AI process actually ended (the
    /// foreground PID changed AND the new process tree has no AI ancestor).
    /// Without this, exiting `claude` to the shell leaves `aiKindByPaneId`
    /// stuck on `.claudeCode` because the pane is still in `livePIDs` and
    /// the new shell PID just fails to classify — same shape as a poller
    /// miss, so the "preserve on miss" rule above incorrectly keeps the
    /// stale kind.
    func applyScan(
        kinds: [UUID: AIKind],
        cwds: [UUID: String],
        livePIDs: Set<UUID>,
        exited: Set<UUID> = []
    ) {
        objectWillChange.send()
        var newKinds = aiKindByPaneId
        var newCwds = aiCwdByPaneId
        // Drop panes that fell out of livePIDs.
        for paneId in newKinds.keys where !livePIDs.contains(paneId) {
            newKinds.removeValue(forKey: paneId)
        }
        for paneId in newCwds.keys where !livePIDs.contains(paneId) {
            newCwds.removeValue(forKey: paneId)
        }
        // Drop panes whose AI actually exited (PID change + no AI ancestor).
        for paneId in exited {
            newKinds.removeValue(forKey: paneId)
            newCwds.removeValue(forKey: paneId)
            aiModelByPaneId.removeValue(forKey: paneId)
            aiEffortByPaneId.removeValue(forKey: paneId)
            grokPhaseByPaneId.removeValue(forKey: paneId)
            busyByPaneId.removeValue(forKey: paneId)
        }
        // Apply poller's classifications (overwrite — most-recent ground truth).
        for (paneId, kind) in kinds {
            newKinds[paneId] = kind
        }
        for (paneId, cwd) in cwds {
            newCwds[paneId] = cwd
        }
        aiKindByPaneId = newKinds
        aiCwdByPaneId = newCwds
        // Pre-create per-pane SubagentRunStores for every CC / kimi pane.
        for (paneId, kind) in newKinds where kind == .claudeCode || kind == .kimi {
            if subagentStores[paneId] == nil {
                subagentStores[paneId] = SubagentRunStore()
            }
        }
    }

    /// Additive kind setter for asynchronous signals (claude hook,
    /// status-line, future codex rollout watch). No-op if a kind is
    /// already known — the first classification wins until the pane's
    /// process exits and the next applyScan clears the entry.
    func setKind(_ kind: AIKind, for paneId: UUID) {
        guard aiKindByPaneId[paneId] == nil else { return }
        aiKindByPaneId[paneId] = kind
        if kind == .claudeCode || kind == .kimi, subagentStores[paneId] == nil {
            subagentStores[paneId] = SubagentRunStore()
        }
    }

    /// Per-pane model update from the transcript scanner. Called separately
    /// from applyScan because it's keyed by cwd-matching, not by the live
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

    /// Drop all per-pane state for a closed pane id. Called from
    /// `AppModel.releasePaneResources(for:)` so closed-pane entries
    /// don't accumulate forever in the registry's @Published dicts.
    func releasePaneData(for paneId: UUID) {
        objectWillChange.send()
        aiKindByPaneId.removeValue(forKey: paneId)
        aiCwdByPaneId.removeValue(forKey: paneId)
        aiModelByPaneId.removeValue(forKey: paneId)
        aiEffortByPaneId.removeValue(forKey: paneId)
        subagentStores.removeValue(forKey: paneId)
        busyByPaneId.removeValue(forKey: paneId)
        grokPhaseByPaneId.removeValue(forKey: paneId)
        attentionByPaneId.remove(paneId)
    }

    /// Returns the subagent store for a pane, creating it lazily if absent.
    func subagentStore(for paneId: UUID) -> SubagentRunStore {
        if let s = subagentStores[paneId] { return s }
        let s = SubagentRunStore()
        subagentStores[paneId] = s
        return s
    }

    /// Resets the subagent store for a pane. Called on session boundary
    /// (when the scanner switches to a new transcript file for the pane).
    func resetSubagentStore(for paneId: UUID) {
        subagentStores[paneId]?.reset()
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

    /// paneId-keyed lookup used by the remote layer, which doesn't carry a
    /// `Pane` reference. Skips the `pane.cwd` spawn-time fallback — for
    /// remote-published sessions, the AI poller has populated the live cwd
    /// by the time the pane is detected as AI.
    func cwd(forPaneId paneId: UUID) -> String? {
        aiCwdByPaneId[paneId]
    }

    /// Invoked once per pane that transitions busy→idle. The closure
    /// owner (AppModel) decides the appropriate side effect — sidebar
    /// red dot when nusto is frontmost-but-pane-unfocused, desktop
    /// notification when the app is in the background, etc. Filtered
    /// to AI panes only so plain shells running long commands don't
    /// dispatch user-visible signals.
    var onPaneTaskFinished: ((UUID) -> Void)?

    /// Apply a fresh per-pane busy snapshot from the PID poller.
    /// IMPORTANT: AI pane busy is owned by `setBusy(_:for:)` (driven by
    /// claude hooks) — process-tree polling can't tell "AI thinking" apart
    /// from "AI idle at prompt" because both look like the same single
    /// process with no shell child. So the poller's value is only applied
    /// to panes that aren't currently classified as AI.
    func applyBusy(_ next: [UUID: Bool]) {
        var merged = busyByPaneId
        var changed = false
        for (paneId, b) in next {
            if aiKindByPaneId[paneId] != nil { continue }
            if merged[paneId] != b {
                merged[paneId] = b
                changed = true
            }
        }
        // Drop entries for panes that disappeared from the snapshot AND
        // aren't AI-tracked (closed terminals, etc.).
        for paneId in busyByPaneId.keys
        where next[paneId] == nil && aiKindByPaneId[paneId] == nil {
            merged.removeValue(forKey: paneId)
            changed = true
        }
        if changed { busyByPaneId = merged }
    }

    /// Authoritative busy setter for AI panes — called from
    /// `NustoClaudeEventListener` when claude's `UserPromptSubmit` /
    /// `Stop` hooks fire. Detects the busy→idle edge and routes through
    /// `onPaneTaskFinished` (red dot or notification).
    func setBusy(_ busy: Bool, for paneId: UUID) {
        let was = busyByPaneId[paneId] ?? false
        if was == busy { return }
        busyByPaneId[paneId] = busy
        if was && !busy, aiKindByPaneId[paneId] != nil {
            onPaneTaskFinished?(paneId)
        }
    }

    /// Apply Grok's authoritative metadata-only lifecycle without routing a
    /// synthetic busy→idle completion through the generic poller callback.
    /// AppModel dispatches completion only after the matching durable update.
    func setGrokPhase(_ phase: GrokTurnPhase, for paneId: UUID) {
        aiKindByPaneId[paneId] = .grok
        grokPhaseByPaneId[paneId] = phase
        switch phase {
        case .busy, .finishing:
            busyByPaneId[paneId] = true
        case .idle, .failed:
            busyByPaneId[paneId] = false
        }
    }

    func clearGrokLifecycle(for paneId: UUID) {
        grokPhaseByPaneId.removeValue(forKey: paneId)
        busyByPaneId.removeValue(forKey: paneId)
    }

    /// Tell the registry which pane is globally focused. Clearing focus
    /// (nil) is allowed. Side effect: if the newly-focused pane had an
    /// attention badge, it's cleared since the user is now looking.
    func setFocusedPane(_ paneId: UUID?) {
        guard focusedPaneId != paneId else { return }
        focusedPaneId = paneId
        if let paneId, attentionByPaneId.contains(paneId) {
            attentionByPaneId.remove(paneId)
        }
    }

    func setAttention(_ paneId: UUID) {
        guard !attentionByPaneId.contains(paneId) else { return }
        attentionByPaneId.insert(paneId)
    }

    func isFocused(_ paneId: UUID) -> Bool { paneId == focusedPaneId }
    func isBusy(_ paneId: UUID) -> Bool { busyByPaneId[paneId] ?? false }
    func hasAttention(_ paneId: UUID) -> Bool { attentionByPaneId.contains(paneId) }
    /// Plan 3 §A.8: true when the pane has a detected AI session AND
    /// is mid-stream (busy). Drives the close-confirm prompt — only
    /// AI panes get the "Claude is responding" alert; idle AI panes
    /// and plain shells close without friction.
    func isStreaming(_ paneId: UUID) -> Bool {
        guard aiKindByPaneId[paneId] != nil else { return false }
        return busyByPaneId[paneId] ?? false
    }
}

extension PaneAIRegistry {
    /// Stable agent session id for the given pane. Returns the pane id as
    /// the session id when an AI is detected (one pane = one session in v1),
    /// or nil for shell/browser panes with no AI.
    func aiSessionId(for paneId: UUID) -> UUID? {
        guard aiKindByPaneId[paneId] != nil else { return nil }
        return paneId
    }
}
