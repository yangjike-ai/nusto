// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later.

import XCTest
@testable import Nusto

final class AIKindTests: XCTestCase {
    func testDetect_kimiExecutables() {
        XCTAssertEqual(AIKind.detect(executable: "kimi"), .kimi)
        XCTAssertEqual(AIKind.detect(executable: "kimi-code"), .kimi)
        XCTAssertEqual(AIKind.detect(executable: "/usr/local/bin/kimi"), .kimi)
        // Matches case-insensitively, like the other flavors.
        XCTAssertEqual(AIKind.detect(executable: "KIMI"), .kimi)
    }

    func testDetect_existingFlavorsUnchanged() {
        XCTAssertEqual(AIKind.detect(executable: "claude"), .claudeCode)
        XCTAssertEqual(AIKind.detect(executable: "codex"), .codex)
        XCTAssertNil(AIKind.detect(executable: "zsh"))
    }

    func testKimi_labels() {
        XCTAssertEqual(AIKind.kimi.shortLabel, "KM")
        XCTAssertEqual(AIKind.kimi.displayName, "Kimi")
    }
}
