// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// Brand glyphs for the per-AI chip in subtitle rows. Each Shape draws
/// inside the rect it's given; AIIcon sizes them down to a 9-9.5pt inner
/// area inside the 14×14 chip.

struct ClaudeAsteriskShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let cx = rect.midX
        let cy = rect.midY
        let r = min(rect.width, rect.height) / 2 * 0.92
        // 8-spoke burst — Anthropic's recognizable mark.
        for i in 0..<8 {
            let angle = Double(i) * .pi / 4
            let dx = CGFloat(cos(angle)) * r
            let dy = CGFloat(sin(angle)) * r
            p.move(to: CGPoint(x: cx, y: cy))
            p.addLine(to: CGPoint(x: cx + dx, y: cy + dy))
        }
        return p
    }
}

struct KimiKShape: Shape {
    /// Geometric "K" — vertical stem plus an arm/leg polyline meeting at
    /// the stem's midpoint. Drawn in a 9×9 design space: stem `M2,1 L2,8`,
    /// arm/leg `M7.2,1 L2,4.5 L7.4,8`.
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let sx = rect.width / 9
        let sy = rect.height / 9
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }
        p.move(to: pt(2, 1))
        p.addLine(to: pt(2, 8))
        p.move(to: pt(7.2, 1))
        p.addLine(to: pt(2, 4.5))
        p.addLine(to: pt(7.4, 8))
        return p
    }
}

struct CodexPromptShape: Shape {
    /// Renders `>_` — chevron + horizontal underscore. Matches the Codex
    /// CLI app icon's prompt mark.
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width
        let h = rect.height
        let ox = rect.minX
        let oy = rect.minY
        // Chevron `>` — left third of the rect, vertically centered.
        p.move(to: CGPoint(x: ox + 0.18 * w, y: oy + 0.30 * h))
        p.addLine(to: CGPoint(x: ox + 0.55 * w, y: oy + 0.55 * h))
        p.addLine(to: CGPoint(x: ox + 0.18 * w, y: oy + 0.80 * h))
        // Underscore `_` — right third, near the bottom.
        p.move(to: CGPoint(x: ox + 0.62 * w, y: oy + 0.84 * h))
        p.addLine(to: CGPoint(x: ox + 0.96 * w, y: oy + 0.84 * h))
        return p
    }
}

struct GeminiSparkleShape: Shape {
    /// 4-point star with skinny diagonals, the way Google renders Gemini.
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let cx = rect.midX
        let cy = rect.midY
        let r = min(rect.width, rect.height) / 2
        let waist: CGFloat = r * 0.20
        p.move(to: CGPoint(x: cx, y: cy - r))
        p.addLine(to: CGPoint(x: cx + waist, y: cy - waist))
        p.addLine(to: CGPoint(x: cx + r, y: cy))
        p.addLine(to: CGPoint(x: cx + waist, y: cy + waist))
        p.addLine(to: CGPoint(x: cx, y: cy + r))
        p.addLine(to: CGPoint(x: cx - waist, y: cy + waist))
        p.addLine(to: CGPoint(x: cx - r, y: cy))
        p.addLine(to: CGPoint(x: cx - waist, y: cy - waist))
        p.closeSubpath()
        return p
    }
}

struct CursorArrowShape: Shape {
    /// Filled mouse-cursor silhouette — top-left point with a tail
    /// dropping toward the lower-right.
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width
        let h = rect.height
        let ox = rect.minX
        let oy = rect.minY
        p.move(to: CGPoint(x: ox + 0.20 * w, y: oy + 0.10 * h))
        p.addLine(to: CGPoint(x: ox + 0.92 * w, y: oy + 0.55 * h))
        p.addLine(to: CGPoint(x: ox + 0.55 * w, y: oy + 0.62 * h))
        p.addLine(to: CGPoint(x: ox + 0.40 * w, y: oy + 0.95 * h))
        p.closeSubpath()
        return p
    }
}

struct CopilotFaceShape: Shape {
    /// Two-circle face — a stylized stand-in for the GitHub Copilot mark.
    /// Strokes only (no fill) so the chip color stays readable.
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width
        let h = rect.height
        let ox = rect.minX
        let oy = rect.minY
        let eyeR = w * 0.13
        let leftEye = CGRect(
            x: ox + 0.22 * w - eyeR, y: oy + 0.42 * h - eyeR,
            width: eyeR * 2, height: eyeR * 2
        )
        let rightEye = CGRect(
            x: ox + 0.72 * w - eyeR, y: oy + 0.42 * h - eyeR,
            width: eyeR * 2, height: eyeR * 2
        )
        p.addEllipse(in: leftEye)
        p.addEllipse(in: rightEye)
        // Smile arc along the bottom.
        p.move(to: CGPoint(x: ox + 0.18 * w, y: oy + 0.68 * h))
        p.addQuadCurve(
            to: CGPoint(x: ox + 0.82 * w, y: oy + 0.68 * h),
            control: CGPoint(x: ox + 0.50 * w, y: oy + 0.96 * h)
        )
        return p
    }
}

struct ContinueChevronShape: Shape {
    /// Right-pointing triangular arrow — Continue.dev's "play forward" mark.
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width
        let h = rect.height
        let ox = rect.minX
        let oy = rect.minY
        p.move(to: CGPoint(x: ox + 0.30 * w, y: oy + 0.20 * h))
        p.addLine(to: CGPoint(x: ox + 0.85 * w, y: oy + 0.50 * h))
        p.addLine(to: CGPoint(x: ox + 0.30 * w, y: oy + 0.80 * h))
        return p
    }
}
