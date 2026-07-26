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

    func testDetailedPrimaryItemsFitAtMinimumSidebarWidth() {
        let itemWidth = SidebarStatusDockLayout.primaryItemWidth(
            sidebarWidth: SidebarController.minDetailedWidth,
            isCompact: false,
            itemCount: 2
        )

        XCTAssertEqual(itemWidth, 87.5)
        XCTAssertGreaterThanOrEqual(
            RemoteStatusButtonLayout.availableDetailedTextWidth(
                cardWidth: itemWidth
            ),
            50
        )
    }

    func testPopoverWidthAndAlignmentLeaveStableSidebarGap() {
        XCTAssertEqual(SidebarStatusDockLayout.quotaPopoverWidth, 360)
        XCTAssertEqual(SidebarStatusDockLayout.remotePopoverWidth, 320)
        XCTAssertEqual(SidebarStatusDockLayout.popoverGap, 8)
    }

    func testClickAwayKeepsDockAndPopoverClicksOpen() {
        let dock = CGRect(x: 0, y: 0, width: 76, height: 52)
        let popover = CGRect(x: 84, y: 0, width: 360, height: 160)

        XCTAssertFalse(
            SidebarStatusDockLayout.shouldDismissPopover(
                clickPoint: CGPoint(x: 38, y: 20),
                dockFrame: dock,
                popoverFrame: popover
            )
        )
        XCTAssertFalse(
            SidebarStatusDockLayout.shouldDismissPopover(
                clickPoint: CGPoint(x: 200, y: 80),
                dockFrame: dock,
                popoverFrame: popover
            )
        )
    }

    func testClickAwayDismissesOutsideBothRegions() {
        XCTAssertTrue(
            SidebarStatusDockLayout.shouldDismissPopover(
                clickPoint: CGPoint(x: 600, y: 300),
                dockFrame: CGRect(x: 0, y: 0, width: 76, height: 52),
                popoverFrame: CGRect(x: 84, y: 0, width: 360, height: 160)
            )
        )
        XCTAssertFalse(
            SidebarStatusDockLayout.shouldDismissPopover(
                clickPoint: CGPoint(x: 600, y: 300),
                dockFrame: .null,
                popoverFrame: .null
            )
        )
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
