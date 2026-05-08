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

/// 1px line divider rendered with an 8pt invisible hit area and a
/// resize cursor. The line itself is the entire visual reaction:
/// idle is a near-invisible `Color.white.opacity(0.06)`, hover
/// brightens it achromatically to `Color.white.opacity(0.22)`, and
/// drag tints it with `Palette.cyan` plus a soft shadow so the line
/// appears to glow without a separate halo layer (a wide gradient
/// column read as cheap on dark terminal backgrounds).
///
/// Cyan is reserved for the active-drag state where the color carries
/// meaning ("the user is operating"). Hover is monochromatic so the
/// divider doesn't shout for attention. State transitions animate at
/// 180ms easeInOut to avoid snapping. Cursor is `resizeLeftRight` for
/// vertical splits and `resizeUpDown` for horizontal splits.
struct SplitDividerOverlay: View {
    let direction: SplitDirection
    /// Orthogonal dimension of the divider. For a vertical divider this
    /// is the full pane height (so the 1px line spans floor-to-ceiling).
    /// For a horizontal divider it is the full pane width. Required
    /// because Color has no intrinsic size and would collapse to 0
    /// inside the layout otherwise.
    let span: CGFloat
    let isHovering: Bool
    let isDragging: Bool

    private static let hitWidth: CGFloat = 8

    var body: some View {
        // The 8pt frame paints nothing; it only exists for cursor +
        // gesture capture via .contentShape. The 1px line sits centered
        // inside it (default .frame alignment).
        line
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
        lineColor
            .frame(
                width:  direction == .vertical   ? 1 : span,
                height: direction == .horizontal ? 1 : span
            )
            .shadow(color: shadowColor, radius: 3)
            .animation(.easeInOut(duration: 0.18), value: isHovering)
            .animation(.easeInOut(duration: 0.18), value: isDragging)
            .allowsHitTesting(false)
    }

    private var lineColor: Color {
        if isDragging {
            return Palette.cyan.opacity(0.55)
        } else if isHovering {
            return Color.white.opacity(0.22)
        } else {
            return Color.white.opacity(0.06)
        }
    }

    private var shadowColor: Color {
        isDragging ? Palette.cyan.opacity(0.35) : .clear
    }
}
