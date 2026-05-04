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

struct EdgeRenderer: View {
    let edges: [MemoryEdge]
    let positions: [UUID: CGPoint]
    let showSimilarity: Bool
    /// The single focused node id (selected or hovered). An edge is in the
    /// `selected` state only when one of its endpoints is exactly this id —
    /// not when an endpoint happens to be a neighbor of this id. The earlier
    /// "any node in 1-hop neighborhood" semantics produced an all-cyan
    /// graph in dense topologies because the neighborhood covered everything.
    let focusedNodeId: UUID?
    /// IDs that should be dimmed regardless (e.g. filtered out by search).
    let dimmedNodeIds: Set<UUID>

    var body: some View {
        Canvas { ctx, _ in
            for edge in edges {
                if edge.kind == .similarity && !showSimilarity { continue }
                guard let p1 = positions[edge.from],
                      let p2 = positions[edge.to] else { continue }

                let endpointDimmed =
                    dimmedNodeIds.contains(edge.from) ||
                    dimmedNodeIds.contains(edge.to)
                let highlightActive = focusedNodeId != nil
                let highlighted = focusedNodeId.map { id in
                    edge.from == id || edge.to == id
                } ?? false

                var path = Path()
                path.move(to: p1)
                path.addLine(to: p2)

                let dash: [CGFloat] = (edge.kind == .similarity) ? [2.5, 3] : []
                let baseLineWidth: CGFloat = (edge.kind == .explicit) ? 0.6 : 0.4

                // Three-state precedence: miss > selected > default.
                // - miss   : an endpoint is filtered out of the visible set.
                // - selected: a node is in focus and this edge is incident to it.
                //             cyan, strongest — the only state with an explicit accent.
                // - default: nothing's in focus, or this edge isn't adjacent to the
                //             focused node. Foreground tone, weakened so the focused
                //             cluster reads cleanly without losing the global graph
                //             structure entirely.
                let alpha: Double
                let color: Color
                let lineWidth: CGFloat
                if endpointDimmed {
                    alpha = (edge.kind == .explicit) ? 0.03 : 0.02
                    color = Palette.foreground.opacity(alpha)
                    lineWidth = baseLineWidth
                } else if highlightActive && highlighted {
                    alpha = (edge.kind == .explicit) ? 0.75 : 0.40
                    color = Palette.cyan.opacity(alpha)
                    lineWidth = 0.9
                } else {
                    alpha = (edge.kind == .explicit) ? 0.10 : 0.055
                    color = Palette.foreground.opacity(alpha)
                    lineWidth = baseLineWidth
                }

                ctx.stroke(path, with: .color(color),
                           style: StrokeStyle(lineWidth: lineWidth, dash: dash))
            }
        }
    }
}
