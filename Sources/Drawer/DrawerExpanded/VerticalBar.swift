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

struct VerticalBar: View {
    let fillPercent: Int

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .bottom) {
                Rectangle()
                    .fill(Color.white.opacity(0.04))
                    .frame(width: 6)
                    .overlay(
                        Rectangle()
                            .strokeBorder(Palette.cyan.opacity(0.15), lineWidth: 1)
                    )

                LinearGradient(
                    colors: [Palette.alertRed, Palette.purpleClaude, Palette.cyan],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(width: 4, height: 0)  // dynamic
                .frame(maxHeight: .infinity, alignment: .bottom)
                .mask(
                    GeometryReader { geo in
                        Rectangle()
                            .frame(height: geo.size.height * Double(fillPercent) / 100.0)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                )
            }
            .frame(width: 8)

            Text("\(fillPercent)")
                .font(Typography.drawerValue)
                .foregroundColor(Palette.purpleClaude)

            Text("% USED")
                .font(.system(size: 7, weight: .medium))
                .foregroundColor(Palette.subtleText)
                .tracking(1)
        }
        .frame(width: 28)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 2)
                .strokeBorder(Palette.cyan.opacity(0.15), lineWidth: 1)
        )
    }
}
