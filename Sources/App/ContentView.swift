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
import AppKit

struct ContentView: View {
    @EnvironmentObject var appModel: AppModel
    @StateObject private var sidebar = SidebarController()
    @State private var showAtlas = false
    @State private var showMemoryPicker = false
    @State private var showPalette = false
    @State private var saveSelectionText: String?
    /// Horizontal scroll offsets of gallery-mode tab strips, keyed by
    /// workspace id. Drives the pane card's hairline-gap translation (P2.10).
    @State private var tabStripScrollOffsets: [UUID: CGFloat] = [:]

    /// Width of the invisible left strip that opens the sidebar on hover when unpinned.
    private static let edgeTriggerWidth: CGFloat = 6
    /// Inset around the main content card.
    private static let contentInset = EdgeInsets(top: 6, leading: 8, bottom: 10, trailing: 10)
    /// Corner radius of the main content surface.
    private static let surfaceCorner: CGFloat = 12

    var body: some View {
        ZStack {
            mainContent
            AtlasFullModeContainer(
                isPresented: $showAtlas,
                store: appModel.memoryStore,
                reduceMotion: appModel.settings.appearance.reduceMotion,
                onClose: { showAtlas = false }
            )
            .zIndex(10)
            ModalScrim(
                isPresented: $showMemoryPicker,
                reduceMotion: appModel.settings.appearance.reduceMotion,
                onScrimTap: { showMemoryPicker = false }
            ) {
                MemoryPickerSheet(
                    store: appModel.memoryStore,
                    onPick: { node in
                        showMemoryPicker = false
                        MemoryInjector.insert(node)
                    },
                    onCancel: { showMemoryPicker = false }
                )
            }
            .zIndex(20)
            ModalScrim(
                isPresented: $showPalette,
                reduceMotion: appModel.settings.appearance.reduceMotion,
                onScrimTap: { dismissPalette() }
            ) {
                PaletteHostView(host: appModel.paletteHost)
                    .padding(.top, 80)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            .zIndex(30)
            .onChange(of: appModel.paletteHost.isVisible) { vis in
                if !vis { showPalette = false }
            }
            ModalScrim(
                isPresented: Binding(
                    get: { saveSelectionText != nil },
                    set: { if !$0 { saveSelectionText = nil } }
                ),
                reduceMotion: appModel.settings.appearance.reduceMotion,
                onScrimTap: { saveSelectionText = nil }
            ) {
                if let initial = saveSelectionText {
                    SaveSelectionAsMemoryModal(
                        initialText: initial,
                        projects: Array(Set(appModel.memoryStore.nodes.compactMap { $0.projectCwd })).sorted(),
                        onSave: { req in
                            _ = try? SaveSelectionAsMemory.writeMemory(req)
                            saveSelectionText = nil
                            Task { await appModel.memoryStore.refresh() }
                        },
                        onCancel: { saveSelectionText = nil }
                    )
                }
            }
            .zIndex(40)
            ModalScrim(
                isPresented: Binding(
                    get: { appModel.pendingWorkspaceClose != nil },
                    set: { if !$0 { appModel.cancelPendingWorkspaceClose() } }
                ),
                reduceMotion: appModel.settings.appearance.reduceMotion,
                onScrimTap: { appModel.cancelPendingWorkspaceClose() }
            ) {
                if let pending = appModel.pendingWorkspaceClose {
                    WorkspaceCloseConfirmPanel(
                        request: pending,
                        onCancel: { appModel.cancelPendingWorkspaceClose() },
                        onConfirm: { appModel.confirmPendingWorkspaceClose() }
                    )
                }
            }
            .zIndex(50)
            ModalScrim(
                isPresented: Binding(
                    get: { appModel.pendingTabClose != nil },
                    set: { if !$0 { appModel.cancelPendingTabClose() } }
                ),
                reduceMotion: appModel.settings.appearance.reduceMotion,
                onScrimTap: { appModel.cancelPendingTabClose() }
            ) {
                if let pending = appModel.pendingTabClose {
                    TabCloseConfirmPanel(
                        pending: pending,
                        onCancel: { appModel.cancelPendingTabClose() },
                        onConfirm: { appModel.confirmPendingTabClose() }
                    )
                }
            }
            .zIndex(51)
        }
        .onAppear {
            PerformanceRemoteHarness.shared.startIfRequested()
        }
        .onReceive(NotificationCenter.default.publisher(for: .nustoOpenAtlasFullMode)) { _ in
            // ⌘⇧M is a toggle: open if closed, close if already open.
            showAtlas.toggle()
        }
        .onReceive(NotificationCenter.default.publisher(for: .nustoOpenMemoryPicker)) { _ in
            showMemoryPicker = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .nustoTogglePalette)) { _ in
            if showPalette { dismissPalette() } else { openPalette() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nustoSaveSelectionAsMemory)) { notif in
            if let txt = notif.userInfo?["text"] as? String, !txt.isEmpty {
                saveSelectionText = txt
            }
        }
    }

