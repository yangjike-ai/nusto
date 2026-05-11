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

    /// Snapshot of `controller.pinnedWidth` taken at drag start so the
    /// gesture's cumulative `translation.width` can be added back to it
    /// on every frame. Nil when no drag is in flight.
    @State private var dragStartWidth: CGFloat?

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

    /// In pinned mode the sidebar is user-resizable via the trailing edge
    /// handle; in floating mode it stays at the canonical expanded width
    /// so the overlay doesn't visually shrink with the inline preference.
    private var shellWidth: CGFloat {
        controller.isPinned ? controller.pinnedWidth : SidebarController.expandedWidth
    }

    var body: some View {
        ZStack(alignment: .leading) {
            visualLayer
                .padding(.vertical, verticalInset)
        }
        .frame(width: shellWidth)
        .frame(maxHeight: .infinity, alignment: .leading)
        .overlay(alignment: .trailing) {
            if controller.isPinned {
                resizeHandle
            }
        }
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
            SidebarSection(String(localized: "sidebar.section.spaces")) {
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
                        onClose: { appModel.requestCloseWorkspace(id: ws.id) },
                        onNewBrowserPane: {
                            guard let focused = ws.paneTree.focusedPaneId else { return }
                            workspaces.spawnBrowserPane(near: focused)
                        },
                        onFocusPane: { paneId in
                            // Switch to the owning workspace if needed,
                            // then focus the specific pane.
                            if workspaces.activeId != ws.id {
                                workspaces.activate(id: ws.id)
                            }
                            workspaces.focusPane(paneId, in: ws.id)
                        },
                        isCollapsed: controller.isCollapsed(ws.id),
                        onToggleCollapse: { controller.toggleCollapsed(ws.id) }
                    )
                }
                NewSpaceButton {
                    workspaces.create(name: String(
                        format: String(localized: "sidebar.newSpace.namePrefix"),
                        workspaces.workspaces.count + 1
                    ))
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 14)

            Spacer()

            SidebarSection(String(localized: "sidebar.section.quick"))
            quickActionsRow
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

    /// Trailing-edge drag handle. ~6pt wide, transparent — looks invisible
    /// but the cursor flips to a horizontal-resize indicator on hover, so
    /// the user can grab the centerline and drag like in Zen Browser /
    /// macOS Sidebar splitters. Drag updates `controller.pinnedWidth`
    /// continuously; the new width is persisted on `.onEnded`.
    private var resizeHandle: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 6)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering {
                    NSCursor.resizeLeftRight.push()
                } else {
                    NSCursor.pop()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let start = dragStartWidth ?? controller.pinnedWidth
                        if dragStartWidth == nil { dragStartWidth = start }
                        controller.setPinnedWidth(start + gesture.translation.width)
                    }
                    .onEnded { _ in
                        dragStartWidth = nil
                        controller.persistPinnedWidth()
                    }
            )
            // Sit on the very edge so the visible 6pt strip overlaps both
            // the inside of the sidebar and the gutter — easier to grab.
            .offset(x: 3)
    }

    @ViewBuilder
    private var sidebarBackground: some View {
        // Pinned: shares the window's transparent backdrop directly — the
        // window-level CGS blur already gives the user a frosted-glass
        // backdrop visible through the sidebar.
        //
        // Floating: there's opaque workspace content directly beneath, so
        // we blur it within the window — the terminal stays as the visual
        // base, just softened. .hudWindow material matches the popover
        // surface (FrostedPopover, ContextPopoverContent), so all floating
        // chrome in the app reads as the same frosted-glass family.
        if isOverlay {
            VisualEffect(material: .hudWindow, blending: .withinWindow)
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

    private var quickActionsRow: some View {
        HStack(spacing: 8) {
            quickButton(tint: Palette.cyan,
                        tooltip: String(localized: "sidebar.quick.settings"),
                        action: openSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 18, weight: .regular))
            }
            quickButton(tint: Palette.purpleClaude,
                        tooltip: String(localized: "sidebar.quick.memoryAtlas"),
                        action: openAtlas) {
                MemoryAtlasGlyph()
                    .frame(width: 22, height: 22)
            }
        }
    }

    private func openSettings() {
        NSApp.activate(ignoringOtherApps: true)

        // The reliable path: walk the auto-generated main menu, find the
        // Settings item by its Cmd+, key equivalent, and trigger it via
        // performActionForItem — that simulates a real click on the menu
        // item, including running the SwiftUI binding that creates the
        // Settings window. Direct `sendAction` is fragile from inside a
        // SwiftUI Button (responder chain may not reach the SwiftUI
        // Settings handler), but the menu-item path is rock-solid because
        // it goes through the same code path the Cmd+, accelerator uses.
        if let mainMenu = NSApp.mainMenu {
            for top in mainMenu.items {
                guard let sub = top.submenu else { continue }
                for (idx, item) in sub.items.enumerated() {
                    if item.keyEquivalent == "," && item.keyEquivalentModifierMask == .command {
                        sub.performActionForItem(at: idx)
                        return
                    }
                }
            }
        }

        // Last-resort fallback: direct selector send. Mirrors the pattern
        // used by QuotaBarView, RemoteStatusButton, and ShortcutHandler.
        NSApp.sendAction(NSSelectorFromString("showSettingsWindow:"), to: nil, from: nil)
    }

    private func openAtlas() {
        NotificationCenter.default.post(name: .nustoOpenAtlasFullMode, object: nil)
    }

    private func quickButton<Content: View>(
        tint: Color,
        tooltip: String,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        Button(action: action) {
            content()
                .foregroundColor(tint)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .contentShape(Rectangle())
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tint.opacity(0.06))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(tint.opacity(0.22), lineWidth: 1)
                        )
                )
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }
}

