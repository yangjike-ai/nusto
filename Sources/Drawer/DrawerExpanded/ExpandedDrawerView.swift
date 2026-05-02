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

struct ExpandedDrawerView: View {
    @ObservedObject var store: ContextInventoryStore
    let onApplyEvictHint: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            HStack(alignment: .top, spacing: 8) {
                VerticalBar(fillPercent: store.fillPercent)
                CategoryList(store: store)
                    .frame(maxWidth: .infinity)
                EvictSuggestPanel(store: store, onApplyHint: onApplyEvictHint)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            HistorySparkline(recorder: store.historyRecorder)
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 220)
        .background(
            ZStack {
                Color(red: 8/255, green: 8/255, blue: 14/255).opacity(0.95)
                ScanLinesBackground(opacity: 0.014)
                    .allowsHitTesting(false)
            }
        )
        .overlay(alignment: .top) {
            Rectangle().fill(Palette.cyan).frame(height: 1)
        }
    }

    private var header: some View {
        HStack {
            Text("◢◤ CONTEXT INVENTORY · \(store.totalTokens / 1000)k / \(store.contextWindowMax / 1000)k")
                .font(Typography.sectionLabel)
                .foregroundColor(Palette.cyan)
                .tracking(LetterSpacing.sectionLabel)
            Spacer()
            Text("⌘⇧C · ESC")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
        }
        .padding(.horizontal, 12)
        .frame(height: 26)
    }
}
