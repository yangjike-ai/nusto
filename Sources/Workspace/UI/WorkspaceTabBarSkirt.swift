// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

/// Quarter-arc fillet stroke at the bottom corner of the active tab spot.
///
/// Geometry (unchanged):
/// - The skirt's bounding box is W × W, attached at the spot's BL or BR.
/// - The arc's centre of curvature is at the OUTER UPPER corner of the box.
/// - Tangent is VERTICAL where the arc meets the spot's vertical edge,
///   HORIZONTAL where it meets the pane card top. No 90° kink.
///
/// P2: the fill role was removed — skirts are stroke-only so the spot area
/// shares the window's translucent backdrop with the pane card.
///
/// We use a cubic-bezier approximation of the quarter circle (Kappa
/// constant) so the path is unambiguous and doesn't depend on the
/// SwiftUI `addArc(clockwise:)` interpretation.
struct TabSkirt: Shape {
    enum Side { case leading, trailing }

    let side: Side

    /// Kappa constant for cubic-bezier approximation of a quarter circle.
    /// Control points sit at distance R*kappa from the endpoints along the tangents.
    private static let kappa: CGFloat = 0.5522847498307933

    func path(in rect: CGRect) -> Path {
        let W = min(rect.width, rect.height)
        let c = W * Self.kappa
        var p = Path()

        switch side {
        case .leading:
            // Bare arc from (W, 0) to (0, W).
            p.move(to: CGPoint(x: W, y: 0))
            p.addCurve(
                to: CGPoint(x: 0, y: W),
                control1: CGPoint(x: W, y: c),
                control2: CGPoint(x: c, y: W)
            )

        case .trailing:
            // Bare arc from (0, 0) to (W, W).
            p.move(to: CGPoint(x: 0, y: 0))
            p.addCurve(
                to: CGPoint(x: W, y: W),
                control1: CGPoint(x: 0, y: c),
                control2: CGPoint(x: W - c, y: W)
            )
        }
        return p
    }
}
