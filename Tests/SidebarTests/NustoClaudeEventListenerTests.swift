// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later.

import XCTest
@testable import Nusto

@MainActor
final class NustoClaudeEventListenerTests: XCTestCase {
    /// The listener's TTY → paneId resolution walks PaneTerminalRegistry
    /// looking for a view whose `ttyName` matches. We can't easily inject
    /// a stub registry, so these tests rely on the real registry being
    /// empty. The TTY in the test JSON is therefore unmatchable, and the
    /// dispatch path early-returns before mutating the AI registry.
    ///
    /// To assert the kind-elevation logic itself, we verify that
    /// PaneAIRegistry.shared remains untouched when TTY is unknown
    /// (negative case), then in the positive case we register a fake
    /// pane id directly via setKind first to confirm the additive
    /// invariant (a second hook event for the same pane doesn't change
    /// the kind).
    private func resetRegistry() {
        PaneAIRegistry.shared.applyScan(kinds: [:], cwds: [:], livePIDs: [])
    }

    private func makeListener() -> NustoClaudeEventListener {
        NustoClaudeEventListener(poller: PaneAIPoller())
    }

    func testDispatch_unknownTTY_doesNotMutateRegistry() {
        resetRegistry()
        let listener = makeListener()
        listener._test_dispatch(
            line: #"{"event":"SessionStart","ts":1,"tty":"/dev/ttysFAKE","payload":{}}"#
        )
        XCTAssertTrue(
            PaneAIRegistry.shared.aiKindByPaneId.isEmpty,
            "Unknown TTY should early-return without writing aiKind"
        )
    }

    func testDispatch_setKindAdditive_doesNotOverwrite() {
        resetRegistry()
        let p = UUID()
        PaneAIRegistry.shared.setKind(.codex, for: p)
        // Even if a hook event somehow matched this pane id, setKind is
        // additive so the codex classification must survive.
        PaneAIRegistry.shared.setKind(.claudeCode, for: p)
        XCTAssertEqual(PaneAIRegistry.shared.aiKindByPaneId[p], .codex)
    }

    func testDispatch_malformedJSON_isIgnored() {
        resetRegistry()
        let listener = makeListener()
        listener._test_dispatch(line: "not json")
        listener._test_dispatch(line: #"{"oops":1}"#)
        XCTAssertTrue(PaneAIRegistry.shared.aiKindByPaneId.isEmpty)
    }

    func testKindForHookSource_kimiSourceYieldsKimi() {
        // Lines written by nusto-kimi-hook carry "source":"kimi".
        XCTAssertEqual(NustoClaudeEventListener.kind(forHookSource: "kimi"), .kimi)
    }

    func testKindForHookSource_missingOrUnknownSourceStaysClaude() {
        // Claude's installed hook script predates the `source` field —
        // its lines must keep elevating to .claudeCode.
        XCTAssertEqual(NustoClaudeEventListener.kind(forHookSource: nil), .claudeCode)
        XCTAssertEqual(NustoClaudeEventListener.kind(forHookSource: "claude"), .claudeCode)
        XCTAssertEqual(NustoClaudeEventListener.kind(forHookSource: "bogus"), .claudeCode)
    }
}
