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
        let view = GhosttyTerminalView()
        view.start(
            executable: process.executable,
            args: process.args,
            cwd: process.cwd,
            env: process.env
        )
        view.onMouseDown = { onClick() }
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
    }

    static func dismantleNSView(_ nsView: GhosttyTerminalView, coordinator: Coordinator) {
        coordinator.onTerminalRemoved(coordinator.paneId)
    }
}
