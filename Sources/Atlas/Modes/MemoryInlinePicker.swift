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

@MainActor
final class MemoryInlinePickerController: ObservableObject {
    @Published var isVisible: Bool = false
    @Published var query: String = ""

    func handleInputChange(_ input: String, cursorPosition: Int, in store: MemoryStore) -> InlineMatch? {
        // Look back from cursor for `@memory ` trigger
        guard cursorPosition <= input.count else { return nil }
        let prefix = String(input.prefix(cursorPosition))
        guard let triggerRange = prefix.range(of: "@memory ", options: .backwards) else {
            isVisible = false
            return nil
        }
        let queryStart = triggerRange.upperBound
        let queryStr = String(prefix[queryStart...])
        // If the user typed a space/newline, dismiss
        if queryStr.contains(" ") || queryStr.contains("\n") {
            isVisible = false
            return nil
        }
        self.query = queryStr
        self.isVisible = true
        return InlineMatch(triggerStart: triggerRange.lowerBound, queryStart: queryStart, query: queryStr)
    }

    struct InlineMatch {
        let triggerStart: String.Index
        let queryStart: String.Index
        let query: String
    }
}

struct MemoryInlinePickerView: View {
    @ObservedObject var controller: MemoryInlinePickerController
    @ObservedObject var store: MemoryStore
    let anchor: CGPoint
    let onPick: (MemoryNode) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("memory · matching \"\(controller.query)\"")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .padding(8)

            let hits = MemoryPaletteRouter.search(query: controller.query, in: store)
            ForEach(hits.prefix(5)) { hit in
                Button {
                    onPick(hit.node)
                } label: {
                    HStack {
                        LetterformTag(hit.node.source.label.uppercased(),
                                       color: hit.node.source.color, style: .chip)
                        Text(hit.node.displayName)
                            .foregroundColor(Palette.foreground)
                        Spacer()
                        Text(idShort(hit.node.id))
                            .font(Typography.tag)
                            .foregroundColor(Palette.subtleText)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: 280)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Palette.background.opacity(0.96))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Palette.cyan.opacity(0.3), lineWidth: 1)
                )
        )
        .position(anchor)
    }

    private func idShort(_ id: UUID) -> String {
        String(id.uuidString.prefix(7))
    }
}
