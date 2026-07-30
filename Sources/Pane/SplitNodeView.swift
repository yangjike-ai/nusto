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

/// A single split node in `PaneTree`, rendered with a draggable divider
/// between its two children. Owns the live drag state in local `@State`
/// so dragging updates re-render only this subtree — they never travel
/// through `WorkspaceController.@Published`. On drag-end the final ratio
/// is committed upward via `onCommitRatio`.
///
/// Layout is a `GeometryReader` + `ZStack`: children are sized by ratio
/// against the GR's size, and `SplitDividerOverlay` sits on top at the
/// boundary with the gesture handlers. Double-tapping the divider commits
/// 0.5 to reset. The static `clamp` helper enforces the 100pt minimum on
/// both sides during drag.
struct SplitNodeView: View {
    let splitId: UUID
    let direction: SplitDirection
    let modelRatio: Double
    let left: PaneNode
    let right: PaneNode
    let renderChild: (PaneNode) -> AnyView
    let onCommitRatio: (UUID, Double) -> Void

    @State private var dragRatio: Double? = nil
    @State private var isHovering: Bool = false

    private var effectiveRatio: Double { dragRatio ?? modelRatio }
    private var isDragging: Bool { dragRatio != nil }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                container(geo: geo)
                SplitDividerOverlay(
                    direction: direction,
                    span: direction == .vertical ? geo.size.height : geo.size.width,
                    isHovering: isHovering,
                    isDragging: isDragging
                )
                .position(dividerCenter(in: geo))
                // minimumDistance: 1 lets a true tap (no movement) bypass
                // DragGesture so the double-tap reset stays resolvable.
                .gesture(dragGesture(geo: geo))
                .onTapGesture(count: 2) {
                    onCommitRatio(splitId, 0.5)
                }
                .onHover { isHovering = $0 }
            }
        }
    }

    @ViewBuilder
    private func container(geo: GeometryProxy) -> some View {
        if direction == .vertical {
            HStack(spacing: 0) {
                renderChild(left).frame(width: geo.size.width * effectiveRatio)
                renderChild(right).frame(width: geo.size.width * (1 - effectiveRatio))
            }
        } else {
            VStack(spacing: 0) {
                renderChild(left).frame(height: geo.size.height * effectiveRatio)
                renderChild(right).frame(height: geo.size.height * (1 - effectiveRatio))
            }
        }
    }

    private func dividerCenter(in geo: GeometryProxy) -> CGPoint {
        if direction == .vertical {
            return CGPoint(x: geo.size.width * effectiveRatio, y: geo.size.height / 2)
        } else {
            return CGPoint(x: geo.size.width / 2, y: geo.size.height * effectiveRatio)
        }
    }

    private func dragGesture(geo: GeometryProxy) -> some Gesture {
        // The gesture is attached to the 8pt-wide divider overlay, so
        // `value.location` is in the OVERLAY's local space (0..8) — not
        // useful for computing a ratio. We use `value.translation`
        // (delta since drag start) and add it to `modelRatio` (the
        // divider's position when the drag began). modelRatio doesn't
        // change during the drag because we only mutate the local
        // dragRatio @State — so this formula tracks the drag correctly
        // from start to end.
        DragGesture(minimumDistance: 1, coordinateSpace: .local)
            .onChanged { value in
                let total = direction == .vertical ? geo.size.width : geo.size.height
                let delta = direction == .vertical ? value.translation.width : value.translation.height
                let newRatio = modelRatio + Double(delta) / Double(total)
                dragRatio = Self.clamp(raw: newRatio, total: total)
            }
            .onEnded { _ in
                if let final = dragRatio {
                    onCommitRatio(splitId, final)
                }
                dragRatio = nil
            }
    }

    /// Pure mapping from raw ratio (mouse position / container size) to
    /// a ratio that respects a 100pt minimum on both sides. When the
    /// container itself is smaller than 200pt the clamp range collapses
    /// to a single point and we return 0.5 — drags effectively do
    /// nothing in that degenerate case.
    static func clamp(raw: Double, total: CGFloat) -> Double {
        let minPt: CGFloat = 100
        if total < minPt * 2 {
            return 0.5
        }
        let lo = Double(minPt / total)
        let hi = 1.0 - lo
        return min(max(raw, lo), hi)
    }
}
