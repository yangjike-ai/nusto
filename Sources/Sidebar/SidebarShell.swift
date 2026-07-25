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

    /// Snapshot of `controller.detailedWidth` taken at drag start so the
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

    /// Live drag-reorder state for tab rows (ghostty-style, shared
    /// `LiveReorder` geometry). One state covers every workspace's tab
    /// stack — only one drag can be in flight, and `draggedId` identifies
    /// which workspace it belongs to. Model order is untouched until the
    /// drop commits via `WorkspaceController.moveTab`.
    @State private var tabDragReorder: LiveReorderState<UUID>?

    /// Live drag-reorder state for whole workspace cards (header +
    /// expanded subtree move as one block). Commits via
    /// `WorkspaceController.reorder(id:to:)`.
    @State private var workspaceDragReorder: LiveReorderState<UUID>?

    // MARK: - Live-reorder row-height model

    /// Heights derived from each row's layout constants (padding + text
    /// line); pane rows are exact (fixed 20pt frame). They feed the
    /// cumulative-band geometry in `LiveReorder` — a small estimate error
    /// only shifts WHERE a drop target flips, never the committed order.
    private static let inactiveTabRowHeight: CGFloat = 27     // 12pt text + 6/6 padding
    private static let activeTabTitleHeight: CGFloat = 26     // 12.5pt text + 5/5 padding
    private static let activeTabEmptyHintHeight: CGFloat = 26 // 11pt italic + 6/6 padding
    private static let paneRowHeight: CGFloat = 20            // PaneSubItemRow .frame(height: 20)
    private static let activeTabBlockPadding: CGFloat = 4     // block .padding(.vertical, 2)
    private static let workspaceHeaderHeight: CGFloat = 21    // ~12pt content + 5/4 padding
    private static let workspaceCardPadding: CGFloat = 8      // card .padding(4), top + bottom
    private static let compactTabRowHeight: CGFloat = 26
    private static let compactWorkspaceHeaderHeight: CGFloat = 28
    private static let compactWorkspaceCardPadding: CGFloat = 4
    private static let workspaceRowSpacing: CGFloat = 3       // LazyVStack inter-card spacing

    /// Per-tab row heights (pitches) for a workspace's ungrouped tab
    /// stack, derived from the same branch `renderTab` uses: the selected
    /// workspace's active tab is the tall block (title + pane sub-rows),
    /// every other tab a slim inactive row. Frozen for the duration of a
    /// drag because the model — and thus which tab is active — only
    /// changes on drop.
    private func tabRowHeights(for tabs: [WorkspaceTab], in ws: Workspace, isSelected: Bool) -> [CGFloat] {
        if controller.isCompact {
            return Array(repeating: Self.compactTabRowHeight, count: tabs.count)
        }
        let activeTabId = ws.activeTab?.id ?? ws.tabs.first?.id
        return tabs.map { tab in
            guard isSelected, tab.id == activeTabId else { return Self.inactiveTabRowHeight }
            let paneCount = ws.paneItems(for: tab, using: aiRegistry).count
            let body = paneCount == 0
                ? Self.activeTabEmptyHintHeight
                : CGFloat(paneCount) * Self.paneRowHeight
            return Self.activeTabTitleHeight + body + Self.activeTabBlockPadding
        }
    }

    /// Per-workspace card pitches (card height + trailing LazyVStack gap,
    /// so sibling shifts close the landing hole exactly): header + tab
    /// rows when expanded + card padding. The height model reflects the
    /// CURRENT collapse state; toggling collapse mid-drag isn't possible
    /// because the gesture owns the pointer.
    private func workspaceRowHeights() -> [CGFloat] {
        workspaces.workspaces.map { ws in
            var height = controller.isCompact
                ? Self.compactWorkspaceHeaderHeight + Self.compactWorkspaceCardPadding
                : Self.workspaceHeaderHeight + Self.workspaceCardPadding
            if !controller.isCollapsed(ws.id) {
                // v1: `ws.tabGroups` is always empty, so the ungrouped
                // stack IS the full tab list (group headers unmodelled).
                let ungrouped = ws.tabs.filter { $0.groupId == nil }
                height += tabRowHeights(for: ungrouped, in: ws, isSelected: workspaces.activeId == ws.id).reduce(0, +)
            }
            return height + Self.workspaceRowSpacing
        }
    }

    private var shellWidth: CGFloat { controller.inlineWidth }

    var body: some View {
        ZStack(alignment: .leading) {
            visualLayer
        }
        .frame(width: shellWidth)
        .frame(maxHeight: .infinity, alignment: .leading)
        .overlay(alignment: .trailing) {
            if !controller.isCompact {
                resizeHandle
            }
        }
        .contentShape(Rectangle())
        .onReceive(NotificationCenter.default.publisher(for: .nustoToggleSidebarDensity)) { _ in
            controller.toggleDensity()
        }
        .onChange(of: controller.density) { _ in
            // Density changes alter every row's geometry. End transient
            // interactions before the 0.24s width transition so a stale drag
            // target or invisible rename field cannot survive the mode swap.
            tabDragReorder = nil
            workspaceDragReorder = nil
            dragStartWidth = nil
            WorkspaceTabRenameVM.commitActive()
        }
    }

    // MARK: - Visual

    private var visualLayer: some View {
        VStack(spacing: 0) {
            if controller.isCompact {
                compactDensityHeader
                    .transition(.opacity)
            } else {
                SidebarSection(String(localized: "sidebar.section.spaces")) {
                    SidebarDensityButton(density: controller.density) {
                        controller.toggleDensity()
                    }
                }
                .transition(.opacity)
            }

            workspaceScrollView
                .frame(maxHeight: .infinity)

            Group {
                if controller.isCompact {
                    compactQuickActionsRow
                } else {
                    quickActionsRow
                }
            }
            .padding(.horizontal, controller.isCompact ? 8 : 10)
            .padding(.bottom, 8)

            SidebarStatusDock(isCompact: controller.isCompact)
        }
        .background(sidebarBackground)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(LinearGradient(
                    colors: [.clear, Palette.cyan.opacity(0.3), .clear],
                    startPoint: .top, endPoint: .bottom))
                .frame(width: 1)
                .blur(radius: 0.5)
        }
        .animation(
            controller.reduceMotion() ? .linear(duration: 0) : .easeInOut(duration: 0.24),
            value: controller.density
        )
    }

    private var compactDensityHeader: some View {
        VStack(spacing: 0) {
            // Keep the titlebar's 69pt-wide traffic-light cluster unobstructed.
            Color.clear.frame(height: 32)
            SidebarDensityButton(density: controller.density) {
                controller.toggleDensity()
            }
            .padding(.vertical, 4)
        }
        .frame(maxWidth: .infinity)
    }

    /// Scrollable workspace list. Sits below the SPACES section header and
    /// takes up all the remaining vertical space — prevents 10+ workspaces
    /// from pushing the top item out of view (the "fixed VStack" layout we
    /// had before would just overflow the window without scrolling).
    ///
    /// Drag-to-reorder: whole workspace cards live-reorder ghostty-style —
    /// the dragged card follows the cursor while siblings slide aside
    /// (cumulative row heights; see `LiveReorder`), committing through
    /// `WorkspaceController.reorder(id:to:)` + `AppModel.saveState()`.
    ///
    /// Top/bottom fades hint that more content exists above/below the
    /// viewport. Hidden when the list fits without scrolling.
    private var workspaceScrollView: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 3) {
                let rowHeights = workspaceRowHeights()
                ForEach(Array(workspaces.workspaces.enumerated()), id: \.element.id) { idx, ws in
                    workspaceRow(ws, index: idx, rowHeights: rowHeights)
                }
                NewSpaceButton(isCompact: controller.isCompact) {
                    workspaces.create(name: String(
                        format: String(localized: "sidebar.newSpace.namePrefix"),
                        workspaces.workspaces.count + 1
                    ))
                }
                .padding(.top, 4)

                // Dead space below the list: taps here confirm any
                // in-flight rename (click-away = commit), independent of
                // the AppKit click monitor in NustoRenameField.
                Color.clear
                    .frame(maxWidth: .infinity, minHeight: 200)
                    .contentShape(Rectangle())
                    .onTapGesture { WorkspaceTabRenameVM.commitActive() }
            }
            .padding(
                .horizontal,
                controller.isCompact ? SidebarCompactLayout.scrollHorizontalPadding : 10
            )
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
    private func workspaceRow(_ ws: Workspace, index: Int, rowHeights: [CGFloat]) -> some View {
        let isSelected = workspaces.activeId == ws.id
        let ungroupedTabs = ws.tabs.filter { $0.groupId == nil }
        let displayedTabs = controller.isCompact ? ws.tabs : ungroupedTabs
        let tabHeights = tabRowHeights(for: displayedTabs, in: ws, isSelected: isSelected)
        // Non-nil only while the in-flight tab drag belongs to THIS
        // workspace — the one shared `tabDragReorder` covers every
        // workspace's tab stack.
        let tabDrag: LiveReorderState<UUID>? = tabDragReorder.flatMap { drag in
            displayedTabs.contains(where: { $0.id == drag.draggedId }) ? drag : nil
        }
        VStack(alignment: .leading, spacing: 0) {
            if controller.isCompact {
                SidebarCompactWorkspaceHeader(
                    workspace: ws,
                    tabCount: ws.tabs.count,
                    isCollapsed: controller.isCollapsed(ws.id),
                    hasAttention: controller.isCollapsed(ws.id)
                        && ws.tabs.contains(where: { tabHasAttention($0) }),
                    hasBusy: controller.isCollapsed(ws.id)
                        && ws.tabs.contains(where: { tabHasBusyAIPane($0, in: ws) }),
                    isActive: isSelected,
                    reduceMotion: appModel.settings.appearance.reduceMotion,
                    onActivate: { workspaces.activate(id: ws.id) },
                    onToggleCollapse: { controller.toggleCollapsed(ws.id) },
                    onRename: { requestDetailedWorkspaceRename(ws.id) },
                    onClose: { appModel.requestCloseWorkspace(id: ws.id) },
                    onNewBrowserPane: {
                        guard let focused = ws.activeTab?.paneTree.focusedPaneId else { return }
                        workspaces.spawnBrowserPane(near: focused)
                    },
                    onDragChanged: { translation in
                        handleWorkspaceDragChanged(
                            translation, id: ws.id, index: index, rowHeights: rowHeights
                        )
                    },
                    onDragEnded: { handleWorkspaceDragEnded() }
                )
            } else {
                WorkspaceSectionHeader(
                    workspace: ws,
                    isCollapsed: controller.isCollapsed(ws.id),
                    hasAttention: WorkspaceSectionHeader.showsAttentionBubble(
                        isCollapsed: controller.isCollapsed(ws.id),
                        childAttentionStates: ws.tabs.map { tabHasAttention($0) }
                    ),
                    hasBusy: WorkspaceSectionHeader.showsBusyIndicator(
                        isCollapsed: controller.isCollapsed(ws.id),
                        childBusyStates: ws.tabs.map { tabHasBusyAIPane($0, in: ws) }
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
                    },
                    onDragChanged: { translation in
                        handleWorkspaceDragChanged(
                            translation, id: ws.id, index: index, rowHeights: rowHeights
                        )
                    },
                    onDragEnded: { handleWorkspaceDragEnded() }
                )
            }

            if !controller.isCollapsed(ws.id) {
                if controller.isCompact {
                    ForEach(Array(ws.tabs.enumerated()), id: \.element.id) { idx, tab in
                        renderCompactTab(
                            tab,
                            in: ws,
                            isSelected: isSelected,
                            tabIndex: idx,
                            rowHeights: tabHeights,
                            drag: tabDrag
                        )
                    }
                } else {
                    // Ungrouped tabs first.
                    ForEach(Array(ungroupedTabs.enumerated()), id: \.element.id) { idx, tab in
                        renderTab(tab, in: ws, isSelected: isSelected,
                                  tabIndex: idx, rowHeights: tabHeights, drag: tabDrag)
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
        }
        // Card design (2026-07): every workspace is ONE rounded card. The
        // selected workspace gets a cyan border + faint cyan fill; the rest
        // get a quiet neutral fill, and the inter-card gaps act as the
        // boundaries between workspaces.
        .padding(controller.isCompact ? SidebarCompactLayout.cardPadding : 4)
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
        // Workspace live-reorder: the whole card (header + expanded
        // subtree) follows the cursor; sibling cards slide aside by the
        // dragged card's pitch. The dragged card draws above its siblings.
        .offset(y: LiveReorder.liveReorderCellOffset(
            index: index, state: workspaceDragReorder, rowHeights: rowHeights))
        .zIndex(workspaceDragReorder?.draggedId == ws.id ? 1 : 0)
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
    ///
    /// `tabIndex`/`rowHeights`/`drag` carry the tab-level live-reorder
    /// coordination from `workspaceRow`; they default for the (v1 dead)
    /// grouped-tab call site, which renders without reorder support.
    @ViewBuilder
    private func renderTab(_ tab: WorkspaceTab, in ws: Workspace, isSelected: Bool,
                           tabIndex: Int = 0, rowHeights: [CGFloat] = [],
                           drag: LiveReorderState<UUID>? = nil) -> some View {
        // Fall back to tabs.first when activeTabId points at a missing tab
        // (Workspace.activeTab documents this as the caller's recovery).
        let activeTabId = ws.activeTab?.id ?? ws.tabs.first?.id
        let dragOffset = LiveReorder.liveReorderCellOffset(
            index: tabIndex, state: drag, rowHeights: rowHeights)
        if isSelected, tab.id == activeTabId {
            SidebarActiveTabBlock(
                tab: tab,
                paneItems: ws.paneItems(for: tab, using: aiRegistry),
                focusedPaneId: tab.paneTree.focusedPaneId,
                aiRegistry: aiRegistry,
                reduceMotion: appModel.settings.appearance.reduceMotion,
                onRenameTab: { newName in
                    _ = try? workspaces.renameTab(
                        tabId: tab.id,
                        in: ws.id,
                        to: newName
                    )
                },
                onCloseTab: { appModel.requestCloseTab(tabId: tab.id, in: ws.id) },
                onFocusPane: { paneId in
                    if workspaces.activeId != ws.id {
                        workspaces.activate(id: ws.id)
                    }
                    workspaces.focusPane(paneId, in: ws.id)
                },
                onMovePane: { fromIndex, toIndex in
                    // Mutations don't autosave, so persist immediately —
                    // same precedent as the tab bar's onMoveTab wiring.
                    workspaces.movePane(in: ws.id, tabId: tab.id, fromIndex: fromIndex, toIndex: toIndex)
                    appModel.saveState()
                },
                onTabDragChanged: { translation in
                    handleTabDragChanged(translation, tab: tab, index: tabIndex, rowHeights: rowHeights)
                },
                onTabDragEnded: { handleTabDragEnded(in: ws) }
            )
            .offset(y: dragOffset)
            .zIndex(drag?.draggedId == tab.id ? 1 : 0)
        } else {
            SidebarInactiveTabRow(
                workspaceId: ws.id,
                tab: tab,
                hasAttention: tabHasAttention(tab),
                hasBusy: tabHasBusyAIPane(tab, in: ws),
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
                onRename: { newName in
                    _ = try? workspaces.renameTab(
                        tabId: tab.id,
                        in: ws.id,
                        to: newName
                    )
                },
                onDragChanged: { translation in
                    handleTabDragChanged(translation, tab: tab, index: tabIndex, rowHeights: rowHeights)
                },
                onDragEnded: { handleTabDragEnded(in: ws) }
            )
            .offset(y: dragOffset)
            .zIndex(drag?.draggedId == tab.id ? 1 : 0)
        }
    }

    @ViewBuilder
    private func renderCompactTab(
        _ tab: WorkspaceTab,
        in ws: Workspace,
        isSelected: Bool,
        tabIndex: Int,
        rowHeights: [CGFloat],
        drag: LiveReorderState<UUID>?
    ) -> some View {
        let dragOffset = LiveReorder.liveReorderCellOffset(
            index: tabIndex, state: drag, rowHeights: rowHeights
        )
        SidebarCompactTabRow(
            tab: tab,
            paneCount: tab.paneTree.allPaneIds.count,
            isActive: isSelected && tab.id == (ws.activeTab?.id ?? ws.tabs.first?.id),
            hasAttention: tabHasAttention(tab),
            hasBusy: tabHasBusyAIPane(tab, in: ws),
            reduceMotion: appModel.settings.appearance.reduceMotion,
            onActivate: {
                if workspaces.activeId != ws.id {
                    workspaces.activate(id: ws.id)
                }
                workspaces.activateTab(tabId: tab.id, in: ws.id)
            },
            onClose: { appModel.requestCloseTab(tabId: tab.id, in: ws.id) },
            onRename: { requestDetailedTabRename(tab.id) },
            onDragChanged: { translation in
                handleTabDragChanged(
                    translation, tab: tab, index: tabIndex, rowHeights: rowHeights
                )
            },
            onDragEnded: { handleTabDragEnded(in: ws) }
        )
        .offset(y: dragOffset)
        .zIndex(drag?.draggedId == tab.id ? 1 : 0)
    }

    private func requestDetailedWorkspaceRename(_ workspaceId: UUID) {
        controller.setDensity(.detailed)
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: .nustoRenameWorkspaceInSidebar,
                object: nil,
                userInfo: ["id": workspaceId]
            )
        }
    }

    private func requestDetailedTabRename(_ tabId: UUID) {
        controller.setDensity(.detailed)
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: .nustoRenameTabInSidebar,
                object: nil,
                userInfo: ["id": tabId]
            )
        }
    }

    /// Shared onChanged for a tab-row drag: the dragged row tracks the
    /// cursor 1:1 (unanimated); sibling shifts animate only when the
    /// discrete target index changes — same cadence as the pane rows.
    private func handleTabDragChanged(_ translation: CGFloat, tab: WorkspaceTab, index: Int, rowHeights: [CGFloat]) {
        if tabDragReorder == nil {
            tabDragReorder = LiveReorderState(draggedId: tab.id, fromIndex: index, translation: translation, target: index)
            return
        }
        tabDragReorder?.translation = translation
        guard let from = tabDragReorder?.fromIndex else { return }
        let target = LiveReorder.dragTargetIndex(translation: translation, rowHeights: rowHeights, fromIndex: from)
        if target != tabDragReorder?.target {
            withAnimation(WorkspaceTabBarAnimation.standard) {
                tabDragReorder?.target = target
            }
        }
    }

    /// Tab drop commit: model order is untouched during the drag, so
    /// mutate + persist here. Indices address the ungrouped tab order,
    /// which IS `ws.tabs` while tab groups are unwired (v1: `ws.tabGroups`
    /// is always empty). `toIndex` is the post-removal index — the
    /// `moveTab` convention, same as the pane rows.
    private func handleTabDragEnded(in ws: Workspace) {
        guard let drag = tabDragReorder else { return }
        withAnimation(WorkspaceTabBarAnimation.standard) {
            tabDragReorder = nil
        }
        guard drag.target != drag.fromIndex else { return }
        workspaces.moveTab(in: ws.id, fromIndex: drag.fromIndex, toIndex: drag.target)
        appModel.saveState()
    }

    /// Shared onChanged for a workspace-card drag — same cadence as the
    /// tab rows above.
    private func handleWorkspaceDragChanged(_ translation: CGFloat, id: UUID, index: Int, rowHeights: [CGFloat]) {
        if workspaceDragReorder == nil {
            workspaceDragReorder = LiveReorderState(draggedId: id, fromIndex: index, translation: translation, target: index)
            return
        }
        workspaceDragReorder?.translation = translation
        guard let from = workspaceDragReorder?.fromIndex else { return }
        let target = LiveReorder.dragTargetIndex(translation: translation, rowHeights: rowHeights, fromIndex: from)
        if target != workspaceDragReorder?.target {
            withAnimation(WorkspaceTabBarAnimation.standard) {
                workspaceDragReorder?.target = target
            }
        }
    }

    /// Workspace drop commit. Also backfills the persistence the old
    /// drop-gap path missed: `reorder` mutates the model but never saved.
    private func handleWorkspaceDragEnded() {
        guard let drag = workspaceDragReorder else { return }
        withAnimation(WorkspaceTabBarAnimation.standard) {
            workspaceDragReorder = nil
        }
        guard drag.target != drag.fromIndex else { return }
        workspaces.reorder(id: drag.draggedId, to: drag.target)
        appModel.saveState()
    }

    private func tabHasAttention(_ tab: WorkspaceTab) -> Bool {
        tab.paneTree.allPaneIds.contains { aiRegistry.hasAttention($0) }
    }

    /// Uses the same live + persisted AI classification as expanded pane
    /// rows, then aggregates busy state for compact tab/workspace rows.
    static func tabHasBusyAIPane(
        _ tab: WorkspaceTab,
        in workspace: Workspace,
        using registry: PaneAIRegistry
    ) -> Bool {
        workspace.paneItems(for: tab, using: registry).contains {
            $0.aiKind != nil && registry.isBusy($0.id)
        }
    }

    private func tabHasBusyAIPane(_ tab: WorkspaceTab, in workspace: Workspace) -> Bool {
        Self.tabHasBusyAIPane(tab, in: workspace, using: aiRegistry)
    }

    /// Trailing-edge drag handle. ~6pt wide, transparent — looks invisible
    /// but the cursor flips to a horizontal-resize indicator on hover, so
    /// the user can grab the centerline and drag like in Zen Browser /
    /// macOS Sidebar splitters. Drag updates `controller.detailedWidth`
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
                        // `translation.width` is cumulative from gesture
                        // start, so always add it to one frozen snapshot.
                        // Feeding each frame back into the latest width causes
                        // the exponential/jittering resize seen previously.
                        let start = dragStartWidth ?? controller.detailedWidth
                        if dragStartWidth == nil { dragStartWidth = start }
                        controller.setDetailedWidth(start + gesture.translation.width)
                    }
                    .onEnded { _ in
                        dragStartWidth = nil
                        controller.persistDetailedWidth()
                    }
            )
            // Sit on the very edge so the visible 6pt strip overlaps both
            // the inside of the sidebar and the gutter — easier to grab.
            .offset(x: 3)
    }

    @ViewBuilder
    private var sidebarBackground: some View {
        Color.clear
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

    private var compactQuickActionsRow: some View {
        HStack(spacing: 6) {
            compactQuickButton(
                tint: Palette.cyan,
                tooltip: String(localized: "sidebar.quick.settings"),
                action: { SettingsWindowController.shared.show() }
            ) {
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .regular))
            }
            compactQuickButton(
                tint: Palette.purpleClaude,
                tooltip: String(localized: "sidebar.quick.memoryAtlas"),
                action: openAtlas
            ) {
                MemoryAtlasGlyph()
                    .frame(width: 16, height: 16)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func compactQuickButton<Content: View>(
        tint: Color,
        tooltip: String,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        Button(action: action) {
            content()
                .foregroundColor(tint)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(tint.opacity(0.07))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(tint.opacity(0.20), lineWidth: 0.5)
                        )
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }

    /// Settings button. Routes through `SettingsWindowController`, the
    /// AppKit-managed Settings window — the SwiftUI Settings scene's open
    /// paths (selector send, \.openSettings) are either blocked on macOS 26
    /// or unreachable from AppKit-hosted view trees.
    @ViewBuilder
    private var settingsQuickButton: some View {
        quickButton(tint: Palette.cyan,
                    tooltip: String(localized: "sidebar.quick.settings"),
                    action: { SettingsWindowController.shared.show() }) {
            Image(systemName: "gearshape")
                .font(.system(size: 18, weight: .regular))
        }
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

    /// The styled inside of a quick-action button, factored out of
    /// `quickButton` so the label can also be composed on its own.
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

// MARK: - Compact sidebar rows

extension Notification.Name {
    static let nustoRenameWorkspaceInSidebar = Notification.Name("nustoRenameWorkspaceInSidebar")
    static let nustoRenameTabInSidebar = Notification.Name("nustoRenameTabInSidebar")
}

enum SidebarCompactLayout {
    static let shellWidth: CGFloat = 76
    static let scrollHorizontalPadding: CGFloat = 4
    static let cardPadding: CGFloat = 2
    static let headerHorizontalPadding: CGFloat = 1
    static let workspaceItemSpacing: CGFloat = 1
    static let workspaceAvailableWidth = shellWidth
        - 2 * scrollHorizontalPadding
        - 2 * cardPadding
        - 2 * headerHorizontalPadding
    static let workspaceRequiredWidth: CGFloat =
        10 + 18 + 16 + 12 + 4 * workspaceItemSpacing

    static let tabLeadingPadding: CGFloat = 10
    static let tabTrailingPadding: CGFloat = 1
    static let tabHorizontalPadding = tabLeadingPadding + tabTrailingPadding
    static let tabItemSpacing: CGFloat = 2
    static let tabAvailableWidth = shellWidth
        - 2 * scrollHorizontalPadding
        - 2 * cardPadding
    static let tabRequiredWidth: CGFloat =
        tabHorizontalPadding + 14 + 16 + 12 + 3 * tabItemSpacing
}

struct SidebarCompactWorkspaceHeader: View {
    let workspace: Workspace
    let tabCount: Int
    let isCollapsed: Bool
    let hasAttention: Bool
    let hasBusy: Bool
    let isActive: Bool
    let reduceMotion: Bool
    let onActivate: () -> Void
    let onToggleCollapse: () -> Void
    let onRename: () -> Void
    let onClose: () -> Void
    let onNewBrowserPane: () -> Void
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: SidebarCompactLayout.workspaceItemSpacing) {
            Button(action: onToggleCollapse) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundColor(Palette.subtleText.opacity(0.72))
                    .frame(width: 10, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isCollapsed ? "Expand workspace" : "Collapse workspace")

            Button(action: onActivate) {
                Image("sidebar-workspace")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(isActive ? Palette.cyan : Palette.subtleText)
                    .frame(width: 16, height: 16)
                    .overlay(alignment: .topTrailing) {
                        if hasAttention {
                            compactAttentionDot
                                .offset(x: 2, y: -2)
                        }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(width: 18, height: 22)
            .accessibilityLabel(workspaceAccessibilityLabel)

            Spacer(minLength: 0)

            SidebarCompactCountBadge(count: tabCount)

            compactStatusSlot
        }
        .padding(.horizontal, SidebarCompactLayout.headerHorizontalPadding)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isActive ? Palette.cyan.opacity(0.08) : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button(String(localized: "sidebar.workspace.menu.rename"), action: onRename)
            if FeatureFlags.browserPane {
                Button(String(localized: "sidebar.workspace.menu.newBrowserPane"), action: onNewBrowserPane)
            }
            Button(String(localized: "sidebar.workspace.menu.close"), role: .destructive, action: onClose)
        }
        .gesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .onChanged { onDragChanged($0.translation.height) }
                .onEnded { _ in onDragEnded() }
        )
        .animation(
            nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
            value: CompactStatusState(hasBusy: hasBusy, hasAttention: hasAttention, hovering: hovering)
        )
    }

    @ViewBuilder
    private var compactStatusSlot: some View {
        ZStack {
            if hovering {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(Color(red: 247/255, green: 118/255, blue: 142/255))
                        .frame(width: 12, height: 14)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close workspace")
            } else if hasBusy {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.mini)
                    .tint(Palette.cyan)
                    .scaleEffect(0.54)
                    .frame(width: 10, height: 10)
                    .accessibilityLabel("Workspace has running AI processes")
            }
        }
        .frame(width: 12, height: 20)
    }

    private var workspaceAccessibilityLabel: String {
        var parts = ["Workspace \(workspace.name)", "\(tabCount) tabs"]
        if hasBusy { parts.append("running") }
        if hasAttention { parts.append("needs attention") }
        if isActive { parts.append("selected") }
        return parts.joined(separator: ", ")
    }
}

