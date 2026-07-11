// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
// GNU Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import XCTest
@testable import Nusto

@MainActor
final class SurfaceVisibilityCoordinatorTests: XCTestCase {
    func testOnlyActiveWorkspaceActiveTabIsUnoccluded() {
        let state = PerformanceFixture.make(root: URL(fileURLWithPath: "/tmp"))

        let intents = SurfaceVisibilityPlanning.intents(
            workspaces: state.workspaces,
            activeWorkspaceId: state.activeId
        )

        let visible = intents.filter { !$0.value }.map(\.key)
        XCTAssertEqual(
            Set(visible),
            Set(state.workspaces.first?.activeTab?.paneTree.allPaneIds ?? [])
        )
        XCTAssertEqual(intents.count, 10)
    }

    func testReconcileBeforeRegisterAppliesRetainedIntentWhenRegistered() {
        let state = PerformanceFixture.make(root: URL(fileURLWithPath: "/tmp"))
        let paneId = state.workspaces[0].tabs[0].paneTree.allPaneIds[0]
        var terminals: [UUID: FakeTerminal] = [:]
        let coordinator = SurfaceVisibilityCoordinator { terminals[$0] }

        coordinator.reconcile(
            workspaces: state.workspaces,
            activeWorkspaceId: state.activeId
        )
        let terminal = FakeTerminal()
        terminals[paneId] = terminal
        coordinator.registered(paneId: paneId)

        XCTAssertEqual(terminal.occlusionRequests, [false])
        XCTAssertEqual(terminal.refreshRequestCount, 0)
    }

    func testRegisterBeforeReconcileAppliesIntentDuringReconcile() {
        let state = PerformanceFixture.make(root: URL(fileURLWithPath: "/tmp"))
        let paneId = state.workspaces[0].tabs[0].paneTree.allPaneIds[0]
        let terminal = FakeTerminal()
        let coordinator = SurfaceVisibilityCoordinator { id in
            id == paneId ? terminal : nil
        }

        coordinator.registered(paneId: paneId)
        XCTAssertEqual(terminal.occlusionRequests, [])

        coordinator.reconcile(
            workspaces: state.workspaces,
            activeWorkspaceId: state.activeId
        )

        XCTAssertEqual(terminal.occlusionRequests, [false])
    }

    func testFirstVisitToPreviouslyHiddenTabUnoccludesAndRefreshesIt() {
        let state = PerformanceFixture.make(root: URL(fileURLWithPath: "/tmp"))
        var workspace = state.workspaces[0]
        let firstPaneId = workspace.tabs[0].paneTree.allPaneIds[0]
        let secondPaneId = workspace.tabs[1].paneTree.allPaneIds[0]
        let first = FakeTerminal()
        let second = FakeTerminal()
        let terminals = [firstPaneId: first, secondPaneId: second]
        let coordinator = SurfaceVisibilityCoordinator { terminals[$0] }

        coordinator.reconcile(
            workspaces: [workspace],
            activeWorkspaceId: workspace.id
        )
        workspace.activeTabId = workspace.tabs[1].id
        coordinator.reconcile(
            workspaces: [workspace],
            activeWorkspaceId: workspace.id
        )

        XCTAssertEqual(first.occlusionRequests, [false, true])
        XCTAssertEqual(first.refreshRequestCount, 0)
        XCTAssertEqual(second.occlusionRequests, [true, false])
        XCTAssertEqual(second.refreshRequestCount, 1)
    }

    func testRepeatedIntentIsNoOp() {
        let paneId = UUID()
        let workspace = makeWorkspace(paneId: paneId)
        let terminal = FakeTerminal()
        let coordinator = SurfaceVisibilityCoordinator { id in
            id == paneId ? terminal : nil
        }

        coordinator.reconcile(
            workspaces: [workspace],
            activeWorkspaceId: workspace.id
        )
        coordinator.reconcile(
            workspaces: [workspace],
            activeWorkspaceId: workspace.id
        )

        XCTAssertEqual(terminal.occlusionRequests, [false])
        XCTAssertEqual(terminal.refreshRequestCount, 0)
    }

