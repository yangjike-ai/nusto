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

struct NodeView: View {
    let node: MemoryNode
    let position: CGPoint
    let isSelected: Bool
    /// Set when the user is hovering over this exact node.
    let isHovered: Bool
    /// Set when this node is a one-step neighbour of the hovered/selected node.
    let isNeighbour: Bool
    /// Search/filter dim — non-matching nodes drop to ~15 % opacity.
    let isDimmed: Bool
    /// User has dragged this node into place — we draw a small indicator
    /// ring so they remember it's been taken out of the simulation.
    let isPinnedByDrag: Bool
    let onTap: () -> Void
    let onDoubleTap: () -> Void
    /// Drag callbacks. `dragChanged` fires repeatedly during the drag
    /// with the cumulative viewport-space translation; `dragEnded` fires
    /// once on release.
    var onDragChanged: (CGSize) -> Void = { _ in }
    var onDragEnded: () -> Void = {}

    /// Radius scales with degree — passed in by the parent so we don't
    /// have to recompute it for every node. Hub nodes get a visible bump.
    let degree: Int

    /// Final rendered radius. Tightened from the previous 4–14 range to
    /// 2–6 to match the Obsidian aesthetic; hub nodes still pop because
    /// they get the +degree term.
    private var radius: CGFloat {
        let base: CGFloat = 2.5
        let deg = CGFloat(min(degree, 12))
        return base + deg * 0.35
    }

    /// Default node fill is a uniform white-ish — source colour only
    /// surfaces when this node (or one of its neighbours) is the user's
    /// focus. This is the Q1=C "hover reveal" mode.
    private var fillColor: Color {
        let highlight = isSelected || isHovered || isNeighbour
        let base: Color = highlight ? node.source.color : Palette.foreground
        let alpha: Double = isDimmed ? 0.15 : (highlight ? 1.0 : 0.7)
        return base.opacity(alpha)
    }

    var body: some View {
        ZStack {
            if isSelected || isHovered {
                Circle()
                    .strokeBorder(Palette.cyan.opacity(0.85), lineWidth: 1.0)
                    .frame(width: radius * 4 + 4, height: radius * 4 + 4)
            }
            if isPinnedByDrag {
                // Faint dashed ring marks user-pinned nodes — distinct
                // from the solid cyan selection ring above.
                Circle()
                    .strokeBorder(
                        Palette.cyan.opacity(0.5),
                        style: StrokeStyle(lineWidth: 0.6, dash: [2, 2])
                    )
                    .frame(width: radius * 2 + 6, height: radius * 2 + 6)
            }
            Circle()
                .fill(fillColor)
                .frame(width: radius * 2, height: radius * 2)
        }
        .position(position)
        .gesture(
            // Drag wins over tap when motion exceeds a few pixels (default).
            // Below that threshold the tap fires; above, the drag callbacks
            // fire and SwiftUI suppresses the tap.
            DragGesture(minimumDistance: 3)
                .onChanged { g in onDragChanged(g.translation) }
                .onEnded   { _ in onDragEnded() }
        )
        .onTapGesture(count: 2) { onDoubleTap() }
        .onTapGesture { onTap() }
    }
}
