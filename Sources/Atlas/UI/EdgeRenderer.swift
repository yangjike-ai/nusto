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

    var body: some View {
        Canvas { ctx, _ in
            for edge in edges {
                guard let p1 = positions[edge.from], let p2 = positions[edge.to] else { continue }
                if edge.kind == .similarity && !showSimilarity { continue }
                var path = Path()
                path.move(to: p1)
                path.addLine(to: p2)
                let color: Color
                let lineWidth: CGFloat
                let dash: [CGFloat]
                switch edge.kind {
                case .explicit:
                    color = Palette.cyan.opacity(0.45)
                    lineWidth = 0.8
                    dash = []
                case .similarity:
                    color = Palette.purpleClaude.opacity(0.30)
                    lineWidth = 0.5
                    dash = [3, 3]
                }
                ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, dash: dash))
            }
        }
    }
}
