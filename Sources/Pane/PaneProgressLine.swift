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

/// 1.5px progress line rendered above the pane footer. Cyan when running,
/// red when error, narrow center segment when indeterminate. Hidden at
/// idle.
struct PaneProgressLine: View {
    let state: PaneProgressState

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Color.clear
                if state.kind != .idle {
                    Capsule()
                        .fill(fillColor)
                        .frame(width: barWidth(in: geo))
                        .shadow(color: fillColor.opacity(0.5), radius: 2, x: 0, y: 0)
                }
            }
        }
        .frame(height: 1.5)
        .animation(.nustoBar, value: state.fraction)
        .animation(.nustoBar, value: state.kind)
    }

    private func barWidth(in geo: GeometryProxy) -> CGFloat {
        switch state.kind {
        case .idle: return 0
        case .running, .error: return geo.size.width * state.fraction
        case .indeterminate: return geo.size.width * 0.3
        }
    }

    private var fillColor: Color {
        switch state.kind {
        case .error:
            return Color(red: 0.94, green: 0.27, blue: 0.27) // red
        default:
            return Color(red: 0.13, green: 0.83, blue: 0.93) // cyan
        }
    }
}
