import XCTest
@testable import Nusto

final class UpdateDisplayStateTests: XCTestCase {

    func testNeverChecked_whenIdleAndNoLastCheckedAndNotChecking() {
        let s = UpdateDisplayState.from(
            updateState: .idle,
            isChecking: false,
            lastCheckedAt: nil,
            heartbeatError: nil
        )
        XCTAssertEqual(s, .neverChecked)
    }

    func testChecking_whenIsCheckingTrueAndStateIdle() {
        let s = UpdateDisplayState.from(
            updateState: .idle,
            isChecking: true,
            lastCheckedAt: Date(),
            heartbeatError: nil
        )
        XCTAssertEqual(s, .checking)
    }

    func testUpToDate_whenIdleAndLastCheckedSetAndNotChecking() {
        let date = Date()
        let s = UpdateDisplayState.from(
            updateState: .idle,
            isChecking: false,
            lastCheckedAt: date,
            heartbeatError: nil,
            serverReportedUpdateAvailable: false
        )
        XCTAssertEqual(s, .upToDate)
    }

    func testBlocked_whenServerOfferedUpdateButPipelineStayedIdle() {
        let s = UpdateDisplayState.from(
            updateState: .idle,
            isChecking: false,
            lastCheckedAt: Date(),
            heartbeatError: nil,
            serverReportedUpdateAvailable: true
        )
        XCTAssertEqual(s, .blocked)
    }

    func testLastCheckedAloneDoesNotClaimUpToDate() {
        let s = UpdateDisplayState.from(
            updateState: .idle,
            isChecking: false,
            lastCheckedAt: Date(),
            heartbeatError: nil,
            serverReportedUpdateAvailable: nil
        )
        XCTAssertEqual(s, .neverChecked)
    }

    func testDownloading_winsOverIsChecking() {
        let s = UpdateDisplayState.from(
            updateState: .downloading(version: "1.0.5"),
            isChecking: true,                  // would otherwise be .checking
            lastCheckedAt: Date(),
            heartbeatError: nil
        )
        XCTAssertEqual(s, .downloading(version: "1.0.5"))
    }

    func testVerifying_winsOverIsChecking() {
        let s = UpdateDisplayState.from(
            updateState: .verifying(version: "1.0.5"),
            isChecking: true,
            lastCheckedAt: Date(),
            heartbeatError: nil
        )
        XCTAssertEqual(s, .verifying(version: "1.0.5"))
    }

    func testReadyToInstall_carriesUpdateReady() {
        let ready = UpdateReady(
            currentVersion: "1.0.4",
            targetVersion: "1.0.5",
            notes: "Adds About refactor.",
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: URL(fileURLWithPath: "/tmp/x.app"),
            publishedAt: nil
        )
        let s = UpdateDisplayState.from(
            updateState: .readyToInstall(ready),
            isChecking: false,
            lastCheckedAt: Date(),
            heartbeatError: nil
        )
        XCTAssertEqual(s, .readyToInstall(ready))
    }

    func testInstalling_winsOverIsChecking() {
        let s = UpdateDisplayState.from(
            updateState: .installing(version: "1.0.5"),
            isChecking: true,
            lastCheckedAt: Date(),
            heartbeatError: nil
        )
        XCTAssertEqual(s, .installing(version: "1.0.5"))
    }

    func testFailedFromUpdateState_winsOverHeartbeatError() {
        // Expect the update failure (more specific) to win.
        let s = UpdateDisplayState.from(
            updateState: .failed(.signatureMismatch),
            isChecking: false,
            lastCheckedAt: Date(),
            heartbeatError: "DNS resolution failed"
        )
        XCTAssertEqual(s, .failed(message: UpdateFailure.signatureMismatch.errorDescription ?? ""))
    }

    func testFailedFromHeartbeat_whenStateIsIdle() {
        let s = UpdateDisplayState.from(
            updateState: .idle,
            isChecking: false,
            lastCheckedAt: nil,
            heartbeatError: "Network unreachable"
        )
        XCTAssertEqual(s, .failed(message: "Network unreachable"))
    }

    func testFailedFromHeartbeat_suppressedWhenStateIsActive() {
        // While downloading, a transient heartbeat error must not surface a "failed" display.
        let s = UpdateDisplayState.from(
            updateState: .downloading(version: "1.0.5"),
            isChecking: false,
            lastCheckedAt: Date(),
            heartbeatError: "Transient blip"
        )
        XCTAssertEqual(s, .downloading(version: "1.0.5"))
    }
}