    private func openPalette() {
        appModel.paletteHost.isVisible = true
        showPalette = true
    }

    private func dismissPalette() {
        // Setting isVisible = false on the host fires .onChange and drives
        // showPalette to false, keeping the host as a single source of truth.
        appModel.paletteHost.reset()
    }

    /// P3.8: the active workspace's active tab id, flattened so a single
    /// onChange can watch tab switches inside the visible workspace.
    private var activeWorkspaceActiveTabId: UUID? {
        appModel.workspaces.workspaces
            .first(where: { $0.id == appModel.workspaces.activeId })?.activeTabId
    }

    /// P3.8: the active workspace's active tab's focused pane id. Watching
    /// this catches pane closes (no activeTabId change fires then): when the
    /// closed terminal was first responder, AppKit's auto-pick could land on
    /// a hidden mounted tab's view — the handoff corrects it.
    private var activeWorkspaceFocusedPaneId: UUID? {
        appModel.workspaces.workspaces
            .first(where: { $0.id == appModel.workspaces.activeId })?.activeTab?.paneTree.focusedPaneId
    }

    private var mainContent: some View {
        ZStack(alignment: .leading) {
            // Layout layer: an empty placeholder takes the inline space the
            // pinned sidebar would occupy, so the workspace area shifts in
            // sync with the pin animation. When floating, inlineWidth = 0
            // and the workspace area takes the full window.
            HStack(spacing: 0) {
                Color.clear.frame(width: sidebar.inlineWidth)
                workspaceArea
            }

            // Hover trigger strip: present only when floating, opens the
            // sidebar on hover-into the leading edge.
            if !sidebar.isPinned {
                Color.clear
                    .frame(width: Self.edgeTriggerWidth)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        guard hovering, !sidebar.isOverlayVisible else { return }
                        sidebar.hoverEntered()
                    }
            }

            // Sidebar visual: rendered as a single morphing view in both
            // pinned and floating modes. Visibility transitions via .move
            // (used only by the hover-show / hover-hide path; pin↔float
            // never inserts/removes the shell, only morphs it).
            if sidebar.shellRendered {
                SidebarShell(controller: sidebar, workspaces: appModel.workspaces)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .frame(minWidth: 800, minHeight: 500)
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: sidebar.isOverlayVisible)
        .onAppear {
            sidebar.reduceMotion = { [weak appModel] in
                appModel?.settings.appearance.reduceMotion ?? false
            }
        }
    }

