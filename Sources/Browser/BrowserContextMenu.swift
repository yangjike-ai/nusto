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

/// Right-click menu for a browser pane's owner swatch slot. For free
/// browsers it lists every active AI session ("Hand to claude (T1)");
/// for agent-owned browsers it offers "Release". Selecting an item
/// mutates the pane's owner via the workspace controller.
struct OwnerContextMenu: View {
    let pane: Pane
    let availableAgents: [AvailableAgent]
    let onHand: (UUID) -> Void
    let onRelease: () -> Void

    struct AvailableAgent: Identifiable {
        let sessionId: UUID
        let label: String
        var id: UUID { sessionId }
    }

    var body: some View {
        Group {
            switch pane.browser?.owner ?? .free {
            case .free:
                if availableAgents.isEmpty {
                    Text(String(localized: "browser.owner.noAgents")).foregroundStyle(.secondary)
                } else {
                    ForEach(availableAgents) { agent in
                        Button(String(format: String(localized: "browser.owner.handTo"),
                                      agent.label)) { onHand(agent.sessionId) }
                    }
                }
            case .agent:
                Button(String(localized: "browser.owner.release")) { onRelease() }
            }
        }
    }
}
