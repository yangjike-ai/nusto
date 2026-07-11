// Sources/Context/Subagent/SubagentRun.swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

/// A single subagent run dispatched by a CC `Task` tool_use, with its
/// matching tool_result if any. Identified by the parent transcript's
/// tool_use id (stable across the run's lifecycle).
struct SubagentRun: Identifiable, Equatable {
    let id: String
    let type: String          // input.subagent_type, e.g. "general-purpose"
    let modelLabel: String    // pretty-formatted; may be parent's if input.model absent
    let description: String   // input.description, single line, ≤120 chars
    let startedAt: Date
    var finishedAt: Date?
    var isError: Bool = false

    enum Status: Equatable { case running, done, failed }

    var status: Status {
        guard finishedAt != nil else { return .running }
        return isError ? .failed : .done
    }

    func durationSeconds(now: Date = Date()) -> Int {
        let end = finishedAt ?? now
        return max(0, Int(end.timeIntervalSince(startedAt)))
    }
}

/// Parser-emitted dispatch event for a `Task` tool_use.
struct SubagentDispatch: Equatable, Sendable {
    let id: String
    let subagentType: String
    let modelOverride: String?      // input.model, nil if absent
    let description: String
    let prompt: String
    let timestamp: Date
}

/// Parser-emitted result event for a `tool_result` whose tool_use_id
/// matches a previously-seen Task dispatch.
struct SubagentResult: Equatable, Sendable {
    let id: String
    let isError: Bool
    let timestamp: Date
}
