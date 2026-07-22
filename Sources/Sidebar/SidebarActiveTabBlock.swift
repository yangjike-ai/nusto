// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

/// Rounded-8pt block grouping a workspace's ACTIVE tab with its pane
/// sub-rows (I4.3): one container holding the tab title row (rename
/// target) plus every `PaneSubItemRow` of that tab, so users read the
/// panes as belonging to the tab.
///
/// Emphasis (I4.4, revised): when this workspace is the globally active one
/// the block gets a cyan accent bar + a clearly visible cyan-tinted
/// background; a locally-active tab inside a background workspace renders
/// with NO fill and a dimmed title, so exactly one block in the sidebar
/// reads as "the current selection" instead of every workspace sporting
/// its own highlighted pill.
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
    let isGloballyActive: Bool
    /// `ws.activeTab?.paneTree.focusedPaneId` at the call site — combined
    /// with `isGloballyActive` to drive each row's `isFocused`.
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
         isGloballyActive: Bool,
         focusedPaneId: UUID?,
         aiRegistry: PaneAIRegistry,
         reduceMotion: Bool,
         onRenameTab: @escaping (String) -> Void,
         onCloseTab: @escaping () -> Void,
         onFocusPane: @escaping (UUID) -> Void) {
        self.tab = tab
        self.paneItems = paneItems
        self.isGloballyActive = isGloballyActive
        self.focusedPaneId = focusedPaneId
        self.reduceMotion = reduceMotion
        self.onRenameTab = onRenameTab
        self.onCloseTab = onCloseTab
        self.onFocusPane = onFocusPane
        _aiRegistry = ObservedObject(wrappedValue: aiRegistry)
        _renameVM = StateObject(wrappedValue: WorkspaceTabRenameVM(initialName: tab.name))
    }

    /// I4.4 emphasis decision.
    enum Emphasis: Equatable {
        case global, local
    }

    static func emphasis(isGloballyActive: Bool) -> Emphasis {
        isGloballyActive ? .global : .local
    }

    static func showsAccentBar(isGloballyActive: Bool) -> Bool {
        isGloballyActive
    }

    /// I4.8: no pane items (no active tab, or an emptied pane tree) means
    /// the hint row renders instead of pane sub-rows.
    static func showsEmptyHint(paneItems: [PaneItem]) -> Bool {
        paneItems.isEmpty
    }

    private var blockEmphasis: Emphasis {
        Self.emphasis(isGloballyActive: isGloballyActive)
    }

    private var blockBackground: Color {
        switch blockEmphasis {
        case .global:
            // rgba(82,210,255,0.12) — strong enough to read as THE
            // selection against unfilled background-workspace blocks.
            return Color(red: 82/255, green: 210/255, blue: 255/255, opacity: 0.12)
        case .local:
            // No fill: background workspaces must not render a second
            // "selected-looking" pill.
            return Color.clear
        }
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
                        isFocused: isGloballyActive && focusedPaneId == item.pane.id,
                        isBusy: aiRegistry.isBusy(item.pane.id),
                        hasAttention: aiRegistry.hasAttention(item.pane.id),
                        reduceMotion: reduceMotion,
                        onFocus: { onFocusPane(item.pane.id) }
                    )
                }
            }
        }
        // I4.6: the block contributes 10pt of the pane rows' old 38pt
        // leading indent; the rows themselves keep the remaining 28pt.
        .padding(.leading, 10)
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(blockBackground)
        )
        .overlay(alignment: .leading) {
            if Self.showsAccentBar(isGloballyActive: isGloballyActive) {
                Capsule(style: .continuous)
                    .fill(Palette.cyan)
                    .frame(width: 3)
                    .padding(.vertical, 6)
                    .transition(.opacity)
            }
        }
        .animation(
            nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
            value: isGloballyActive
        )
        .onHover { hovering = $0 }
    }

    /// Tab title row — the rename target for the active tab (I4 keeps
    /// double-click-to-rename on tab titles). No attention dot here: dots
    /// live on the pane chips inside the block (spec edge-case table).
    private var titleRow: some View {
        HStack(spacing: 7) {
            ZStack {
                if renameVM.isEditing {
                    TabRenameField(vm: renameVM, onCommit: { newName in
                        onRenameTab(newName)
                    })
                    .transition(.opacity)
                } else {
                    Text(tab.name)
                        .font(.system(size: 12.5, weight: .medium))
                        // Full white only for the globally active block;
                        // background workspaces dim to match their quiet,
                        // unfilled block.
                        .foregroundColor(blockEmphasis == .global ? .white : .white.opacity(0.7))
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
        .padding(.leading, 6)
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

    /// I4.8 placeholder. Sits where the pane rows would be (same 28pt
    /// leading they use) so the block keeps a sensible height.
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