/// 5-node force-directed graph glyph, hand-drawn to mirror the look of the
/// Memory Atlas overlay itself. Coordinates are sized in a 24×24 design
/// space and scaled to the rendered frame.
private struct MemoryAtlasGlyph: View {
    var body: some View {
        ZStack {
            MemoryAtlasEdges()
                .stroke(style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            MemoryAtlasNodes()
                .fill()
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

private struct MemoryAtlasEdges: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24.0
        var path = Path()
        let curves: [(start: CGPoint, control: CGPoint, end: CGPoint)] = [
            (CGPoint(x: 6, y: 7),  CGPoint(x: 11, y: 5),  CGPoint(x: 17, y: 5)),
            (CGPoint(x: 6, y: 7),  CGPoint(x: 9,  y: 10), CGPoint(x: 12, y: 13)),
            (CGPoint(x: 17, y: 5), CGPoint(x: 16, y: 9),  CGPoint(x: 12, y: 13)),
            (CGPoint(x: 12, y: 13), CGPoint(x: 16, y: 16), CGPoint(x: 19, y: 17)),
            (CGPoint(x: 5, y: 18), CGPoint(x: 9,  y: 16), CGPoint(x: 12, y: 13)),
            (CGPoint(x: 5, y: 18), CGPoint(x: 13, y: 19), CGPoint(x: 19, y: 17)),
        ]
        for c in curves {
            path.move(to: CGPoint(x: c.start.x * s, y: c.start.y * s))
            path.addQuadCurve(
                to: CGPoint(x: c.end.x * s, y: c.end.y * s),
                control: CGPoint(x: c.control.x * s, y: c.control.y * s)
            )
        }
        return path
    }
}

private struct MemoryAtlasNodes: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24.0
        var path = Path()
        let nodes: [(center: CGPoint, radius: CGFloat)] = [
            (CGPoint(x: 6, y: 7),   1.8),
            (CGPoint(x: 17, y: 5),  2.4),
            (CGPoint(x: 12, y: 13), 1.6),
            (CGPoint(x: 19, y: 17), 1.4),
            (CGPoint(x: 5, y: 18),  1.8),
        ]
        for n in nodes {
            let r = n.radius * s
            path.addEllipse(in: CGRect(
                x: n.center.x * s - r,
                y: n.center.y * s - r,
                width: 2 * r,
                height: 2 * r
            ))
        }
        return path
    }
}
