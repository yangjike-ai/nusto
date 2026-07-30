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
    /// Corner radius applied to the three corners that never change —
    /// matches the pane card's clip shape.
    var cornerRadius: CGFloat
    /// TOP-LEFT corner radius. Goes square (0) when the active tab is the
    /// leftmost one, so the spot's left edge lands on a straight corner
    /// and the outline runs continuously without a gap at the arc (owner
    /// direction 2026-07-22 — supersedes the P2.6 no-flattening rule for
    /// this corner only).
    var topLeadingRadius: CGFloat
    /// Leading edge of the top-hairline gap, in card coordinates.
    /// Ignored when `hasGap` is false. Animated via `animatableData`.
    var gapX: CGFloat
    /// Width of the top-hairline gap. Ignored when `hasGap` is false.
    var gapWidth: CGFloat
    /// Whether the top hairline yields a gap under the active spot.
    var hasGap: Bool

    init(cornerRadius: CGFloat, gapRect: CGRect?, topLeadingRadius: CGFloat? = nil) {
        self.cornerRadius = cornerRadius
        self.topLeadingRadius = topLeadingRadius ?? cornerRadius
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
        let tl = min(topLeadingRadius, r.width / 2, r.height / 2)
        // Clamp both gap ends so the corner arcs are never swallowed — with
        // one refinement: a gap that starts/ends INSIDE a top corner region
        // still gets a straight connector from the arc's endpoint out to the
        // gap edge, because that's where the active spot's vertical edge
        // lands. A gap at/past the card edge itself (gallery-scroll clamp)
        // keeps the tangent clamp so no stub paints across the arc. (With a
        // square top-left corner — active tab at the leftmost position —
        // tl = 0 and the hairline runs right up to the corner point.)
        let g0 = gapX > r.minX ? min(gapX, r.maxX - c) : r.minX + tl
        let g1 = gapX + gapWidth < r.maxX ? max(gapX + gapWidth, r.minX + tl) : r.maxX - c

        var p = Path()
        // With a gap: start at the gap's trailing edge, end at its leading
        // edge — one open path covering the perimeter minus the gap.
        // Without a gap: start/end at the TL corner's top-edge endpoint, so
        // the perimeter is visually complete without closeSubpath.
        p.move(to: CGPoint(x: hasGap ? g1 : r.minX + tl, y: r.minY))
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
        // Left edge — up to the TL arc tangent, or the corner point itself
        // when the corner is square.
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + tl))
        // Top-left corner — ends at (r.minX + tl, r.minY). Skipped when
        // square: the left edge already terminated at the corner point.
        if tl > 0 {
            p.addArc(
                center: CGPoint(x: r.minX + tl, y: r.minY + tl),
                radius: tl,
                startAngle: .degrees(180),
                endAngle: .degrees(270),
                clockwise: false
            )
        }
        if hasGap {
            // Top edge, left segment — stops at the gap. Open path.
            p.addLine(to: CGPoint(x: g0, y: r.minY))
        }
        return p
    }
}
