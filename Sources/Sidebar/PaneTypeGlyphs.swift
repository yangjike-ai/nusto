// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// 14×14 line glyphs used by `PaneSubItemRow` for plain-terminal and
/// browser panes. Both shapes draw inside the rect they're given. Stroke
/// color is left to the parent (`.foregroundColor(...)`) — the shapes
/// themselves are colorless `Path`s.

/// macOS Terminal.app silhouette: rounded window, three traffic-light
/// dots in the title bar, and a `>` prompt mark in the body.
struct TerminalGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 14.0
        var p = Path()
        // Window outline
        let windowRect = CGRect(
            x: rect.minX + 0.6 * s, y: rect.minY + 2 * s,
            width: 12.8 * s, height: 10 * s
        )
        p.addRoundedRect(in: windowRect,
                         cornerSize: CGSize(width: 1.6 * s, height: 1.6 * s))
        // Title bar separator
        p.move(to: CGPoint(x: rect.minX + 0.6 * s, y: rect.minY + 4.4 * s))
        p.addLine(to: CGPoint(x: rect.minX + 13.4 * s, y: rect.minY + 4.4 * s))
        // Three traffic-light dots
        for cx in [2.4, 4.0, 5.6] {
            let center = CGPoint(x: rect.minX + cx * s, y: rect.minY + 3.1 * s)
            p.addEllipse(in: CGRect(
                x: center.x - 0.5 * s, y: center.y - 0.5 * s,
                width: 1.0 * s, height: 1.0 * s
            ))
        }
        // `>` prompt
        p.move(to: CGPoint(x: rect.minX + 2.6 * s, y: rect.minY + 7.4 * s))
        p.addLine(to: CGPoint(x: rect.minX + 4.2 * s, y: rect.minY + 8.8 * s))
        p.addLine(to: CGPoint(x: rect.minX + 2.6 * s, y: rect.minY + 10.2 * s))
        return p
    }
}

/// Globe: outer circle, equator, two longitude curves. Matches the
/// SF Symbol `globe` silhouette but drawn as a `Shape` so we can stroke
/// at exactly stroke-width 1.2 like the terminal glyph.
struct BrowserGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 14.0
        var p = Path()
        // Outer circle
        p.addEllipse(in: CGRect(
            x: rect.minX + 1 * s, y: rect.minY + 1 * s,
            width: 12 * s, height: 12 * s
        ))
        // Equator
        p.move(to: CGPoint(x: rect.minX + 1 * s, y: rect.minY + 7 * s))
        p.addLine(to: CGPoint(x: rect.minX + 13 * s, y: rect.minY + 7 * s))
        // Two longitude meridians (left + right)
        p.move(to: CGPoint(x: rect.minX + 7 * s, y: rect.minY + 1 * s))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + 7 * s, y: rect.minY + 13 * s),
            control: CGPoint(x: rect.minX + 4.5 * s, y: rect.minY + 7 * s)
        )
        p.move(to: CGPoint(x: rect.minX + 7 * s, y: rect.minY + 1 * s))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + 7 * s, y: rect.minY + 13 * s),
            control: CGPoint(x: rect.minX + 9.5 * s, y: rect.minY + 7 * s)
        )
        return p
    }
}
