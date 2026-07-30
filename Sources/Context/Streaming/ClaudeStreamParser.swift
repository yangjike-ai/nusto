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

enum ClaudeStreamParser {
    static func parseLine(_ line: String) -> StreamEvent? {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return nil }

        switch type {
        case "system":
            let dataDict = obj["data"] as? [String: Any] ?? [:]
            let prompt = dataDict["system_prompt"] as? String ?? ""
            let tools = dataDict["tools"] as? [String] ?? []
            return .system(.init(prompt: prompt, tools: tools))

        case "user":
            let msg = obj["message"] as? [String: Any] ?? [:]
            let text = msg["content"] as? String ?? ""
            let idx = msg["turn_index"] as? Int ?? 0
            return .userMessage(.init(text: text, turnIndex: idx))

        case "assistant":
            let msg = obj["message"] as? [String: Any] ?? [:]
            let text = msg["content"] as? String ?? ""
            let idx = msg["turn_index"] as? Int ?? 0
            return .assistantText(.init(text: text, turnIndex: idx))

        case "tool_use":
            let name = obj["name"] as? String ?? ""
            let id = obj["id"] as? String ?? ""
            let argsAny = obj["arguments"] as? [String: Any] ?? [:]

            if name == "Task" {
                let subagentType = argsAny["subagent_type"] as? String ?? ""
                let descriptionRaw = argsAny["description"] as? String ?? ""
                let firstLine = descriptionRaw.split(separator: "\n").first.map(String.init) ?? ""
                let description = String(firstLine.prefix(120))
                let prompt = argsAny["prompt"] as? String ?? ""
                let modelOverrideRaw = argsAny["model"] as? String
                let modelOverride: String? = (modelOverrideRaw?.isEmpty ?? true) ? nil : modelOverrideRaw
                let ts = (obj["timestamp"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? Date()
                return .subagentDispatch(.init(
                    id: id,
                    subagentType: subagentType,
                    modelOverride: modelOverride,
                    description: description,
                    prompt: prompt,
                    timestamp: ts
                ))
            }

            var args: [String: String] = [:]
            for (k, v) in argsAny {
                args[k] = "\(v)"
            }
            // Count the input JSON against the context budget too — the
            // wire format is `{"name": ..., "input": {...}}`, so the args
            // object is what consumes tokens beyond the call header.
            let inputTokens = tokenizeInputArgs(argsAny)
            return .toolUse(.init(name: name, arguments: args, id: id, inputTokens: inputTokens))

        case "tool_result":
            let id = obj["tool_use_id"] as? String ?? ""
            let content = obj["content"] as? String ?? ""
            return .toolResult(.init(toolUseId: id, content: content))

        case "usage":
            let u = obj["usage"] as? [String: Any] ?? [:]
            return .usage(.init(
                inputTokens: u["input_tokens"] as? Int ?? 0,
                outputTokens: u["output_tokens"] as? Int ?? 0,
                cacheCreationInputTokens: u["cache_creation_input_tokens"] as? Int ?? 0,
                cacheReadInputTokens: u["cache_read_input_tokens"] as? Int ?? 0
            ))

        case "error":
            return .error(obj["message"] as? String ?? "")

        default:
            return .unknown(type: type)
        }
    }

    /// Tokenize the raw tool-input args block exactly as serialized for the
    /// API call. Sorted-keys keeps the count deterministic across runs.
    /// Returns 0 if the dict is empty or fails to serialize.
    private static func tokenizeInputArgs(_ args: [String: Any]) -> Int {
        guard !args.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: args, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8)
        else { return 0 }
        return AnthropicTokenizerFFI.shared.count(json)
    }
}
