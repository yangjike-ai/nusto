import XCTest
@testable import Nusto

final class UpdateStatusPresentationTests: XCTestCase {
    func testTitlebarButtonIsHiddenForNonReadyStates() {
        XCTAssertFalse(UpdateStatusPresentation.showsTitlebarButton(for: .idle))
        XCTAssertFalse(UpdateStatusPresentation.showsTitlebarButton(for: .downloading(version: "0.2.0")))
        XCTAssertFalse(UpdateStatusPresentation.showsTitlebarButton(for: .failed(.invalidVersion)))
    }

    func testTitlebarButtonIsVisibleForReadyUpdate() {
        XCTAssertTrue(UpdateStatusPresentation.showsTitlebarButton(for: .readyToInstall(ready())))
    }

    func testMandatoryReadyUpdateNeedsAttention() {
        XCTAssertTrue(UpdateStatusPresentation.needsAttention(ready(mandatory: true)))
    }

    func testMinimumSupportedVersionNewerThanCurrentNeedsAttention() {
        let ready = ready(currentVersion: "0.1.0", minSupportedVersion: "0.2.0")

        XCTAssertTrue(UpdateStatusPresentation.needsAttention(ready))
    }

    func testNoAttentionWhenCurrentVersionMeetsMinimumSupportedVersion() {
        let ready = ready(currentVersion: "0.2.0", minSupportedVersion: "0.2.0")

        XCTAssertFalse(UpdateStatusPresentation.needsAttention(ready))
    }

    func testAccessibilityLabelDescribesUpdateAvailabilityWithoutImplyingImmediateInstall() {
        XCTAssertEqual(
            UpdateStatusPresentation.accessibilityLabel(for: ready(targetVersion: "0.2.0")),
            String(
                format: String(localized: "update.titlebar.a11y"),
                "0.2.0"
            )
        )
    }

    private func ready(
        currentVersion: String = "0.1.0",
        targetVersion: String = "0.2.0",
        notes: String? = nil,
        mandatory: Bool = false,
        minSupportedVersion: String? = nil
    ) -> UpdateReady {
        UpdateReady(
            currentVersion: currentVersion,
            targetVersion: targetVersion,
            notes: notes,
            mandatory: mandatory,
            minSupportedVersion: minSupportedVersion,
            stagedAppURL: URL(fileURLWithPath: "/tmp/Nusto.app"),
            publishedAt: nil
        )
    }
}
