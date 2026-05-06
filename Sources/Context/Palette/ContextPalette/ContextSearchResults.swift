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

struct ContextSearchResults: View {
    let hits: [ContextSearchHit]
    let onSelect: (ContextItem) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(hits) { hit in
                Button {
                    onSelect(hit.item)
                } label: {
                    HStack {
                        LetterformTag(hit.item.category.label.uppercased(),
                                       color: hit.item.category.color, style: .chip)
                        Text(hit.item.displayName)
                            .font(Typography.body)
                            .foregroundColor(Palette.foreground)
                        Spacer()
                        Text("\(hit.item.tokenCount / 1000)k")
                            .font(Typography.body)
                            .foregroundColor(Palette.subtleText)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
