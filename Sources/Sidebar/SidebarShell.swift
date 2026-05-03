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

struct SidebarShell: View {
    @ObservedObject var controller: SidebarController
    @ObservedObject var workspaces: WorkspaceController
    @EnvironmentObject var bgController: BackgroundController

    /// When `true`, sidebar is rendered as a floating panel (rounded corners,
    /// shadow, slight inset). When `false` (pinned), it sits flush against
    /// the window edge.
    var isOverlay: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            SidebarSection("SPACES") {
                PinButton(isPinned: controller.isPinned) {
                    controller.togglePin()
                }
            }

            VStack(spacing: 3) {
                ForEach(workspaces.workspaces) { ws in
                    WorkspaceTabRow(
                        workspace: ws,
                        isActive: ws.id == workspaces.activeId,
                        isIdle: false,
                        hasAlert: false,
                        onSelect: { workspaces.activate(id: ws.id) },
                        onRename: { newName in
                            try? workspaces.rename(id: ws.id, to: newName)
                        }
                    )
                }
                NewSpaceButton {
                    workspaces.create(name: "Workspace \(workspaces.workspaces.count + 1)")
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 14)

            Spacer()

            SidebarSection("QUICK")
            VStack(spacing: 3) {
                memoryAtlasRow
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 14)
        }
        .frame(width: SidebarController.expandedWidth, alignment: .leading)
        .background(sidebarBackground)
        .overlay(alignment: .trailing) {
            if controller.isPinned {
                Rectangle()
                    .fill(LinearGradient(
                        colors: [.clear, Palette.cyan.opacity(0.3), .clear],
                        startPoint: .top, endPoint: .bottom))
                    .frame(width: 1)
                    .blur(radius: 0.5)
            }
        }
        .clipShape(sidebarShape)
        .shadow(color: isOverlay ? .black.opacity(0.45) : .clear,
                radius: isOverlay ? 18 : 0, x: 6, y: 0)
        .onHover { hovering in
            // Hover-true keeps the sidebar anchored open by cancelling any
            // pending collapse the parent's hit area may have scheduled.
            // We deliberately do NOT call hoverExited on hover-false: the
            // cursor moving from the sidebar visual into the surrounding
            // hit-area gap (the 8 px vertical padding) is not a "leave",
            // and the stable hit-area layer in the overlay parent decides
            // when an actual leave happens.
            if hovering { controller.hoverEntered() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nustoToggleSidebarPin)) { _ in
            controller.togglePin()
        }
    }

    @ViewBuilder
    private var sidebarBackground: some View {
        ZStack {
            Color(red: 8/255, green: 8/255, blue: 12/255)
                .opacity(bgController.sidebarOpacity * (isOverlay ? 0.92 : 0.65))
            if bgController.sidebarBlur > 0 {
                BackgroundView(opacity: bgController.sidebarOpacity, blurRadius: bgController.sidebarBlur)
            }
        }
    }

    private var sidebarShape: some Shape {
        RoundedRectangle(
            cornerRadius: isOverlay ? 14 : 0,
            style: .continuous
        )
    }

    private var memoryAtlasRow: some View {
        HStack(spacing: 8) {
            Text("Memory Atlas")
                .font(Typography.tabTitle)
                .foregroundColor(Palette.purpleClaude)
                .tracking(LetterSpacing.body)
            Spacer()
            Text("⌘⇧M")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.white.opacity(0.05))
                )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(minHeight: 34)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Palette.purpleClaude.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Palette.purpleClaude.opacity(0.22), lineWidth: 1)
                )
        )
    }
}
