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

/// 1px hairline divider with an 8pt invisible hit area, a cyan glow
/// that fades in on hover/drag, and a resize cursor. Rendered as an
/// overlay positioned at the boundary inside `SplitNodeView`'s ZStack.
///
/// Visual style was confirmed in brainstorm (option C — cyan glow, line
/// itself static). The 1px line is `gray.opacity(0.04)` always; only
/// the glow reacts to interaction. Cursor is `resizeLeftRight` for
/// vertical splits and `resizeUpDown` for horizontal splits.
struct SplitDividerOverlay: View {
    let direction: SplitDirection
    /// Orthogonal dimension of the divider. For a vertical divider this
    /// is the full pane height (so the 1px line and the glow both span
    /// floor-to-ceiling). For a horizontal divider it is the full pane
    /// width. Required because Color/Gradient have no intrinsic size and
    /// would collapse to 0 inside a ZStack overlay otherwise.
    let span: CGFloat
    let isHovering: Bool
    let isDragging: Bool

    private static let hitWidth: CGFloat = 8

    var body: some View {
        ZStack {
            if isHovering || isDragging {
                glow.allowsHitTesting(false)
            }
            line.allowsHitTesting(false)
        }
        .frame(
            width:  direction == .vertical   ? Self.hitWidth : span,
            height: direction == .horizontal ? Self.hitWidth : span
        )
        .contentShape(Rectangle())
        // NSCursor.push/pop is global. Tear-down mid-hover (e.g. split
        // closed while the mouse is on it) leaves the cursor pushed —
        // the next non-divider hover pops it back. We deliberately do
        // NOT add .onDisappear { NSCursor.pop() } here: the design doc
        // risk register accepts this leak, and an .onDisappear cleanup
        // would double-pop on normal hover-out. See
        // docs/superpowers/specs/2026-05-08-resizable-pane-split-design.md
        .onHover { hovering in
            if hovering {
                (direction == .vertical
                    ? NSCursor.resizeLeftRight
                    : NSCursor.resizeUpDown).push()
            } else {
                NSCursor.pop()
            }
        }
    }

    private var line: some View {
        Color.gray.opacity(0.04)
            .frame(
                width:  direction == .vertical   ? 1    : span,
                height: direction == .horizontal ? 1    : span
            )
    }

    private var glow: some View {
        // Strengths chosen in brainstorm to read calm at hover (0.18) and
        // alive-but-not-loud during drag (0.32). Cyan token is the locked-
        // palette accent (Palette.cyan), matching SidebarShell's similar
        // [.clear, Palette.cyan.opacity(N), .clear] gradient pattern.
        let strength: Double = isDragging ? 0.32 : 0.18
        return LinearGradient(
            colors: [.clear, Palette.cyan.opacity(strength), .clear],
            startPoint: direction == .vertical ? .leading  : .top,
            endPoint:   direction == .vertical ? .trailing : .bottom
        )
    }
}
