import XCTest
@testable import Nusto

final class QuotaBarVisibilityTests: XCTestCase {
    private func settings(
        master: Bool = true,
        claude: Bool,
        codex: Bool,
        kimi: Bool,
        grok: Bool = true
    ) -> SettingsModel.Quota {
        SettingsModel.Quota(
            showInTitlebar: master,
            showClaude: claude,
            showCodex: codex,
            showKimi: kimi,
            showGrok: grok
        )
    }

    func testMasterToggleOff_hidesBarEvenWithProvidersOn() {
        XCTAssertFalse(settings(master: false, claude: true, codex: true, kimi: true).effectiveShowInTitlebar)
    }

    func testAllProvidersOff_hidesBar() {
        XCTAssertFalse(
            settings(claude: false, codex: false, kimi: false, grok: false)
                .effectiveShowInTitlebar
        )
    }

    func testAnySingleProviderOn_keepsBarVisible() {
        XCTAssertTrue(settings(claude: true, codex: false, kimi: false).effectiveShowInTitlebar)
        XCTAssertTrue(settings(claude: false, codex: true, kimi: false).effectiveShowInTitlebar)
        XCTAssertTrue(settings(claude: false, codex: false, kimi: true).effectiveShowInTitlebar)
        XCTAssertTrue(
            settings(claude: false, codex: false, kimi: false, grok: true)
                .effectiveShowInTitlebar
        )
    }

    func testShowsProvider_requiresToggleAndData() {
        let all = settings(claude: true, codex: true, kimi: true)
        XCTAssertTrue(QuotaBarView.showsProvider(.claude, hasData: true, settings: all))
        XCTAssertTrue(QuotaBarView.showsProvider(.codex, hasData: true, settings: all))
        XCTAssertTrue(QuotaBarView.showsProvider(.kimi, hasData: true, settings: all))
        // Toggle on but nothing to render → hidden.
        XCTAssertFalse(QuotaBarView.showsProvider(.kimi, hasData: false, settings: all))

        let kimiOff = settings(claude: true, codex: true, kimi: false)
        XCTAssertFalse(QuotaBarView.showsProvider(.kimi, hasData: true, settings: kimiOff))
        XCTAssertTrue(QuotaBarView.showsProvider(.claude, hasData: true, settings: kimiOff))

        let allOff = settings(claude: false, codex: false, kimi: false)
        XCTAssertFalse(QuotaBarView.showsProvider(.claude, hasData: true, settings: allOff))
        XCTAssertFalse(QuotaBarView.showsProvider(.codex, hasData: true, settings: allOff))
        XCTAssertFalse(QuotaBarView.showsProvider(.kimi, hasData: true, settings: allOff))
    }

    func testVisibleProviderCount_countsOnlyRenderedProviders() {
        let all = settings(claude: true, codex: true, kimi: true)
        // Empty snapshot → nothing renders even with all toggles on.
        XCTAssertEqual(
            QuotaBarView.visibleProviderCount(snapshot: .empty, settings: all),
            0
        )

        let claudeSnap = QuotaSnapshot(
            claude: ClaudeUsageSnapshot(fiveHour: ClaudeUsageWindow(usedPercentage: 20), sevenDay: nil),
            codex: nil,
            kimi: KimiUsageSnapshot(fiveHour: KimiUsageWindow(usedPercentage: 20), sevenDay: nil),
            capturedAt: Date()
        )
        XCTAssertEqual(
            QuotaBarView.visibleProviderCount(snapshot: claudeSnap, settings: all),
            2
        )
        // Kimi toggle off removes it from the count even with data present.
        XCTAssertEqual(
            QuotaBarView.visibleProviderCount(
                snapshot: claudeSnap,
                settings: settings(claude: true, codex: true, kimi: false)
            ),
            1
        )
    }

    func testGrokCountsOnlyWhenAuthorizedDataIsPresentAndVisible() {
        let grokOnly = settings(
            claude: false,
            codex: false,
            kimi: false,
            grok: true
        )
        let value = GrokBillingSnapshot(
            periods: [
                GrokBillingPeriod(
                    kind: "monthly",
                    usedPercentage: 27,
                    startsAt: nil,
                    resetsAt: nil
                ),
            ],
            observedAt: Date(),
            isStale: false
        )

        XCTAssertEqual(
            QuotaBarView.visibleProviderCount(
                snapshot: .empty,
                grokState: .available(value),
                settings: grokOnly
            ),
            1
        )
        XCTAssertEqual(
            QuotaBarView.visibleProviderCount(
                snapshot: .empty,
                grokState: .unavailable,
                settings: grokOnly
            ),
            0
        )
        XCTAssertEqual(
            QuotaBarView.visibleProviderCount(
                snapshot: .empty,
                grokState: .available(value),
                settings: settings(
                    claude: false,
                    codex: false,
                    kimi: false,
                    grok: false
                )
            ),
            0
        )
    }
}
