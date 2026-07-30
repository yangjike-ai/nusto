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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
    }

    private var border: some View {
        shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
    }

    var body: some View {
        Group {
            if reduceTransparency {
                base
                    .background(shape.fill(Palette.surface))
            } else if #available(macOS 26.0, *) {
                // Liquid Glass. The app appearance is pinned to darkAqua
                // (see NustoApp.runAppKitApp), so it always renders dark.
                base
                    .glassEffect(.regular, in: shape)
            } else {
                // .withinWindow, not .behindWindow: .behindWindow skips the
                // window and samples the desktop, which turned the popover
                // white over light wallpapers.
                base
                    .background(VisualEffect(material: .hudWindow, blending: .withinWindow))
                    .clipShape(shape)
            }
        }
        .overlay(border)
        .shadow(color: Color.black.opacity(0.45), radius: 25, x: 0, y: 24)
        .shadow(color: Color.black.opacity(0.30), radius: 8,  x: 0, y: 8)
        .transition(.nustoPopover)
    }

    @ViewBuilder
    private var base: some View {
        Group {
            if grokContextUnavailable {
                grokUnavailableState
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    barAndTicks
                    Divider().background(Color.white.opacity(0.06))

                    ZStack {
                        if store.allItems.isEmpty && store.totalTokens == 0 {
                            emptyState.transition(.opacity)
                        } else if store.allItems.isEmpty {
                            sparseState.transition(.opacity)
                        } else {
                            bodyList.transition(.opacity)
                        }
                    }
                    .frame(minHeight: 200)
                    .animation(
                        nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
                        value: store.allItems.isEmpty
                    )

                    Divider().background(Color.white.opacity(0.06))
                    footer
                }
            }
        }
        .frame(width: 320)
        .frame(maxHeight: 720)
    }

    private var grokContextUnavailable: Bool {
        kind == .grok
            && !store.isLoading
            && store.allItems.isEmpty
            && store.totalTokens == 0
    }

    private var grokUnavailableState: some View {
        VStack(spacing: 10) {
            AIIcon(kind: .grok)
                .scaleEffect(1.35)
            Text(String(localized: "grok.context.unavailable.title"))
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
            Text(String(localized: "grok.context.unavailable.hint"))
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 230)
        }
        .frame(maxWidth: .infinity, minHeight: 210)
        .padding(20)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if store.isLoading {
                shimmerRect(width: 70, height: 26)
                shimmerRect(width: 30, height: 13)
            } else {
                Text(formatTokens(store.totalTokens))
                    .font(.system(size: 22, weight: .semibold, design: .default))
                    .foregroundStyle(.primary)
                    .monospacedDigit()
                Text("\(store.fillPercent)%")
                    .font(.system(size: 12))
                    .foregroundStyle(percentColor(store.fillPercent))
                    .monospacedDigit()
            }
            Spacer()
            Text("/ \(formatTokens(store.contextWindowMax))")
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    /// Stacked horizontal bar + per-category tick row. Hidden when
    /// there's no breakdown yet (sparse state).
    @ViewBuilder
    private var barAndTicks: some View {
        if !store.allItems.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                stackedBar
                tickRow
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        } else {
            // Reserve a thin strip so the header→divider gap doesn't jump
            // when items show up.
            Spacer().frame(height: 8)
        }
    }

    private var stackedBar: some View {
        let total = max(store.totalTokens, 1)
        let other = store.unaccountedTokens
        return GeometryReader { geo in
            HStack(spacing: 0) {
                ForEach(visibleCategories, id: \.self) { cat in
                    let frac = CGFloat(store.tokens(in: cat)) / CGFloat(total)
                    Rectangle()
                        .fill(cat.color.opacity(0.85))
                        .frame(width: max(2, geo.size.width * frac))
                }
                if other > 0 {
                    let frac = CGFloat(other) / CGFloat(total)
                    Rectangle()
                        .fill(Self.otherColor.opacity(0.85))
                        .frame(width: max(2, geo.size.width * frac))
                }
            }
        }
        .frame(height: 3)
        .background(Color.white.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 1.5))
    }

    private var tickRow: some View {
        let total = max(store.totalTokens, 1)
        let other = store.unaccountedTokens
        return HStack {
            ForEach(Array(visibleCategories.enumerated()), id: \.offset) { _, cat in
                let pct = Int((Double(store.tokens(in: cat)) / Double(total)) * 100)
                Text("\(cat.label) \(pct)%")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color.white.opacity(0.45))
                if cat != visibleCategories.last || other > 0 {
                    Spacer(minLength: 0)
                }
            }
            if other > 0 {
                let pct = Int((Double(other) / Double(total)) * 100)
                Text("\(Self.otherLabel) \(pct)%")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color.white.opacity(0.45))
            }
        }
    }

    private var visibleCategories: [ContextCategory] {
        ContextCategory.allCases.filter { store.tokens(in: $0) > 0 }
    }

    /// Label + color for the synthetic "Other" row that closes the gap
    /// between the API-reported total and our itemized sum (system prompt
    /// + thinking blocks redacted in the on-disk transcript + tokenizer
    /// estimation drift). Lives here rather than on `ContextCategory` so
    /// the enum stays a clean mirror of evictable real categories.
    static var otherLabel: String { String(localized: "pane.context.category.other") }
    static let otherColor: Color = Palette.subtleText.opacity(0.40)

    private var bodyList: some View {
        CategoryList(store: store, reduceMotion: reduceMotion, allExpanded: $allExpanded)
            .padding(.horizontal, 0)
            .padding(.vertical, 4)
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black, location: 0.04),
                        .init(color: .black, location: 0.96),
                        .init(color: .clear, location: 1.0),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
            )
    }

    private var footer: some View {
        HStack {
            Text(footerLeftText)
                .font(.system(size: 10))
                .foregroundStyle(Color.white.opacity(0.42))
            Spacer()
            Text(String(localized: "pane.context.footer.expand"))
                .font(.system(size: 10))
                .foregroundStyle(Color.white.opacity(0.42))
            Text("⇧E")
                .font(.system(size: 9.5, design: .monospaced))
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.white.opacity(0.06))
                )
                .foregroundStyle(Color.white.opacity(0.7))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var footerLeftText: String {
        let tier = store.contextWindowMax >= 1_000_000
            ? "1M"
            : "\(store.contextWindowMax / 1_000)k"
        return "ctx \(tier)"
    }

    private var sparseState: some View {
        VStack(spacing: 6) {
            // Kimi rollups only publish totals (no per-item rows), so the
            // steady state is this sparse view — surface the fresh/cached
            // split here instead of leaving the body empty. The
            // "no per-file data yet" copy would contradict those totals,
            // so the kimi branch skips it entirely.
            if kind == .kimi {
                kimiTotalRow(
                    label: String(localized: "pane.context.sparse.fresh"),
                    value: store.billableTokens
                )
                kimiTotalRow(
                    label: String(localized: "pane.context.sparse.cached"),
                    value: store.cachedTokens
                )
            } else {
                Text(String(localized: "pane.context.sparse.title"))
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
                    .tracking(LetterSpacing.tag)
                Text(String(localized: "pane.context.sparse.hint"))
                    .font(.system(size: 11))
                    .foregroundColor(Palette.mutedText)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 14)
        .padding(.vertical, 22)
    }

    /// Label-left / monospaced-value-right total row, mirroring the
    /// "Other" header idiom in CategoryList.
    private func kimiTotalRow(label: String, value: Int) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 12, weight: .regular))
                .foregroundColor(Color.white.opacity(0.92))
            Spacer()
            Text(formatTokens(value))
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(Color.white.opacity(0.55))
        }
        .frame(height: 24)
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Text(String(localized: "pane.context.empty.title"))
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .tracking(LetterSpacing.tag)
            Text(emptyStateHint)
                .font(.system(size: 11))
                .foregroundColor(Palette.mutedText)
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 14)
        .padding(.vertical, 22)
    }

    private var emptyStateHint: String {
        switch kind {
        case .claudeCode:
            return String(localized: "pane.context.empty.hint.claude")
        case .codex:
            return String(localized: "pane.context.empty.hint.codex")
        case .grok:
            return String(localized: "grok.context.unavailable.hint")
        default:
            return String(localized: "pane.context.empty.hint.default")
        }
    }

    private func percentColor(_ p: Int) -> Color {
        if p >= 95 { return Color(red: 255/255, green:  81/255, blue:  81/255) }
        if p >= 80 { return Color(red: 255/255, green: 161/255, blue:  74/255) }
        return Color(red: 130/255, green: 210/255, blue: 255/255)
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
