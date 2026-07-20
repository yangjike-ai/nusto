// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

/// The active-tab outline. Sits 1pt below the tab strip's bottom so the
/// seam with the pane card disappears.
///
/// Visual (P2, "one surface" model):
/// - NO fill anywhere — the pane card below is unfilled translucent, so a
///   filled spot read as a solid patch. Spot and card now share the
///   window's backdrop and read as one surface (approved mockup
///   `spot-fill-options.html` option 1).
/// - Outline: top + left + right only via the TabSpotOutline custom Shape,
///   plus TabSkirt arc strokes at BL/BR. NO bottom border — that is where
///   the pane card's gapped top hairline runs (P2.3).
/// - NO cyan rim — the active signal is the spot outline + skirts + the
///   opacity contrast on inactive tabs.
/// - Hit-testing is unaffected by the missing fill: the spot has no
///   gestures and sits behind the cells, each of which has a full-frame
///   `.contentShape`.
struct WorkspaceTabBarSpot: View {
    let width: CGFloat
    let height: CGFloat
    let topLeadingRadius: CGFloat
    let topTrailingRadius: CGFloat
    let showsLeadingSkirt: Bool
    let showsTrailingSkirt: Bool

    static let skirtRadius: CGFloat = 14
    /// Stroke colour for the spot outline and skirt arcs. With no fill, the
    /// outline is the only active-tab boundary, so it starts brighter than
    /// the card hairline (0.04). P2.2: the final value is picked visually
    /// with owner sign-off — smoke-test item 12 is the acceptance gate.
    private static let outlineColor = Color.white.opacity(0.10)
    private static let outlineWidth: CGFloat = 0.5

    var body: some View {
        let outline = TabSpotOutline(
            topLeadingRadius: topLeadingRadius,
            topTrailingRadius: topTrailingRadius,
            leadingSkirtRadius: showsLeadingSkirt ? Self.skirtRadius : 0,
            trailingSkirtRadius: showsTrailingSkirt ? Self.skirtRadius : 0
        )

        ZStack(alignment: .topLeading) {
            if showsLeadingSkirt {
                TabSkirt(side: .leading)
                    .stroke(Self.outlineColor, lineWidth: Self.outlineWidth)
                    .frame(width: Self.skirtRadius, height: Self.skirtRadius)
                    .offset(x: -Self.skirtRadius, y: height - Self.skirtRadius)
            }
            if showsTrailingSkirt {
                TabSkirt(side: .trailing)
                    .stroke(Self.outlineColor, lineWidth: Self.outlineWidth)
                    .frame(width: Self.skirtRadius, height: Self.skirtRadius)
                    .offset(x: width, y: height - Self.skirtRadius)
            }
            // Spot body — outline only. The open bottom lets the skirt
            // strokes continue past the spot's BL/BR into the card hairline.
            outline
                .stroke(Self.outlineColor, lineWidth: Self.outlineWidth)
                .frame(width: width, height: height)
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }
}
