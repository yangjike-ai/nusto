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

struct CornerBrackets: ViewModifier {
    let color: Color
    let length: CGFloat
    let lineWidth: CGFloat

    init(color: Color = Palette.cyan.opacity(0.30),
         length: CGFloat = 12,
         lineWidth: CGFloat = 1) {
        self.color = color
        self.length = length
        self.lineWidth = lineWidth
    }

    func body(content: Content) -> some View {
        content.overlay(alignment: .topLeading) {
            Path { p in
                p.move(to: CGPoint(x: 0, y: length))
                p.addLine(to: .zero)
                p.addLine(to: CGPoint(x: length, y: 0))
            }
            .stroke(color, lineWidth: lineWidth)
            .frame(width: length, height: length)
        }
        .overlay(alignment: .topTrailing) {
            Path { p in
                p.move(to: CGPoint(x: 0, y: 0))
                p.addLine(to: CGPoint(x: length, y: 0))
                p.addLine(to: CGPoint(x: length, y: length))
            }
            .stroke(color, lineWidth: lineWidth)
            .frame(width: length, height: length)
        }
    }
}

extension View {
    func cornerBrackets(color: Color = Palette.cyan.opacity(0.30)) -> some View {
        modifier(CornerBrackets(color: color))
    }
}
