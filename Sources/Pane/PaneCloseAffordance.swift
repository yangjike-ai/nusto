// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// Hover-only close pill anchored at bottom-left of any pane.
/// Visual is fixed at 22×14pt to match `PaneFooterBar.chip` so AI panes
/// see a pixel-perfect overlay when hover'd. Other variants tune background
/// opacity for readability against light webpages (browser variant).
///
/// Caller is responsible for parenting at the right z-order — this view
/// uses `.transition(.opacity.combined(with: .offset))` and expects the
/// host to drive `isVisible` via pane-hover state.
struct PaneCloseAffordance: View {
    let isVisible: Bool
    let variant: Variant
    let onClose: () -> Void

    enum Variant {
        case standard      // dark surfaces — chip overlay etc.
        case browser       // for Browser pane — opaque dark backdrop
                           // for readability on light webpages.
    }

    @State private var hovering = false

    var body: some View {
        Button(action: onClose) {
            ZStack {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(backgroundFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder(borderColor, lineWidth: 0.5)
                    )
                Text("×")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(glyphColor)
                    .offset(y: -0.5)  // optical centering for the × glyph
            }
            .frame(width: 22, height: 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(String(localized: "pane.close.tooltip"))
        .onHover { hovering = $0 }
        .opacity(isVisible ? 1 : 0)
        .offset(y: isVisible ? 0 : 4)
        .allowsHitTesting(isVisible)
        // Spring approximates the spec's cubic-bezier(0.16, 1, 0.3, 1) —
        // SwiftUI's closest match without dropping into a custom timing curve.
        .animation(.spring(response: 0.22, dampingFraction: 0.85), value: isVisible)
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    /// Salmon alertRed at 16% / 32% (standard) or opaque dark backdrop
    /// (browser, for readability over light webpage content).
    private var backgroundFill: Color {
        let alertRed = Color(red: 247/255, green: 118/255, blue: 142/255)
        switch variant {
        case .standard:
            return hovering
                ? alertRed.opacity(0.32)
                : alertRed.opacity(0.16)
        case .browser:
            return hovering
                ? alertRed.opacity(0.40)
                : Color.black.opacity(0.50)
        }
    }

    private var borderColor: Color {
        let alpha = hovering ? 0.45 : 0.24
        return Color(red: 247/255, green: 118/255, blue: 142/255).opacity(alpha)
    }

    private var glyphColor: Color {
        switch variant {
        case .standard:
            return Palette.alertRed
        case .browser:
            return hovering ? .white : Palette.alertRed
        }
    }
}
