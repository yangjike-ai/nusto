// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

final class CodexRolloutParserTests: XCTestCase {
    func testParseSessionMeta_returnsCwd() {
        let line = #"{"timestamp":"2026-05-03T02:39:40.042Z","type":"session_meta","payload":{"cwd":"/Users/me/proj","cli_version":"0.128.0"}}"#
        let event = CodexRolloutParser.parse(line: line)
        guard case .sessionMeta(let cwd) = event else {
            XCTFail("Expected .sessionMeta, got \(String(describing: event))"); return
        }
        XCTAssertEqual(cwd, "/Users/me/proj")
    }

    func testParseTurnContext_returnsCwdAndModel() {
        let line = #"{"type":"turn_context","payload":{"cwd":"/tmp/x","model":"gpt-5.5"}}"#
        let event = CodexRolloutParser.parse(line: line)
        guard case .turnContext(let cwd, let model, let effort) = event else {
            XCTFail("Expected .turnContext, got \(String(describing: event))"); return
        }
        XCTAssertEqual(cwd, "/tmp/x")
        XCTAssertEqual(model, "gpt-5.5")
        XCTAssertNil(effort)
    }

    func testParseTurnContext_extractsReasoningEffort() {
        let line = #"""
        {"type":"turn_context","payload":{"cwd":"/tmp/x","model":"gpt-5.5","collaboration_mode":{"mode":"default","settings":{"model":"gpt-5.5","reasoning_effort":"xhigh"}}}}
        """#
        let event = CodexRolloutParser.parse(line: line.trimmingCharacters(in: .whitespacesAndNewlines))
        guard case .turnContext(_, _, let effort) = event else {
            XCTFail("Expected .turnContext, got \(String(describing: event))"); return
        }
        XCTAssertEqual(effort, "xhigh")
    }

    func testParseTokenCount_withInfo_returnsUsage() {
        let line = #"""
        {"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":123811,"cached_input_tokens":60288,"output_tokens":2477,"reasoning_output_tokens":1640,"total_tokens":126288},"model_context_window":258400}}}
        """#
        let event = CodexRolloutParser.parse(line: line.trimmingCharacters(in: .whitespacesAndNewlines))
        guard case .tokenCount(let usage) = event else {
            XCTFail("Expected .tokenCount, got \(String(describing: event))"); return
        }
        XCTAssertEqual(usage.inputTokens, 123811)
        XCTAssertEqual(usage.cachedInputTokens, 60288)
        XCTAssertEqual(usage.modelContextWindow, 258400)
    }

    func testParseTaskStarted_returnsLifecycleEvent() {
        let line = #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"turn-1","started_at":123}}"#
        XCTAssertEqual(CodexRolloutParser.parse(line: line), .taskStarted)
    }

    func testParseTaskComplete_returnsLifecycleEvent() {
        let line = #"{"type":"event_msg","payload":{"type":"task_complete","turn_id":"turn-1","duration_ms":456}}"#
        XCTAssertEqual(CodexRolloutParser.parse(line: line), .taskComplete)
    }

    func testParseTurnAborted_returnsLifecycleEvent() {
        let line = #"{"type":"event_msg","payload":{"type":"turn_aborted","turn_id":"turn-1","reason":"interrupted"}}"#
        XCTAssertEqual(CodexRolloutParser.parse(line: line), .turnAborted)
    }

    func testParseTokenCount_withoutInfo_returnsNil() {
        // Early codex turns emit a token_count event with `"info": null`.
        // Those are useful only to the rate-limits-driven QuotaPoller; for
        // context tracking we skip them.
        let line = #"{"type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{}}}"#
        let event = CodexRolloutParser.parse(line: line)
        XCTAssertNil(event)
    }

    func testParseUnrelatedEvent_returnsNil() {
        let line = #"{"type":"event_msg","payload":{"type":"agent_message","payload":{"text":"hi"}}}"#
        XCTAssertNil(CodexRolloutParser.parse(line: line))
    }

    func testParseMalformedJson_returnsNil() {
        XCTAssertNil(CodexRolloutParser.parse(line: "{not json"))
        XCTAssertNil(CodexRolloutParser.parse(line: ""))
    }
}
