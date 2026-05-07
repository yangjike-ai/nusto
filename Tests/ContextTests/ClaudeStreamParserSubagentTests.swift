// Tests/ContextTests/ClaudeStreamParserSubagentTests.swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

final class ClaudeStreamParserSubagentTests: XCTestCase {

    func testParsesTaskToolUse_asSubagentDispatch() {
        let line = #"""
        {"type":"tool_use","name":"Task","id":"toolu_abc","arguments":{"subagent_type":"general-purpose","description":"Final whole-branch code review","prompt":"Audit ...","model":"opus"},"timestamp":1714000000}
        """#
        guard case .subagentDispatch(let d) = ClaudeStreamParser.parseLine(line)! else {
            XCTFail("expected .subagentDispatch"); return
        }
        XCTAssertEqual(d.id, "toolu_abc")
        XCTAssertEqual(d.subagentType, "general-purpose")
        XCTAssertEqual(d.description, "Final whole-branch code review")
        XCTAssertEqual(d.modelOverride, "opus")
    }

    func testParsesTaskToolUseWithoutModel_modelOverrideNil() {
        let line = #"""
        {"type":"tool_use","name":"Task","id":"toolu_xyz","arguments":{"subagent_type":"general-purpose","description":"hello","prompt":"do stuff"},"timestamp":1714000000}
        """#
        guard case .subagentDispatch(let d) = ClaudeStreamParser.parseLine(line)! else {
            XCTFail("expected .subagentDispatch"); return
        }
        XCTAssertNil(d.modelOverride)
    }

    func testParsesToolResultStillAsPlainToolResult() {
        // Parser is stateless; SubagentRunStore correlates id -> result.
        let line = #"""
        {"type":"tool_result","tool_use_id":"toolu_abc","content":"...","is_error":false,"timestamp":1714000060}
        """#
        guard case .toolResult(let r) = ClaudeStreamParser.parseLine(line)! else {
            XCTFail("expected .toolResult"); return
        }
        XCTAssertEqual(r.toolUseId, "toolu_abc")
    }

    func testIgnoresNonTaskToolUse() {
        let line = #"""
        {"type":"tool_use","name":"Bash","id":"toolu_b1","arguments":{"command":"ls"},"timestamp":0}
        """#
        guard case .toolUse(let t) = ClaudeStreamParser.parseLine(line)! else {
            XCTFail("expected .toolUse for non-Task"); return
        }
        XCTAssertEqual(t.name, "Bash")
    }

    func testTaskDescriptionTruncatedToFirstLine120Chars() {
        let longDesc = "Line 1 description that is very long " + String(repeating: "x", count: 200) + "\nLine 2"
        let json: [String: Any] = [
            "type": "tool_use",
            "name": "Task",
            "id": "toolu_t",
            "arguments": [
                "subagent_type": "general-purpose",
                "description": longDesc,
                "prompt": "p"
            ],
            "timestamp": 0
        ]
        let data = try! JSONSerialization.data(withJSONObject: json)
        let line = String(data: data, encoding: .utf8)!
        guard case .subagentDispatch(let d) = ClaudeStreamParser.parseLine(line)! else {
            XCTFail("expected .subagentDispatch"); return
        }
        XCTAssertFalse(d.description.contains("\n"))
        XCTAssertLessThanOrEqual(d.description.count, 120)
        XCTAssertTrue(d.description.hasPrefix("Line 1 description that is very long"))
    }
}
