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
@testable import nusto

@MainActor
final class ContextInventoryStoreTests: XCTestCase {
    func testEmptyStore_zeroTokens() {
        let s = ContextInventoryStore()
        XCTAssertEqual(s.totalTokens, 0)
        XCTAssertEqual(s.contextWindowMax, 200_000)
        XCTAssertEqual(s.fillPercent, 0)
    }

    func testIngest_systemEvent_addsSystemItem() {
        let s = ContextInventoryStore()
        s.ingest(.system(.init(prompt: "You are Claude", tools: ["Read", "Bash"])))
        XCTAssertEqual(s.items(in: .system).count, 1)
        XCTAssertGreaterThan(s.totalTokens, 0)
    }

    func testIngest_userMessage_addsTurnItem() {
        let s = ContextInventoryStore()
        s.ingest(.userMessage(.init(text: "hello", turnIndex: 0)))
        XCTAssertEqual(s.items(in: .turns).count, 1)
    }

    func testIngest_toolUseRead_addsFileItem() {
        let s = ContextInventoryStore()
        s.ingest(.toolUse(.init(name: "Read", arguments: ["file_path": "/tmp/x.swift"], id: "t1")))
        s.ingest(.toolResult(.init(toolUseId: "t1", content: "// some swift code")))
        XCTAssertEqual(s.items(in: .files).count, 1)
        XCTAssertEqual(s.items(in: .files).first?.sourcePath, "/tmp/x.swift")
    }

    func testIngest_toolUseBash_addsToolResultItem() {
        let s = ContextInventoryStore()
        s.ingest(.toolUse(.init(name: "Bash", arguments: ["command": "ls"], id: "t1")))
        s.ingest(.toolResult(.init(toolUseId: "t1", content: "a.txt")))
        XCTAssertEqual(s.items(in: .toolResults).count, 1)
    }

    func testIngest_usage_reconcilesTotal() {
        let s = ContextInventoryStore()
        s.ingest(.userMessage(.init(text: "test", turnIndex: 0)))
        s.ingest(.usage(.init(inputTokens: 1000, outputTokens: 200, cacheCreationInputTokens: 0, cacheReadInputTokens: 0)))

        // After usage event arrives, totalTokens should match input_tokens (the most recent count Claude sent)
        XCTAssertEqual(s.totalTokens, 1000)
    }

    func testCache_splits_total() {
        let s = ContextInventoryStore()
        s.ingest(.userMessage(.init(text: "test", turnIndex: 0)))
        s.ingest(.usage(.init(inputTokens: 1000, outputTokens: 200, cacheCreationInputTokens: 0, cacheReadInputTokens: 600)))

        XCTAssertEqual(s.totalTokens, 1000)
        XCTAssertEqual(s.cachedTokens, 600)
        XCTAssertEqual(s.billableTokens, 400)
    }

    func testFillPercent_clamped() {
        let s = ContextInventoryStore()
        s.ingest(.usage(.init(inputTokens: 250_000, outputTokens: 0, cacheCreationInputTokens: 0, cacheReadInputTokens: 0)))
        XCTAssertEqual(s.fillPercent, 100)
    }
}
