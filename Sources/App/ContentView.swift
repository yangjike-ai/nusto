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

    /// Width of the invisible left strip that opens the sidebar on hover when unpinned.
    private static let edgeTriggerWidth: CGFloat = 6
    /// Inset around the main content card.
    private static let contentInset = EdgeInsets(top: 6, leading: 8, bottom: 10, trailing: 10)
    /// Corner radius of the main content surface.
    private static let surfaceCorner: CGFloat = 12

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
        HStack(spacing: 0) {
            if sidebar.isPinned {
                SidebarShell(controller: sidebar, workspaces: appModel.workspaces)
            }
            workspaceArea
        }
        .overlay(alignment: .leading) { sidebarOverlayLayer }
        .frame(minWidth: 800, minHeight: 500)
        .onChange(of: focusedAIKind) { kind in drawerVisibility.update(focusedKind: kind) }
    }

    /// The PaneTreeView + drawer column. Wrapped in a rounded surface so it
    /// reads as a content card rather than a flush rectangle.
    private var workspaceArea: some View {
        VStack(spacing: 8) {
            if let workspace = appModel.workspaces.workspaces.first(where: { $0.id == appModel.workspaces.activeId }) {
                PaneTreeView(
                    root: workspace.paneTree.root,
                    focusedPaneId: workspace.paneTree.focusedPaneId,
                    reduceMotion: appModel.settings.appearance.reduceMotion,
                    onPaneFocus: { _ in }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.background)
                .clipShape(RoundedRectangle(cornerRadius: Self.surfaceCorner, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Self.surfaceCorner, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.05), lineWidth: 1)
                )
            }
            if let pid = focusedPaneId {
                BottomDrawerShell(
                    visibility: drawerVisibility,
                    store: appModel.contextStore(for: pid),
                    sourceLabel: focusedSourceLabel,
                    reduceMotion: appModel.settings.appearance.reduceMotion
                )
                .clipShape(RoundedRectangle(cornerRadius: Self.surfaceCorner, style: .continuous))
            }
        }
        .padding(Self.contentInset)
    }

    /// Floating sidebar layer for the unpinned state. Three layers stacked
    /// (back to front): edge hover strip → stable overlay hit area → sliding
    /// sidebar visual. Splitting the *hit area* from the *visual* is what
    /// stops the cursor from "falling off" mid slide-in.
    @ViewBuilder
    private var sidebarOverlayLayer: some View {
        if !sidebar.isPinned {
            ZStack(alignment: .leading) {
                // 1. Edge trigger — always on; opens the sidebar on first hover.
                Color.clear
                    .frame(width: Self.edgeTriggerWidth)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        guard hovering, !sidebar.isOverlayVisible else { return }
                        sidebar.hoverEntered()
                    }

                // 2. Stable hit area — appears with the sidebar but does NOT
                //    participate in the move transition, so the hovered region
                //    doesn't change shape while the visual slides in. Includes
                //    the 8 px vertical-padding gap around the visual sidebar.
                if sidebar.isOverlayVisible {
                    Color.clear
                        .frame(width: SidebarController.expandedWidth)
                        .contentShape(Rectangle())
                        .onHover { hovering in
                            if hovering { sidebar.hoverEntered() }
                            else { sidebar.hoverExited() }
                        }
                        .transition(.identity)
                }

                // 3. Sidebar visual — this is the only layer that animates.
                if sidebar.isOverlayVisible {
                    SidebarShell(controller: sidebar, workspaces: appModel.workspaces, isOverlay: true)
                        .padding(.vertical, 8)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
            .frame(maxHeight: .infinity, alignment: .leading)
            .animation(.spring(response: 0.32, dampingFraction: 0.85), value: sidebar.isOverlayVisible)
        }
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
