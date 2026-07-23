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
    @ObservedObject private var aiRegistry: PaneAIRegistry = .shared

    /// Snapshot of `controller.pinnedWidth` taken at drag start so the
    /// gesture's cumulative `translation.width` can be added back to it
    /// on every frame. Nil when no drag is in flight.
    @State private var dragStartWidth: CGFloat?

    /// Vertical scroll offset of the workspace list, sampled via a
    /// `PreferenceKey` written from a hidden GeometryReader inside the
    /// ScrollView's content. Drives the top-fade overlay so users get a
    /// "content above" cue once the list scrolls down even a few points.
    @State private var workspaceScrollOffset: CGFloat = 0

    /// Total content height of the workspace list. When ≤ visible area,
    /// the bottom-fade overlay stays hidden so a fully visible short list
    /// doesn't get a phantom shadow at its tail.
    @State private var workspaceContentHeight: CGFloat = 0
    @State private var workspaceViewportHeight: CGFloat = 0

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

            workspaceScrollView
                .frame(maxHeight: .infinity)

            // The QUICK section (settings / memory-atlas buttons) is hidden
            // for the current release. The helpers below (quickActionsRow
            // etc.) are intentionally kept so the row can be reinstated by
            // re-adding it here.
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

    /// Scrollable workspace list. Sits below the SPACES section header and
    /// takes up all the remaining vertical space — prevents 10+ workspaces
    /// from pushing the top item out of view (the "fixed VStack" layout we
    /// had before would just overflow the window without scrolling).
    ///
    /// Drag-to-reorder: each row is `.draggable` carrying the workspace
    /// UUID as a String; 6pt "drop gap" zones live between rows + at the
    /// list ends, each rendering a 2pt cyan indicator on hover and
    /// committing through `WorkspaceController.reorder(id:to:)`.
    ///
    /// Top/bottom fades hint that more content exists above/below the
    /// viewport. Hidden when the list fits without scrolling.
    private var workspaceScrollView: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 3) {
                dropGap(insertIndex: 0)
                ForEach(Array(workspaces.workspaces.enumerated()), id: \.element.id) { idx, ws in
                    workspaceRow(ws)
                    dropGap(insertIndex: idx + 1)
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
            // Sample our content height + scroll offset via a hidden
            // GeometryReader; consumed by the fade overlays below.
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .preference(
                            key: WorkspaceScrollOffsetKey.self,
                            value: -proxy.frame(in: .named("nusto.workspaceScroll")).minY
                        )
                        .preference(
                            key: WorkspaceContentHeightKey.self,
                            value: proxy.size.height
                        )
                }
            )
        }
        .coordinateSpace(name: "nusto.workspaceScroll")
        .background(
            // Sample the viewport height (= ScrollView bounds) so the
            // bottom fade only shows when content actually overflows.
            GeometryReader { proxy in
                Color.clear
                    .preference(
                        key: WorkspaceViewportHeightKey.self,
                        value: proxy.size.height
                    )
            }
        )
        .onPreferenceChange(WorkspaceScrollOffsetKey.self) { workspaceScrollOffset = max(0, $0) }
        .onPreferenceChange(WorkspaceContentHeightKey.self) { workspaceContentHeight = $0 }
        .onPreferenceChange(WorkspaceViewportHeightKey.self) { workspaceViewportHeight = $0 }
        .overlay(alignment: .top) {
            // Fades in as the user scrolls past the top edge — 6pt softening
            // window so the first 6pt of scroll smoothly fades the gradient.
            LinearGradient(
                colors: [Color.black.opacity(0.32), .clear],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: 14)
            .allowsHitTesting(false)
            .opacity(min(1, workspaceScrollOffset / 6))
        }
        .overlay(alignment: .bottom) {
            // Bottom fade: only when content overflows AND we haven't
            // already scrolled to the bottom (offset + viewport ≥ content).
            let scrolledToBottom = workspaceScrollOffset + workspaceViewportHeight
                >= workspaceContentHeight - 1
            let overflows = workspaceContentHeight > workspaceViewportHeight + 1
            LinearGradient(
                colors: [.clear, Color.black.opacity(0.32)],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: 14)
            .allowsHitTesting(false)
            .opacity(overflows && !scrolledToBottom ? 1 : 0)
        }
        .animation(
            nustoAnimation(.nustoInline, reduceMotion: appModel.settings.appearance.reduceMotion),
            value: workspaceScrollOffset > 0
        )
    }

    @ViewBuilder
    private func workspaceRow(_ ws: Workspace) -> some View {
        let isSelected = workspaces.activeId == ws.id
        VStack(alignment: .leading, spacing: 0) {
            WorkspaceSectionHeader(
                workspace: ws,
                isCollapsed: controller.isCollapsed(ws.id),
                hasAttention: WorkspaceSectionHeader.showsAttentionBubble(
                    isCollapsed: controller.isCollapsed(ws.id),
                    childAttentionStates: ws.tabs.map { tabHasAttention($0) }
                ),
                isActive: isSelected,
                reduceMotion: appModel.settings.appearance.reduceMotion,
                onToggleCollapse: { controller.toggleCollapsed(ws.id) },
                onRename: { newName in
                    try? workspaces.rename(id: ws.id, to: newName)
                },
                onClose: { appModel.requestCloseWorkspace(id: ws.id) },
                onNewBrowserPane: {
                    guard let focused = ws.activeTab?.paneTree.focusedPaneId else { return }
                    workspaces.spawnBrowserPane(near: focused)
                }
            )
            // Drag the header carrying just the workspace UUID (I4.9 —
            // payload + drop handling unchanged from WorkspaceTabRow).
            // `.draggable` has a built-in minimum distance, so plain taps
            // and right-click (context menu) still work normally.
            .draggable(ws.id.uuidString) {
                WorkspaceDragPreview(name: ws.name)
            }

            if !controller.isCollapsed(ws.id) {
                // Ungrouped tabs first.
                let ungroupedTabs = ws.tabs.filter { $0.groupId == nil }
                ForEach(ungroupedTabs) { tab in
                    renderTab(tab, in: ws, isSelected: isSelected)
                }

                // Then each named group, in declaration order.
                // v2: ws.tabGroups is always empty in v1 — the ForEach
                // renders nothing until the group-create UI is wired up.
                ForEach(ws.tabGroups) { group in
                    let groupTabs = ws.tabs.filter { $0.groupId == group.id }
                    SidebarTabGroupHeader(
                        groupName: group.name,
                        collapsed: group.collapsed,
                        childAttentionStates: groupTabs.map { tabHasAttention($0) },
                        onToggleCollapse: { workspaces.toggleGroupCollapse(groupId: group.id, in: ws.id) }
                    )
                    if !group.collapsed {
                        ForEach(groupTabs) { tab in
                            renderTab(tab, in: ws, isSelected: isSelected)
                        }
                    }
                }
            }
        }
        // Card design (2026-07): every workspace is ONE rounded card. The
        // selected workspace gets a cyan border + faint cyan fill; the rest
        // get a quiet neutral fill, and the inter-card gaps act as the
        // boundaries between workspaces.
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? Palette.cyan.opacity(0.04) : Color.white.opacity(0.02))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isSelected ? Palette.cyan.opacity(0.25) : Color.white.opacity(0.05),
                    lineWidth: 0.5
                )
        )
        .animation(
            nustoAnimation(.nustoInline, reduceMotion: appModel.settings.appearance.reduceMotion),
            value: isSelected
        )
    }

    /// One visual row per tab. Inside the SELECTED workspace, the active
    /// tab renders as the merged `SidebarActiveTabBlock` (title + pane
    /// sub-rows — the only place vendor chips appear); every other tab —
    /// and EVERY tab of a background workspace — renders as a slim,
    /// text-only `SidebarInactiveTabRow`.
    @ViewBuilder
    private func renderTab(_ tab: WorkspaceTab, in ws: Workspace, isSelected: Bool) -> some View {
        // Fall back to tabs.first when activeTabId points at a missing tab
        // (Workspace.activeTab documents this as the caller's recovery).
        let activeTabId = ws.activeTab?.id ?? ws.tabs.first?.id
        if isSelected, tab.id == activeTabId {
            SidebarActiveTabBlock(
                tab: tab,
                paneItems: ws.paneItems(for: tab, using: aiRegistry),
                focusedPaneId: tab.paneTree.focusedPaneId,
                aiRegistry: aiRegistry,
                reduceMotion: appModel.settings.appearance.reduceMotion,
                onRenameTab: { newName in
                    try? workspaces.renameTab(tabId: tab.id, in: ws.id, to: newName)
                },
                onCloseTab: { appModel.requestCloseTab(tabId: tab.id, in: ws.id) },
                onFocusPane: { paneId in
                    if workspaces.activeId != ws.id {
                        workspaces.activate(id: ws.id)
                    }
                    workspaces.focusPane(paneId, in: ws.id)
                }
            )
        } else {
            SidebarInactiveTabRow(
                workspaceId: ws.id,
                tab: tab,
                hasAttention: tabHasAttention(tab),
                shortcutLabel: WorkspaceTabBar.shortcutLabel(
                    forIndex: ws.tabs.firstIndex(where: { $0.id == tab.id }) ?? 0),
                onActivate: {
                    // Clicking a tab of a background workspace must select
                    // the workspace too (same pattern as onFocusPane
                    // above). Without this the click silently flipped the
                    // tab with zero visible effect — the active block only
                    // renders inside the globally selected workspace.
                    if workspaces.activeId != ws.id {
                        workspaces.activate(id: ws.id)
                    }
                    workspaces.activateTab(tabId: tab.id, in: ws.id)
                },
                onClose:    { appModel.requestCloseTab(tabId: tab.id, in: ws.id) },
                onRename:   { newName in try? workspaces.renameTab(tabId: tab.id, in: ws.id, to: newName) }
            )
        }
    }

    private func tabHasAttention(_ tab: WorkspaceTab) -> Bool {
        tab.paneTree.allPaneIds.contains { aiRegistry.hasAttention($0) }
    }

    /// 6pt-tall hit zone between adjacent workspace rows (and at the list
    /// ends). Accepts a dropped workspace UUID string and reorders via the
    /// existing `WorkspaceController.reorder` API. `insertIndex` is the
    /// final position the workspace should land at; if the drag originated
    /// above that position we subtract one to account for the upcoming
    /// `remove` from the source slot.
    @ViewBuilder
    private func dropGap(insertIndex: Int) -> some View {
        DropGap(isTargeted: { hovering in
            // No-op; visual state is internal to DropGap.
            _ = hovering
        }, perform: { droppedId in
            guard let uuid = UUID(uuidString: droppedId),
                  let oldIdx = workspaces.workspaces.firstIndex(where: { $0.id == uuid })
            else { return false }
            // `reorder` does remove-then-insert, so when dragging downward
            // the post-remove array is one shorter and we offset by 1.
            let target = oldIdx < insertIndex ? insertIndex - 1 : insertIndex
            // Clamp to [0, count-1] for the controller's bounds guard.
            let clamped = max(0, min(workspaces.workspaces.count - 1, target))
            if clamped != oldIdx {
                workspaces.reorder(id: uuid, to: clamped)
            }
            return true
        })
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
            settingsQuickButton
            quickButton(tint: Palette.purpleClaude,
                        tooltip: String(localized: "sidebar.quick.memoryAtlas"),
                        action: openAtlas) {
                MemoryAtlasGlyph()
                    .frame(width: 22, height: 22)
            }
        }
    }

    /// Settings button. On macOS 14+ uses SwiftUI's `SettingsLink`, which
    /// is the only path that doesn't log "Please use SettingsLink for
    /// opening the Settings scene." every time it fires. On macOS 13 we
    /// fall back to the legacy selector send.
    @ViewBuilder
    private var settingsQuickButton: some View {
        if #available(macOS 14.0, *) {
            SettingsLink {
                quickButtonLabel(tint: Palette.cyan) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 18, weight: .regular))
                }
            }
            .buttonStyle(.plain)
            .help(String(localized: "sidebar.quick.settings"))
        } else {
            quickButton(tint: Palette.cyan,
                        tooltip: String(localized: "sidebar.quick.settings"),
                        action: openSettingsLegacy) {
                Image(systemName: "gearshape")
                    .font(.system(size: 18, weight: .regular))
            }
        }
    }

    private func openSettingsLegacy() {
        NSApp.activate(ignoringOtherApps: true)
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
            quickButtonLabel(tint: tint, content: content)
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }

    /// The styled inside of a quick-action button. Factored out so that
    /// `settingsQuickButton` can hand it to `SettingsLink` (macOS 14+)
    /// instead of wrapping it in our own `Button`.
    @ViewBuilder
    private func quickButtonLabel<Content: View>(
        tint: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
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

// MARK: - Workspace list scrolling + drag-reorder helpers

/// Drop hit zone rendered between adjacent workspace rows + at the list
/// ends. When a workspace UUID is hovered over the gap, render a 2pt
/// cyan indicator so the user can see exactly where their drop will
/// land — closer to Mail.app / Reminders than to AppKit's "insertion
/// point" caret-style indicator.
private struct DropGap: View {
    /// Called whenever the hovered state changes (currently unused by
    /// the caller — kept so the gap can drive an external focus halo
    /// if we add one later).
    let isTargeted: (Bool) -> Void
    /// Returns true if the drop was applied. SwiftUI uses the return
    /// value to pick the visual accept/reject feedback.
    let perform: (String) -> Bool

    @State private var hovering: Bool = false

    var body: some View {
        ZStack {
            Color.clear
            if hovering {
                Capsule()
                    .fill(Palette.cyan)
                    .frame(height: 2)
                    .padding(.horizontal, 6)
            }
        }
        .frame(height: 6)
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { items, _ in
            guard let id = items.first else { return false }
            return perform(id)
        } isTargeted: { value in
            hovering = value
            isTargeted(value)
        }
    }
}

/// Floating preview shown under the cursor while a workspace is being
/// dragged. Mimics the row's pill so the drag visual reads as "the row
/// you grabbed" rather than SwiftUI's default ghosted text snippet.
private struct WorkspaceDragPreview: View {
    let name: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 11, weight: .regular))
                .foregroundColor(Palette.cyan)
            Text(name)
                .font(Typography.tabTitle)
                .foregroundColor(.white)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.black.opacity(0.78))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Palette.cyan.opacity(0.45), lineWidth: 0.5)
                )
        )
        .frame(maxWidth: 200)
    }
}

private struct WorkspaceScrollOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        // Use the latest non-default value — multiple emitters in the
        // ScrollView's content space can fire; the outermost background
        // is the one we actually care about, and it comes last.
        value = nextValue()
    }
}

private struct WorkspaceContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct WorkspaceViewportHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
