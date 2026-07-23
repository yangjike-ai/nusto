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
final class ContextInventoryStore: ObservableObject {
    @Published private(set) var allItems: [ContextItem] = []

    /// Most recently observed counts (reconciled by usage events when available).
    @Published private(set) var totalTokens: Int = 0
    @Published private(set) var cachedTokens: Int = 0
    @Published private(set) var lastUsageEventAt: Date? = nil
    @Published private(set) var isStale: Bool = false

    private let staleScheduler = ContextStaleScheduler()
    private let countTokens: (String) -> Int
    private var categoryTotals: [ContextCategory: Int] = [:]
    private var createdAt = Date()

    #if PERFORMANCE_HARNESS
    var performanceStaleDeadlineFireCount: Int {
        staleScheduler.performanceDeadlineFireCount
    }
    #endif

    var billableTokens: Int { max(0, totalTokens - cachedTokens) }

    /// Tokens the API counted (`totalTokens`) that we couldn't pin to a
    /// specific itemized category. Mostly the system prompt + tool defs,
    /// any extended-thinking blocks (Claude Code redacts those in the on-
    /// disk transcript so we can't tokenize them locally), and the
    /// tokenizer-vs-API estimation gap. Surfaced as the "Other" row in the
    /// popover so the header total and the breakdown finally reconcile.
    var unaccountedTokens: Int {
        let summed = categoryTotals.values.reduce(0, +)
        return max(0, totalTokens - summed)
    }

    private(set) var contextWindowMax: Int
    private(set) var currentTurn: Int = 0

    let historyRecorder = ContextHistoryRecorder()

    /// Track tool_use IDs to associate later tool_result content.
    private var pendingToolUses: [String: StreamEvent.ToolUse] = [:]

    init(
        contextWindowMax: Int = 200_000,
        countTokens: @escaping (String) -> Int = { AnthropicTokenizerFFI.shared.count($0) }
    ) {
        self.contextWindowMax = contextWindowMax
        self.countTokens = countTokens
    }

    func items(in category: ContextCategory) -> [ContextItem] {
        allItems.filter { $0.category == category }
    }

    func tokens(in category: ContextCategory) -> Int {
        categoryTotals[category] ?? 0
    }

    var fillPercent: Int {
        guard contextWindowMax > 0 else { return 0 }
        return min(100, Int(Double(totalTokens) / Double(contextWindowMax) * 100))
    }

    /// How long a store with no usage event still counts as "loading".
    /// A session that never produces usage (kimi opened but no prompt
    /// sent) would otherwise shimmer forever; after the grace the footer
    /// renders the bar at its current (zero) value instead.
    static let coldStartGraceSeconds: TimeInterval = 5

    /// True while the store has never received any usage event AND is
    /// still inside the cold-start grace window. Once data arrives (or
    /// the grace lapses), this stays false forever for this session.
    /// Drives the full shimmer skeleton on cold start.
    var isLoading: Bool {
        return lastUsageEventAt == nil
            && Date().timeIntervalSince(createdAt) < Self.coldStartGraceSeconds
    }

    #if DEBUG
    func _test_setLastUsageEventAt(_ d: Date) {
        lastUsageEventAt = d
        setStale(Date().timeIntervalSince(d) > 5.0)
    }
    func _test_setStale(_ value: Bool) { setStale(value) }
    func _test_setCreatedAt(_ d: Date) { createdAt = d }
    #endif

