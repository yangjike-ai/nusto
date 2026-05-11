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

struct EvictSuggestPanel: View {
    @ObservedObject var store: ContextInventoryStore
    let reduceMotion: Bool
    let onApplyHint: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "pane.context.evict.section"))
                .font(Typography.sectionLabel)
                .foregroundColor(Palette.success)
                .tracking(LetterSpacing.sectionLabel)

            ZStack(alignment: .topLeading) {
                if let candidate = topEvictCandidate {
                    candidateView(candidate)
                        .transition(.nustoBar)
                } else {
                    Text(String(localized: "pane.context.evict.empty"))
                        .font(Typography.body)
                        .foregroundColor(Palette.subtleText)
                        .transition(.nustoBar)
                }
            }
            .animation(
                nustoAnimation(.nustoBar, reduceMotion: reduceMotion),
                value: topEvictCandidate?.id
            )
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(Palette.success.opacity(0.2), lineWidth: 1)
        )
    }

    private func candidateView(_ candidate: ContextItem) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(candidate.displayName)
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
                .lineLimit(2)

            Text(String(format: String(localized: "pane.context.evict.cold"),
                        store.currentTurn - candidate.lastTouchedAtTurn))
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)

            Text("−\(candidate.tokenCount / 1000)k")
                .font(Typography.body)
                .foregroundColor(Palette.success)
                .padding(.top, 4)

            Button(String(localized: "pane.context.evict.apply")) { onApplyHint() }
                .buttonStyle(.borderedProminent)
                .tint(Palette.cyan)
                .padding(.top, 4)
        }
    }

    private var topEvictCandidate: ContextItem? {
        let candidates = store.allItems.filter { $0.category == .files }
        return candidates.max { lhs, rhs in
            // Score = tokens × cold-ness
            let lhsCold = (store.currentTurn - lhs.lastTouchedAtTurn) + 1
            let rhsCold = (store.currentTurn - rhs.lastTouchedAtTurn) + 1
            return (lhs.tokenCount * lhsCold) < (rhs.tokenCount * rhsCold)
        }
    }
}
