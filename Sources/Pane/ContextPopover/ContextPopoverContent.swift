// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// Bound to a single pane's `ContextInventoryStore`. Rendered inside a
/// SwiftUI `.popover` anchored at `PaneFooterBar`'s CTX segment.
///
/// Layout: header (token total · fill% · max · expand-all toggle) →
/// CategoryList (only categories with non-zero data render) →
/// EvictSuggestPanel for claude panes, hidden for codex (codex rollouts
/// don't expose per-item data, so eviction has nothing to suggest).
struct ContextPopoverContent: View {
    @ObservedObject var store: ContextInventoryStore
    let kind: AIKind
    let reduceMotion: Bool

    @State private var allExpanded: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().background(Color.white.opacity(0.06))

            ZStack {
                if store.allItems.isEmpty && store.totalTokens == 0 {
                    emptyState
                        .transition(.opacity)
                } else if store.allItems.isEmpty {
                    // We have totals but no per-item breakdown (production
                    // scanner only ingests usage events; per-message content
                    // ingestion is a separate follow-up). Render nothing
                    // below the header rather than a misleading empty state.
                    EmptyView()
                } else {
                    VStack(spacing: 0) {
                        CategoryList(store: store, reduceMotion: reduceMotion, allExpanded: $allExpanded)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)

                        if kind == .claudeCode {
                            Divider().background(Color.white.opacity(0.06))
                            EvictSuggestPanel(
                                store: store,
                                reduceMotion: reduceMotion,
                                onApplyHint: { }
                            )
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                        }
                    }
                    .transition(.opacity)
                }
            }
            .animation(
                nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
                value: store.allItems.isEmpty
            )
        }
        .background(VisualEffect(material: .hudWindow, blending: .behindWindow))
        .overlay(alignment: .top) {
            Rectangle().fill(Palette.cyan).frame(height: 1)
        }
    }

    /// Shown when the store has no items yet — typically right after the
    /// AI process starts but before the first turn (claude) or first
    /// `token_count` event (codex). Replaces the otherwise-blank middle
    /// area + truncated empty Evict panel with a single calm message.
    private var emptyState: some View {
        VStack(spacing: 6) {
            Text("NO CONTEXT YET")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .tracking(LetterSpacing.tag)
            Text(emptyStateHint)
                .font(.system(size: 11))
                .foregroundColor(Palette.mutedText)
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 14)
        .padding(.vertical, 22)
    }

    private var emptyStateHint: String {
        switch kind {
        case .claudeCode:
            return "Send the first message to populate the context inventory."
        case .codex:
            return "Waiting for the first turn from Codex…"
        default:
            return "Waiting for the AI session to start."
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if store.isLoading {
                shimmerRect(width: 60, height: 22)
                shimmerRect(width: 30, height: 12)
            } else {
                Text(formatTokens(store.totalTokens))
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("\(store.fillPercent)%")
                    .font(.system(size: 12))
                    .foregroundStyle(percentColor(store.fillPercent))
            }
            Spacer()
            Text("/ \(formatTokens(store.contextWindowMax))")
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
            ExpandAllToggle(allExpanded: $allExpanded)
                .disabled(store.isLoading)
                .opacity(store.isLoading ? 0.4 : 1.0)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
        .padding(.top, 10)
    }

    private func percentColor(_ p: Int) -> Color {
        if p >= 95 { return Color(red: 255/255, green:  81/255, blue:  81/255) }
        if p >= 80 { return Color(red: 255/255, green: 161/255, blue:  74/255) }
        return .secondary
    }

    private func formatTokens(_ n: Int) -> String {
        if n < 1_000 { return "\(n)" }
        if n < 1_000_000 {
            let k = Double(n) / 1_000.0
            return String(format: "%.1fk", k)
        }
        let m = Double(n) / 1_000_000.0
        return String(format: "%.2fM", m)
    }

    @ViewBuilder
    private func shimmerRect(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(Color.white.opacity(0.10))
            .frame(width: width, height: height)
            .overlay(
                LinearGradient(
                    colors: [Color.white.opacity(0.04),
                             Color.white.opacity(0.18),
                             Color.white.opacity(0.04)],
                    startPoint: .leading, endPoint: .trailing)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
            )
    }
}
