import XCTest
@testable import nusto

final class RemoteStatusPresentationTests: XCTestCase {
    func testTitlesDescribeConnectionStates() {
        XCTAssertEqual(RemoteStatusPresentation.title(for: .unregistered), "Remote not registered")
        XCTAssertEqual(RemoteStatusPresentation.title(for: .disabled), "Remote disabled")
        XCTAssertEqual(RemoteStatusPresentation.title(for: .connecting), "Remote connecting")
        XCTAssertEqual(RemoteStatusPresentation.title(for: .connected), "Remote connected")
        XCTAssertEqual(RemoteStatusPresentation.title(for: .disconnecting), "Remote disconnecting")
        XCTAssertEqual(RemoteStatusPresentation.title(for: .error("Socket closed")), "Socket closed")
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
            ]
        )

        XCTAssertEqual(RemoteStatusPresentation.subtitle(for: snapshot), "2 AI sessions, 1 pending approval")
        XCTAssertTrue(RemoteStatusPresentation.needsAttention(snapshot))
    }
}
