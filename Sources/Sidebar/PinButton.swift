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

struct SidebarDensityButton: View {
    static let compactWidth: CGFloat = 60
    static let detailedWidth: CGFloat = 28
    static let compactHeight: CGFloat = 30
    static let detailedHeight: CGFloat = 28

    let density: SidebarDensity
    let action: () -> Void
    @State private var isHovered = false

    static func controlWidth(for density: SidebarDensity) -> CGFloat {
        density == .compact ? compactWidth : detailedWidth
    }

    static func controlHeight(for density: SidebarDensity) -> CGFloat {
        density == .compact ? compactHeight : detailedHeight
    }

    static func showsExpansionCue(for density: SidebarDensity) -> Bool {
        density == .compact
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(backgroundColor)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(
                                borderColor,
                                lineWidth: 1
                            )
                    )
                if Self.showsExpansionCue(for: density) {
                    HStack(spacing: 4) {
                        densityIcon
                            .frame(width: 15, height: 15)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 7.5, weight: .semibold))
                    }
                    .foregroundColor(compactIconColor)
                } else {
                    densityIcon
                        .frame(width: 15, height: 15)
                        .foregroundColor(Palette.cyan)
                }
            }
            .frame(
                width: Self.controlWidth(for: density),
                height: Self.controlHeight(for: density)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(density == .compact
              ? "Switch to detailed sidebar (⌘⇧B)"
              : "Switch to compact sidebar (⌘⇧B)")
        .accessibilityLabel(density == .compact
                            ? "Switch to detailed sidebar"
                            : "Switch to compact sidebar")
    }

    private var backgroundColor: Color {
        if density == .compact {
            return Color.white.opacity(isHovered ? 0.045 : 0.015)
        }
        return Palette.cyan.opacity(0.10)
    }

    private var borderColor: Color {
        if density == .compact {
            return isHovered
                ? Palette.cyan.opacity(0.22)
                : Color.white.opacity(0.12)
        }
        return Palette.cyan.opacity(0.32)
    }

    private var compactIconColor: Color {
        isHovered
            ? Palette.cyan.opacity(0.82)
            : Palette.subtleText.opacity(0.82)
    }

    /// Two sidebar silhouettes: the filled narrow rail indicates compact,
    /// the wider outlined rail indicates detailed. The glyph is drawn as
    /// vectors so it remains crisp at every backing scale.
    private var densityIcon: some View {
        Canvas { ctx, size in
            let scale = size.width / 16.0
            let outline = Path(roundedRect: CGRect(
                x: 1.5 * scale, y: 2.5 * scale,
                width: 13 * scale, height: 11 * scale
            ), cornerRadius: 1.2 * scale)
            ctx.stroke(outline, with: .color(.primary), lineWidth: 1.2 * scale)

            let dividerX = (density == .compact ? 5.0 : 8.5) * scale
            var divider = Path()
            divider.move(to: CGPoint(x: dividerX, y: 3 * scale))
            divider.addLine(to: CGPoint(x: dividerX, y: 13 * scale))
            ctx.stroke(divider, with: .color(.primary), lineWidth: 1.2 * scale)

            let rail = Path(roundedRect: CGRect(
                x: 2.6 * scale, y: 3.6 * scale,
                width: max(1.6 * scale, dividerX - 3.7 * scale),
                height: 8.8 * scale
            ), cornerRadius: 0.7 * scale)
            ctx.fill(
                rail,
                with: .color(.primary.opacity(density == .compact ? 0.85 : 0.35))
            )
        }
    }
}
