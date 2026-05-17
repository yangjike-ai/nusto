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

struct WorkspaceTabRow: View {
    let workspace: Workspace
    let isActive: Bool
    let isIdle: Bool
    let reduceMotion: Bool
    let onSelect: () -> Void
    let onRename: (String) -> Void
    /// Invoked when the user picks "Close" from the row's context menu.
    /// The caller decides whether to close immediately or route through
    /// the AI-session confirmation dialog (AppModel does the latter).
    let onClose: () -> Void
    /// Invoked when the user picks "New Browser Pane" from the row's
    /// context menu. The caller spawns a browser pane next to this
    /// workspace's focused pane.
    let onNewBrowserPane: () -> Void
    /// Called when an AI subtitle row is plain-clicked. Receives the pane id;
    /// the caller is responsible for activating the workspace + focusing the pane.
    let onFocusPane: (UUID) -> Void
    /// Whether this workspace's subtitle list is collapsed (chevron points
    /// right). When true, `paneItems` are hidden.
    let isCollapsed: Bool
    /// Invoked when the chevron is clicked. The caller flips the collapsed
    /// state via `SidebarController.toggleCollapsed(_:)`.
    let onToggleCollapse: () -> Void

    /// Live AI session map per pane. Re-renders the subtitle list when the
    /// poller detects claude / codex starts or stops.
    @ObservedObject private var aiRegistry: PaneAIRegistry = .shared

    @StateObject private var renameVM: WorkspaceTabRenameVM
    @State private var lastTapAt: Date?

    /// Click cadence required to enter rename: a second click on an already-selected
    /// row within this many seconds switches the row to edit mode.
    private static let editGapWindow: TimeInterval = 0.45

    init(
        workspace: Workspace,
        isActive: Bool,
        isIdle: Bool,
        reduceMotion: Bool,
        onSelect: @escaping () -> Void,
        onRename: @escaping (String) -> Void,
        onClose: @escaping () -> Void = {},
        onNewBrowserPane: @escaping () -> Void = {},
        onFocusPane: @escaping (UUID) -> Void = { _ in },
        isCollapsed: Bool,
        onToggleCollapse: @escaping () -> Void
    ) {
        self.workspace = workspace
        self.isActive = isActive
        self.isIdle = isIdle
        self.reduceMotion = reduceMotion
        self.onSelect = onSelect
        self.onRename = onRename
        self.onClose = onClose
        self.onNewBrowserPane = onNewBrowserPane
        self.onFocusPane = onFocusPane
        self.isCollapsed = isCollapsed
        self.onToggleCollapse = onToggleCollapse
        _renameVM = StateObject(wrappedValue: WorkspaceTabRenameVM(initialName: workspace.name))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            tabRow
            // Subtitle rows: one per AI session in this workspace's pane
            // tree. Hidden when the workspace is collapsed. The registry
            // merges runtime detection (PaneAIPoller) with the pane's
            // persisted aiKind hint (demo seed).
            if !isCollapsed {
                ForEach(workspace.paneItems(using: aiRegistry)) { item in
                    PaneSubItemRow(
                        pane: item.pane,
                        aiKind: item.aiKind,
                        cwd: item.cwd,
                        isFocused: isActive && workspace.activeTab?.paneTree.focusedPaneId == item.pane.id,
                        isBusy: aiRegistry.isBusy(item.pane.id),
                        hasAttention: aiRegistry.hasAttention(item.pane.id),
                        reduceMotion: reduceMotion,
                        onFocus: { onFocusPane(item.pane.id) }
                    )
                }
            }
        }
    }

    private var tabRow: some View {
        HStack(spacing: 4) {
            Button(action: onToggleCollapse) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(Palette.subtleText.opacity(0.6))
                    .frame(width: 12, height: 12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            ZStack {
                if renameVM.isEditing {
                    TabRenameField(vm: renameVM, onCommit: { name in
                        onRename(name)
                    })
                    .transition(.opacity)
                } else {
                    Text(workspace.name)
                        .font(Typography.tabTitle)
                        .foregroundColor(titleColor)
                        .tracking(LetterSpacing.body)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .transition(.opacity)
                }
            }
            .animation(
                nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
                value: renameVM.isEditing
            )
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(minHeight: 34)
        .background(rowBackground)
        .overlay(alignment: .leading) {
            ZStack(alignment: .leading) {
                if isActive {
                    Capsule(style: .continuous)
                        .fill(Palette.cyan)
                        .frame(width: 3)
                        .padding(.vertical, 8)
                        .padding(.leading, 0)
                        .transition(.opacity)
                }
            }
            .animation(
                nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
                value: isActive
            )
        }
        .contentShape(Rectangle())
        .onTapGesture {
            handleTap()
        }
        .contextMenu {
            Button(String(localized: "sidebar.workspace.menu.rename")) { renameVM.startEditing(currentName: workspace.name) }
            Button(String(localized: "sidebar.workspace.menu.newBrowserPane")) { onNewBrowserPane() }
            Button(String(localized: "sidebar.workspace.menu.close"), role: .destructive) { onClose() }
        }
    }

    private func handleTap() {
        guard !renameVM.isEditing else { return }
        let now = Date()
        if !isActive {
            // Single click on inactive row: just select it.
            onSelect()
            lastTapAt = now
            return
        }
        // Already active: a second click within the window enters edit mode.
        if let last = lastTapAt, now.timeIntervalSince(last) < Self.editGapWindow {
            renameVM.startEditing(currentName: workspace.name)
            lastTapAt = nil
        } else {
            lastTapAt = now
        }
    }

    private var titleColor: Color {
        if isIdle { Palette.subtleText }
        else if isActive { .white }
        else { Palette.foreground }
    }

    @ViewBuilder
    private var rowBackground: some View {
        if isActive {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(0.06))
        } else {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.clear)
        }
    }
}
