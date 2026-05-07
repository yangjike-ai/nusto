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

        // totalTokens = input + cache_read + cache_creation + output —
        // i.e. the full context window utilization after this turn.
        XCTAssertEqual(s.totalTokens, 1200)
    }

    func testCache_splits_total() {
        let s = ContextInventoryStore()
        s.ingest(.userMessage(.init(text: "test", turnIndex: 0)))
        s.ingest(.usage(.init(inputTokens: 1000, outputTokens: 200, cacheCreationInputTokens: 0, cacheReadInputTokens: 600)))

        // 1000 (new input) + 600 (cache_read) + 0 (cache_creation) + 200 (output)
        XCTAssertEqual(s.totalTokens, 1800)
        XCTAssertEqual(s.cachedTokens, 600)
        // billable = total - cached = non-cached input + cache_creation + output
        XCTAssertEqual(s.billableTokens, 1200)
    }

    func testFillPercent_clamped() {
        // After auto-tier growth (200k → 1M → 2M), fillPercent still clamps
        // at 100% when usage exceeds even the largest tier.
        let s = ContextInventoryStore()
        s.ingest(.usage(.init(inputTokens: 2_500_000, outputTokens: 0, cacheCreationInputTokens: 0, cacheReadInputTokens: 0)))
        XCTAssertEqual(s.fillPercent, 100)
    }

    func testFillPercent_growsWindowOnOverflow() {
        // 250k input exceeds the default 200k window; auto-grow to the next
        // standard tier (1M) so the bar reflects real headroom.
        let s = ContextInventoryStore()
        s.ingest(.usage(.init(inputTokens: 250_000, outputTokens: 0, cacheCreationInputTokens: 0, cacheReadInputTokens: 0)))
        XCTAssertEqual(s.contextWindowMax, 1_000_000)
        XCTAssertEqual(s.fillPercent, 25)
    }

    // MARK: - Codex ingestion

    func testIngestCodexUsage_setsTotalAndCached() {
        let s = ContextInventoryStore()
        s.ingestCodexUsage(input: 100_000, cached: 60_000, contextWindow: 258_400)
        XCTAssertEqual(s.totalTokens, 100_000)
        XCTAssertEqual(s.cachedTokens, 60_000)
        XCTAssertEqual(s.contextWindowMax, 258_400)
        XCTAssertEqual(s.fillPercent, Int(100_000.0 / 258_400.0 * 100))
    }

    func testIngestCodexUsage_populatesCodexCategoriesOnly() {
        let s = ContextInventoryStore()
        s.ingestCodexUsage(input: 100_000, cached: 60_000, contextWindow: 258_400)
        XCTAssertEqual(s.tokens(in: .codexInputFresh), 40_000)
        XCTAssertEqual(s.tokens(in: .codexInputCached), 60_000)
        XCTAssertEqual(s.tokens(in: .system), 0)
        XCTAssertEqual(s.tokens(in: .files), 0)
    }

    func testIngestCodexUsage_replacesPriorCodexItems() {
        let s = ContextInventoryStore()
        s.ingestCodexUsage(input: 100_000, cached: 60_000, contextWindow: 258_400)
        s.ingestCodexUsage(input: 130_000, cached: 90_000, contextWindow: 258_400)
        XCTAssertEqual(s.totalTokens, 130_000)
        XCTAssertEqual(s.tokens(in: .codexInputFresh), 40_000)
        XCTAssertEqual(s.tokens(in: .codexInputCached), 90_000)
        XCTAssertEqual(s.items(in: .codexInputFresh).count, 1)
        XCTAssertEqual(s.items(in: .codexInputCached).count, 1)
    }

    func testIngestCodexUsage_zeroFresh_omitsFreshItem() {
        let s = ContextInventoryStore()
        s.ingestCodexUsage(input: 50_000, cached: 50_000, contextWindow: 258_400)
        XCTAssertEqual(s.tokens(in: .codexInputFresh), 0)
        XCTAssertEqual(s.items(in: .codexInputFresh).count, 0)
    }

    // MARK: - isLoading

    func testIsLoading_trueBeforeAnyUsageEvent() {
        let store = ContextInventoryStore()
        XCTAssertTrue(store.isLoading)
    }

    func testIsLoading_falseImmediatelyAfterUsageEvent() {
        let store = ContextInventoryStore()
        let usage = StreamEvent.usage(.init(
            inputTokens: 100, outputTokens: 50,
            cacheCreationInputTokens: 0, cacheReadInputTokens: 0
        ))
        store.ingest(usage)
        XCTAssertFalse(store.isLoading)
    }

    func testIsStale_trueAfterStaleUsageEvent() {
        let store = ContextInventoryStore()
        let usage = StreamEvent.usage(.init(
            inputTokens: 100, outputTokens: 50,
            cacheCreationInputTokens: 0, cacheReadInputTokens: 0
        ))
        store.ingest(usage)
        store._test_setLastUsageEventAt(Date().addingTimeInterval(-6))
        XCTAssertFalse(store.isLoading)
        XCTAssertTrue(store.isStale)
    }

    @MainActor
    func testIsStale_falseImmediatelyAfterUsageEvent() {
        let store = ContextInventoryStore()
        let usage = StreamEvent.usage(.init(
            inputTokens: 100, outputTokens: 50,
            cacheCreationInputTokens: 0, cacheReadInputTokens: 0
        ))
        store.ingest(usage)
        XCTAssertFalse(store.isStale)
    }

    @MainActor
    func testIsLoading_falseAfterIngestCodexUsage() {
        let store = ContextInventoryStore(contextWindowMax: 200_000)
        store.ingestCodexUsage(input: 1000, cached: 500, contextWindow: 200_000)
        XCTAssertFalse(store.isLoading)
    }
}
