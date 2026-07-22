// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

final class KimiConfigReaderTests: XCTestCase {
    func testParse_defaultModelEffortAndContextSizes() {
        let toml = """
        default_model = "kimi-code/k3"
        default_permission_mode = "yolo"

        [models."kimi-code/kimi-for-coding"]
        provider = "managed:kimi-code"
        model = "kimi-for-coding"
        max_context_size = 262144
        display_name = "K2.7 Coding"

        [models."kimi-code/k3"]
        provider = "managed:kimi-code"
        model = "k3"
        max_context_size = 1048576
        display_name = "K3"
        support_efforts = [ "low", "high", "max" ]
        default_effort = "high"

        [thinking]
        enabled = true
        effort = "high"
        """
        let d = KimiConfigReader.parse(toml)
        XCTAssertEqual(d.model, "kimi-code/k3")
        XCTAssertEqual(d.effort, "high")
        XCTAssertEqual(d.maxContextByModel["kimi-code/kimi-for-coding"], 262_144)
        XCTAssertEqual(d.maxContextByModel["kimi-code/k3"], 1_048_576)
    }

    func testParse_ignoresHooksSections() {
        // [[hooks]] array-of-tables sections carry `event`/`command` keys
        // that must not leak into the defaults.
        let toml = """
        default_model = "kimi-code/k3"

        [[hooks]]
        event = "Stop"
        command = "open-island hook"

        [thinking]
        effort = "max"
        """
        let d = KimiConfigReader.parse(toml)
        XCTAssertEqual(d.model, "kimi-code/k3")
        XCTAssertEqual(d.effort, "max")
        XCTAssertTrue(d.maxContextByModel.isEmpty)
    }

    func testParse_sectionKeysDoNotShadowTopLevel() {
        // `model` inside a [models."…"] section is the short id, not the
        // default model; `default_effort` there is not [thinking].effort.
        let toml = """
        [models."kimi-code/k3"]
        model = "k3"
        default_effort = "low"
        max_context_size = 1048576
        """
        let d = KimiConfigReader.parse(toml)
        XCTAssertNil(d.model)
        XCTAssertNil(d.effort)
        XCTAssertEqual(d.maxContextByModel["kimi-code/k3"], 1_048_576)
    }

    func testParse_ignoresCommentsAndBlankLines() {
        let toml = """
        # default_model = "wrong"
        default_model = "kimi-code/k3"  # inline comment
        """
        let d = KimiConfigReader.parse(toml)
        XCTAssertEqual(d.model, "kimi-code/k3")
    }

    func testLoad_missingFileReturnsEmpty() {
        let bogus = URL(fileURLWithPath: "/tmp/this-kimi-config-does-not-exist-\(UUID()).toml")
        let d = KimiConfigReader.load(from: bogus)
        XCTAssertNil(d.model)
        XCTAssertNil(d.effort)
        XCTAssertTrue(d.maxContextByModel.isEmpty)
        XCTAssertTrue(d.models.isEmpty)
    }

    func testParse_modelSections_yieldSwitcherMetadata() {
        let toml = """
        [models."kimi-code/kimi-for-coding"]
        provider = "managed:kimi-code"
        model = "kimi-for-coding"
        max_context_size = 262144
        capabilities = [ "thinking", "always_thinking", "image_in", "video_in", "tool_use" ]
        display_name = "K2.7 Coding"

        [models."kimi-code/k3"]
        provider = "managed:kimi-code"
        model = "k3"
        max_context_size = 1048576
        capabilities = [ "thinking", "always_thinking" ]
        display_name = "K3"
        support_efforts = [ "low", "high", "max" ]
        default_effort = "high"
        """
        let d = KimiConfigReader.parse(toml)
        let k3 = d.models["kimi-code/k3"]
        XCTAssertEqual(k3?.modelId, "k3")
        XCTAssertEqual(k3?.displayName, "K3")
        XCTAssertEqual(k3?.supportEfforts, ["low", "high", "max"])
        XCTAssertEqual(k3?.defaultEffort, "high")
        let coding = d.models["kimi-code/kimi-for-coding"]
        XCTAssertEqual(coding?.modelId, "kimi-for-coding")
        XCTAssertEqual(coding?.displayName, "K2.7 Coding")
        XCTAssertEqual(coding?.supportEfforts ?? [], [],
                       "capabilities must not leak into supportEfforts")
        XCTAssertNil(coding?.defaultEffort)
    }

    func testParse_modelInfoDoesNotDisturbExistingDefaults() {
        // The switcher fields are additive: default_model / effort /
        // max_context_size parse exactly as before.
        let toml = """
        default_model = "kimi-code/k3"

        [models."kimi-code/k3"]
        model = "k3"
        max_context_size = 1048576
        support_efforts = [ "low", "max" ]

        [thinking]
        effort = "max"
        """
        let d = KimiConfigReader.parse(toml)
        XCTAssertEqual(d.model, "kimi-code/k3")
        XCTAssertEqual(d.effort, "max")
        XCTAssertEqual(d.maxContextByModel["kimi-code/k3"], 1_048_576)
    }
}
