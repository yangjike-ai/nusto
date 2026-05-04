// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

final class ClaudeConfigReaderTests: XCTestCase {
    private func writeTempJSON(_ content: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-claude-settings-\(UUID()).json")
        try? content.data(using: .utf8)?.write(to: url)
        return url
    }

    func testLoad_extractsEffortLevel() {
        let url = writeTempJSON("""
        { "effortLevel": "high", "enabledPlugins": {} }
        """)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(ClaudeConfigReader.load(from: url).effortLevel, "high")
    }

    func testLoad_missingKeyReturnsNil() {
        let url = writeTempJSON(#"{ "enabledPlugins": {} }"#)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertNil(ClaudeConfigReader.load(from: url).effortLevel)
    }

    func testLoad_missingFileReturnsEmpty() {
        let bogus = URL(fileURLWithPath: "/tmp/nusto-no-such-claude-settings-\(UUID()).json")
        XCTAssertNil(ClaudeConfigReader.load(from: bogus).effortLevel)
    }

    func testLoad_malformedJsonReturnsEmpty() {
        let url = writeTempJSON("{not json")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertNil(ClaudeConfigReader.load(from: url).effortLevel)
    }
}
