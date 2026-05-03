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
    @ObservedObject var filters: AtlasFilterState
    let onClose: () -> Void
    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack(spacing: 14) {
            Text("◢◤ MEMORY ATLAS")
                .font(Typography.sectionLabel)
                .foregroundColor(Palette.purpleClaude)
                .tracking(LetterSpacing.bigLabel)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundColor(Palette.subtleText)
                TextField("Search memories  (⌘F)", text: $filters.searchText)
                    .textFieldStyle(.plain)
                    .font(Typography.body)
                    .focused($searchFocused)
                if !filters.searchText.isEmpty {
                    Button {
                        filters.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(Palette.subtleText)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.white.opacity(0.04))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(searchFocused
                                ? Palette.cyan.opacity(0.6)
                                : Color.clear, lineWidth: 1)
                    )
            )
            .frame(maxWidth: 360)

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
        .background(
            // ⌘F focuses the search field. Hidden button binds the keyboard
            // shortcut without consuming layout space.
            Button("") { searchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
        )
    }
}
