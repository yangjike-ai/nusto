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

/// Visual indicator that the pane is in keyboard copy mode (vim-style
/// h/j/k/l navigation + v/y selection). Color: amber #f59e0b — distinct
/// from the cyan focus glow and the red attention dot.
struct PaneCopyModeOverlay: View {
    var body: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 6)
                .stroke(amber.opacity(0.25), lineWidth: 1)
            HStack(spacing: 4) {
                Image(systemName: "rectangle.dashed")
                    .font(.system(size: 10))
                Text(String(localized: "pane.copyMode.indicator"))
                    .font(.system(size: 10, design: .monospaced).weight(.semibold))
                    .tracking(1.8)
            }
            .foregroundStyle(amber)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(amber.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .padding(.top, 6)
            .padding(.trailing, 8)
        }
        .allowsHitTesting(false)
    }

    private var amber: Color {
        Color(red: 0.96, green: 0.62, blue: 0.04)
    }
}
