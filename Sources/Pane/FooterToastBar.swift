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

/// Transient one-line status message rendered above the active pane's
/// footer. Source of truth is `AppModel.footerToast`; this view only
/// observes and animates. Auto-clearing logic lives in AppModel so the
/// signal stays accurate across view-tree rebuilds (e.g. workspace
/// switches).
struct FooterToastBar: View {
    let toast: FooterToast?

    var body: some View {
        ZStack {
            if let toast {
                Text(toast.message)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(.white.opacity(0.85))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    // 12pt monospaced text + 6pt vertical padding ≈ 26pt tall;
                    // a corner radius at/above half that renders as a capsule.
                    .glassSurface(cornerRadius: 14)
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
                    )
                    .id(toast.id)
                    .transition(
                        .move(edge: .bottom)
                            .combined(with: .opacity)
                    )
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: toast?.id)
        .allowsHitTesting(false)
    }
}
