import XCTest
@testable import Nusto

final class SidebarStatusDockTests: XCTestCase {
    func testModeReflectsCompactFlag() {
        XCTAssertEqual(
            SidebarStatusDock.Mode(isCompact: true),
            .compact
        )
        XCTAssertFalse(
            SidebarStatusDock.Mode(isCompact: true).showsText
        )
        XCTAssertEqual(
            SidebarStatusDock.Mode(isCompact: false),
            .detailed
        )
        XCTAssertTrue(
            SidebarStatusDock.Mode(isCompact: false).showsText
        )
    }

    func testVisibleItemsPreserveStableOrder() {
        XCTAssertEqual(
            SidebarStatusDock.visibleItems(
                showsQuota: true,
                showsRemote: true,
                updateState: .readyToInstall(ready())
            ),
            [.quota, .remote, .update]
        )
    }

    func testVisibleItemsHonorPreferencesAndConditionalUpdate() {
        XCTAssertEqual(
            SidebarStatusDock.visibleItems(
                showsQuota: false,
                showsRemote: true,
                updateState: .idle
            ),
            [.remote]
        )
        XCTAssertEqual(
            SidebarStatusDock.visibleItems(
                showsQuota: false,
                showsRemote: false,
                updateState: .idle
            ),
            []
        )
    }

    func testPrimaryItemsStaySideBySideBelowFullWidthUpdate() {
        let items = SidebarStatusDock.visibleItems(
            showsQuota: true,
            showsRemote: true,
            updateState: .readyToInstall(ready())
        )

        XCTAssertEqual(SidebarStatusDock.primaryItems(in: items), [.quota, .remote])
        XCTAssertTrue(SidebarStatusDock.showsUpdate(in: items))
    }

    private func ready() -> UpdateReady {
        UpdateReady(
            currentVersion: "1.0.0",
            targetVersion: "1.1.0",
            notes: nil,
            mandatory: true,
            minSupportedVersion: "1.0.5",
            stagedAppURL: URL(fileURLWithPath: "/tmp/Nusto.app"),
            publishedAt: nil
        )
    }
}
