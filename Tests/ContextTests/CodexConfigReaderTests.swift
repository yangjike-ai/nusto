// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

final class CodexConfigReaderTests: XCTestCase {
    func testParse_topLevelModelAndEffort() {
        let toml = """
        model = "gpt-5.5"
        model_reasoning_effort = "xhigh"

        notify = ["foo"]

        [features]
        codex_hooks = true
        """
        let d = CodexConfigReader.parse(toml)
        XCTAssertEqual(d.model, "gpt-5.5")
        XCTAssertEqual(d.reasoningEffort, "xhigh")
    }

    func testParse_stopsAtFirstSection() {
        // A `model` key inside a section should NOT shadow the (absent)
        // top-level. We only return defaults for top-level scalars.
        let toml = """
        [provider.openai]
        model = "gpt-other"
        """
        let d = CodexConfigReader.parse(toml)
        XCTAssertNil(d.model)
        XCTAssertNil(d.reasoningEffort)
    }

    func testParse_ignoresCommentsAndBlankLines() {
        let toml = """
        # commented out: model = "wrong"
        model = "gpt-5.5"  # inline comment
        """
        let d = CodexConfigReader.parse(toml)
        XCTAssertEqual(d.model, "gpt-5.5")
    }

    func testParse_unrelatedKeysIgnored() {
        let toml = """
        notify = ["foo"]
        provider = "openai"
        """
        let d = CodexConfigReader.parse(toml)
        XCTAssertNil(d.model)
        XCTAssertNil(d.reasoningEffort)
    }

    func testLoad_missingFileReturnsEmpty() {
        let bogus = URL(fileURLWithPath: "/tmp/this-codex-config-does-not-exist-\(UUID()).toml")
        let d = CodexConfigReader.load(from: bogus)
        XCTAssertNil(d.model)
        XCTAssertNil(d.reasoningEffort)
    }
}
