// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

final class PerformanceSignpostsTests: XCTestCase {
    func testAcceptedInputMustMatchTargetPaneAndGeneration() {
        let targetPane = UUID()
        var tracker = PerformanceSwitchGenerationTracker()
        let first = tracker.begin(targetPaneId: targetPane)
        let second = tracker.begin(targetPaneId: targetPane)

        XCTAssertFalse(tracker.acceptedInput(paneId: UUID(), generation: second))
        XCTAssertFalse(tracker.acceptedInput(paneId: targetPane, generation: first))
        XCTAssertTrue(tracker.acceptedInput(paneId: targetPane, generation: second))
        XCTAssertFalse(tracker.acceptedInput(paneId: targetPane, generation: second))
    }

    func testGenerationIsCapturedOnlyForTheCurrentTargetPane() {
        let targetPane = UUID()
        var tracker = PerformanceSwitchGenerationTracker()
        let generation = tracker.begin(targetPaneId: targetPane)

        XCTAssertEqual(tracker.pendingGeneration(for: targetPane), generation)
        XCTAssertNil(tracker.pendingGeneration(for: UUID()))
    }

    @MainActor
    func testWorkspaceActivateBeginsGenerationForDestinationFocusedPane() {
        let fixture = PerformanceFixture.make(root: URL(fileURLWithPath: "/tmp"))
        var observedPaneId: UUID?
        let controller = WorkspaceController(
            initial: fixture.workspaces,
            beginWorkspaceSwitch: { observedPaneId = $0 }
        )
        let destination = fixture.workspaces[1]

        controller.activate(id: destination.id)

        XCTAssertEqual(observedPaneId, destination.activeTab?.paneTree.focusedPaneId)
    }

    @MainActor
    func testWorkspaceActivateDoesNotBeginForUnknownOrAlreadyActiveWorkspace() {
        let fixture = PerformanceFixture.make(root: URL(fileURLWithPath: "/tmp"))
        var beginCount = 0
        let controller = WorkspaceController(
            initial: fixture.workspaces,
            beginWorkspaceSwitch: { _ in beginCount += 1 }
        )

        controller.activate(id: fixture.workspaces[0].id)
        controller.activate(id: UUID())

        XCTAssertEqual(beginCount, 0)
    }

    @MainActor
    func testRemoteHarnessBuildsFiveLiveScreenReplaceSessions() {
        let registry = PerformanceRemoteHarness.makeSessionRegistry()

        XCTAssertEqual(registry.currentSessions().count, 5)
        for session in registry.currentSessions() {
            let handle = registry.handle(forSessionId: session.sessionId)
            XCTAssertFalse(handle?.screenText(500).isEmpty ?? true)
        }
    }
}
