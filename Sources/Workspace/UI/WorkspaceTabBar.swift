// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

enum WorkspaceChromeMode: Equatable {
    case pinned
    case floating
}

struct WorkspaceTabBar: View {

    static let stripHeight: CGFloat = 32
    static let spotHeight: CGFloat = 31
    static let floatingLeadingInset: CGFloat = 80  // clears traffic lights
    static let minTabWidth: CGFloat = 60
    static let maxTabWidth: CGFloat = 180

    /// Per-tab equal-share width within [minTabWidth, maxTabWidth].
    /// When tabs would all hit the min and still overflow, the caller
    /// (the View body) switches to gallery scroll mode and still
    /// uses minTabWidth (returned here).
    static func perTabWidth(availableWidth: CGFloat, tabCount: Int) -> CGFloat {
        guard tabCount > 0 else { return minTabWidth }
        let share = availableWidth / CGFloat(tabCount)
        return min(max(share, minTabWidth), maxTabWidth)
    }

    /// True iff even at minTabWidth the tabs would overflow the
    /// available width — in which case the View body wraps everything
    /// in a horizontal ScrollView with auto-center on the active tab.
    static func needsGalleryScroll(availableWidth: CGFloat, tabCount: Int) -> Bool {
        guard tabCount > 0 else { return false }
        return minTabWidth * CGFloat(tabCount) > availableWidth
    }

    let workspace: Workspace
    let mode: WorkspaceChromeMode
    @ObservedObject var aiRegistry: PaneAIRegistry  // share .shared singleton at call site
    let onSelectTab: (UUID) -> Void
    let onCloseTab:  (UUID) -> Void
    let onNewTab:    () -> Void
    let onRenameTab: (UUID, String) -> Void   // (tabId, newName)

    var body: some View {
        GeometryReader { geo in
            content(availableWidth: max(0, geo.size.width - leadingInset - 32 - 24))
        }
        .frame(height: Self.stripHeight, alignment: .bottom)
        .animation(WorkspaceTabBarAnimation.standard, value: workspace.activeTabId)
        .animation(WorkspaceTabBarAnimation.standard, value: workspace.tabs.count)
    }

    @ViewBuilder
    private func content(availableWidth: CGFloat) -> some View {
        let perTab = Self.perTabWidth(availableWidth: availableWidth, tabCount: workspace.tabs.count)
        let scrolls = Self.needsGalleryScroll(availableWidth: availableWidth, tabCount: workspace.tabs.count)

        if scrolls {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    tabZStack(perTab: perTab)
                }
                .onChange(of: workspace.activeTabId) { newId in
                    withAnimation(WorkspaceTabBarAnimation.standard) {
                        proxy.scrollTo(newId, anchor: .center)
                    }
                }
            }
        } else {
            tabZStack(perTab: perTab)
        }
    }

    @ViewBuilder
    private func tabZStack(perTab: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            if let activeIdx = activeTabIndex {
                WorkspaceTabBarSpot(
                    width: perTab,
                    height: Self.spotHeight,
                    topLeadingRadius: topLeadingRadiusFor(activeIdx),
                    topTrailingRadius: topTrailingRadiusFor(activeIdx),
                    showsLeadingSkirt:  mode == .floating || activeIdx != 0,
                    showsTrailingSkirt: mode == .floating || activeIdx != workspace.tabs.count - 1
                )
                .offset(x: leadingInset + CGFloat(activeIdx) * perTab, y: 1)
            }
            HStack(spacing: 0) {
                Spacer().frame(width: leadingInset)
                ForEach(Array(workspace.tabs.enumerated()), id: \.element.id) { idx, tab in
                    let isActive = tab.id == workspace.activeTabId
                    let hasAttention = !isActive && tab.paneTree.allPaneIds.contains { aiRegistry.hasAttention($0) }
                    WorkspaceTabBarCell(
                        tab: tab, idx: idx, perTab: perTab,
                        isActive: isActive, hasAttention: hasAttention,
                        onSelect: { onSelectTab(tab.id) },
                        onRename: { newName in onRenameTab(tab.id, newName) }
                    )
                    .id(tab.id)
                }
                Button(action: onNewTab) {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .light))
                        .foregroundColor(Color(white: 0.55))
                        .frame(width: 32, height: Self.spotHeight)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 24)
            }
        }
    }

    private var leadingInset: CGFloat {
        mode == .floating ? Self.floatingLeadingInset : 0
    }

    private var activeTabIndex: Int? {
        workspace.tabs.firstIndex(where: { $0.id == workspace.activeTabId })
    }

    /// Outer corner = 12pt; inner = 8pt. Leftmost active → TL outer (12);
    /// otherwise → TL inner (8). Mirror for TR.
    private func topLeadingRadiusFor(_ idx: Int) -> CGFloat {
        idx == 0 ? 12 : 8
    }

    private func topTrailingRadiusFor(_ idx: Int) -> CGFloat {
        idx == workspace.tabs.count - 1 ? 12 : 8
    }

    /// Name for a brand-new tab. Derived from the workspace's cwd
    /// (abbreviated to `~/…`), or `"tab"` if no cwd is set.
    /// Captured at creation time — subsequent `cd` in the shell does
    /// NOT update the tab name (per spec: 1-time snapshot).
    static func defaultTabName(for workspace: Workspace) -> String {
        guard let cwdURL = workspace.cwd else { return "tab" }
        let path = cwdURL.path
        let home = NSString(string: NSHomeDirectory()).expandingTildeInPath
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    /// Returns `"⌘1"`, `"⌘2"`, ..., `"⌘9"` for tab indices 0–8. nil for index 9+.
    /// Used as a small visual hint on the tab.
    static func shortcutLabel(forIndex idx: Int) -> String? {
        guard idx >= 0, idx < 9 else { return nil }
        return "⌘\(idx + 1)"
    }
}