    func ingest(_ event: StreamEvent) {
        switch event {
        case .system(let s):
            // Replace any existing system entry; system prompt is recomputed each turn
            removeItems(in: [.system])
            let promptTokens = countTokens(s.prompt)
            appendItem(ContextItem(
                category: .system,
                displayName: "system prompt + tools (\(s.tools.count) tools)",
                tokenCount: promptTokens
            ))

        case .userMessage(let u):
            currentTurn = u.turnIndex
            let tokens = u.tokenCount ?? countTokens(u.text)
            appendItem(ContextItem(
                category: .turns,
                displayName: "turn \(u.turnIndex) · user",
                tokenCount: tokens,
                addedAtTurn: u.turnIndex,
                lastTouchedAtTurn: u.turnIndex
            ))
            historyRecorder.record(store: self)

        case .assistantText(let a):
            currentTurn = a.turnIndex
            let tokens = a.tokenCount ?? countTokens(a.text)
            appendItem(ContextItem(
                category: .turns,
                displayName: "turn \(a.turnIndex) · assistant",
                tokenCount: tokens,
                addedAtTurn: a.turnIndex,
                lastTouchedAtTurn: a.turnIndex
            ))

        case .toolUse(let t):
            pendingToolUses[t.id] = t
            // Tool-input JSON consumes tokens too. The matching tool_result
            // (.toolResults / .files below) lands in its own item; we keep
            // input separate so users can see the cost of long Edit / Write
            // calls without conflating it with the result.
            if t.inputTokens > 0 {
                appendItem(ContextItem(
                    category: .toolUseInput,
                    displayName: "\(t.name) · input · turn \(currentTurn)",
                    tokenCount: t.inputTokens,
                    addedAtTurn: currentTurn,
                    lastTouchedAtTurn: currentTurn
                ))
            }

        case .toolResult(let r):
            guard let pending = pendingToolUses.removeValue(forKey: r.toolUseId) else { return }
            let tokens = r.tokenCount ?? countTokens(r.content)
            switch pending.name {
            case "Read":
                let path = pending.arguments["file_path"] ?? pending.arguments["path"] ?? "?"
                appendItem(ContextItem(
                    category: .files,
                    displayName: (path as NSString).lastPathComponent,
                    tokenCount: tokens,
                    sourcePath: path,
                    addedAtTurn: currentTurn,
                    lastTouchedAtTurn: currentTurn
                ))
            default:
                appendItem(ContextItem(
                    category: .toolResults,
                    displayName: "\(pending.name) · turn \(currentTurn)",
                    tokenCount: tokens,
                    addedAtTurn: currentTurn,
                    lastTouchedAtTurn: currentTurn
                ))
            }

        case .usage(let u):
            // Reconcile against ground truth from the API. "Context window
            // utilization" is the sum of every category that lives in the
            // window after this turn:
            //   - input_tokens          (this turn's NEW non-cached input)
            //   - cache_read_input      (already-cached prefix the API loaded)
            //   - cache_creation_input  (input that this turn added to cache)
            //   - output_tokens         (assistant's reply)
            // Treating only `input_tokens` as the total under-counts because
            // cached prefixes (most of the conversation history) wouldn't
            // contribute, and the bar would barely move turn-over-turn.
            let total = u.inputTokens
                + u.cacheReadInputTokens
                + u.cacheCreationInputTokens
                + u.outputTokens
            totalTokens = total
            cachedTokens = u.cacheReadInputTokens + u.cacheCreationInputTokens
            receivedUsageEvent()
            // The Anthropic stream events don't expose the model's context
            // window; we can only infer it from observed usage. Snap up to
            // the next standard tier whenever observed total exceeds the
            // current ceiling (200k → 1M → 2M). For users on the 1M Opus
            // tier this stops the bar from saturating at "100% of 200k"
            // once their conversation grows past the legacy ceiling.
            if total > contextWindowMax {
                contextWindowMax = Self.nextClaudeContextTier(for: total)
            }

        case .subagentDispatch, .subagentResult:
            // Handled by SubagentRunStore (added in Task 15-16); the token
            // store doesn't track subagent activity directly.
            break

        case .error, .unknown:
            break
        }

        // Sum local tokens if no usage event seen yet (drives bar movement during streaming)
        if totalTokens == 0 {
            totalTokens = categoryTotals.values.reduce(0, +)
        }
    }

    /// Codex-flavored ingestion. Codex rollouts publish per-turn token
    /// usage (input / cached / output / reasoning); only `input_tokens`
    /// is in the next prompt — that's the context fill. We split it into
    /// fresh vs cached as the only two category rows for codex panes.
    /// Replaces any prior codex items so each call is idempotent.
    func ingestCodexUsage(input: Int, cached: Int, contextWindow: Int) {
        if contextWindowMax != contextWindow { contextWindowMax = contextWindow }
        totalTokens = input
        cachedTokens = cached
        receivedUsageEvent()

        removeItems(in: [.codexInputFresh, .codexInputCached])
        let fresh = max(0, input - cached)
        if fresh > 0 {
            appendItem(ContextItem(
                category: .codexInputFresh,
                displayName: "Input · fresh",
                tokenCount: fresh
            ))
        }
        if cached > 0 {
            appendItem(ContextItem(
                category: .codexInputCached,
                displayName: "Input · cached",
                tokenCount: cached,
                cachedTokenCount: cached
            ))
        }
        historyRecorder.record(store: self)
    }

