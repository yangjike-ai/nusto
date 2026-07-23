// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

final class KimiWireParserTests: XCTestCase {
    func testParseTurnPrompt_returnsTurnPrompt() {
        let line = #"{"type":"turn.prompt","input":[{"type":"text","text":"hello"}],"origin":{"kind":"user"},"time":1784706855936}"#
        let event = KimiWireParser.parse(line: line)
        guard case .turnPrompt = event else {
            XCTFail("Expected .turnPrompt, got \(String(describing: event))"); return
        }
    }

    func testParseStepEnd_endTurn_returnsUsageAndReason() {
        let line = #"{"type":"context.append_loop_event","event":{"type":"step.end","turnId":"0","step":1,"usage":{"inputOther":389,"output":507,"inputCacheRead":83712,"inputCacheCreation":0},"finishReason":"end_turn"}}"#
        let event = KimiWireParser.parse(line: line)
        guard case .stepEnd(let usage, let finishReason) = event else {
            XCTFail("Expected .stepEnd, got \(String(describing: event))"); return
        }
        XCTAssertEqual(finishReason, "end_turn")
        XCTAssertEqual(usage?.inputOther, 389)
        XCTAssertEqual(usage?.output, 507)
        XCTAssertEqual(usage?.inputCacheRead, 83712)
        XCTAssertEqual(usage?.inputCacheCreation, 0)
    }

    func testParseStepEnd_toolUse_isMidTurn() {
        let line = #"{"type":"context.append_loop_event","event":{"type":"step.end","turnId":"0","step":2,"usage":{"inputOther":12,"output":34,"inputCacheRead":100,"inputCacheCreation":5},"finishReason":"tool_use"}}"#
        let event = KimiWireParser.parse(line: line)
        guard case .stepEnd(_, let finishReason) = event else {
            XCTFail("Expected .stepEnd, got \(String(describing: event))"); return
        }
        XCTAssertEqual(finishReason, "tool_use")
    }

    func testParseStepEnd_withoutUsage_returnsNilUsage() {
        let line = #"{"type":"context.append_loop_event","event":{"type":"step.end","turnId":"0","step":3,"finishReason":"end_turn"}}"#
        let event = KimiWireParser.parse(line: line)
        guard case .stepEnd(let usage, let finishReason) = event else {
            XCTFail("Expected .stepEnd, got \(String(describing: event))"); return
        }
        XCTAssertNil(usage)
        XCTAssertEqual(finishReason, "end_turn")
    }

    func testParseOtherLoopEvents_returnsNil() {
        let stepBegin = #"{"type":"context.append_loop_event","event":{"type":"step.begin","turnId":"0","step":1}}"#
        let toolCall = #"{"type":"context.append_loop_event","event":{"type":"tool.call","toolCallId":"t1","name":"Grep","args":{}}}"#
        let contentPart = #"{"type":"context.append_loop_event","event":{"type":"content.part","part":{"type":"text","text":"hi"}}}"#
        XCTAssertNil(KimiWireParser.parse(line: stepBegin))
        XCTAssertNil(KimiWireParser.parse(line: toolCall))
        XCTAssertNil(KimiWireParser.parse(line: contentPart))
    }

    func testParseLLMRequest_returnsModelAliasAndEffort() {
        // Real-shape 0.29.0 wire line: carries the model's context
        // window as maxTokens.
        let line = #"{"type":"llm.request","provider":"kimi","model":"k3","modelAlias":"kimi-code/k3","thinkingEffort":"max","maxTokens":1006260,"time":1784706855936}"#
        let event = KimiWireParser.parse(line: line)
        guard case .llmRequest(let model, let modelAlias, let effort, let maxTokens) = event else {
            XCTFail("Expected .llmRequest, got \(String(describing: event))"); return
        }
        XCTAssertEqual(model, "k3")
        XCTAssertEqual(modelAlias, "kimi-code/k3")
        XCTAssertEqual(effort, "max")
        XCTAssertEqual(maxTokens, 1_006_260)
    }

    func testParseLLMRequest_withoutMaxTokens_returnsNilMaxTokens() {
        let line = #"{"type":"llm.request","provider":"kimi","model":"k3","modelAlias":"kimi-code/k3","thinkingEffort":"max"}"#
        let event = KimiWireParser.parse(line: line)
        guard case .llmRequest(_, _, _, let maxTokens) = event else {
            XCTFail("Expected .llmRequest, got \(String(describing: event))"); return
        }
        XCTAssertNil(maxTokens)
    }

