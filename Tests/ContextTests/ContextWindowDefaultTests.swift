// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

final class ContextWindowDefaultTests: XCTestCase {
    func testOpus47_defaults1M() {
        XCTAssertEqual(
            ContextInventoryStore.defaultContextWindow(forModelId: "claude-opus-4-7"),
            1_000_000
        )
    }

    func testOpus48_defaults1M() {
        XCTAssertEqual(
            ContextInventoryStore.defaultContextWindow(forModelId: "claude-opus-4-8"),
            1_000_000
        )
    }

    func testOpus46_defaults200k() {
        XCTAssertEqual(
            ContextInventoryStore.defaultContextWindow(forModelId: "claude-opus-4-6"),
            200_000
        )
    }

    func testOpus46With1mSuffix_returns1M() {
        XCTAssertEqual(
            ContextInventoryStore.defaultContextWindow(forModelId: "claude-opus-4-6[1m]"),
            1_000_000
        )
    }

    func testSonnet46_defaults200k() {
        XCTAssertEqual(
            ContextInventoryStore.defaultContextWindow(forModelId: "claude-sonnet-4-6"),
            200_000
        )
    }

    func testSonnet46With1mSuffix_returns1M() {
        XCTAssertEqual(
            ContextInventoryStore.defaultContextWindow(forModelId: "claude-sonnet-4-6[1m]"),
            1_000_000
        )
    }

    func testHaiku45_defaults200k() {
        XCTAssertEqual(
            ContextInventoryStore.defaultContextWindow(forModelId: "claude-haiku-4-5"),
            200_000
        )
    }

    func testUnknown_defaults200k() {
        XCTAssertEqual(
            ContextInventoryStore.defaultContextWindow(forModelId: "gpt-4-turbo"),
            200_000
        )
    }

    func testEmpty_defaults200k() {
        XCTAssertEqual(
            ContextInventoryStore.defaultContextWindow(forModelId: ""),
            200_000
        )
    }

    func testAnthropicPrefix_handled() {
        XCTAssertEqual(
            ContextInventoryStore.defaultContextWindow(forModelId: "anthropic/claude-opus-4-7"),
            1_000_000
        )
    }

    func testOpus50_defaults1M() {
        XCTAssertEqual(
            ContextInventoryStore.defaultContextWindow(forModelId: "claude-opus-5-0"),
            1_000_000
        )
    }
}
