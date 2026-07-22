// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

/// Open-path outline for the active tab spot: top edge + left + right
/// vertical edges, WITH the top corners rounded per the passed-in
/// radii. The BOTTOM EDGE IS NOT INCLUDED so the spot doesn't draw a
/// horizontal line that would clash with the pane card's top border
/// or the skirt arc strokes.
///
/// SwiftUI's `UnevenRoundedRectangle.strokeBorder` draws all four
/// sides; we need three. Custom Path is the only way.
///
/// Stroked by `WorkspaceTabBarSpot` at 0.5 pt with its own `outlineColor`
/// (white 0.10 since P2.2); the pane card border and skirt arcs share the
/// seam.
///
/// When skirts are present, the corresponding vertical edge stops at
/// `height - skirtRadius` rather than `height`. This eliminates the
/// Y-junction "line head" at the point where the spot's left/right
/// outline meets the skirt arc — both lines would otherwise converge
/// at a visible intersection.
struct TabSpotOutline: Shape {
    let topLeadingRadius: CGFloat
    let topTrailingRadius: CGFloat
    var leadingSkirtRadius: CGFloat = 0
    var trailingSkirtRadius: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width
        let h = rect.height
        let tl = min(topLeadingRadius, w / 2, h)
        let tr = min(topTrailingRadius, w / 2, h)

        // Start at bottom-left (shortened when leading skirt is present)
        p.move(to: CGPoint(x: 0, y: h - leadingSkirtRadius))
        p.addLine(to: CGPoint(x: 0, y: tl))
        // Top-left rounded corner (centre at (tl, tl))
        p.addArc(
            center: CGPoint(x: tl, y: tl),
            radius: tl,
            startAngle: .degrees(180),
            endAngle: .degrees(270),
            clockwise: false
        )
        // Top edge straight, from (tl, 0) to (w - tr, 0)
        p.addLine(to: CGPoint(x: w - tr, y: 0))
        // Top-right rounded corner (centre at (w - tr, tr))
        p.addArc(
            center: CGPoint(x: w - tr, y: tr),
            radius: tr,
            startAngle: .degrees(270),
            endAngle: .degrees(0),
            clockwise: false
        )
        // Down the right edge to bottom-right (shortened when trailing skirt is present)
        p.addLine(to: CGPoint(x: w, y: h - trailingSkirtRadius))
        // NO closeSubpath — open path, no bottom edge.
        return p
    }
}
