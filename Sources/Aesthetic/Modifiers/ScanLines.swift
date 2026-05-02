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

struct ScanLinesBackground: View {
    let opacity: Double

    init(opacity: Double = 0.014) {
        self.opacity = opacity
    }

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                let lineSpacing: CGFloat = 3
                var y: CGFloat = 0
                while y < size.height {
                    let rect = CGRect(x: 0, y: y, width: size.width, height: 1)
                    ctx.fill(Path(rect), with: .color(Palette.cyan.opacity(opacity)))
                    y += lineSpacing
                }
            }
        }
    }
}

extension View {
    func scanLines(opacity: Double = 0.014) -> some View {
        background(ScanLinesBackground(opacity: opacity))
    }
}
