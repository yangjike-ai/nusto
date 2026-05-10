// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// Bottom-of-window banner that appears for 5s after a pane (or batch
/// of panes) closes. Surfaces an Undo button + ⌘Z hint + a decrementing
/// seconds counter so the user knows the recovery window is finite.
///
/// AppModel drives the `count`, `secondsRemaining`, and visibility
/// state. Click the button — or press ⌘Z (handled at the menu) — to
/// restore the quarantined panes.
struct UndoCloseToast: View {
    let count: Int                     // 1 for single, n for batch
    let secondsRemaining: Int
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Palette.alertRed)
                .frame(width: 5, height: 5)
                .shadow(color: Palette.alertRed.opacity(0.6), radius: 3)

            Text(label)
                .font(Typography.body)
                .foregroundColor(Palette.foreground)

            Text("·")
                .foregroundColor(Palette.subtleText)

            Button(String(localized: "undoClose.action"), action: onUndo)
                .buttonStyle(.plain)
                .foregroundColor(Palette.cyan)

            Text("⌘Z")
                .font(.system(size: 9.5, design: .monospaced))
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.white.opacity(0.06))
                )
                .foregroundColor(Palette.foreground.opacity(0.7))

            Text("\(secondsRemaining)s")
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(Palette.subtleText)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color(red: 28/255, green: 30/255, blue: 34/255).opacity(0.95))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                )
        )
        .shadow(color: Color.black.opacity(0.40), radius: 8, x: 0, y: 4)
    }

    private var label: String {
        if count == 1 {
            return String(localized: "undoClose.label")
        }
        return String(format: String(localized: "undoClose.batch"), count)
    }
}
