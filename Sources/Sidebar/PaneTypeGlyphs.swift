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

// MARK: - Tab type icon (sidebar card design)

/// The leading type icon of a sidebar tab row: what runs inside the tab —
/// an AI CLI, a plain shell, or a browser.
enum TabIconKind: Equatable {
    case ai(AIKind)
    case terminal
    case browser
}

enum TabIconResolver {
    /// Focused pane wins (the icon reflects what the user is looking at);
    /// else the first AI pane (the tab's most notable tenant); else the
    /// first pane's kind. An empty tab falls back to a dimmed shell glyph.
    static func resolve(items: [PaneItem], focusedPaneId: UUID?) -> TabIconKind {
        if let focusedPaneId, let item = items.first(where: { $0.pane.id == focusedPaneId }) {
            return kind(of: item)
        }
        if let ai = items.first(where: { $0.aiKind != nil }), let kind = ai.aiKind {
            return .ai(kind)
        }
        if let first = items.first {
            return kind(of: first)
        }
        return .terminal
    }

    private static func kind(of item: PaneItem) -> TabIconKind {
        if let ai = item.aiKind { return .ai(ai) }
        return item.pane.kind == .browser ? .browser : .terminal
    }
}

/// 12pt leading type icon for a sidebar tab row — same glyph family the
/// pane sub-rows use, one size smaller.
struct TabTypeIcon: View {
    let kind: TabIconKind

    var body: some View {
        switch kind {
        case .ai(let aiKind):
            AIIcon(kind: aiKind)
                .frame(width: 12, height: 12)
        case .terminal:
            TerminalGlyph()
                .stroke(style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                .foregroundColor(Palette.subtleText)
                .frame(width: 12, height: 12)
        case .browser:
            BrowserGlyph()
                .stroke(style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                .foregroundColor(Palette.subtleText)
                .frame(width: 12, height: 12)
        }
    }
}
