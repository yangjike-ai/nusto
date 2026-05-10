// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// One-shot onboarding tooltip. Displayed once per app install (gated by
/// `nusto.hint.paneClose.shown` in UserDefaults), the first time the
/// user reaches 2+ total panes. Tells them right-click manages the
/// pane and ⌘W closes it.
///
/// Visual: dark rounded card centered above the focused pane's footer
/// with a subtle cyan border. AppModel drives `isVisible` — fade in
/// 200ms, hold 3s, fade out 400ms.
struct PaneCloseHint: View {
    let isVisible: Bool

    var body: some View {
        Text(String(localized: "pane.close.hint"))
            .font(Typography.tag)
            .foregroundColor(Palette.foreground)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(red: 28/255, green: 30/255, blue: 34/255).opacity(0.92))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Palette.cyan.opacity(0.25), lineWidth: 0.5)
                    )
            )
            .opacity(isVisible ? 1 : 0)
            .animation(.easeInOut(duration: isVisible ? 0.2 : 0.4), value: isVisible)
            .allowsHitTesting(false)
    }
}
