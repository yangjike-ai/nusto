// Tests/PaneTests/ModelOptionsTests.swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

final class ModelOptionsTests: XCTestCase {

    func testEffortSupport_opus47_full() {
        XCTAssertEqual(ModelOptions.effortSupport(for: "Opus 4.7"), .full)
    }

    func testEffortSupport_opus46_noXhigh() {
        XCTAssertEqual(ModelOptions.effortSupport(for: "Opus 4.6"), .noXhigh)
    }

    func testEffortSupport_sonnet46_noXhigh() {
        XCTAssertEqual(ModelOptions.effortSupport(for: "Sonnet 4.6"), .noXhigh)
    }

    func testEffortSupport_haiku_none() {
        XCTAssertEqual(ModelOptions.effortSupport(for: "Haiku 4.5"), .none)
    }

    func testEffortSupport_unknown_full() {
        // Unknown / nil → assume full so we don't gray things falsely.
        XCTAssertEqual(ModelOptions.effortSupport(for: nil), .full)
        XCTAssertEqual(ModelOptions.effortSupport(for: "GPT-5"), .full)
    }

    func testPrimaryModelsList_isExactly4() {
        XCTAssertEqual(ModelOptions.primaryModels.map(\.alias),
                       ["opus", "sonnet", "haiku", "default"])
    }

    func testExtendedModelsList_containsExpectedAliases() {
        XCTAssertEqual(Set(ModelOptions.extendedModels.map(\.alias)),
                       Set(["opusplan", "opus[1m]", "sonnet[1m]", "best"]))
    }

    func testEffortLevelsList_includesAll6() {
        XCTAssertEqual(ModelOptions.effortLevels.map(\.name),
                       ["low", "medium", "high", "xhigh", "max", "auto"])
    }
}