    func testClosedPaneIntentAndLastAppliedStateAreRemoved() {
        let paneId = UUID()
        let workspace = makeWorkspace(paneId: paneId)
        let terminal = FakeTerminal()
        let coordinator = SurfaceVisibilityCoordinator { id in
            id == paneId ? terminal : nil
        }

        coordinator.reconcile(
            workspaces: [workspace],
            activeWorkspaceId: workspace.id
        )
        coordinator.reconcile(workspaces: [], activeWorkspaceId: nil)
        coordinator.registered(paneId: paneId)
        XCTAssertEqual(terminal.occlusionRequests, [false])

        coordinator.reconcile(
            workspaces: [workspace],
            activeWorkspaceId: workspace.id
        )

        XCTAssertEqual(terminal.occlusionRequests, [false, false])
    }

    func testFailedOcclusionReportsRecoveryAndRetainsIntentForRetry() {
        let paneId = UUID()
        let workspace = makeWorkspace(paneId: paneId)
        let terminal = FakeTerminal()
        terminal.occlusionResult = .unavailable
        var recoveryFailures: [UUID] = []
        let coordinator = SurfaceVisibilityCoordinator(
            resolve: { id in id == paneId ? terminal : nil },
            onRecoveryFailure: { recoveryFailures.append($0) }
        )

        coordinator.reconcile(
            workspaces: [workspace],
            activeWorkspaceId: workspace.id
        )
        terminal.occlusionResult = .accepted
        coordinator.registered(paneId: paneId)

        XCTAssertEqual(terminal.occlusionRequests, [false, false])
        XCTAssertEqual(recoveryFailures, [paneId])
    }

    func testRefreshFailureOnlyReportsRecoveryAndKeepsTerminalRegistered() {
        let paneId = UUID()
        let workspace = makeWorkspace(paneId: paneId)
        let terminal = FakeTerminal()
        terminal.refreshResult = .failed(message: "refresh rejected")
        let terminals = [paneId: terminal]
        var recoveryFailures: [UUID] = []
        let coordinator = SurfaceVisibilityCoordinator(
            resolve: { terminals[$0] },
            onRecoveryFailure: { recoveryFailures.append($0) }
        )

        coordinator.reconcile(workspaces: [workspace], activeWorkspaceId: nil)
        coordinator.reconcile(
            workspaces: [workspace],
            activeWorkspaceId: workspace.id
        )

        XCTAssertEqual(terminal.occlusionRequests, [true, false])
        XCTAssertEqual(terminal.refreshRequestCount, 1)
        XCTAssertEqual(recoveryFailures, [paneId])
        XCTAssertTrue(terminals[paneId] === terminal)
    }

    func testReconcileDoesNotDisposeOrUnregisterTerminalView() {
        let paneId = UUID()
        let workspace = makeWorkspace(paneId: paneId)
        let view = GhosttyTerminalView()
        PaneTerminalRegistry.shared.register(view, for: paneId)
        defer { PaneTerminalRegistry.shared.dispose(paneId: paneId) }
        let paneIdsBefore = Set(PaneTerminalRegistry.shared.paneIds)
        let coordinator = SurfaceVisibilityCoordinator()

        coordinator.reconcile(
            workspaces: [workspace],
            activeWorkspaceId: workspace.id
        )

        XCTAssertEqual(Set(PaneTerminalRegistry.shared.paneIds), paneIdsBefore)
        XCTAssertTrue(PaneTerminalRegistry.shared.view(for: paneId) === view)
    }

    func testTerminalViewWithoutSurfaceReportsOcclusionUnavailable() {
        let view = GhosttyTerminalView()

        XCTAssertEqual(view.setOccluded(true), .unavailable)
    }

    private func makeWorkspace(paneId: UUID) -> Workspace {
        var workspace = Workspace(name: "Visibility", cwd: nil)
        let tab = WorkspaceTab(
            name: "main",
            paneTree: PaneTree(.leaf(Pane(id: paneId, kind: .terminal)))
        )
        workspace.tabs = [tab]
        workspace.activeTabId = tab.id
        return workspace
    }
}

@MainActor
private final class FakeTerminal: TerminalVisibilityControlling {
    var occlusionResult: TerminalVisibilityResult = .accepted
    var refreshResult: TerminalVisibilityResult = .accepted
    private(set) var occlusionRequests: [Bool] = []
    private(set) var refreshRequestCount = 0

    func setOccluded(_ occluded: Bool) -> TerminalVisibilityResult {
        occlusionRequests.append(occluded)
        return occlusionResult
    }

    func refreshAfterBecomingVisible() -> TerminalVisibilityResult {
        refreshRequestCount += 1
        return refreshResult
    }
}
