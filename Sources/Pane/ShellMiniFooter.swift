// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// Hover-only thin strip at the bottom of a plain shell pane. Empty bar by
/// design — its only job is to provide a backdrop hint of "there is chrome
/// here" so the close pill that floats on top doesn't look orphaned.
/// Static layout is unchanged when not hovered.
///
/// Pointer-events disabled (`allowsHitTesting(false)`) so scrolling and
/// clicks pass through to the terminal underneath. The close pill above
/// is the only interactive element in the strip's footprint.
struct ShellMiniFooter: View {
    let isVisible: Bool

    var body: some View {
        Rectangle()
            .fill(Color.black.opacity(0.40))
            .overlay(
                Rectangle()
                    .fill(Color.white.opacity(0.06))
                    .frame(height: 1),
                alignment: .top
            )
            .frame(height: 22)
            .opacity(isVisible ? 1 : 0)
            .allowsHitTesting(false)
            .animation(.spring(response: 0.22, dampingFraction: 0.85), value: isVisible)
    }
}
