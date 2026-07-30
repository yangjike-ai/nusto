// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

struct ClaudeTranscriptRecord: Sendable {
    let cwd: String
    let model: String?
    let timestamp: Date
    let sessionStem: String
    let turnKey: String
    let isSidechain: Bool
    let events: [StreamEvent]
    let marksBusy: Bool?
}

struct TranscriptDelta: Sendable {
    let nextOffset: UInt64
    let remainder: Data
    let records: [ClaudeTranscriptRecord]
    let didReset: Bool
}

enum ClaudeTranscriptDeltaParser {
    static func parse(
        data: Data,
        fileURL: URL,
        turnByKey: inout [String: Int],
        nextOffset: UInt64,
        didReset: Bool
    ) -> TranscriptDelta {
        let split = splitCompleteLines(data)
        let records = split.lines.compactMap { line in
            parseLine(line, fileURL: fileURL, turnByKey: &turnByKey)
        }
        return TranscriptDelta(
            nextOffset: nextOffset,
            remainder: split.remainder,
            records: records,
            didReset: didReset
        )
    }

    static func splitCompleteLines(_ data: Data) -> (lines: [Data], remainder: Data) {
        guard let newline = data.lastIndex(of: 0x0A) else {
            return ([], data)
        }

        let complete = data[data.startIndex...newline]
        let remainderStart = data.index(after: newline)
        let remainder = Data(data[remainderStart..<data.endIndex])
        let lines = complete.split(separator: 0x0A, omittingEmptySubsequences: false)
            .dropLast()
            .compactMap { bytes -> Data? in
                var line = Data(bytes)
                if line.last == 0x0D { line.removeLast() }
                return line.isEmpty ? nil : line
            }
        return (Array(lines), remainder)
    }

    private static func parseLine(
        _ data: Data,
        fileURL: URL,
        turnByKey: inout [String: Int]
    ) -> ClaudeTranscriptRecord? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String,
              let cwd = obj["cwd"] as? String
        else { return nil }

        let message = obj["message"] as? [String: Any] ?? [:]
        let timestamp = (obj["timestamp"] as? String).flatMap {
            ISO8601DateFormatter().date(from: $0)
        } ?? Date()
        let sessionStem = fileURL.deletingPathExtension().lastPathComponent
        let turnKey = "\(cwd)::\(sessionStem)"
        let model = message["model"] as? String
        let isSidechain = obj["isSidechain"] as? Bool == true
        var events: [StreamEvent] = []

        if !isSidechain && type == "assistant" {
            if let usage = message["usage"] as? [String: Any] {
                events.append(.usage(.init(
                    inputTokens: usage["input_tokens"] as? Int ?? 0,
                    outputTokens: usage["output_tokens"] as? Int ?? 0,
                    cacheCreationInputTokens: usage["cache_creation_input_tokens"] as? Int ?? 0,
                    cacheReadInputTokens: usage["cache_read_input_tokens"] as? Int ?? 0
                )))
            }

            let currentTurn = turnByKey[turnKey] ?? 0
            let content = message["content"] as? [[String: Any]] ?? []
            for item in content {
                guard let kind = item["type"] as? String else { continue }
                switch kind {
                case "text":
                    let text = item["text"] as? String ?? ""
                    if !text.isEmpty {
                        events.append(.assistantText(.init(
                            text: text,
                            turnIndex: currentTurn,
                            tokenCount: AnthropicTokenizerFFI.shared.count(text)
                        )))
                    }
                case "tool_use":
                    guard let id = item["id"] as? String,
                          let name = item["name"] as? String,
                          let input = item["input"] as? [String: Any]
                    else { continue }
                    let arguments = stringArguments(input)
                    events.append(.toolUse(.init(
                        name: name,
                        arguments: arguments,
                        id: id,
                        inputTokens: tokenizeInput(input)
                    )))
                    if name == "Task" {
                        events.append(.subagentDispatch(.init(
                            id: id,
                            subagentType: input["subagent_type"] as? String ?? "",
                            modelOverride: nonEmpty(input["model"] as? String),
                            description: firstLine(input["description"] as? String ?? ""),
                            prompt: input["prompt"] as? String ?? "",
                            timestamp: timestamp
                        )))
                    }
                default:
                    continue
                }
            }
        } else if !isSidechain && type == "user" {
            let content = message["content"] as? [[String: Any]] ?? []
            let hasPlainText = content.contains { item in
                item["type"] as? String == "text"
                    && !(item["text"] as? String ?? "").isEmpty
            }
            if hasPlainText {
                let nextTurn = (turnByKey[turnKey] ?? 0) + 1
                turnByKey[turnKey] = nextTurn
                for item in content where item["type"] as? String == "text" {
                    let text = item["text"] as? String ?? ""
                    if !text.isEmpty {
                        events.append(.userMessage(.init(
                            text: text,
                            turnIndex: nextTurn,
                            tokenCount: AnthropicTokenizerFFI.shared.count(text)
                        )))
                    }
                }
            }
            for item in content where item["type"] as? String == "tool_result" {
                guard let id = item["tool_use_id"] as? String else { continue }
                let resultContent = (item["content"] as? String)
                    ?? (item["content"] as? [[String: Any]])?
                        .compactMap { $0["text"] as? String }
                        .joined(separator: "\n")
                    ?? ""
                events.append(.toolResult(.init(
                    toolUseId: id,
                    content: resultContent,
                    tokenCount: AnthropicTokenizerFFI.shared.count(resultContent)
                )))
                events.append(.subagentResult(.init(
                    id: id,
                    isError: item["is_error"] as? Bool ?? false,
                    timestamp: timestamp
                )))
            }
        }

        return ClaudeTranscriptRecord(
            cwd: cwd,
            model: model,
            timestamp: timestamp,
            sessionStem: sessionStem,
            turnKey: turnKey,
            isSidechain: isSidechain,
            events: events,
            marksBusy: nil
        )
    }

    private static func stringArguments(_ input: [String: Any]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: input.compactMap { key, value in
            if let string = value as? String { return (key, string) }
            if let number = value as? NSNumber { return (key, number.stringValue) }
            return nil
        })
    }

    private static func tokenizeInput(_ input: [String: Any]) -> Int {
        guard !input.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8)
        else { return 0 }
        return AnthropicTokenizerFFI.shared.count(json)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func firstLine(_ value: String) -> String {
        let first = value.split(separator: "\n").first.map(String.init) ?? ""
        return String(first.prefix(120))
    }
}
