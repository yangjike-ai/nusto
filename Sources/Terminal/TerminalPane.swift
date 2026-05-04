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
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
// Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import SwiftUI
import AppKit

struct TerminalPane: NSViewRepresentable {
    let pane: Pane
    let process: TerminalProcess
    /// Called when the user clicks inside this terminal so the parent
    /// can sync `focusedPaneId` with the actual keyboard responder.
    /// Without it, clicking a different pane forwards keys to that
    /// ghostty surface but the focus dim stays on the previously
    /// focused pane.
    var onClick: () -> Void = {}
    var onTerminalReady: (UUID, GhosttyTerminalView) -> Void = { _, _ in }
    var onTerminalRemoved: (UUID) -> Void = { _ in }

    final class Coordinator {
        var paneId: UUID
        var onTerminalRemoved: (UUID) -> Void

        init(paneId: UUID, onTerminalRemoved: @escaping (UUID) -> Void) {
            self.paneId = paneId
            self.onTerminalRemoved = onTerminalRemoved
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(paneId: pane.id, onTerminalRemoved: onTerminalRemoved)
    }

    func makeNSView(context: Context) -> GhosttyTerminalView {
        // Re-mount path: tree restructures (split, close-sibling, workspace
        // switch) all tear down and recreate this NSViewRepresentable.
        // Returning the cached view keeps the PTY alive across those.
        if let existing = PaneTerminalRegistry.shared.view(for: pane.id) {
            existing.onMouseDown = { onClick() }
            existing.refreshLayoutAfterRemount()
            onTerminalReady(pane.id, existing)
            return existing
        }
        let view = GhosttyTerminalView()
        view.start(
            executable: process.executable,
            args: process.args,
            cwd: process.cwd,
            env: process.env
        )
        view.onMouseDown = { onClick() }
        PaneTerminalRegistry.shared.register(view, for: pane.id)
        onTerminalReady(pane.id, view)
        return view
    }

    func updateNSView(_ nsView: GhosttyTerminalView, context: Context) {
        // Re-bind the closure each render so the up-to-date capture
        // (with the latest pane id) is used.
        nsView.onMouseDown = { onClick() }
        context.coordinator.paneId = pane.id
        context.coordinator.onTerminalRemoved = onTerminalRemoved
        onTerminalReady(pane.id, nsView)
        nsView.refreshLayoutAfterRemount()
    }

    static func dismantleNSView(_ nsView: GhosttyTerminalView, coordinator: Coordinator) {
        coordinator.onTerminalRemoved(coordinator.paneId)
    }

    static func dismantleNSView(_ nsView: GhosttyTerminalView, coordinator: ()) {
        // No-op on purpose. SwiftUI calls this on every tree restructure,
        // even when the user just split / closed a sibling — disposing
        // here would kill the PTY of whatever's running in this pane.
        // The registry holds a strong reference; explicit dispose happens
        // via WorkspaceController when the pane is actually closed.
    }
}
