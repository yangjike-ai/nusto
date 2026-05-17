// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

enum WorkspaceChromeMode: Equatable {
    case pinned
    case floating
}

struct WorkspaceTabBar: View {

    static let tabWidth: CGFloat = 110
    static let stripHeight: CGFloat = 32
    static let spotHeight: CGFloat = 31
    static let floatingLeadingInset: CGFloat = 80  // clears traffic lights

    let workspace: Workspace
    let mode: WorkspaceChromeMode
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
            // Tab text (spot painted underneath).
            HStack(spacing: 0) {
                Spacer().frame(width: leadingInset)
                ForEach(Array(workspace.tabs.enumerated()), id: \.element.id) { idx, tab in
                    Text(tab.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(tab.id == workspace.activeTabId
                            ? .white
                            : Color(white: 0.32))
                        .frame(width: Self.tabWidth, height: Self.spotHeight)
                        .contentShape(Rectangle())
                        .onTapGesture { onSelectTab(tab.id) }
                }
                Button(action: onNewTab) {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .light))
                        .foregroundColor(Color(white: 0.30))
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
}
