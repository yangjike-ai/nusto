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

import XCTest
@testable import Nusto

final class ClaudeStreamParserTests: XCTestCase {
    func testParse_systemEvent() throws {
        let json = #"{"type":"system","subtype":"init","data":{"system_prompt":"You are Claude.","tools":["Read","Bash"]}}"#
        let event = try XCTUnwrap(ClaudeStreamParser.parseLine(json))
        guard case .system(let s) = event else { XCTFail(); return }
        XCTAssertTrue(s.prompt.contains("Claude"))
        XCTAssertEqual(s.tools, ["Read", "Bash"])
    }

    func testParse_userMessage() throws {
        let json = #"{"type":"user","message":{"content":"hello","turn_index":0}}"#
        let event = try XCTUnwrap(ClaudeStreamParser.parseLine(json))
        guard case .userMessage(let u) = event else { XCTFail(); return }
        XCTAssertEqual(u.text, "hello")
        XCTAssertEqual(u.turnIndex, 0)
    }

    func testParse_toolUse() throws {
        let json = #"{"type":"tool_use","name":"Read","arguments":{"path":"/tmp/x"},"id":"abc"}"#
        let event = try XCTUnwrap(ClaudeStreamParser.parseLine(json))
        guard case .toolUse(let t) = event else { XCTFail(); return }
        XCTAssertEqual(t.name, "Read")
        XCTAssertEqual(t.id, "abc")
        XCTAssertEqual(t.arguments["path"], "/tmp/x")
        // Args block is what gets sent to the API verbatim, so the parser
        // must tokenize it for the popover's `.toolUseInput` row to land.
        XCTAssertGreaterThan(t.inputTokens, 0)
    }

    func testParse_toolUse_emptyArgs_zeroInputTokens() throws {
        // Producers may emit a tool call with no args (`Glob`, `LS` with
        // defaults). Skip tokenization rather than logging a zero-length
        // item with a fake count.
        let json = #"{"type":"tool_use","name":"NoOp","arguments":{},"id":"t2"}"#
        let event = try XCTUnwrap(ClaudeStreamParser.parseLine(json))
        guard case .toolUse(let t) = event else { XCTFail(); return }
        XCTAssertEqual(t.inputTokens, 0)
    }

    func testParse_toolResult() throws {
        let json = #"{"type":"tool_result","tool_use_id":"abc","content":"ok"}"#
        let event = try XCTUnwrap(ClaudeStreamParser.parseLine(json))
        guard case .toolResult(let r) = event else { XCTFail(); return }
        XCTAssertEqual(r.toolUseId, "abc")
        XCTAssertEqual(r.content, "ok")
    }

    func testParse_usage() throws {
        let json = #"""
        {"type":"usage","usage":{"input_tokens":100,"output_tokens":50,"cache_creation_input_tokens":40,"cache_read_input_tokens":60}}
        """#
        let event = try XCTUnwrap(ClaudeStreamParser.parseLine(json))
        guard case .usage(let u) = event else { XCTFail(); return }
        XCTAssertEqual(u.inputTokens, 100)
        XCTAssertEqual(u.cacheReadInputTokens, 60)
    }

    func testParse_unknownType() throws {
        let json = #"{"type":"some_future_type","data":{}}"#
        let event = try XCTUnwrap(ClaudeStreamParser.parseLine(json))
        guard case .unknown(let t) = event else { XCTFail(); return }
        XCTAssertEqual(t, "some_future_type")
    }

    func testParse_garbageReturnsNil() {
        XCTAssertNil(ClaudeStreamParser.parseLine("not json"))
        XCTAssertNil(ClaudeStreamParser.parseLine(""))
    }
}
