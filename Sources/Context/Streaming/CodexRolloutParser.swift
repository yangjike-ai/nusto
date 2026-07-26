// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

/// Stateless parser for one line of a codex rollout JSONL file. Recognises
/// the session, task-lifecycle, and usage events the per-pane context bar
/// and busy indicator care about, and ignores everything else.
///
/// Decoupled from FSEvent / file IO so unit tests can run without
/// filesystem fixtures.
enum CodexRolloutParser {
    /// Per-turn token usage extracted from `event_msg.payload.type=="token_count"`
    /// when `info` is present (early-session events have `info: null` and are
    /// skipped — they're rate-limits-only and consumed by `CodexUsageReader`).
    struct TokenCountUsage: Equatable, Sendable {
        let inputTokens: Int
        let cachedInputTokens: Int
        let modelContextWindow: Int
    }

    enum Event: Equatable, Sendable {
        case sessionMeta(cwd: String)
        case turnContext(cwd: String, model: String?, reasoningEffort: String?)
        case taskStarted
        case taskComplete
        case turnAborted
        case tokenCount(TokenCountUsage)
    }

    static func parse(line: String) -> Event? {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        let type = obj["type"] as? String

        if type == "session_meta",
           let payload = obj["payload"] as? [String: Any],
           let cwd = payload["cwd"] as? String {
            return .sessionMeta(cwd: cwd)
        }

        if type == "turn_context",
           let payload = obj["payload"] as? [String: Any],
           let cwd = payload["cwd"] as? String {
            let model = payload["model"] as? String
            // reasoning_effort lives at
            // `payload.collaboration_mode.settings.reasoning_effort`. The
            // top-level payload doesn't carry it directly.
            let mode = payload["collaboration_mode"] as? [String: Any]
            let modeSettings = mode?["settings"] as? [String: Any]
            let effort = modeSettings?["reasoning_effort"] as? String
            return .turnContext(cwd: cwd, model: model, reasoningEffort: effort)
        }

        if type == "event_msg",
           let payload = obj["payload"] as? [String: Any] {
            switch payload["type"] as? String {
            case "task_started":
                return .taskStarted
            case "task_complete":
                return .taskComplete
            case "turn_aborted":
                return .turnAborted
            default:
                break
            }
        }

        if type == "event_msg",
           let payload = obj["payload"] as? [String: Any],
           payload["type"] as? String == "token_count",
           let info = payload["info"] as? [String: Any],
           let last = info["last_token_usage"] as? [String: Any],
           let input = (last["input_tokens"] as? NSNumber)?.intValue,
           let window = (info["model_context_window"] as? NSNumber)?.intValue {
            let cached = (last["cached_input_tokens"] as? NSNumber)?.intValue ?? 0
            return .tokenCount(TokenCountUsage(
                inputTokens: input,
                cachedInputTokens: cached,
                modelContextWindow: window
            ))
        }

        return nil
    }
}
