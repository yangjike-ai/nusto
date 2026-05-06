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
    @EnvironmentObject var appModel: AppModel

    /// The visual sits inside this much vertical inset when floating.
    private static let overlayVerticalInset: CGFloat = 8
    /// Trailing corner radius for the floating panel.
    private static let overlayCorner: CGFloat = 14
    /// Shadow radius for the floating panel.
    private static let overlayShadowRadius: CGFloat = 22
    /// Shadow opacity for the floating panel.
    private static let overlayShadowOpacity: Double = 0.5

    /// Floating mode is the inverse of pinned. Derived (not a parameter)
    /// so `togglePin()`'s animation drives every dependent property below
    /// from a single observable change.
    private var isOverlay: Bool { !controller.isPinned }

    private var verticalInset: CGFloat { isOverlay ? Self.overlayVerticalInset : 0 }
    private var trailingCornerRadius: CGFloat { isOverlay ? Self.overlayCorner : 0 }
    private var shadowRadius: CGFloat { isOverlay ? Self.overlayShadowRadius : 0 }
    private var shadowOpacity: Double { isOverlay ? Self.overlayShadowOpacity : 0 }

    var body: some View {
        ZStack(alignment: .leading) {
            visualLayer
                .padding(.vertical, verticalInset)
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
                        reduceMotion: appModel.settings.appearance.reduceMotion,
                        onSelect: { workspaces.activate(id: ws.id) },
                        onRename: { newName in
                            try? workspaces.rename(id: ws.id, to: newName)
                        },
                        onInjectDemoAIPanes: {
                            workspaces.injectDemoAIPanes(in: ws.id)
                        },
                        onFocusPane: { paneId in
                            // Switch to the owning workspace if needed,
                            // then focus the specific pane.
                            if workspaces.activeId != ws.id {
                                workspaces.activate(id: ws.id)
                            }
                            workspaces.focusPane(paneId, in: ws.id)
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
            // Vertical accent line on the trailing edge — fades out smoothly
            // as the sidebar transitions from pinned to overlay (no accent
            // when floating, since the rounded corner already separates it).
            Rectangle()
                .fill(LinearGradient(
                    colors: [.clear, Palette.cyan.opacity(0.3), .clear],
                    startPoint: .top, endPoint: .bottom))
                .frame(width: 1)
                .blur(radius: 0.5)
                .opacity(isOverlay ? 0 : 1)
        }
        .clipShape(sidebarShape)
        .shadow(color: .black.opacity(shadowOpacity),
                radius: shadowRadius, x: 4, y: 0)
    }

    @ViewBuilder
    private var sidebarBackground: some View {
        // Pinned: shares the window's transparent backdrop directly — the
        // window-level CGS blur already gives the user a frosted-glass
        // backdrop visible through the sidebar.
        //
        // Floating: there's opaque workspace content directly beneath, so
        // we need our own frosted-glass effect inside the window to keep
        // the visual story consistent with pinned mode. SwiftUI's
        // `.regularMaterial` blurs the views behind it in the same window,
        // and the small black tint on top keeps sidebar text readable.
        if isOverlay {
            Rectangle()
                .fill(.regularMaterial)
                .overlay(Color.black.opacity(0.15))
        } else {
            Color.clear
        }
    }

    /// Single shape with continuous corner radii so the pinned↔floating
    /// transition can interpolate the trailing corner from 0 → 14 instead
    /// of swapping shape types.
    private var sidebarShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: trailingCornerRadius,
            topTrailingRadius: trailingCornerRadius,
            style: .continuous
        )
    }

    private var memoryAtlasRow: some View {
        Button {
            NotificationCenter.default.post(name: .nustoOpenAtlasFullMode, object: nil)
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
