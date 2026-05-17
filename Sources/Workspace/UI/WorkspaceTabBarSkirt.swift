// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

/// Quarter-arc fillet at the bottom corner of the active tab spot.
///
/// Geometry (per spec, F2.22):
/// - The skirt's bounding box is W × W, attached at the spot's BL or BR.
/// - The arc's centre of curvature is at the OUTER UPPER corner of the box.
/// - Tangent is VERTICAL where the arc meets the spot's vertical edge,
///   HORIZONTAL where it meets the pane card top. No 90° kink.
///
/// We use a cubic-bezier approximation of the quarter circle (Kappa
/// constant) so the path is unambiguous and doesn't depend on the
/// SwiftUI `addArc(clockwise:)` interpretation.
struct TabSkirt: Shape {
    enum Side { case leading, trailing }
    enum Role { case fill, stroke }

    let side: Side
    let role: Role

    /// Kappa constant for cubic-bezier approximation of a quarter circle.
    /// Control points sit at distance R*kappa from the endpoints along the tangents.
    private static let kappa: CGFloat = 0.5522847498307933

    func path(in rect: CGRect) -> Path {
        let W = min(rect.width, rect.height)
        let c = W * Self.kappa
        var p = Path()

        switch (side, role) {
        case (.leading, .fill):
            // Lens vertices: (W, 0), (W, W), (0, W). Arc from (0, W) back
            // to (W, 0), passing through ~(W/√2, W/√2). Centre (0, 0).
            p.move(to: CGPoint(x: W, y: 0))
            p.addLine(to: CGPoint(x: W, y: W))
            p.addLine(to: CGPoint(x: 0, y: W))
            p.addCurve(
                to: CGPoint(x: W, y: 0),
                control1: CGPoint(x: c, y: W),
                control2: CGPoint(x: W, y: c)
            )
            p.closeSubpath()

        case (.leading, .stroke):
            // Bare arc from (W, 0) to (0, W) — same curve, opposite direction.
            p.move(to: CGPoint(x: W, y: 0))
            p.addCurve(
                to: CGPoint(x: 0, y: W),
                control1: CGPoint(x: W, y: c),
                control2: CGPoint(x: c, y: W)
            )

        case (.trailing, .fill):
            // Lens vertices: (0, 0), (0, W), (W, W). Arc from (W, W) back
            // to (0, 0). Centre (W, 0).
            p.move(to: CGPoint(x: 0, y: 0))
            p.addLine(to: CGPoint(x: 0, y: W))
            p.addLine(to: CGPoint(x: W, y: W))
            p.addCurve(
                to: CGPoint(x: 0, y: 0),
                control1: CGPoint(x: W - c, y: W),
                control2: CGPoint(x: 0, y: c)
            )
            p.closeSubpath()

        case (.trailing, .stroke):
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
