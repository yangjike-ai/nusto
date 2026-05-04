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
    @StateObject private var fgDetector = ForegroundProcessDetector()
    @State private var focusedAIKind: AICliKind = .none
    @State private var showAtlas = false
    @State private var showMemoryPicker = false
    @State private var showPalette = false
    @State private var saveSelectionText: String?
    @State private var fgTimer: Timer?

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
            if showMemoryPicker {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .onTapGesture { showMemoryPicker = false }
                    .zIndex(20)
                MemoryPickerSheet(
                    store: appModel.memoryStore,
                    onPick: { node in
                        showMemoryPicker = false
                        MemoryInjector.insert(node)
                    },
                    onCancel: { showMemoryPicker = false }
                )
                .zIndex(21)
            }
            if showPalette {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .onTapGesture { dismissPalette() }
                    .zIndex(30)
                PaletteHostView(host: appModel.paletteHost)
                    .padding(.top, 80)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .zIndex(31)
                    .onChange(of: appModel.paletteHost.isVisible) { vis in
                        if !vis { showPalette = false }
                    }
            }
            if let initial = saveSelectionText {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .onTapGesture { saveSelectionText = nil }
                    .zIndex(40)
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
                .zIndex(41)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nustoToggleAtlasFullMode)) { _ in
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
        .onAppear { startForegroundDetection() }
        .onDisappear { stopForegroundDetection() }
    }

    private func openPalette() {
        appModel.paletteHost.isVisible = true
        showPalette = true
    }

    private func dismissPalette() {
        appModel.paletteHost.reset()
        showPalette = false
    }

    private func startForegroundDetection() {
        guard fgTimer == nil else { return }
        // Initial sample so the drawer reflects current state immediately.
        focusedAIKind = fgDetector.detect()
        fgTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            Task { @MainActor in
                let kind = fgDetector.detect()
                if kind != focusedAIKind { focusedAIKind = kind }
            }
        }
    }

    private func stopForegroundDetection() {
        fgTimer?.invalidate()
        fgTimer = nil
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
                    onPaneFocus: { paneId in
                        appModel.workspaces.focusPane(paneId, in: workspace.id)
                    },
                    onTerminalReady: { pane, view in
                        appModel.remote.sessionRegistry.upsertTerminal(
                            RemoteTerminalHandle.live(paneId: pane.id, title: pane.title, view: view)
                        )
                    },
                    onTerminalRemoved: { paneId in
                        appModel.remote.sessionRegistry.removeTerminal(paneId: paneId)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.background)
                .clipShape(RoundedRectangle(cornerRadius: Self.surfaceCorner, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Self.surfaceCorner, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.04), lineWidth: 0.5)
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

    /// Floating sidebar layer for the unpinned state. Two layers:
    /// - an always-on 6 px hover strip on the left edge that opens the panel
    /// - the sidebar itself, which now owns its own hover region
    ///   (240 × full height — includes the visual's vertical inset gap)
    @ViewBuilder
    private var sidebarOverlayLayer: some View {
        if !sidebar.isPinned {
            ZStack(alignment: .leading) {
                Color.clear
                    .frame(width: Self.edgeTriggerWidth)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        guard hovering, !sidebar.isOverlayVisible else { return }
                        sidebar.hoverEntered()
                    }
                if sidebar.isOverlayVisible {
                    SidebarShell(controller: sidebar, workspaces: appModel.workspaces, isOverlay: true)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
            .frame(maxHeight: .infinity, alignment: .leading)
            .animation(.spring(response: 0.32, dampingFraction: 0.85), value: sidebar.isOverlayVisible)
        }
    }

    // focusedAIKind is driven by ForegroundProcessDetector (sysctl process-tree
    // scan, polled every 1s). Detection is process-wide, not per-pane —
    // ghostty doesn't expose per-surface PTY fds, so we can't attribute an
    // AI process to a specific pane. The drawer treats it as "an AI is
    // running somewhere in nusto", which is fine for V1.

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
