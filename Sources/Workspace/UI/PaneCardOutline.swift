// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

/// Open-perimeter outline for the pane card, following the TabSpotOutline
/// idiom: one open `Path` covering the whole rounded-rect perimeter EXCEPT
/// a gap in the top edge under the active spot (P2.3). The gap removes the
/// stroke overlap directly under the (now unfilled) spot so spot outline +
/// skirt arcs + card hairline read as one continuous 0.5pt line.
///
/// The gap rect is prepared by the caller (`ContentView.cardGapRect`):
/// already extended by the skirt radius on each skirted side and translated
/// by the tab strip's scroll offset in gallery mode. This shape only knows
/// how to draw around it.
///
/// Stroke this with `.stroke(...)` at 0.5pt (NOT `.strokeBorder` — the path
/// is open). The path insets itself by 0.25pt so the centered stroke lands
/// fully inside the card bounds, matching the old strokeBorder appearance.
///
/// `animatableData` interpolates `gapX`/`gapWidth` so the gap slides with
/// the spot during the 0.18s `activeTabId` animation instead of
/// teleporting (P2.9).
struct PaneCardOutline: Shape {
    /// Corner radius applied to all four corners — matches the pane card's
    /// clip shape (both top corners stay 12pt in both chrome modes, P2.6).
    var cornerRadius: CGFloat
    /// Leading edge of the top-hairline gap, in card coordinates.
    /// Ignored when `hasGap` is false. Animated via `animatableData`.
    var gapX: CGFloat
    /// Width of the top-hairline gap. Ignored when `hasGap` is false.
    var gapWidth: CGFloat
    /// Whether the top hairline yields a gap under the active spot.
    var hasGap: Bool

    init(cornerRadius: CGFloat, gapRect: CGRect?) {
        self.cornerRadius = cornerRadius
        self.gapX = gapRect?.minX ?? 0
        self.gapWidth = gapRect?.width ?? 0
        self.hasGap = gapRect != nil
    }

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(gapX, gapWidth) }
        set { gapX = newValue.first; gapWidth = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        // Half the 0.5pt stroke, so the centered .stroke stays in bounds.
        let r = rect.insetBy(dx: 0.25, dy: 0.25)
        let c = min(cornerRadius, r.width / 2, r.height / 2)
        // Clamp both gap ends so the corner arcs are never swallowed — with
        // one refinement: a gap that starts/ends INSIDE a top corner region
        // still gets a straight connector from the arc's endpoint out to the
        // gap edge, because that's where the active spot's vertical edge
        // lands (the first tab's spot begins at the 4pt strip inset, left of
        // the 12pt corner tangent — without the connector the hairline breaks
        // right under the spot's bottom corner). A gap at/past the card edge
        // itself (gallery-scroll clamp) keeps the tangent clamp so no stub
        // paints across the arc.
        let g0 = gapX > r.minX ? min(gapX, r.maxX - c) : r.minX + c
        let g1 = gapX + gapWidth < r.maxX ? max(gapX + gapWidth, r.minX + c) : r.maxX - c

        var p = Path()
        // With a gap: start at the gap's trailing edge, end at its leading
        // edge — one open path covering the perimeter minus the gap.
        // Without a gap: start/end at the TL corner's top-edge endpoint, so
        // the perimeter is visually complete without closeSubpath.
        p.move(to: CGPoint(x: hasGap ? g1 : r.minX + c, y: r.minY))
        // Top edge (right segment when gapped)
        p.addLine(to: CGPoint(x: r.maxX - c, y: r.minY))
        // Top-right corner (centre at (maxX - c, minY + c))
        p.addArc(
            center: CGPoint(x: r.maxX - c, y: r.minY + c),
            radius: c,
            startAngle: .degrees(270),
            endAngle: .degrees(0),
            clockwise: false
        )
        // Right edge
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c))
        // Bottom-right corner
        p.addArc(
            center: CGPoint(x: r.maxX - c, y: r.maxY - c),
            radius: c,
            startAngle: .degrees(0),
            endAngle: .degrees(90),
            clockwise: false
        )
        // Bottom edge
        p.addLine(to: CGPoint(x: r.minX + c, y: r.maxY))
        // Bottom-left corner
        p.addArc(
            center: CGPoint(x: r.minX + c, y: r.maxY - c),
            radius: c,
            startAngle: .degrees(90),
            endAngle: .degrees(180),
            clockwise: false
        )
        // Left edge
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + c))
        // Top-left corner — ends at (r.minX + c, r.minY)
        p.addArc(
            center: CGPoint(x: r.minX + c, y: r.minY + c),
            radius: c,
            startAngle: .degrees(180),
            endAngle: .degrees(270),
            clockwise: false
        )
        if hasGap {
            // Top edge, left segment — stops at the gap. Open path.
            p.addLine(to: CGPoint(x: g0, y: r.minY))
        }
        return p
    }
}