    /// Kimi-flavored ingestion. Kimi's `usage.record` wire events publish
    /// per-turn usage as fresh non-cached input (`inputOther`), cached
    /// input (read vs creation), and output; the context fill is their
    /// sum — the same reconcile formula as claude's `.usage` events. The
    /// context window comes from the model's `max_context_size` in
    /// `~/.kimi-code/config.toml` (nil when unknown), so unlike claude
    /// there is no observed-usage tier snapping.
    func ingestKimiUsage(input: Int, cacheRead: Int, cacheCreation: Int, output: Int, contextWindow: Int?) {
        if let contextWindow, contextWindowMax != contextWindow {
            contextWindowMax = contextWindow
        }
        totalTokens = input + cacheRead + cacheCreation + output
        cachedTokens = cacheRead + cacheCreation
        receivedUsageEvent()
        historyRecorder.record(store: self)
    }

    private func appendItem(_ item: ContextItem) {
        allItems.append(item)
        categoryTotals[item.category, default: 0] += item.tokenCount
    }

    private func removeItems(in categories: Set<ContextCategory>) {
        guard !categories.isEmpty else { return }
        for item in allItems where categories.contains(item.category) {
            categoryTotals[item.category, default: 0] -= item.tokenCount
            if categoryTotals[item.category] == 0 {
                categoryTotals[item.category] = nil
            }
        }
        allItems.removeAll { categories.contains($0.category) }
    }

    private func receivedUsageEvent() {
        lastUsageEventAt = Date()
        setStale(false)
        staleScheduler.schedule { [weak self] in
            self?.setStale(true)
        }
    }

    private func setStale(_ value: Bool) {
        guard isStale != value else { return }
        isStale = value
    }

    /// Snap an observed-token total up to the nearest known Claude
    /// context-window tier. Mirrors the public model lineup at the time
    /// of writing: 200k, 1M, 2M. Adding a new tier is a one-line change.
    private static func nextClaudeContextTier(for observed: Int) -> Int {
        let tiers = [200_000, 1_000_000, 2_000_000]
        return tiers.first { $0 >= observed } ?? tiers.last ?? 200_000
    }

    /// Default context-window tier for a given Anthropic model id, in
    /// tokens. Used at first-usage to set `contextWindowMax` so the
    /// progress bar shows the right ceiling before we've observed any
    /// turn that exceeds 200k. The `[1m]` suffix always wins (matches
    /// the alias users select via `/model`); without it, we look up
    /// family + version: opus-4 ≥ 4.7 → 1M, everything else → 200k.
    nonisolated static func defaultContextWindow(forModelId modelId: String) -> Int {
        guard !modelId.isEmpty else { return 200_000 }
        if modelId.contains("[1m]") { return 1_000_000 }

        let trimmed: String
        if let r = modelId.range(of: "claude-") {
            trimmed = String(modelId[r.upperBound...])
        } else {
            return 200_000
        }
        let parts = trimmed
            .split(separator: "-", omittingEmptySubsequences: true)
            .map(String.init)
        guard parts.count >= 3,
              let major = Int(parts[1]),
              let minor = Int(parts[2])
        else { return 200_000 }

        let family = parts[0]
        if family == "opus" && (major > 4 || (major == 4 && minor >= 7)) {
            return 1_000_000
        }
        return 200_000
    }

    /// Set `contextWindowMax` from the Claude model id. Anthropic's
    /// `[1m]` alias forces 1M; otherwise the default is family-aware
    /// (Opus 4.7+ ships with 1M context out of the box). The runtime
    /// snap-up logic in `ingest(.usage)` is preserved as a defense in
    /// depth for unknown-family ids.
    func applyClaudeModelContextWindow(modelId: String?) {
        guard let modelId, !modelId.isEmpty else { return }
        let resolved = Self.defaultContextWindow(forModelId: modelId)
        if contextWindowMax != resolved { contextWindowMax = resolved }
    }
}
