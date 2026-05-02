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

struct ContentView: View {
    @EnvironmentObject var appModel: AppModel

    var body: some View {
        if let workspace = appModel.workspaces.workspaces.first {
            paneTreeView(for: workspace.paneTree.root)
                .frame(minWidth: 800, minHeight: 500)
        }
    }

    @ViewBuilder
    private func paneTreeView(for node: PaneNode) -> some View {
        switch node {
        case .leaf(let pane):
            TerminalPane(pane: pane, process: .defaultShell)
        case .split:
            // Plan 1 doesn't render splits visually yet; only single panes.
            Color.black
        }
    }
}