    func testParseUsageRecord_returnsModelAndUsage() {
        let line = #"{"type":"usage.record","model":"kimi-code/k3","usage":{"inputOther":8271,"output":305,"inputCacheRead":19200,"inputCacheCreation":0},"usageScope":"turn"}"#
        let event = KimiWireParser.parse(line: line)
        guard case .usageRecord(let model, let usage) = event else {
            XCTFail("Expected .usageRecord, got \(String(describing: event))"); return
        }
        XCTAssertEqual(model, "kimi-code/k3")
        XCTAssertEqual(usage.inputOther, 8271)
        XCTAssertEqual(usage.output, 305)
        XCTAssertEqual(usage.inputCacheRead, 19200)
        XCTAssertEqual(usage.inputCacheCreation, 0)
    }

    func testParseUnrelatedEvent_returnsNil() {
        let line = #"{"type":"context.append_message","message":{"role":"user","content":[]},"time":1}"#
        XCTAssertNil(KimiWireParser.parse(line: line))
    }

    func testParseMalformedJson_returnsNil() {
        XCTAssertNil(KimiWireParser.parse(line: "{not json"))
        XCTAssertNil(KimiWireParser.parse(line: ""))
    }

    func testParseTurnSteer_userOrigin_returnsTurnSteer() {
        let line = #"{"type":"turn.steer","input":[{"type":"text","text":"also do X"}],"origin":{"kind":"user"},"time":1784706856000}"#
        let event = KimiWireParser.parse(line: line)
        guard case .turnSteer = event else {
            XCTFail("Expected .turnSteer, got \(String(describing: event))"); return
        }
    }

    func testParseTurnSteer_backgroundTaskOrigin_returnsNil() {
        // Background-task notifications steer the turn too, but they're
        // not user input and must not count as a busy edge.
        let line = #"{"type":"turn.steer","input":[{"type":"text","text":"<notification …/>"}],"origin":{"kind":"background_task"},"time":1784706856000}"#
        XCTAssertNil(KimiWireParser.parse(line: line))
    }

    func testParseAgentToolCall_returnsSubagentDispatch() {
        let line = #"{"type":"context.append_loop_event","event":{"type":"tool.call","uuid":"tool_MAMVZS5p7oS2yPTRTxgtS8N2","turnId":"9","step":1,"toolCallId":"tool_MAMVZS5p7oS2yPTRTxgtS8N2","name":"Agent","args":{"description":"摸清 Kimi CLI 集成点","prompt":"In the repo…","subagent_type":"explore"}},"time":1784706855936}"#
        let event = KimiWireParser.parse(line: line)
        guard case .subagentDispatch(let d) = event else {
            XCTFail("Expected .subagentDispatch, got \(String(describing: event))"); return
        }
        XCTAssertEqual(d.id, "tool_MAMVZS5p7oS2yPTRTxgtS8N2")
        XCTAssertEqual(d.subagentType, "explore")
        XCTAssertEqual(d.description, "摸清 Kimi CLI 集成点")
        XCTAssertNil(d.modelOverride)
        XCTAssertEqual(d.timestamp, Date(timeIntervalSince1970: Double(1_784_706_855_936) / 1_000))
    }

    func testParseAgentToolCall_withoutSubagentType_defaultsToCoder() {
        let line = #"{"type":"context.append_loop_event","event":{"type":"tool.call","toolCallId":"tool_x","name":"Agent","args":{"description":"d","prompt":"p"}},"time":1}"#
        guard case .subagentDispatch(let d) = KimiWireParser.parse(line: line) else {
            XCTFail("Expected .subagentDispatch"); return
        }
        XCTAssertEqual(d.subagentType, "coder")
    }

    func testParseToolResult_returnsSubagentResult() {
        let line = #"{"type":"context.append_loop_event","event":{"type":"tool.result","parentUuid":"tool_xcAC","toolCallId":"tool_xcAC","result":{"output":"done"}},"time":1784706857000}"#
        let event = KimiWireParser.parse(line: line)
        guard case .subagentResult(let r) = event else {
            XCTFail("Expected .subagentResult, got \(String(describing: event))"); return
        }
        XCTAssertEqual(r.id, "tool_xcAC")
        XCTAssertFalse(r.isError)
        XCTAssertEqual(r.timestamp, Date(timeIntervalSince1970: Double(1_784_706_857_000) / 1_000))
    }

    func testParseNonAgentToolCall_returnsNil() {
        let line = #"{"type":"context.append_loop_event","event":{"type":"tool.call","toolCallId":"t1","name":"Grep","args":{}},"time":1}"#
        XCTAssertNil(KimiWireParser.parse(line: line))
    }
}
