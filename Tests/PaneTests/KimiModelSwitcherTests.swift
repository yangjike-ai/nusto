// Tests/PaneTests/KimiModelSwitcherTests.swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

final class KimiModelSwitcherTests: XCTestCase {
    private let models: [String: KimiConfigReader.ModelInfo] = [
        "kimi-code/k3": .init(
            modelId: "k3",
            displayName: "K3",
            supportEfforts: ["low", "high", "max"],
            defaultEffort: "high"
        ),
        "kimi-code/kimi-for-coding": .init(
            modelId: "kimi-for-coding",
            displayName: "K2.7 Coding",
            supportEfforts: [],
            defaultEffort: nil
        ),
    ]

    func testSortedAliases_isStable() {
        XCTAssertEqual(
            KimiModelSwitcher.sortedAliases(models),
            ["kimi-code/k3", "kimi-code/kimi-for-coding"]
        )
    }

    func testIsCurrent_matchesAliasAndShortModelId() {
        let info = models["kimi-code/k3"]!
        // Config's default_model form (alias).
        XCTAssertTrue(KimiModelSwitcher.isCurrent(
            alias: "kimi-code/k3", info: info, currentRaw: "kimi-code/k3"
        ))
        // Wire llm.request form (short id).
        XCTAssertTrue(KimiModelSwitcher.isCurrent(
            alias: "kimi-code/k3", info: info, currentRaw: "k3"
        ))
        XCTAssertFalse(KimiModelSwitcher.isCurrent(
            alias: "kimi-code/kimi-for-coding", info: models["kimi-code/kimi-for-coding"]!,
            currentRaw: "k3"
        ))
        XCTAssertFalse(KimiModelSwitcher.isCurrent(
            alias: "kimi-code/k3", info: info, currentRaw: nil
        ))
    }

    func testEffortOptions_returnsCurrentModelsSupportEfforts() {
        XCTAssertEqual(
            KimiModelSwitcher.effortOptions(currentRaw: "k3", in: models),
            ["low", "high", "max"]
        )
    }

    func testEffortOptions_emptyWhenModelDeclaresNone() {
        XCTAssertTrue(KimiModelSwitcher.effortOptions(
            currentRaw: "kimi-for-coding", in: models
        ).isEmpty)
    }

    func testEffortOptions_emptyWhenModelUnknown() {
        XCTAssertTrue(KimiModelSwitcher.effortOptions(
            currentRaw: "no-such-model", in: models
        ).isEmpty)
    }

    func testSlashCommands_matchVerifiedKimiSurface() {
        // Verified against the installed kimi binary: handleModelCommand
        // validates the alias then opens the picker pre-focused on it;
        // handleEffortCommand switches immediately for a valid level.
        XCTAssertEqual(KimiModelSwitcher.modelSwitchCommand(alias: "kimi-code/k3"),
                       "/model kimi-code/k3")
        XCTAssertEqual(KimiModelSwitcher.effortSwitchCommand(level: "max"),
                       "/effort max")
    }
}
