// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

/// The active-tab surface. Sits 1pt below the tab strip's bottom so the
/// seam with the pane card disappears. Top corners are passed in
/// (animated from outside). Skirts render at BL/BR via ZStack overlays.
struct WorkspaceTabBarSpot: View {
    let width: CGFloat
    let height: CGFloat
    let topLeadingRadius: CGFloat
    let topTrailingRadius: CGFloat
    let showsLeadingSkirt: Bool
    let showsTrailingSkirt: Bool

    static let skirtRadius: CGFloat = 14
    private static let spotFill = Color(red: 0.082, green: 0.082, blue: 0.106)
    private static let spotBorder = Color.white.opacity(0.06)
    private static let rimLight = Color(red: 0.49, green: 0.81, blue: 1.0).opacity(0.22)

    var body: some View {
        let cornerShape = UnevenRoundedRectangle(
            topLeadingRadius: topLeadingRadius,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: topTrailingRadius
        )

        ZStack(alignment: .topLeading) {
            // Leading skirt sits at left: -14, aligned to spot's bottom.
            if showsLeadingSkirt {
                ZStack {
                    TabSkirt(side: .leading, role: .fill).fill(Self.spotFill)
                    TabSkirt(side: .leading, role: .stroke).stroke(Self.spotBorder, lineWidth: 1)
                }
                .frame(width: Self.skirtRadius, height: Self.skirtRadius)
                .offset(x: -Self.skirtRadius, y: height - Self.skirtRadius)
            }
            // Trailing skirt at right: +width, bottom of spot.
            if showsTrailingSkirt {
                ZStack {
                    TabSkirt(side: .trailing, role: .fill).fill(Self.spotFill)
                    TabSkirt(side: .trailing, role: .stroke).stroke(Self.spotBorder, lineWidth: 1)
                }
                .frame(width: Self.skirtRadius, height: Self.skirtRadius)
                .offset(x: width, y: height - Self.skirtRadius)
            }
            // Spot body (last in ZStack — paints over the skirt fills' edges).
            cornerShape
                .fill(Self.spotFill)
                .overlay(cornerShape.strokeBorder(Self.spotBorder, lineWidth: 1))
                .overlay(
                    // Cyan rim light: 1pt strip at the top inside.
                    Rectangle()
                        .fill(Self.rimLight)
                        .frame(height: 1)
                        .frame(maxWidth: .infinity, alignment: .top)
                        .clipShape(cornerShape)
                )
                .frame(width: width, height: height)
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }
}
