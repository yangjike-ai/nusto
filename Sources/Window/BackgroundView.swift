// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
// Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import SwiftUI

/// Single tint rectangle that sits behind all window content. Combined
/// with the genuinely-transparent NSWindow, this gives the user-controlled
/// "opacity" — high opacity = nearly opaque black overlay, low opacity =
/// desktop pixels show through. Blur is set at the window level (see
/// `WindowBackgroundBlur`), not here.
struct BackgroundView: View {
    /// User's "Window opacity" setting. 1 = slider fully right (fully
    /// opaque). 0 = slider fully left, but we still apply a small black
    /// floor (`baselineTint`) so the desktop colors don't bleed through
    /// hard enough to wash the chrome out at low slider values — without
    /// it, the new 10 % default looked like a milky-white pane on a
    /// light desktop.
    let opacity: Double

    /// Always-on black layer that sits below the user-controllable tint.
    /// Tuned so that slider = 0 still produces a readable dim glass look
    /// (≈15 % black) while slider = 1 still composites to fully opaque.
    private static let baselineTint: Double = 0.15

    var body: some View {
        let userScaled = (1.0 - Self.baselineTint) * opacity
        let effective = Self.baselineTint + userScaled
        Color.black
            .opacity(effective)
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}
