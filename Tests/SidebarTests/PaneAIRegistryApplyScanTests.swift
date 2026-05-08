// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later.

import XCTest
@testable import Nusto

@MainActor
final class PaneAIRegistryApplyScanTests: XCTestCase {
    private func freshRegistry() -> PaneAIRegistry {
        // Singleton; reset state between cases via applyScan with empty.
        let r = PaneAIRegistry.shared
        r.applyScan(kinds: [:], cwds: [:], livePIDs: [])
        return r
    }

    func testApplyScan_writesNewKind() {
        let r = freshRegistry()
        let p = UUID()
        r.applyScan(kinds: [p: .claudeCode], cwds: [p: "/tmp"], livePIDs: [p])
        XCTAssertEqual(r.aiKindByPaneId[p], .claudeCode)
        XCTAssertEqual(r.aiCwdByPaneId[p], "/tmp")
    }

    func testApplyScan_preservesKindWhenPaneAliveButNotClassified() {
        let r = freshRegistry()
        let p = UUID()
        r.setKind(.claudeCode, for: p)
        r.applyScan(kinds: [:], cwds: [:], livePIDs: [p])
        XCTAssertEqual(
            r.aiKindByPaneId[p], .claudeCode,
            "Pane still alive but unclassified by scan should keep its kind"
        )
    }

    func testApplyScan_clearsKindWhenPaneNoLongerAlive() {
        let r = freshRegistry()
        let p = UUID()
        r.setKind(.claudeCode, for: p)
        r.applyScan(kinds: [:], cwds: [:], livePIDs: [])
        XCTAssertNil(
            r.aiKindByPaneId[p],
            "Pane fell out of livePIDs (process exit) → kind cleared"
        )
    }

    func testSetKind_isAdditiveOnly() {
        let r = freshRegistry()
        let p = UUID()
        r.setKind(.claudeCode, for: p)
        r.setKind(.codex, for: p)   // must be ignored — first signal wins
        XCTAssertEqual(r.aiKindByPaneId[p], .claudeCode)
    }

    func testApplyScan_pollerOverridesExistingKind() {
        let r = freshRegistry()
        let p = UUID()
        r.setKind(.claudeCode, for: p)
        r.applyScan(kinds: [p: .codex], cwds: [p: "/c"], livePIDs: [p])
        XCTAssertEqual(
            r.aiKindByPaneId[p], .codex,
            "Poller's classification (most-recent ground truth) wins over a stale additive setKind"
        )
    }
}
