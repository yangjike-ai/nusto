// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.
//
// v2 note: this header is staged for the drag-tab-into-sidebar-group flow.
// In v1, ws.tabGroups is always empty so no SidebarTabGroupHeader ever
// renders. The render path is correct; it just has no data to display yet.

import SwiftUI

struct SidebarTabGroupHeader: View {
    let groupName: String
    let collapsed: Bool
    let childAttentionStates: [Bool]
    let onToggleCollapse: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            // Chevron occupies fixed width so labels line up. Visible only on hover.
            Group {
                if hovering {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 8, weight: .medium))
                        .foregroundColor(Color(white: 0.42))
                } else {
                    Color.clear
                }
            }
            .frame(width: 10, alignment: .center)

            Text(groupName.uppercased())
                .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                .tracking(1.6)
                .foregroundColor(Color(red: 0.31, green: 0.33, blue: 0.41))

            // Horizontal hairline filling remaining width.
            Rectangle()
                .fill(Color.white.opacity(0.04))
                .frame(height: 1)

            // Attention dot bubbles from collapsed children.
            if Self.shouldBubble(collapsed: collapsed, childAttentionStates: childAttentionStates) {
                Circle()
                    .fill(Color(red: 0.97, green: 0.46, blue: 0.55))
                    .frame(width: 5, height: 5)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.top, 8)
        .padding(.bottom, 3)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onToggleCollapse)
    }

    /// Pure decision: only collapsed groups bubble attention up to the header.
    /// When expanded, the child rows are visible and surface their own dots.
    static func shouldBubble(collapsed: Bool, childAttentionStates: [Bool]) -> Bool {
        collapsed && childAttentionStates.contains(true)
    }
}
