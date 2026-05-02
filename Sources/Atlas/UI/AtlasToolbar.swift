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

struct AtlasToolbar: View {
    @ObservedObject var store: MemoryStore
    @Binding var searchText: String
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Text("◢◤ MEMORY ATLAS")
                .font(Typography.sectionLabel)
                .foregroundColor(Palette.purpleClaude)
                .tracking(LetterSpacing.bigLabel)

            TextField("Search memories... (⌘F)", text: $searchText)
                .textFieldStyle(.plain)
                .font(Typography.body)
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.white.opacity(0.04))
                )
                .frame(maxWidth: 320)

            Toggle("similarity", isOn: $store.showSimilarityEdges)
                .toggleStyle(.button)

            Spacer()

            Button("⌘⇧M EXIT") { onClose() }
                .buttonStyle(.borderless)
                .foregroundColor(Palette.subtleText)
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(Color.black.opacity(0.3))
        .overlay(
            Rectangle().fill(Palette.cyan.opacity(0.3)).frame(height: 1),
            alignment: .bottom
        )
    }
}
