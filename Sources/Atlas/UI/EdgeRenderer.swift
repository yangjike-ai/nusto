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
    /// IDs of the edges' endpoint that should be rendered at full
    /// strength. When empty, every edge renders normally; when populated,
    /// edges *not* touching one of these IDs are dimmed.
    let highlightAdjacentTo: Set<UUID>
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
                let highlightActive = !highlightAdjacentTo.isEmpty
                let highlighted = highlightAdjacentTo.contains(edge.from) ||
                                  highlightAdjacentTo.contains(edge.to)
                let dim = endpointDimmed || (highlightActive && !highlighted)

                var path = Path()
                path.move(to: p1)
                path.addLine(to: p2)

                let baseAlpha: Double
                let lineWidth: CGFloat
                let dash: [CGFloat]
                switch edge.kind {
                case .explicit:
                    baseAlpha = 0.18
                    lineWidth = 0.6
                    dash = []
                case .similarity:
                    baseAlpha = 0.10
                    lineWidth = 0.4
                    dash = [2.5, 3]
                }
                let alpha: Double = dim
                    ? baseAlpha * 0.25
                    : (highlighted ? min(1.0, baseAlpha * 3.5) : baseAlpha)
                let color = highlighted
                    ? Palette.cyan.opacity(alpha)
                    : Palette.foreground.opacity(alpha)
                ctx.stroke(path, with: .color(color),
                           style: StrokeStyle(lineWidth: lineWidth, dash: dash))
            }
        }
    }
}
