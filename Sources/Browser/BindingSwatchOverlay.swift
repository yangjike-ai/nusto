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

/// Renders the owner swatch on top of a pane, *outside* the focusDim
/// envelope. This way the binding signal stays vivid even when the pane
/// is unfocused (and dimmed). For browser panes, hue comes from
/// `pane.browser?.owner`. For terminal panes with an AI session, hue
/// comes from `PaneAIRegistry.aiSessionId(for:)`.
struct BindingSwatchOverlay: View {
    let pane: Pane
    @ObservedObject private var aiRegistry: PaneAIRegistry = .shared

    var body: some View {
        if let sessionId = resolvedSessionId {
            Rectangle()
                .fill(SessionHue.color(for: sessionId))
                .frame(width: 3, height: footerHeight)
                .padding(.leading, footerLeadingInset)
                .padding(.bottom, footerBottomInset)
                .shadow(color: SessionHue.color(for: sessionId).opacity(0.55), radius: 4)
                .allowsHitTesting(false)
        }
    }

    /// Pixel measurements should match the BrowserFooterBar's footer geometry.
    /// BrowserFooterBar uses .padding(.horizontal, 12) + .padding(.vertical, 6),
    /// so the leading inset is 12 and the bottom is 6 from the pane bottom.
    /// Footer height is whatever the HStack content + vertical padding yields —
    /// approximate as ~24pt; actual value is dynamic and not critical.
    private var footerHeight: CGFloat { 24 }
    private var footerLeadingInset: CGFloat { 12 }
    private var footerBottomInset: CGFloat { 6 }

    private var resolvedSessionId: UUID? {
        switch pane.kind {
        case .browser:
            if case .agent(let sid) = pane.browser?.owner { return sid }
            return nil
        case .terminal:
            return aiRegistry.aiSessionId(for: pane.id)
        }
    }
}
