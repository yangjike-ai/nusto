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
///
/// The slider in Appearance settings clamps to
/// `SettingsModel.Appearance.minWindowOpacity` (65 %), which is also the
/// "least dark" value users can ever pick — anything below that turned
/// the workspace chrome milky-white on light desktops, so the floor
/// lives in the data model rather than as a render-time fudge here.
struct BackgroundView: View {
    /// User's "Window opacity" setting. 1 = fully opaque tint, 0.4 =
    /// most-transparent allowed.
    let opacity: Double

    var body: some View {
        // Slightly-lifted cool-tinted dark from the locked palette instead
        // of pure black. At the default 0.70 opacity, pure #000 over a
        // blurred desktop reads as a harsh "void" — Palette.surface
        // (#15151b) carries a subtle cool tint that lifts the workspace
        // out of pure black without breaking the dark aesthetic.
        Palette.surface
            .opacity(opacity)
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}
