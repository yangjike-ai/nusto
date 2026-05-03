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

    /// `true` → render as a floating panel (rounded trailing corners,
    /// shadow, vertical inset). `false` → flush, no inset (pinned mode).
    var isOverlay: Bool = false

    /// The visual sits inside this much vertical inset when floating.
    private static let overlayVerticalInset: CGFloat = 8
    /// Trailing corner radius for the floating panel.
    private static let overlayCorner: CGFloat = 14

    var body: some View {
        ZStack(alignment: .leading) {
            // Visual layer: background + content. In overlay mode this is
            // inset vertically so the panel reads as floating, but it
            // sits *inside* the same outer frame the hover layer uses —
            // so the cursor leaving the visual into the inset gap does
            // NOT leave the sidebar's hover region.
            visualLayer
                .padding(.vertical, isOverlay ? Self.overlayVerticalInset : 0)
        }
        .frame(width: SidebarController.expandedWidth)
        .frame(maxHeight: .infinity, alignment: .leading)
        // contentShape on the outer frame is what makes the whole 240 × full-
        // height rectangle a single hover region — including the vertical inset
        // gap above and below the visual panel.
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering { controller.hoverEntered() }
            else { controller.hoverExited() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nustoToggleSidebarPin)) { _ in
            controller.togglePin()
        }
    }

    // MARK: - Visual

    private var visualLayer: some View {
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
        .shadow(color: isOverlay ? .black.opacity(0.5) : .clear,
                radius: isOverlay ? 22 : 0, x: 4, y: 0)
    }

    @ViewBuilder
    private var sidebarBackground: some View {
        ZStack {
            // Overlay mode wants near-opaque so the workspace area underneath
            // doesn't bleed through; pinned (inline) mode keeps the original
            // translucent reading per spec.
            Color(red: 8/255, green: 8/255, blue: 12/255)
                .opacity(isOverlay ? 0.96 : (bgController.sidebarOpacity * 0.65))
            if !isOverlay, bgController.sidebarBlur > 0 {
                BackgroundView(opacity: bgController.sidebarOpacity, blurRadius: bgController.sidebarBlur)
            }
        }
    }

    /// Trailing-only rounded corners when floating; flush rectangle when pinned.
    /// Leading edge stays straight against the window edge in overlay mode so
    /// the corners don't read as a chipped/notched left side.
    private var sidebarShape: AnyShape {
        if isOverlay {
            return AnyShape(
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: Self.overlayCorner,
                    topTrailingRadius: Self.overlayCorner,
                    style: .continuous
                )
            )
        } else {
            return AnyShape(Rectangle())
        }
    }

    private var memoryAtlasRow: some View {
        Button {
            NotificationCenter.default.post(name: .nustoToggleAtlasFullMode, object: nil)
        } label: {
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
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Palette.purpleClaude.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Palette.purpleClaude.opacity(0.22), lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
    }
}