    /// The PaneTreeView + drawer column. Wrapped in a rounded surface so it
    /// reads as a content card rather than a flush rectangle.
    ///
    /// All workspaces' PaneTreeViews are mounted simultaneously; only the
    /// active one is visible / interactive. Without this, switching spaces
    /// unmounts the inactive workspace's view tree → ghostty surfaces deinit
    /// → child PTYs (zsh, claude, codex…) get killed and restarted on switch
    /// back. Mounting all keeps every terminal alive across switches.
    private var workspaceArea: some View {
        // In floating mode the pane card extends to the window's left edge
        // so the tab strip's first tab sits flush with the card's leading
        // edge (P2.5 — the old 80pt traffic-light offset is gone; the strip
        // renders fully below the titlebar buttons). Pinned mode keeps the
        // standard 8pt breathing room next to the sidebar.
        let insets = EdgeInsets(
            top: Self.contentInset.top,
            leading: sidebar.isPinned ? Self.contentInset.leading : 0,
            bottom: Self.contentInset.bottom,
            trailing: Self.contentInset.trailing
        )
        return VStack(spacing: 8) {
            ZStack {
                ForEach(appModel.workspaces.workspaces) { ws in
                    paneTreeContainer(workspace: ws)
                        .opacity(ws.id == appModel.workspaces.activeId ? 1 : 0)
                        .allowsHitTesting(ws.id == appModel.workspaces.activeId)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onPreferenceChange(TabStripScrollOffsetKey.self) { tabStripScrollOffsets = $0 }
            // P3.8: with accumulate-mounting the hidden tab's terminal stays
            // first responder after a switch — hand keyboard focus to the
            // newly visible pane. Covers both tab switches inside the active
            // workspace and workspace switches.
            .onChange(of: appModel.workspaces.activeId) { _ in
                FirstResponderHandoff.scheduleHandoff(workspaces: appModel.workspaces)
            }
            .onChange(of: activeWorkspaceActiveTabId) { _ in
                FirstResponderHandoff.scheduleHandoff(workspaces: appModel.workspaces)
            }
            .onChange(of: activeWorkspaceFocusedPaneId) { _ in
                FirstResponderHandoff.scheduleHandoff(workspaces: appModel.workspaces)
            }
        }
        .padding(insets)
        .overlay(alignment: .bottomTrailing) {
            FooterToastBar(toast: appModel.footerToast)
                .padding(.trailing, 16)
                .padding(.bottom, 16)
        }
        .overlay(alignment: .bottom) {
            // Plan 3 §A.6: one-time onboarding hint, floats above the
            // pane footer for ~3s the first time the user reaches 2+
            // total panes. AppModel drives `paneCloseHintVisible`.
            PaneCloseHint(isVisible: appModel.paneCloseHintVisible)
                .padding(.bottom, 36)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            // Plan 3 §A.7: 5s undo banner. Visible for the duration of
            // the PaneUndoBuffer quarantine; clicking Undo or hitting
            // ⌘Z restores the closed pane.
            if appModel.undoCloseToastVisible {
                UndoCloseToast(
                    count: appModel.undoCloseCount,
                    secondsRemaining: appModel.undoCloseSecondsRemaining,
                    onUndo: { appModel.undoLastPaneClose() }
                )
                .padding(.bottom, 24)
                .transition(.opacity.combined(with: .offset(y: 8)))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: appModel.undoCloseToastVisible)
    }

    @ViewBuilder
    private func paneTreeContainer(workspace ws: Workspace) -> some View {
        let chromeMode: WorkspaceChromeMode = sidebar.isPinned ? .pinned : .floating
        GeometryReader { containerGeo in
            let containerWidth = containerGeo.size.width
            let activeIdx = ws.tabs.firstIndex(where: { $0.id == ws.activeTabId })
            // In gallery-scroll mode the strip's content is wider than the
            // card: translate the gap by the strip's scroll offset and clamp
            // it to the card (P2.10). A stale offset is ignored once the
            // strip fits without scrolling again (window resized wider).
            // stripAvailable mirrors the bar's width budget exactly
            // (leading inset + plus button + trailing spacer).
            let stripAvailable = max(0, containerWidth - WorkspaceTabBar.floatingLeadingInset - WorkspaceTabBar.plusButtonWidth - WorkspaceTabBar.trailingSpacerMinLength)
            let scrollOffset = WorkspaceTabBar.needsGalleryScroll(availableWidth: stripAvailable, tabCount: ws.tabs.count)
                ? (tabStripScrollOffsets[ws.id] ?? 0)
                : 0
            let spotFrame = WorkspaceTabBar.activeSpotFrame(
                containerWidth: containerWidth,
                tabCount: ws.tabs.count,
                activeIndex: activeIdx
            )
            // The pane card is inset on the left by the same amount as the
            // tab strip's leading inset, so the leftmost spot's left edge
            // lands exactly on the card's left edge — one continuous
            // vertical line, no 4pt jog at the seam. The gap math below
            // therefore runs in CARD coordinates: strip x − cardInset,
            // with the card narrower than the strip container by cardInset.
            let cardInset = WorkspaceTabBar.floatingLeadingInset
            let cardWidth = max(0, containerWidth - cardInset)
            let cardSpotFrame = spotFrame?.offsetBy(dx: -cardInset, dy: 0)
            let gapRect = Self.cardGapRect(
                spotFrame: cardSpotFrame,
                activeIndex: activeIdx ?? 0,
                tabCount: ws.tabs.count,
                containerWidth: cardWidth,
                scrollOffset: scrollOffset
            ) ?? cardSpotFrame.map { spot in
                // Active tab fully scrolled out: a zero-width gap at the
                // nearest card edge draws the full hairline (same visual as
                // no gap) but keeps the x-position, so when the spot scrolls
                // back in the gap reappears from the right place instead of
                // sweeping in from the card's leading edge.
                CGRect(x: spot.midX - scrollOffset < cardWidth / 2 ? 0 : cardWidth,
                       y: 0, width: 0, height: 0)
            }
            VStack(spacing: 0) {
                WorkspaceTabBar(
                    workspace: ws,
                    mode: chromeMode,
                    aiRegistry: PaneAIRegistry.shared,
                    onSelectTab:  { id in appModel.workspaces.activateTab(tabId: id, in: ws.id) },
                    onCloseTab:   { id in appModel.requestCloseTab(tabId: id, in: ws.id) },
                    onNewTab:     { _ = appModel.workspaces.createTab(in: ws.id, name: WorkspaceTabBar.defaultTabName(for: ws)) },
                    onRenameTab:  { id, newName in try? appModel.workspaces.renameTab(tabId: id, in: ws.id, to: newName) },
                    onMoveTab:    { fromIndex, toIndex in
                        // Reorder changes neither activeTabId nor tabs.count,
                        // so the bar's .animation(value:) keys don't fire —
                        // animate explicitly (spec P4.3). Mutations don't
                        // autosave, so persist immediately — same precedent
                        // as onSplitRatioChanged below.
                        withAnimation(WorkspaceTabBarAnimation.standard) {
                            appModel.workspaces.moveTab(in: ws.id, fromIndex: fromIndex, toIndex: toIndex)
                        }
                        appModel.saveState()
                    }
                )

                // P3.5/P3.6: mount every visited tab's pane tree and keep it
                // mounted for the rest of the session; only the active tab is
                // visible and interactive. The mounted set is read per workspace
                // and unioned with the active tab id, so a tab that became active
                // without a funnel insert (e.g. switching to a never-visited
                // workspace) still renders — the miss degrades to today's
                // one-time mount flicker instead of a blank workspace. Tabs that
                // were never activated stay unmounted: no PTY spawn. Empty trees
                // are never mounted (P3.6) — their placeholder root would pin a
                // logically dead pane's live NSView behind EmptyWorkspaceView and
                // keep its PTY alive past the undo quarantine.
                let mountedTabIds = appModel.workspaces.mountedTabIdsByWorkspace[ws.id] ?? []
                // Filter ws.tabs in array order — never iterate the Set — so
                // child identity and z-order stay stable across renders.
                let mountedTabs = ws.tabs.filter {
                    (mountedTabIds.contains($0.id) || $0.id == ws.activeTabId) && !$0.paneTree.isEmpty
                }
                ZStack {
                    ForEach(mountedTabs) { tab in
                        PaneTreeView(
                            root: tab.paneTree.root,
                            focusedPaneId: tab.paneTree.focusedPaneId,
                            reduceMotion: appModel.settings.appearance.reduceMotion,
                            onPaneFocus: { paneId in
                                appModel.workspaces.focusPane(paneId, in: ws.id)
                            },
                            onTerminalReady: { pane, view in
                                appModel.remote.sessionRegistry.upsertTerminal(
                                    RemoteTerminalHandle.live(
                                        paneId: pane.id,
                                        title: pane.title,
                                        workspaceName: ws.name,
                                        view: view
                                    )
                                )
                            },
                            onRestart: { paneId in appModel.restartPane(paneId: paneId) },
                            onClose: { paneId in appModel.closePaneCascading(paneId: paneId) },
                            onCommandClickURL: { paneId, url in
                                if FeatureFlags.browserPane {
                                    appModel.workspaces.spawnBrowserPane(near: paneId, url: url.absoluteString)
                                } else {
                                    NSWorkspace.shared.open(url)
                                }
                            },
                            onSplitRatioChanged: { splitId, ratio in
                                appModel.workspaces.setSplitRatio(in: ws.id, splitId: splitId, to: ratio)
                                appModel.saveState()
                            }
                        )
                        .opacity(tab.id == ws.activeTabId ? 1 : 0)
                        .allowsHitTesting(tab.id == ws.activeTabId)
                    }

                    // Plan 3 §A.9: an empty ACTIVE tab renders the
                    // EmptyWorkspaceView on top of the tree stack (mounted-but-
                    // hidden tabs stay mounted underneath at opacity 0). The CTA
                    // posts .nustoNewPane, which AppModel routes to
                    // splitFocusedRight — `paneTree.splitRight` reseeds the empty
                    // tree with the new pane (see PaneTree.reseedRoot).
                    if ws.activeTab?.paneTree.isEmpty ?? true {
                        EmptyWorkspaceView(onNewPane: {
                            appModel.workspaces.reseedEmptyTree(in: ws.id)
                        })
                    }
                }
                // P3.7: the opacity flip on tab switch must NOT animate — no
                // 0.18s crossfade of two terminal surfaces. Inner
                // `.animation(value:)` modifiers (pane bars etc.) still win for
                // their own values; this only strips the ambient animation the
                // container below injects on activeTabId change.
                .transaction { $0.animation = nil }
                // No fill — share the window's translucent backdrop directly, same as
                // the pinned sidebar (see SidebarShell.sidebarBackground). The outline's
                // top hairline yields a gap under the active spot (extended over the
                // skirt arcs) so spot + card read as one surface (P2.3). The gap slides
                // with the spot during the 0.18s animation via PaneCardOutline's
                // animatableData (P2.9). Border opacity is 0.04 in both modes (P2.8).
                .clipShape(Self.paneCardShape(topLeadingRadius: Self.topLeadingCardCorner(activeIndex: activeIdx)))
                .overlay(
                    PaneCardOutline(cornerRadius: Self.surfaceCorner, gapRect: gapRect,
                                    topLeadingRadius: Self.topLeadingCardCorner(activeIndex: activeIdx))
                        .stroke(Color.white.opacity(0.04), lineWidth: 0.5)
                )
                // Match the tab strip's leading inset: the leftmost spot's
                // left edge then sits exactly on the card's left edge (one
                // continuous vertical seam — owner direction 2026-07-22).
                .padding(.leading, WorkspaceTabBar.floatingLeadingInset)
            }
            .animation(WorkspaceTabBarAnimation.standard, value: ws.activeTabId)
            .animation(WorkspaceTabBarAnimation.standard, value: ws.tabs.count)
        }
    }

    /// The pane card's top-hairline gap, in card coordinates (P2.3, P2.4).
    ///
    /// `spotFrame` must already be translated into card coordinates by the
    /// caller — the card is inset from the strip container by
    /// `WorkspaceTabBar.floatingLeadingInset`, so strip x − inset = card x.
    /// The gap spans the spot extended by the skirt radius on each side
    /// where a skirt is drawn (stroke-only skirts no longer cover the
    /// hairline there), then is translated by `scrollOffset` and clamped to
    /// the card (P2.10). `nil` when there is no active spot or the active
    /// tab is scrolled fully out of view — then the hairline runs
    /// full-width.
    static func cardGapRect(
        spotFrame: CGRect?,
        activeIndex: Int,
        tabCount: Int,
        containerWidth: CGFloat,
        scrollOffset: CGFloat
    ) -> CGRect? {
        guard let spotFrame else { return nil }
        let skirt = WorkspaceTabBarSpot.skirtRadius
        let lead = WorkspaceTabBar.showsLeadingSkirt(activeIndex: activeIndex) ? skirt : 0
        let trail = WorkspaceTabBar.showsTrailingSkirt(activeIndex: activeIndex, tabCount: tabCount) ? skirt : 0
        let lo = max(spotFrame.minX - lead - scrollOffset, 0)
        let hi = min(spotFrame.maxX + trail - scrollOffset, containerWidth)
        guard hi > lo else { return nil }
        return CGRect(x: lo, y: 0, width: hi - lo, height: 0)
    }

    /// The pane card's top-left corner: SQUARE when the active tab is the
    /// leftmost one (the spot's left edge then lands on a straight corner
    /// and the outline stays continuous), 12pt rounded otherwise. Owner
    /// direction 2026-07-22 — supersedes the P2.6 no-flattening rule for
    /// this corner only; all other corners stay 12pt.
    static func topLeadingCardCorner(activeIndex: Int?) -> CGFloat {
        activeIndex == 0 ? 0 : surfaceCorner
    }

    /// The pane card's clip shape: 12pt continuous corners, except the
    /// top-left one which follows `topLeadingCardCorner` (P2.6 as amended —
    /// the TL corner flattens while the leftmost tab is active).
    static func paneCardShape(topLeadingRadius: CGFloat) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: topLeadingRadius,
            bottomLeadingRadius: Self.surfaceCorner,
            bottomTrailingRadius: Self.surfaceCorner,
            topTrailingRadius: Self.surfaceCorner,
            style: .continuous
        )
    }

}
