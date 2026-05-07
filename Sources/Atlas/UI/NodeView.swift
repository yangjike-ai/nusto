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
    /// Hover entry/exit. Owned by the parent (AtlasGraphView) so it can
    /// pick a single hovered node out of the ForEach. Applying `.onHover`
    /// from the outside (after `.position`) was unreliable — SwiftUI
    /// would sometimes route hover to a different positioned sibling
    /// because `.position` flattens layout bounds.
    var onHoverChanged: (Bool) -> Void = { _ in }

    /// Radius scales with degree — passed in by the parent so we don't
    /// have to recompute it for every node. Hub nodes get a visible bump.
    let degree: Int

    /// First-load reveal: 0 = at `revealCenter` (collapsed), 1 = at the
    /// actual layout `position`. Driven by AtlasFullMode's state machine
    /// so all nodes interpolate together. Default 1 keeps existing call
    /// sites (steady-state rendering) unchanged.
    var revealProgress: Double = 1
    /// The center point each node "flies out from" during reveal.
    /// Defaults to .zero; AtlasGraphView overrides with the viewport
    /// center via GeometryReader.
    var revealCenter: CGPoint = .zero

    /// Position the node should actually render at this frame. While
    /// `revealProgress` < 1 the node is interpolated between the center
    /// and its final layout point, giving the "fly out from origin"
    /// effect after the orbital loading collapses.
    private var displayPosition: CGPoint {
        if revealProgress >= 1 { return position }
        let t = max(0, revealProgress)
        return CGPoint(
            x: revealCenter.x + (position.x - revealCenter.x) * t,
            y: revealCenter.y + (position.y - revealCenter.y) * t
        )
    }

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
        // Hit area is tight to visual size (16pt min). The earlier 22pt
        // value caused two regressions: (a) the hit halo bled into empty
        // space between nodes, so a "stuck" hover state was reported when
        // the cursor wasn't actually over a node; (b) hovering a node
        // gave no obvious visual feedback for already-bright neighbour
        // nodes. The smaller halo plus the new subtle hover ring fixes
        // both — hover now clearly tracks where the cursor actually is.
        let visualMax = max(radius * 4 + 4, radius * 2 + 6)
        let hitDiameter = max(16, visualMax)

        return ZStack {
            // Selected gets the strong solid ring. Hovered (when not
            // also selected) gets a thinner, dimmer ring — clearly
            // subordinate so the user can tell hover from select at a
            // glance, without the earlier "two nodes look picked" bug.
            if isSelected {
                Circle()
                    .strokeBorder(Palette.cyan.opacity(0.85), lineWidth: 1.0)
                    .frame(width: radius * 4 + 4, height: radius * 4 + 4)
            } else if isHovered {
                Circle()
                    .strokeBorder(Palette.cyan.opacity(0.35), lineWidth: 0.6)
                    .frame(width: radius * 4, height: radius * 4)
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
        .frame(width: hitDiameter, height: hitDiameter)
        .contentShape(Circle())
        // Hover handler is bound INSIDE NodeView's modifier chain, before
        // `.position`. The outer-position chain version had the bug
        // described above the body — kept here so the hit area is the
        // same Circle that `.contentShape` defines.
        .onHover { onHoverChanged($0) }
        .opacity(revealProgress)
        .position(displayPosition)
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
