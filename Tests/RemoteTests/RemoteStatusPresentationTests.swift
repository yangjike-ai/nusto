import AppKit
import XCTest
@testable import Nusto

final class RemoteStatusPresentationTests: XCTestCase {
    func testTitlebarButtonVisibilityFollowsShowFlag() {
        XCTAssertFalse(RemoteStatusPresentation.showsTitlebarButton(remoteShow: false))
        XCTAssertTrue(RemoteStatusPresentation.showsTitlebarButton(remoteShow: true))
    }

    @MainActor
    func testTitlebarTintUsesConnectionState() {
        XCTAssertEqual(RemoteStatusPresentation.titlebarTint(for: .connected), Palette.cyan)
        XCTAssertEqual(RemoteStatusPresentation.titlebarTint(for: .connecting), Palette.warning)
        XCTAssertEqual(RemoteStatusPresentation.titlebarTint(for: .disconnecting), Palette.warning)
        XCTAssertEqual(RemoteStatusPresentation.titlebarTint(for: .error("x")), Palette.alertRed)
        XCTAssertEqual(RemoteStatusPresentation.titlebarTint(for: .disabled), Palette.subtleText)
        XCTAssertEqual(RemoteStatusPresentation.titlebarTint(for: .unregistered), Palette.subtleText)
    }

    func testTitlesDescribeConnectionStates() {
        XCTAssertEqual(
            RemoteStatusPresentation.title(for: .unregistered),
            String(localized: "remote.status.title.unregistered")
        )
        XCTAssertEqual(
            RemoteStatusPresentation.title(for: .disabled),
            String(localized: "remote.status.title.disabled")
        )
        XCTAssertEqual(
            RemoteStatusPresentation.title(for: .connecting),
            String(localized: "remote.status.title.connecting")
        )
        XCTAssertEqual(
            RemoteStatusPresentation.title(for: .connected),
            String(localized: "remote.status.title.connected")
        )
        XCTAssertEqual(
            RemoteStatusPresentation.title(for: .disconnecting),
            String(localized: "remote.status.title.disconnecting")
        )
        // .error title no longer carries the message — the message lives on
        // `reason(for:)` so the popover header and body never duplicate.
        XCTAssertEqual(
            RemoteStatusPresentation.title(for: .error("Socket closed")),
            String(localized: "remote.status.title.disconnected")
        )
    }

    func testReasonExposesContextualHelpAndErrorMessages() {
        XCTAssertNil(RemoteStatusPresentation.reason(for: .disabled))
        XCTAssertNil(RemoteStatusPresentation.reason(for: .connected))
        XCTAssertEqual(
            RemoteStatusPresentation.reason(for: .unregistered),
            String(localized: "remote.status.reason.unregistered")
        )
        XCTAssertEqual(
            RemoteStatusPresentation.reason(for: .connecting),
            String(localized: "remote.status.reason.connecting")
        )
        XCTAssertEqual(
            RemoteStatusPresentation.reason(for: .disconnecting),
            String(localized: "remote.status.reason.disconnecting")
        )
        XCTAssertEqual(
            RemoteStatusPresentation.reason(for: .error("Socket closed")),
            "Socket closed"
        )
    }

    func testPrimaryActionOnlyExistsWhereSomethingIsActionable() {
        XCTAssertNil(RemoteStatusPresentation.primaryAction(for: .disabled))
        XCTAssertNil(RemoteStatusPresentation.primaryAction(for: .connected))
        XCTAssertNil(RemoteStatusPresentation.primaryAction(for: .connecting))
        XCTAssertNil(RemoteStatusPresentation.primaryAction(for: .disconnecting))

        let unreg = RemoteStatusPresentation.primaryAction(for: .unregistered)
        XCTAssertEqual(unreg?.label, String(localized: "remote.action.register"))
        XCTAssertEqual(unreg?.kind, .register)

        let err = RemoteStatusPresentation.primaryAction(for: .error("x"))
        XCTAssertEqual(err?.label, String(localized: "remote.action.retry"))
        XCTAssertEqual(err?.kind, .retry)
    }

    func testSubtitleSummarizesSessionsAndPendingApprovals() {
        let snapshot = RemoteControllerSnapshot(
            connectionState: .connected,
            connectedDeviceNames: ["iPhone"],
            aiSessionCount: 2,
            pairingChallenge: nil,
            pendingPairingRequests: [
                RemotePairingRequest(
                    challengeId: "challenge-1",
                    phoneDeviceId: "phone-1",
                    displayName: "Quying's iPhone",
                    userAgent: "Mobile Safari",
                    requestedAt: Date()
                )
            ],
            keepAlive: true
        )

        let expectedSessions = String(
            format: String(localized: "remote.subtitle.aiSessions"),
            locale: Locale.current,
            2
        )
        let expectedApproval = "1 \(String(localized: "remote.subtitle.pendingApproval"))"
        XCTAssertEqual(
            RemoteStatusPresentation.subtitle(for: snapshot),
            "\(expectedSessions), \(expectedApproval)"
        )
        XCTAssertTrue(RemoteStatusPresentation.needsAttention(snapshot))
    }

    func testDetailedDockFitsRemoteTitleWithoutEllipsis() {
        let cardWidth = SidebarStatusDockLayout.primaryItemWidth(
            sidebarWidth: SidebarController.minDetailedWidth,
            isCompact: false,
            itemCount: 2
        )
        let availableWidth = RemoteStatusButtonLayout.availableDetailedTextWidth(
            cardWidth: cardWidth
        )
        let titleWidth = textWidth(
            "Remote",
            size: RemoteStatusButtonLayout.detailedTitleFontSize,
            weight: .medium
        )
        XCTAssertLessThanOrEqual(titleWidth, availableWidth)
    }

    private func textWidth(
        _ value: String,
        size: CGFloat,
        weight: NSFont.Weight
    ) -> CGFloat {
        ceil((value as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
        ]).width)
    }
}
