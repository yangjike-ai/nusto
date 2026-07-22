// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

/// Rounded block grouping the SELECTED workspace's ACTIVE tab with its
/// pane sub-rows: one container holding the tab title row (rename target)
/// plus every `PaneSubItemRow` of that tab, so users read the panes as
/// belonging to the tab.
///
/// Card design (2026-07): the block renders ONLY for the globally active
/// workspace's active tab — background workspaces show all their tabs as
/// plain rows. Emphasis therefore no longer lives here: the workspace
/// card's cyan border marks the selected workspace, and this block is
/// just a quiet neutral pill marking the selected tab inside it (the
/// owner asked for tab-level selection to stay subtle — no accent bar,
/// no tint color).
///
/// Empty state (I4.8): when the tab has no panes, an italic hint row
/// renders where the pane rows would be.
///
/// Per-pane close / ⌘-click reveal / copy-URL stay inside
/// `PaneSubItemRow` (it owns those via `AppModel` + `NSEvent` today), so
/// this block only forwards focus, tab rename, and tab close.
struct SidebarActiveTabBlock: View {
    let tab: WorkspaceTab
    let paneItems: [PaneItem]
    /// Leading type icon for the title row (same resolver as inactive rows).
    let icon: TabIconKind
    /// `ws.activeTab?.paneTree.focusedPaneId` at the call site — drives
    /// each pane row's `isFocused`.
    let focusedPaneId: UUID?
    @ObservedObject var aiRegistry: PaneAIRegistry  // share .shared singleton at call site
    let reduceMotion: Bool
    let onRenameTab: (String) -> Void
    let onCloseTab: () -> Void
    let onFocusPane: (UUID) -> Void

    @StateObject private var renameVM: WorkspaceTabRenameVM
    @State private var hovering = false
    @State private var lastTapAt: Date?

    /// Same 0.45s double-click cadence as the other rename targets.
    private static let editGapWindow: TimeInterval = 0.45

    init(tab: WorkspaceTab,
         paneItems: [PaneItem],
         icon: TabIconKind,
         focusedPaneId: UUID?,
         aiRegistry: PaneAIRegistry,
         reduceMotion: Bool,
         onRenameTab: @escaping (String) -> Void,
         onCloseTab: @escaping () -> Void,
         onFocusPane: @escaping (UUID) -> Void) {
        self.tab = tab
        self.paneItems = paneItems
        self.icon = icon
        self.focusedPaneId = focusedPaneId
        self.reduceMotion = reduceMotion
        self.onRenameTab = onRenameTab
        self.onCloseTab = onCloseTab
        self.onFocusPane = onFocusPane
        _aiRegistry = ObservedObject(wrappedValue: aiRegistry)
        _renameVM = StateObject(wrappedValue: WorkspaceTabRenameVM(initialName: tab.name))
    }

    /// I4.8: no pane items (no active tab, or an emptied pane tree) means
    /// the hint row renders instead of pane sub-rows.
    static func showsEmptyHint(paneItems: [PaneItem]) -> Bool {
        paneItems.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            titleRow
            if Self.showsEmptyHint(paneItems: paneItems) {
                emptyHintRow
            } else {
                ForEach(paneItems) { item in
                    PaneSubItemRow(
                        pane: item.pane,
                        aiKind: item.aiKind,
                        cwd: item.cwd,
                        isFocused: focusedPaneId == item.pane.id,
                        isBusy: aiRegistry.isBusy(item.pane.id),
                        hasAttention: aiRegistry.hasAttention(item.pane.id),
                        reduceMotion: reduceMotion,
                        onFocus: { onFocusPane(item.pane.id) }
                    )
                }
            }
        }
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                // Neutral pill: the selected-tab marker inside the already
                // highlighted workspace card.
                .fill(Color.white.opacity(0.07))
        )
        .onHover { hovering = $0 }
    }

    /// Tab title row — type icon + name; the rename target for the active
    /// tab (I4 keeps double-click-to-rename on tab titles). No attention
    /// dot here: dots live on the pane chips inside the block.
    private var titleRow: some View {
        HStack(spacing: 7) {
            TabTypeIcon(kind: icon)
            ZStack {
                if renameVM.isEditing {
                    TabRenameField(vm: renameVM, onCommit: { newName in
                        onRenameTab(newName)
                    })
                    .transition(.opacity)
                } else {
                    Text(tab.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transition(.opacity)
                }
            }
            .animation(
                nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
                value: renameVM.isEditing
            )
            Spacer(minLength: 0)
            if hovering, !renameVM.isEditing {
                Button(action: onCloseTab) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundColor(Color(white: 0.45))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .onTapGesture { handleTitleTap() }
        .contextMenu {
            Button(String(localized: "sidebar.workspace.menu.rename")) {
                renameVM.startEditing(currentName: tab.name)
            }
            Button(String(localized: "sidebar.workspace.menu.close"), role: .destructive) {
                onCloseTab()
            }
        }
    }

    /// The tab is already active, so a lone click on the title does
    /// nothing but arm the cadence; a second click within the window
    /// enters rename.
    private func handleTitleTap() {
        guard !renameVM.isEditing else { return }
        let now = Date()
        if let last = lastTapAt, now.timeIntervalSince(last) < Self.editGapWindow {
            renameVM.startEditing(currentName: tab.name)
            lastTapAt = nil
        } else {
            lastTapAt = now
        }
    }

    /// I4.8 placeholder. Sits where the pane rows would be (same leading
    /// they use) so the block keeps a sensible height.
    private var emptyHintRow: some View {
        Text(String(localized: "sidebar.workspace.emptyHint"))
            .font(.system(size: 11).italic())
            .foregroundColor(Palette.subtleText)
            .lineLimit(1)
            .padding(.leading, 28)
            .padding(.trailing, 12)
            .padding(.vertical, 6)
    }
}
