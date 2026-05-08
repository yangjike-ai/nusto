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

/// Renders the owner swatch on top of a *browser* pane, *outside* the
/// focusDim envelope. Terminal panes no longer carry a swatch overlay —
/// their binding state is signaled by `BrowserBindingButton` in the
/// footer instead.
///
/// On browser panes, hue comes from `pane.browser?.owner`. The bar is
/// 3pt × 12pt and sits vertically centered within the footer's visible
/// region (which is roughly 24pt tall after `.padding(.vertical, 6)`).
struct BindingSwatchOverlay: View {
    let pane: Pane

    var body: some View {
        if pane.kind == .browser, let sessionId = bondedSessionId {
            Rectangle()
                .fill(SessionHue.color(for: sessionId))
                .frame(width: 3, height: footerSwatchHeight)
                .padding(.leading, footerLeadingInset)
                .padding(.bottom, footerBottomInset)
                .allowsHitTesting(false)
        }
    }

    /// Height of the visible swatch — short enough not to compete with
    /// the footer's primary content (was 24pt with a halo, now 12pt
    /// flat).
    private var footerSwatchHeight: CGFloat { 12 }

    /// `BrowserFooterBar` uses `.padding(.horizontal, 12)`, so 12 lines
    /// the swatch up with the leading edge of the nav-button row.
    private var footerLeadingInset: CGFloat { 12 }

    /// Pushes the bar up to vertical-center within the ~24pt footer.
    /// Footer height = nav-button row (~16pt) + 6pt vertical padding × 2
    /// = ~28pt; centering a 12pt bar means leaving (28-12)/2 = 8pt below
    /// it. Round to 8.
    private var footerBottomInset: CGFloat { 8 }

    private var bondedSessionId: UUID? {
        if case .agent(let sid) = pane.browser?.owner { return sid }
        return nil
    }
}
