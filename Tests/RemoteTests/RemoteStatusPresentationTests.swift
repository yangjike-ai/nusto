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
        XCTAssertEqual(RemoteStatusPresentation.title(for: .unregistered), "Not registered")
        XCTAssertEqual(RemoteStatusPresentation.title(for: .disabled), "Off")
        XCTAssertEqual(RemoteStatusPresentation.title(for: .connecting), "Connecting…")
        XCTAssertEqual(RemoteStatusPresentation.title(for: .connected), "Connected")
        XCTAssertEqual(RemoteStatusPresentation.title(for: .disconnecting), "Disconnecting…")
        // .error title no longer carries the message — the message lives on
        // `reason(for:)` so the popover header and body never duplicate.
        XCTAssertEqual(RemoteStatusPresentation.title(for: .error("Socket closed")), "Disconnected")
    }

    func testReasonExposesContextualHelpAndErrorMessages() {
        XCTAssertNil(RemoteStatusPresentation.reason(for: .disabled))
        XCTAssertNil(RemoteStatusPresentation.reason(for: .connected))
        XCTAssertEqual(
            RemoteStatusPresentation.reason(for: .unregistered),
            "Pair this Mac with a phone to use Remote."
        )
        XCTAssertEqual(
            RemoteStatusPresentation.reason(for: .connecting),
            "Establishing handshake with the relay."
        )
        XCTAssertEqual(
            RemoteStatusPresentation.reason(for: .disconnecting),
            "Closing the connection."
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
        XCTAssertEqual(unreg?.label, "Register this Mac")
        XCTAssertEqual(unreg?.kind, .register)

        let err = RemoteStatusPresentation.primaryAction(for: .error("x"))
        XCTAssertEqual(err?.label, "Retry connection")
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

        XCTAssertEqual(RemoteStatusPresentation.subtitle(for: snapshot), "2 AI sessions, 1 pending approval")
        XCTAssertTrue(RemoteStatusPresentation.needsAttention(snapshot))
    }
}
