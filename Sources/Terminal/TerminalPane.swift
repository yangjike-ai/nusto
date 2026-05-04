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

    func makeNSView(context: Context) -> GhosttyTerminalView {
        let view = GhosttyTerminalView()
        view.start(
            executable: process.executable,
            args: process.args,
            cwd: process.cwd,
            env: process.env
        )
        view.onMouseDown = { onClick() }
        // Register so PaneAIPoller can ask "what's running in this pane".
        // Unregister fires from dismantleNSView when the pane is closed
        // (workspace switch keeps the view alive — see ContentView ZStack).
        PaneTerminalRegistry.shared.register(view, for: pane.id)
        return view
    }

    func updateNSView(_ nsView: GhosttyTerminalView, context: Context) {
        // Re-bind the closure each render so the up-to-date capture
        // (with the latest pane id) is used.
        nsView.onMouseDown = { onClick() }
    }

    static func dismantleNSView(_ nsView: GhosttyTerminalView, coordinator: ()) {
        // The view's pane id isn't stored on the NSView, so iterate the
        // registry to find the matching entry. Cheap (≤ 20 panes typical).
        for paneId in PaneTerminalRegistry.shared.paneIds {
            if PaneTerminalRegistry.shared.view(for: paneId) === nsView {
                PaneTerminalRegistry.shared.unregister(paneId)
                return
            }
        }
    }
}
