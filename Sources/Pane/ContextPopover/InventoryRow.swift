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

struct InventoryRow: View {
    let item: ContextItem
    let isCached: Bool

    var body: some View {
        HStack(spacing: 8) {
            LetterformTag(item.category.label.uppercased(),
                          color: item.category.color, style: .chip)
                .frame(width: 60, alignment: .leading)
            Text(item.displayName)
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
                .lineLimit(1).truncationMode(.tail)
            Spacer()
            Text("\(item.tokenCount / 1000)k")
                .font(Typography.body)
                .foregroundColor(isCached ? Palette.success : Palette.subtleText)
                .frame(width: 50, alignment: .trailing)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(
            Color.white.opacity(0.02)
                .overlay(
                    Rectangle()
                        .fill(item.category.color)
                        .frame(width: 2)
                        .frame(maxHeight: .infinity, alignment: .leading),
                    alignment: .leading
                )
        )
        .opacity(isCached ? 0.45 : 1.0)
    }
}
