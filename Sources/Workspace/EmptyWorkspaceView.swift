// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// Plan 3 §A.9: rendered when the active workspace's pane tree is
/// empty (the user closed the last pane). Centered card with a
/// "+ New Pane" CTA. The workspace itself is NOT auto-closed — closing
/// the workspace is ⌘⇧W (window close), which the user has to invoke
/// explicitly.
struct EmptyWorkspaceView: View {
    let onNewPane: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Text("⌧")
                .font(.system(size: 28))
                .foregroundColor(Palette.dimText)

            Text(String(localized: "workspace.empty.title"))
                .font(Typography.body)
                .foregroundColor(Palette.foreground)

            Text(String(localized: "workspace.empty.subtitle"))
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)

            Button(action: onNewPane) {
                HStack(spacing: 6) {
                    Text(String(localized: "workspace.empty.cta"))
                    Text(String(localized: "workspace.empty.cta.shortcut"))
                        .foregroundColor(Palette.subtleText)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Palette.cyan.opacity(0.10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .strokeBorder(Palette.cyan.opacity(0.30), lineWidth: 0.5)
                        )
                )
                .foregroundColor(Palette.cyan)
                .font(Typography.tag)
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
