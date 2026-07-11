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

enum StreamEvent: Equatable, Sendable {
    case system(SystemEvent)
    case userMessage(UserMessage)
    case assistantText(AssistantText)
    case toolUse(ToolUse)
    case toolResult(ToolResult)
    case usage(Usage)
    case subagentDispatch(SubagentDispatch)
    case subagentResult(SubagentResult)
    case error(String)
    case unknown(type: String)

    struct SystemEvent: Equatable, Sendable {
        var prompt: String
        var tools: [String]
    }
    struct UserMessage: Equatable, Sendable {
        var text: String
        var turnIndex: Int
        /// Precomputed by background transcript producers. `nil` keeps
        /// compatibility with producers that still rely on store fallback.
        var tokenCount: Int? = nil
    }
    struct AssistantText: Equatable, Sendable {
        var text: String
        var turnIndex: Int
        var tokenCount: Int? = nil
    }
    struct ToolUse: Equatable, Sendable {
        var name: String
        var arguments: [String: String]
        var id: String
        /// Token count of the tool's input JSON (the args block as sent to
        /// the model). Tokenized at parse time so `ContextInventoryStore`
        /// doesn't have to re-encode here. Zero when the producer didn't
        /// compute it.
        var inputTokens: Int = 0
    }
    struct ToolResult: Equatable, Sendable {
        var toolUseId: String
        var content: String
        var tokenCount: Int? = nil
    }
    struct Usage: Equatable, Sendable {
        var inputTokens: Int
        var outputTokens: Int
        var cacheCreationInputTokens: Int
        var cacheReadInputTokens: Int
    }
}
