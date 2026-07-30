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
    /// Per-category expansion state. Membership = "show ALL items in this
    /// category"; absence = "show only the top `defaultVisibleItemCount`
    /// by token count desc". The previous "completely hidden" state was
    /// dropped — every visible category now always shows at least its
    /// heaviest items so the popover is informative the moment it opens.
    @State private var expanded: Set<ContextCategory> = []

    /// How many items each category shows by default (sorted by token
    /// count desc). Hard-coded for now; tweak here if the popover gets
    /// significantly taller in a future polish pass.
    private static let defaultVisibleItemCount = 3

    var body: some View {
        ScrollView {
            VStack(spacing: 1) {
                ForEach(ContextCategory.allCases, id: \.self) { cat in
                    let total = store.tokens(in: cat)
                    if total > 0 {
                        let sorted = sortedItems(in: cat)
                        let isExpanded = expanded.contains(cat)
                        let visibleItems = isExpanded
                            ? sorted
                            : Array(sorted.prefix(Self.defaultVisibleItemCount))
                        let hiddenCount = max(0, sorted.count - Self.defaultVisibleItemCount)

                        categoryHeader(cat, total: total)
                        ForEach(visibleItems) { item in
                            InventoryRow(item: item, isCached: cachedFraction(for: cat) > 0.5)
                                .padding(.leading, 30)
                                .padding(.trailing, 14)
                                .transition(.nustoBar)
                        }
                        if hiddenCount > 0 {
                            moreButton(for: cat, hiddenCount: hiddenCount, isExpanded: isExpanded)
                        }
                    }
                }
                // Synthetic "Other" footer — closes the gap between the
                // API-reported total and our itemized sum (system prompt,
                // thinking blocks, tokenizer drift). Non-expandable since
                // we have no items to drill into.
                let other = store.unaccountedTokens
                if other > 0 {
                    otherHeader(total: other)
                    otherHint
                }
            }
            .animation(
                nustoAnimation(.nustoBar, reduceMotion: reduceMotion),
                value: expanded
            )
        }
        .scrollIndicators(.hidden)
        .onChange(of: allExpanded) { newValue in
            if newValue {
                expanded = Set(ContextCategory.allCases.filter { store.tokens(in: $0) > 0 })
            } else {
                expanded.removeAll()
            }
        }
    }

    /// Items in this category sorted by `tokenCount` descending. Stable
    /// for ties because `Array.sorted` is stable in Swift's
    /// `MergeSort`-based default; the original order is preserved when
    /// counts match.
    private func sortedItems(in cat: ContextCategory) -> [ContextItem] {
        store.items(in: cat).sorted { $0.tokenCount > $1.tokenCount }
    }

    private func categoryHeader(_ cat: ContextCategory, total: Int) -> some View {
        Button {
            if expanded.contains(cat) { expanded.remove(cat) } else { expanded.insert(cat) }
        } label: {
            HStack(spacing: 8) {
                Rectangle()
                    .fill(cat.color)
                    .frame(width: 3, height: 14)
                    .clipShape(RoundedRectangle(cornerRadius: 1))
                Text(cat.label)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundColor(Color.white.opacity(0.92))
                let n = store.items(in: cat).count
                if n > 1 {
                    Text("(\(n))")
                        .font(.system(size: 11))
                        .foregroundColor(Color.white.opacity(0.45))
                }
                Spacer()
                Text(formatK(total))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Color.white.opacity(0.55))
            }
            .padding(.horizontal, 14)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Trailing affordance for revealing the items beyond the default
    /// top-N. Only rendered when there's at least one hidden item — i.e.
    /// categories with ≤ `defaultVisibleItemCount` items show no button
    /// and read as "fully expanded" because they already are.
    private func moreButton(for cat: ContextCategory, hiddenCount: Int, isExpanded: Bool) -> some View {
        Button {
            if isExpanded { expanded.remove(cat) } else { expanded.insert(cat) }
        } label: {
            HStack {
                Text(isExpanded ? "− show less" : "+ \(hiddenCount) more")
                    .font(.system(size: 11))
                    .foregroundColor(Color.white.opacity(0.42))
                Spacer()
            }
            .padding(.leading, 30)
            .padding(.trailing, 14)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func cachedFraction(for cat: ContextCategory) -> Double {
        let items = store.items(in: cat)
        let total = items.reduce(0) { $0 + $1.tokenCount }
        let cached = items.reduce(0) { $0 + $1.cachedTokenCount }
        return total > 0 ? Double(cached) / Double(total) : 0
    }

    /// Header row for the synthetic "Other" bucket. Visually mirrors
    /// `categoryHeader` but is intentionally not a Button — there's
    /// nothing to expand.
    private func otherHeader(total: Int) -> some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(Palette.subtleText.opacity(0.40))
                .frame(width: 3, height: 14)
                .clipShape(RoundedRectangle(cornerRadius: 1))
            Text(String(localized: "pane.context.category.other"))
                .font(.system(size: 12, weight: .regular))
                .foregroundColor(Color.white.opacity(0.92))
            Spacer()
            Text(formatK(total))
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(Color.white.opacity(0.55))
        }
        .padding(.horizontal, 14)
        .frame(height: 24)
    }

    private var otherHint: some View {
        Text(String(localized: "pane.context.category.other.hint"))
            .font(.system(size: 10.5))
            .foregroundColor(Color.white.opacity(0.42))
            .padding(.leading, 30)
            .padding(.trailing, 14)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func formatK(_ n: Int) -> String {
        if n < 1_000 { return "\(n)" }
        let k = Double(n) / 1_000.0
        return String(format: "%.1fk", k)
    }
}