struct SidebarCompactTabRow: View {
    let tab: WorkspaceTab
    let paneCount: Int
    let isActive: Bool
    let hasAttention: Bool
    let hasBusy: Bool
    let reduceMotion: Bool
    let onActivate: () -> Void
    let onClose: () -> Void
    let onRename: () -> Void
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void

    @State private var hovering = false

    static func displayCount(_ count: Int) -> String {
        count > 99 ? "99+" : String(max(0, count))
    }

    var body: some View {
        HStack(spacing: SidebarCompactLayout.tabItemSpacing) {
            CompactTabGlyph()
                .stroke(
                    isActive ? Palette.cyan : Palette.subtleText,
                    style: StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round)
                )
                .frame(width: 14, height: 14)
                .overlay(alignment: .topTrailing) {
                    if hasAttention {
                        compactAttentionDot
                            .offset(x: 2, y: -2)
                    }
                }
                .accessibilityHidden(true)

            Spacer(minLength: 0)

            SidebarCompactCountBadge(count: paneCount)

            ZStack {
                if hovering {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundColor(Color(red: 247/255, green: 118/255, blue: 142/255))
                            .frame(width: 12, height: 14)
                    }
                    .buttonStyle(.plain)
                } else if hasBusy {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .controlSize(.mini)
                        .tint(Palette.cyan)
                        .scaleEffect(0.54)
                }
            }
            .frame(width: 12, height: 14)
            .accessibilityHidden(true)
        }
        .padding(.leading, SidebarCompactLayout.tabLeadingPadding)
        .padding(.trailing, SidebarCompactLayout.tabTrailingPadding)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(backgroundColor)
        )
        .overlay(alignment: .leading) {
            if isActive {
                Capsule()
                    .fill(Palette.cyan)
                    .frame(width: 2, height: 14)
                    .padding(.leading, 3)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onActivate)
        .contextMenu {
            Button(String(localized: "sidebar.workspace.menu.rename"), action: onRename)
            Button(String(localized: "sidebar.workspace.menu.close"), role: .destructive, action: onClose)
        }
        .gesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .onChanged { onDragChanged($0.translation.height) }
                .onEnded { _ in onDragEnded() }
        )
        .animation(
            nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
            value: CompactStatusState(hasBusy: hasBusy, hasAttention: hasAttention, hovering: hovering)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tabAccessibilityLabel)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onActivate() }
        .accessibilityAction(named: "Close tab") { onClose() }
    }

    private var backgroundColor: Color {
        if isActive { return Color.white.opacity(0.09) }
        if hovering { return Color.white.opacity(0.045) }
        return .clear
    }

    private var tabAccessibilityLabel: String {
        var parts = ["Tab \(tab.name)", "\(paneCount) panes"]
        if hasBusy { parts.append("running") }
        if hasAttention { parts.append("needs attention") }
        if isActive { parts.append("selected") }
        return parts.joined(separator: ", ")
    }
}

private struct SidebarCompactCountBadge: View {
    let count: Int

    var body: some View {
        Text(SidebarCompactTabRow.displayCount(count))
            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
            .foregroundColor(Palette.subtleText)
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            .frame(width: 16, height: 14)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.white.opacity(0.055))
            )
            .accessibilityHidden(true)
    }
}

private struct CompactTabGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let line = max(0.8, min(rect.width, rect.height) / 12)
        let outer = rect.insetBy(dx: line, dy: line)
        var path = Path(roundedRect: outer, cornerRadius: 2)
        path.move(to: CGPoint(x: outer.minX + 1.5, y: outer.minY + 3.7))
        path.addLine(to: CGPoint(x: outer.maxX - 1.5, y: outer.minY + 3.7))
        return path
    }
}

private var compactAttentionDot: some View {
    Circle()
        .fill(Color(red: 1.0, green: 0.32, blue: 0.32))
        .frame(width: 5, height: 5)
        .overlay(Circle().strokeBorder(Color.black.opacity(0.45), lineWidth: 0.5))
        .accessibilityHidden(true)
}

private struct CompactStatusState: Equatable {
    let hasBusy: Bool
    let hasAttention: Bool
    let hovering: Bool
}

// MARK: - Workspace list scrolling helpers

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
