// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

/// Stateless parser for one line of a kimi `wire.jsonl` file. Recognises
/// the event types the per-pane context bar + subagent badge care about
/// and ignores everything else (context.append_message, content.part,
/// non-Agent tool.call, etc.).
///
/// Decoupled from FSEvent / file IO so unit tests can run without
/// filesystem fixtures.
enum KimiWireParser {
    /// Per-turn token usage as published on `step.end` / `usage.record`
    /// events: fresh non-cached input (`inputOther`), cached input split
    /// into read vs creation, and the assistant's output.
    struct Usage: Equatable, Sendable {
        let inputOther: Int
        let output: Int
        let inputCacheRead: Int
        let inputCacheCreation: Int
    }

    enum Event: Equatable, Sendable {
        /// User submitted a prompt — turn starts, pane goes busy. This is
        /// the kimi analog of codex's `turn_context`.
        case turnPrompt
        /// User steered the running turn (`turn.steer` with
        /// `origin.kind == "user"`). Background-task steers
        /// (`origin.kind == "background_task"`) are filtered out by the
        /// parser and never reach the scanner.
        case turnSteer
        /// A loop step finished. `finishReason == "end_turn"` closes the
        /// turn (pane goes idle); `"tool_use"` is mid-turn and stays busy.
        case stepEnd(usage: Usage?, finishReason: String?)
        /// Model + thinking effort for the next request. `maxTokens` is
        /// the model's context window as reported on the wire (0.29.0+),
        /// preferred over the config lookup when present.
        case llmRequest(model: String?, modelAlias: String?, thinkingEffort: String?, maxTokens: Int?)
        /// Ground-truth per-turn usage — the kimi analog of codex's
        /// `token_count` (minus the busy-edge, which `step.end` owns).
        case usageRecord(model: String?, usage: Usage)
        /// An `Agent` tool call — the kimi analog of claude's `Task`
        /// tool_use. Feeds the per-pane SubagentRunStore.
        case subagentDispatch(SubagentDispatch)
        /// Any tool result; the store matches it to a dispatch by
        /// toolCallId (non-Agent results no-op there).
        case subagentResult(SubagentResult)
    }

    static func parse(line: String) -> Event? {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        let type = obj["type"] as? String

        if type == "turn.prompt" {
            return .turnPrompt
        }

        if type == "turn.steer",
           let origin = obj["origin"] as? [String: Any],
           origin["kind"] as? String == "user" {
            return .turnSteer
        }

        if type == "context.append_loop_event",
           let event = obj["event"] as? [String: Any] {
            let eventType = event["type"] as? String
            if eventType == "step.end" {
                return .stepEnd(
                    usage: (event["usage"] as? [String: Any]).map(parseUsage),
                    finishReason: event["finishReason"] as? String
                )
            }
            if eventType == "tool.call",
               event["name"] as? String == "Agent",
               let id = event["toolCallId"] as? String {
                let args = event["args"] as? [String: Any] ?? [:]
                return .subagentDispatch(SubagentDispatch(
                    id: id,
                    subagentType: args["subagent_type"] as? String ?? "coder",
                    modelOverride: nil,
                    description: args["description"] as? String ?? "",
                    prompt: args["prompt"] as? String ?? "",
                    timestamp: timestamp(of: obj)
                ))
            }
            if eventType == "tool.result",
               let id = event["toolCallId"] as? String {
                return .subagentResult(SubagentResult(
                    id: id,
                    isError: event["isError"] as? Bool ?? false,
                    timestamp: timestamp(of: obj)
                ))
            }
            return nil
        }

        if type == "llm.request" {
            return .llmRequest(
                model: obj["model"] as? String,
                modelAlias: obj["modelAlias"] as? String,
                thinkingEffort: obj["thinkingEffort"] as? String,
                maxTokens: (obj["maxTokens"] as? NSNumber)?.intValue
            )
        }

        if type == "usage.record",
           let usage = obj["usage"] as? [String: Any] {
            return .usageRecord(
                model: obj["model"] as? String,
                usage: parseUsage(usage)
            )
        }

        return nil
    }

    private static func parseUsage(_ dict: [String: Any]) -> Usage {
        Usage(
            inputOther: (dict["inputOther"] as? NSNumber)?.intValue ?? 0,
            output: (dict["output"] as? NSNumber)?.intValue ?? 0,
            inputCacheRead: (dict["inputCacheRead"] as? NSNumber)?.intValue ?? 0,
            inputCacheCreation: (dict["inputCacheCreation"] as? NSNumber)?.intValue ?? 0
        )
    }

    /// Wire lines carry a top-level `"time"` in epoch milliseconds.
    private static func timestamp(of obj: [String: Any]) -> Date {
        guard let ms = (obj["time"] as? NSNumber)?.doubleValue, ms > 0 else {
            return Date()
        }
        return Date(timeIntervalSince1970: ms / 1000)
    }
}
