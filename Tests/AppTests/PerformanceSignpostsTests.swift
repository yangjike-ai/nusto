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
    func testSupersedingUnacceptedSwitchKeepsOnlyOnePendingSignpost() {
        let telemetry = PerformanceSwitchTelemetry()

        for _ in 0..<20 {
            telemetry.begin(targetPaneId: UUID())
            XCTAssertEqual(telemetry.pendingSignpostCountForTesting, 1)
        }
    }

    @MainActor
    func testAcceptedGenerationWritesUsableInputLatencySample() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-performance-latency-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("usable-input-latency.jsonl")
        var timestamps: [UInt64] = [1_000_000, 4_500_000]
        let telemetry = PerformanceSwitchTelemetry(
            latencyLogURL: output,
            nowNanoseconds: { timestamps.removeFirst() }
        )
        let paneId = UUID()
        let generation = telemetry.begin(targetPaneId: paneId)

        telemetry.usableInputAccepted(PerformanceSwitchInputToken(paneId: paneId, generation: generation))

        let line = try XCTUnwrap(String(data: Data(contentsOf: output), encoding: .utf8))
        let sample = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        )
        XCTAssertEqual(sample["generation"] as? UInt64, generation)
        XCTAssertEqual(sample["paneId"] as? String, paneId.uuidString)
        XCTAssertEqual(sample["usableInputLatencyMS"] as? Double, 3.5)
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
    func testMixedWorkspaceThenTabSwitchRetargetsGenerationToLatestTerminalPane() throws {
        let fixture = PerformanceFixture.make(root: URL(fileURLWithPath: "/tmp"))
        var observedPaneIds: [UUID] = []
        let controller = WorkspaceController(
            initial: fixture.workspaces,
            beginWorkspaceSwitch: { observedPaneIds.append($0) }
        )
        let destination = fixture.workspaces[1]
        let destinationTab = try XCTUnwrap(destination.tabs.last)

        controller.activate(id: destination.id)
        controller.activateTab(tabId: destinationTab.id, in: destination.id)
        controller.activateTab(tabId: destinationTab.id, in: destination.id)
        controller.activateTab(tabId: UUID(), in: destination.id)

        XCTAssertEqual(observedPaneIds, [
            try XCTUnwrap(destination.tabs.first?.paneTree.focusedPaneId),
            try XCTUnwrap(destinationTab.paneTree.focusedPaneId)
        ])
    }

    @MainActor
    func testInactiveWorkspaceTabStillActivatesWithoutBeginningGeneration() throws {
        let fixture = PerformanceFixture.make(root: URL(fileURLWithPath: "/tmp"))
        var beginCount = 0
        let controller = WorkspaceController(
            initial: fixture.workspaces,
            beginWorkspaceSwitch: { _ in beginCount += 1 }
        )
        let inactiveWorkspace = fixture.workspaces[1]
        let destinationTab = try XCTUnwrap(inactiveWorkspace.tabs.last)

        controller.activateTab(tabId: destinationTab.id, in: inactiveWorkspace.id)

        XCTAssertEqual(controller.workspaces[1].activeTabId, destinationTab.id)
        XCTAssertEqual(beginCount, 0)
    }

    @MainActor
    func testRemoteHarnessBuildsFiveLiveScreenReplaceSessions() async {
        let registry = PerformanceRemoteHarness.makeSessionRegistry()
        let sessions = await registry.currentSessions()

        XCTAssertEqual(sessions.count, 5)
        for session in sessions {
            let handle = registry.handle(forSessionId: session.sessionId)
            XCTAssertFalse(handle?.screenText(500).isEmpty ?? true)
        }
    }
}
