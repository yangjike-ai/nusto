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
    @StateObject private var sidebar = SidebarController()
    @EnvironmentObject var bgController: BackgroundController
    @StateObject private var drawerVisibility = DrawerVisibility()
    @State private var focusedAIKind: AICliKind = .none
    @State private var showAtlas = false

    var body: some View {
        ZStack {
            mainContent
            if showAtlas {
                AtlasFullMode(store: appModel.memoryStore, onClose: { showAtlas = false })
                    .transition(.scale(scale: 1.05).combined(with: .opacity))
                    .zIndex(10)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nustoToggleAtlasFullMode)) { _ in
            showAtlas.toggle()
        }
    }

    private var mainContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                SidebarShell(
                    controller: sidebar,
                    workspaces: appModel.workspaces
                )
                if let workspace = appModel.workspaces.workspaces.first(where: { $0.id == appModel.workspaces.activeId }) {
                    PaneTreeView(
                        root: workspace.paneTree.root,
                        focusedPaneId: workspace.paneTree.focusedPaneId,
                        reduceMotion: appModel.settings.appearance.reduceMotion,
                        onPaneFocus: { _ in }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            if let pid = focusedPaneId {
                BottomDrawerShell(
                    visibility: drawerVisibility,
                    store: appModel.contextStore(for: pid),
                    sourceLabel: focusedSourceLabel,
                    reduceMotion: appModel.settings.appearance.reduceMotion
                )
            }
        }
        .frame(minWidth: 800, minHeight: 500)
        .onChange(of: focusedAIKind) { kind in drawerVisibility.update(focusedKind: kind) }
    }

    // PLAN 4 NOTE: focusedAIKind stays .none — no ghostty surface_command_name wiring yet.
    // Drawer will not auto-show in plan-4 build. ⌘⇧C posts the notification but
    // visibility.toggleExpanded() guards on isVisible, so the drawer stays hidden.
    // Ghostty FFI wiring is a follow-up task.

    private var focusedPaneId: UUID? {
        appModel.workspaces.workspaces.first(where: { $0.id == appModel.workspaces.activeId })?.paneTree.focusedPaneId
    }

    private var focusedSourceLabel: String {
        switch focusedAIKind {
        case .claude: return "CLAUDE · main"
        case .codex: return "CODEX · main"
        case .none: return ""
        }
    }
}
