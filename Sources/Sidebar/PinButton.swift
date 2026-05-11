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

struct PinButton: View {
    let isPinned: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 3)
                    .fill(isPinned ? Palette.cyan.opacity(0.12) : Color.clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .strokeBorder(
                                isPinned ? Palette.cyan.opacity(0.40) : Color.white.opacity(0.06),
                                lineWidth: 1
                            )
                    )
                pinIcon
                    .frame(width: 13, height: 13)
                    .foregroundColor(isPinned ? Palette.cyan : Palette.subtleText)
            }
            .frame(width: 22, height: 22)
        }
        .buttonStyle(.plain)
        .help(isPinned
              ? String(localized: "sidebar.pin.pinned")
              : String(localized: "sidebar.pin.unpinned"))
    }

    private var pinIcon: some View {
        Canvas { ctx, size in
            let scale = size.width / 16.0

            let outer = CGRect(
                x: 2.5 * scale, y: 3 * scale,
                width: 11 * scale, height: 10 * scale
            )
            let outerRect = Path(roundedRect: outer, cornerSize: CGSize(width: 0.5 * scale, height: 0.5 * scale))
            ctx.stroke(outerRect, with: .color(.primary), lineWidth: 1.4)

            if isPinned {
                let inner = CGRect(
                    x: 2.5 * scale, y: 3 * scale,
                    width: 3.5 * scale, height: 10 * scale
                )
                ctx.fill(Path(inner), with: .color(.primary))
            } else {
                var path = Path()
                path.move(to: CGPoint(x: 6 * scale, y: 3 * scale))
                path.addLine(to: CGPoint(x: 6 * scale, y: 13 * scale))
                ctx.stroke(path, with: .color(.primary), lineWidth: 1.4)
            }
        }
    }
}
