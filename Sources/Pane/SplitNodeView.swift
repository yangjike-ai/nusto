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
/// Body, gestures, and visuals are filled in in a follow-up commit. This
/// initial drop carries only the pure `clamp` helper so it can be unit-
/// tested independently of view rendering.
struct SplitNodeView: View {
    let splitId: UUID
    let direction: SplitDirection
    let modelRatio: Double
    let left: PaneNode
    let right: PaneNode
    let renderChild: (PaneNode) -> AnyView
    let onCommitRatio: (UUID, Double) -> Void

    var body: some View {
        // Body lands in the next commit; for now mirror the pre-existing
        // 50/50 layout so the view compiles and renders unchanged.
        GeometryReader { geo in
            if direction == .vertical {
                HStack(spacing: 1) {
                    renderChild(left).frame(maxWidth: .infinity)
                    Color.gray.opacity(0.04).frame(width: 1)
                    renderChild(right).frame(maxWidth: .infinity)
                }
            } else {
                VStack(spacing: 1) {
                    renderChild(left).frame(maxHeight: .infinity)
                    Color.gray.opacity(0.04).frame(height: 1)
                    renderChild(right).frame(maxHeight: .infinity)
                }
            }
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
