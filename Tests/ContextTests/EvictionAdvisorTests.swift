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
final class EvictionAdvisorTests: XCTestCase {
    func testAdvise_returnsClearHint_whenNoBetterCandidate() {
        let store = ContextInventoryStore()
        let cmd = EvictionAdvisor.advise(for: store)
        XCTAssertTrue(cmd.bashCommand.contains("/clear"))
    }

    func testAdvise_pickColdestLargestFile() {
        let store = ContextInventoryStore()
        store.ingest(.toolUse(.init(name: "Read", arguments: ["file_path": "/big/cold.ts"], id: "t1")))
        store.ingest(.toolResult(.init(toolUseId: "t1", content: String(repeating: "x", count: 50000))))
        for i in 1...20 {
            store.ingest(.userMessage(.init(text: "x", turnIndex: i)))
        }

        let cmd = EvictionAdvisor.advise(for: store)
        XCTAssertTrue(cmd.summary.contains("cold.ts") || cmd.summary.contains("/big/cold"))
        XCTAssertGreaterThan(cmd.estimatedSavings, 1000)
    }
}
