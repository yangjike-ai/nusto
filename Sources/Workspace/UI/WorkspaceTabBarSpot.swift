// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

/// The active-tab surface. Sits 1pt below the tab strip's bottom so the
/// seam with the pane card disappears.
///
/// Visual:
/// - Fill: spotFill (#15151b) matching the pane card.
/// - Outline: top + left + right only via TabSpotOutline custom Shape.
///   Stroked 0.5pt rgba(255,255,255,0.04) to match the pane card border
///   and skirt arc strokes — forms one continuous outline with them.
/// - NO bottom border — would clash with the pane card top.
/// - NO cyan rim — active signal is the spot shape + skirts + opacity
///   contrast on inactive tabs (handled in T2).
/// - Skirts at BL/BR via ZStack overlays.
struct WorkspaceTabBarSpot: View {
    let width: CGFloat
    let height: CGFloat
    let topLeadingRadius: CGFloat
    let topTrailingRadius: CGFloat
    let showsLeadingSkirt: Bool
    let showsTrailingSkirt: Bool

    static let skirtRadius: CGFloat = 14
    private static let spotFill = Color(red: 0.082, green: 0.082, blue: 0.106)
    private static let outlineColor = Color.white.opacity(0.04)
    private static let outlineWidth: CGFloat = 0.5

    var body: some View {
        let cornerShape = UnevenRoundedRectangle(
            topLeadingRadius: topLeadingRadius,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: topTrailingRadius
        )
        let outline = TabSpotOutline(
            topLeadingRadius: topLeadingRadius,
            topTrailingRadius: topTrailingRadius,
            leadingSkirtRadius: showsLeadingSkirt ? Self.skirtRadius : 0,
            trailingSkirtRadius: showsTrailingSkirt ? Self.skirtRadius : 0
        )

        ZStack(alignment: .topLeading) {
            if showsLeadingSkirt {
                ZStack {
                    TabSkirt(side: .leading, role: .fill).fill(Self.spotFill)
                    TabSkirt(side: .leading, role: .stroke).stroke(Self.outlineColor, lineWidth: Self.outlineWidth)
                }
                .frame(width: Self.skirtRadius, height: Self.skirtRadius)
                .offset(x: -Self.skirtRadius, y: height - Self.skirtRadius)
            }
            if showsTrailingSkirt {
                ZStack {
                    TabSkirt(side: .trailing, role: .fill).fill(Self.spotFill)
                    TabSkirt(side: .trailing, role: .stroke).stroke(Self.outlineColor, lineWidth: Self.outlineWidth)
                }
                .frame(width: Self.skirtRadius, height: Self.skirtRadius)
                .offset(x: width, y: height - Self.skirtRadius)
            }
            // Spot body — fill first, then outline on top (drawn over the
            // skirt fills' edges; the outline only covers the top + sides
            // so the skirt strokes naturally continue past the spot's BL/BR).
            cornerShape
                .fill(Self.spotFill)
                .overlay(
                    outline
                        .stroke(Self.outlineColor, lineWidth: Self.outlineWidth)
                )
                .frame(width: width, height: height)
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }
}