private struct WorkspaceTabBarCell: View {
    let tab: WorkspaceTab
    let idx: Int
    let perTab: CGFloat
    let isActive: Bool
    let hasAttention: Bool
    let onSelect: () -> Void
    let onRename: (String) -> Void

    @StateObject private var renameVM: WorkspaceTabRenameVM
    @State private var lastTapAt: Date?

    private static let editGapWindow: TimeInterval = 0.45

    init(tab: WorkspaceTab, idx: Int, perTab: CGFloat, isActive: Bool, hasAttention: Bool,
         onSelect: @escaping () -> Void, onRename: @escaping (String) -> Void) {
        self.tab = tab
        self.idx = idx
        self.perTab = perTab
        self.isActive = isActive
        self.hasAttention = hasAttention
        self.onSelect = onSelect
        self.onRename = onRename
        _renameVM = StateObject(wrappedValue: WorkspaceTabRenameVM(initialName: tab.name))
    }

    var body: some View {
        HStack(spacing: 6) {
            // Attention dot
            ZStack {
                if hasAttention {
                    Circle()
                        .fill(Color(red: 1.0, green: 0.32, blue: 0.32))
                        .frame(width: 5, height: 5)
                        .overlay(Circle().strokeBorder(Color.black.opacity(0.45), lineWidth: 0.5))
                }
            }
            .frame(width: 10, height: 10)

            // Name OR rename field
            ZStack {
                if renameVM.isEditing {
                    TabRenameField(vm: renameVM, onCommit: { newName in
                        onRename(newName)
                    })
                } else {
                    Text(tab.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            // ⌘N hint when wide enough AND not renaming
            if !renameVM.isEditing, perTab >= 90, let label = WorkspaceTabBar.shortcutLabel(forIndex: idx) {
                Text(label)
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.45))
            }
        }
        .padding(.horizontal, 10)
        .frame(width: perTab, height: WorkspaceTabBar.spotHeight)
        .opacity(isActive ? 1.0 : 0.55)
        .contentShape(Rectangle())
        .onTapGesture {
            // Cadence-based rename trigger on second click on active tab
            let now = Date()
            if isActive, let last = lastTapAt, now.timeIntervalSince(last) < Self.editGapWindow {
                renameVM.startEditing(currentName: tab.name)
                lastTapAt = nil
            } else {
                // Only arm rename trigger when clicking a tab that's ALREADY active.
                // A first click on an inactive tab just selects; the second click
                // on the now-active tab (within the window) won't trigger rename
                // because lastTapAt is nil.
                if isActive {
                    lastTapAt = now
                } else {
                    lastTapAt = nil
                }
                onSelect()
            }
        }
        .contextMenu {
            Button(String(localized: "sidebar.workspace.menu.rename")) {
                renameVM.startEditing(currentName: tab.name)
            }
        }
    }
}
