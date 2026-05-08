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
final class CodexRolloutScannerBusyTests: XCTestCase {

    /// Spin up the scanner with a tmp root so it doesn't accidentally
    /// scan the user's real ~/.codex. We won't call start() — we just
    /// drive processLine via the test seam.
    private func makeScanner(_ registry: PaneAIRegistry) -> CodexRolloutScanner {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("codex-busy-tests-\(UUID().uuidString)",
                                    isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        return CodexRolloutScanner(
            rootURL: tmp,
            registry: registry,
            storeProvider: { _ in ContextInventoryStore() }
        )
    }

    func testTurnContextSetsBusyTrue_forMatchingCodexPane() {
        let registry = PaneAIRegistry.shared
        let paneId = UUID()
        // Register pane as a codex AI pane with cwd "/tmp/p"
        registry.applyScan(kinds: [paneId: .codex], cwds: [paneId: "/tmp/p"], livePIDs: [paneId])

        let scanner = makeScanner(registry)
        let line = #"{"type":"turn_context","payload":{"cwd":"/tmp/p","model":"gpt-5"}}"#
        scanner._test_processLine(line, fileURL: URL(fileURLWithPath: "/tmp/r.jsonl"))

        XCTAssertTrue(registry.isBusy(paneId))
    }

    func testTokenCountSetsBusyFalse_forMatchingCodexPane() {
        let registry = PaneAIRegistry.shared
        let paneId = UUID()
        registry.applyScan(kinds: [paneId: .codex], cwds: [paneId: "/tmp/q"], livePIDs: [paneId])
        registry.setBusy(true, for: paneId)

        let scanner = makeScanner(registry)
        // Seed the scanner's per-file currentCwd so token_count can match.
        let url = URL(fileURLWithPath: "/tmp/r2.jsonl")
        let ctxLine = #"{"type":"turn_context","payload":{"cwd":"/tmp/q","model":"gpt-5"}}"#
        scanner._test_processLine(ctxLine, fileURL: url)
        // turn_context flips busy true; now feed token_count
        XCTAssertTrue(registry.isBusy(paneId))

        let tcLine = #"{"type":"event_msg","payload":{"type":"token_count","info":{"model_context_window":256000,"last_token_usage":{"input_tokens":1234,"cached_input_tokens":900}}}}"#
        scanner._test_processLine(tcLine, fileURL: url)

        XCTAssertFalse(registry.isBusy(paneId))
    }

    func testNoMatchingPane_busyUnchanged() {
        let registry = PaneAIRegistry.shared
        let paneId = UUID()
        registry.applyScan(kinds: [paneId: .codex], cwds: [paneId: "/tmp/elsewhere"], livePIDs: [paneId])

        let scanner = makeScanner(registry)
        let line = #"{"type":"turn_context","payload":{"cwd":"/tmp/different","model":"gpt-5"}}"#
        scanner._test_processLine(line, fileURL: URL(fileURLWithPath: "/tmp/r3.jsonl"))

        XCTAssertFalse(registry.isBusy(paneId))
    }
}
