// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// Bound to a single pane's `ContextInventoryStore`. Rendered inside a
/// SwiftUI `.popover` anchored at `PaneFooterBar`'s CTX segment.
///
/// Layout: header (token total · context window · ESC hint) → CategoryList
/// (only categories with non-zero data render) → EvictSuggestPanel for
/// claude panes, hidden for codex (codex rollouts don't expose per-item
/// data, so eviction has nothing to suggest).
struct ContextPopoverContent: View {
    @ObservedObject var store: ContextInventoryStore
    let kind: AIKind

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().background(Color.white.opacity(0.06))
            CategoryList(store: store)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)

            if kind == .claudeCode {
                Divider().background(Color.white.opacity(0.06))
                EvictSuggestPanel(store: store, onApplyHint: { })
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
            }
        }
        .background(
            ZStack {
                Color(red: 8/255, green: 8/255, blue: 14/255).opacity(0.95)
                ScanLinesBackground(opacity: 0.014).allowsHitTesting(false)
            }
        )
        .overlay(alignment: .top) {
            Rectangle().fill(Palette.cyan).frame(height: 1)
        }
    }

    private var header: some View {
        HStack {
            Text("◢◤ CONTEXT · \(store.totalTokens / 1000)k / \(store.contextWindowMax / 1000)k")
                .font(Typography.sectionLabel)
                .foregroundColor(Palette.cyan)
                .tracking(LetterSpacing.sectionLabel)
            Spacer()
            Text("ESC")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .tracking(LetterSpacing.tag)
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
    }
}
