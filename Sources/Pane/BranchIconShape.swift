// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// Powerline-style branch glyph used in the per-pane footer.
/// Drawn in a 14×14 viewBox; renders crisply at 11×11 in the footer.
struct BranchIconShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 14
        var p = Path()
        // vertical commit lane
        p.move(to: CGPoint(x: 3 * s, y: 2.5 * s))
        p.addLine(to: CGPoint(x: 3 * s, y: 11.5 * s))
        // branch off: horizontal then up
        p.move(to: CGPoint(x: 3 * s, y: 8 * s))
        p.addLine(to: CGPoint(x: 7 * s, y: 8 * s))
        p.addLine(to: CGPoint(x: 9 * s, y: 6 * s))
        p.addLine(to: CGPoint(x: 9 * s, y: 3 * s))
        return p
    }
}

/// Three filled commit dots overlaid on the branch lines. Same viewBox.
struct BranchIconDots: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 14
        let r: CGFloat = 1.2 * s
        let centers: [(CGFloat, CGFloat)] = [(3, 2.5), (3, 11.5), (9, 3)]
        var p = Path()
        for (cx, cy) in centers {
            p.addEllipse(in: CGRect(
                x: cx * s - r, y: cy * s - r,
                width: 2 * r, height: 2 * r
            ))
        }
        return p
    }
}

/// Composite branch icon — strokes the branch lines and fills the
/// commit dots in a single tinted color.
struct BranchIcon: View {
    let color: Color
    var size: CGFloat = 11

    var body: some View {
        ZStack {
            BranchIconShape()
                .stroke(color, style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
            BranchIconDots()
                .fill(color)
        }
        .frame(width: size, height: size)
    }
}

extension BranchState {
    /// Color shared by the branch icon and the branch name text.
    /// dirty trumps diverged at the state level (see `Snapshot.state`).
    var color: Color {
        switch self {
        case .clean:
            return Color(red: 158/255, green: 227/255, blue: 125/255)  // #9ee37d
        case .dirty:
            return Color(red: 255/255, green: 209/255, blue: 102/255)  // #ffd166
        case .diverged:
            return Color(red: 255/255, green: 138/255, blue: 138/255)  // #ff8a8a
        }
    }
}
