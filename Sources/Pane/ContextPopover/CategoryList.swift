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

struct CategoryList: View {
    @ObservedObject var store: ContextInventoryStore
    let reduceMotion: Bool
    @Binding var allExpanded: Bool
    @State private var expanded: Set<ContextCategory> = []

    var body: some View {
        ScrollView {
            VStack(spacing: 3) {
                ForEach(ContextCategory.allCases, id: \.self) { cat in
                    let total = store.tokens(in: cat)
                    if total > 0 {
                        categoryHeader(cat, total: total)
                        if expanded.contains(cat) {
                            ForEach(store.items(in: cat)) { item in
                                InventoryRow(item: item, isCached: cachedFraction(for: cat) > 0.5)
                                    .padding(.leading, 12)
                                    .transition(.nustoBar)
                            }
                        }
                    }
                }
            }
            .animation(
                nustoAnimation(.nustoBar, reduceMotion: reduceMotion),
                value: expanded
            )
        }
        .onChange(of: allExpanded) { newValue in
            if newValue {
                expanded = Set(ContextCategory.allCases.filter { store.tokens(in: $0) > 0 })
            } else {
                expanded.removeAll()
            }
        }
    }

    private func categoryHeader(_ cat: ContextCategory, total: Int) -> some View {
        Button {
            if expanded.contains(cat) { expanded.remove(cat) } else { expanded.insert(cat) }
        } label: {
            HStack {
                Text(expanded.contains(cat) ? "▾" : "▸")
                    .foregroundColor(Palette.subtleText)
                Text(cat.label.uppercased())
                    .font(Typography.tag)
                    .foregroundColor(cat.color)
                    .tracking(LetterSpacing.tag)
                Text("· \(store.items(in: cat).count) items")
                    .font(Typography.body)
                    .foregroundColor(Palette.subtleText)
                Spacer()
                Text("\(total / 1000)k")
                    .font(Typography.body)
                    .foregroundColor(Palette.foreground)
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Color.white.opacity(0.02))
        }
        .buttonStyle(.plain)
    }

    private func cachedFraction(for cat: ContextCategory) -> Double {
        let items = store.items(in: cat)
        let total = items.reduce(0) { $0 + $1.tokenCount }
        let cached = items.reduce(0) { $0 + $1.cachedTokenCount }
        return total > 0 ? Double(cached) / Double(total) : 0
    }
}
