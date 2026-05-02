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
    let onTap: () -> Void
    let onDoubleTap: () -> Void

    var size: CGFloat {
        let log = log2(Double(max(100, node.charCount)))
        return CGFloat(min(14, max(4, log * 0.7)))
    }

    var brightness: Double {
        // 7-day hit count → brightness 0.4...1.0
        let cap = 30.0
        let frac = min(1.0, Double(node.hitCount) / cap)
        return 0.4 + frac * 0.6
    }

    var body: some View {
        ZStack {
            if isSelected {
                Circle()
                    .strokeBorder(Palette.cyan, lineWidth: 1.2)
                    .frame(width: size * 2.2, height: size * 2.2)
            }
            if node.pinned {
                Circle()
                    .strokeBorder(.white, lineWidth: 0.6)
                    .frame(width: size * 1.6, height: size * 1.6)
            }
            Circle()
                .fill(node.source.color.opacity(brightness))
                .frame(width: size * 2, height: size * 2)
        }
        .position(position)
        .onTapGesture(count: 2) { onDoubleTap() }
        .onTapGesture { onTap() }
    }
}
