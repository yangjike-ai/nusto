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

import Foundation

enum SurfaceVisibilityPlanning {
    static func intents(
        workspaces: [Workspace],
        activeWorkspaceId: UUID?
    ) -> [UUID: Bool] {
        var result: [UUID: Bool] = [:]
        for workspace in workspaces {
            for tab in workspace.tabs {
                let isVisible = workspace.id == activeWorkspaceId
                    && tab.id == workspace.activeTabId
                for paneId in tab.paneTree.allPaneIds {
                    result[paneId] = !isVisible
                }
            }
        }
        return result
    }
}

@MainActor
protocol TerminalVisibilityControlling: AnyObject {
    func setOccluded(_ occluded: Bool) -> TerminalVisibilityResult
    func refreshAfterBecomingVisible() -> TerminalVisibilityResult
}

enum TerminalVisibilityResult: Equatable {
    /// The void Ghostty request was submitted; visual success is not proven.
    case accepted
    case unavailable
    case failed(message: String)
}

@MainActor
final class SurfaceVisibilityCoordinator {
    typealias Resolve = @MainActor (UUID) -> (any TerminalVisibilityControlling)?

    private let resolve: Resolve
    private let onRecoveryFailure: @MainActor (UUID) -> Void
    private var desired: [UUID: Bool] = [:]
    private var lastApplied: [UUID: Bool] = [:]

    init(
        resolve: @escaping Resolve,
        onRecoveryFailure: @escaping @MainActor (UUID) -> Void = { _ in }
    ) {
        self.resolve = resolve
        self.onRecoveryFailure = onRecoveryFailure
    }

    convenience init(
        onRecoveryFailure: @escaping @MainActor (UUID) -> Void = { _ in }
    ) {
        self.init(
            resolve: { PaneTerminalRegistry.shared.view(for: $0) },
            onRecoveryFailure: onRecoveryFailure
        )
    }

    func reconcile(workspaces: [Workspace], activeWorkspaceId: UUID?) {
        desired = SurfaceVisibilityPlanning.intents(
            workspaces: workspaces,
            activeWorkspaceId: activeWorkspaceId
        )
        lastApplied = lastApplied.filter { desired[$0.key] != nil }
        for paneId in desired.keys {
            applyCurrentIntent(paneId: paneId)
        }
    }

    func registered(paneId: UUID) {
        applyCurrentIntent(paneId: paneId)
    }

    private func applyCurrentIntent(paneId: UUID) {
        guard let occluded = desired[paneId],
              lastApplied[paneId] != occluded,
              let view = resolve(paneId) else { return }
        let becameVisible = lastApplied[paneId] == true && !occluded
        guard view.setOccluded(occluded) == .accepted else {
            onRecoveryFailure(paneId)
            return
        }
        lastApplied[paneId] = occluded
        if becameVisible,
           view.refreshAfterBecomingVisible() != .accepted {
            onRecoveryFailure(paneId)
        }
    }
}
