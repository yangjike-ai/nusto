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

struct HistorySparkline: View {
    @ObservedObject var recorder: ContextHistoryRecorder

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                let samples = recorder.samples
                guard samples.count >= 2 else { return }

                let xStep = size.width / CGFloat(max(1, samples.count - 1))
                var path = Path()
                var fillPath = Path()
                fillPath.move(to: CGPoint(x: 0, y: size.height))

                for (i, s) in samples.enumerated() {
                    let x = CGFloat(i) * xStep
                    let y = size.height - size.height * CGFloat(s.fillPercent) / 100.0
                    if i == 0 {
                        path.move(to: CGPoint(x: x, y: y))
                    } else {
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                    fillPath.addLine(to: CGPoint(x: x, y: y))
                }
                fillPath.addLine(to: CGPoint(x: size.width, y: size.height))
                fillPath.closeSubpath()

                ctx.fill(fillPath, with: .color(Palette.purpleClaude.opacity(0.3)))
                ctx.stroke(path, with: .color(Palette.purpleClaude), lineWidth: 0.6)

                for (i, s) in samples.enumerated() where s.event == .clear {
                    let x = CGFloat(i) * xStep
                    var marker = Path()
                    marker.move(to: CGPoint(x: x, y: 0))
                    marker.addLine(to: CGPoint(x: x, y: size.height))
                    ctx.stroke(marker, with: .color(Palette.success), style: StrokeStyle(lineWidth: 0.6, dash: [2, 2]))
                }
            }
        }
        .frame(height: 24)
    }
}
