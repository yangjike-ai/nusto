// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

enum WorkspaceChromeMode: Equatable {
    case pinned
    case floating
}

struct WorkspaceTabBar: View {

    static let tabWidth: CGFloat = 160   // T3 will make this dynamic per available width
    static let stripHeight: CGFloat = 32
    static let spotHeight: CGFloat = 31
    static let floatingLeadingInset: CGFloat = 80  // clears traffic lights

    let workspace: Workspace
    let mode: WorkspaceChromeMode
    let aiRegistry: PaneAIRegistry  // share .shared singleton at call site
    let onSelectTab: (UUID) -> Void
    let onCloseTab:  (UUID) -> Void
    let onNewTab:    () -> Void

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            // Spot positioned over the active tab's column.
            if let activeIdx = activeTabIndex {
                WorkspaceTabBarSpot(
                    width: Self.tabWidth,
                    height: Self.spotHeight,
                    topLeadingRadius: topLeadingRadiusFor(activeIdx),
                    topTrailingRadius: topTrailingRadiusFor(activeIdx),
                    showsLeadingSkirt:  mode == .floating || activeIdx != 0,
                    showsTrailingSkirt: mode == .floating || activeIdx != workspace.tabs.count - 1
                )
                .offset(x: leadingInset + CGFloat(activeIdx) * Self.tabWidth, y: 1)
            }
            // Tab content (spot painted underneath).
            HStack(spacing: 0) {
                Spacer().frame(width: leadingInset)
                ForEach(Array(workspace.tabs.enumerated()), id: \.element.id) { idx, tab in
                    let isActive = tab.id == workspace.activeTabId
                    let hasAttention = !isActive && tab.paneTree.allPaneIds.contains { aiRegistry.hasAttention($0) }
                    HStack(spacing: 6) {
                        // Dot slot — 10pt fixed; visible only when attention
                        ZStack {
                            if hasAttention {
                                Circle()
                                    .fill(Color(red: 1.0, green: 0.32, blue: 0.32))
                                    .frame(width: 5, height: 5)
                                    .overlay(Circle().strokeBorder(Color.black.opacity(0.45), lineWidth: 0.5))
                            }
                        }
                        .frame(width: 10, height: 10)

                        // Name — .head truncation so paths read right-to-left
                        Text(tab.name)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        // ⌘N hint — drop when tab too narrow
                        if Self.tabWidth >= 90, let label = Self.shortcutLabel(forIndex: idx) {
                            Text(label)
                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                .foregroundColor(.white.opacity(0.45))
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(width: Self.tabWidth, height: Self.spotHeight)
                    .opacity(isActive ? 1.0 : 0.55)
                    .contentShape(Rectangle())
                    .onTapGesture { onSelectTab(tab.id) }
                }
                Button(action: onNewTab) {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .light))
                        .foregroundColor(Color(white: 0.55))
                        .frame(width: 32, height: Self.spotHeight)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 24) // right safe-area
            }
        }
        .frame(height: Self.stripHeight, alignment: .bottom)
        .animation(WorkspaceTabBarAnimation.standard, value: workspace.activeTabId)
        .animation(WorkspaceTabBarAnimation.standard, value: workspace.tabs.count)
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
