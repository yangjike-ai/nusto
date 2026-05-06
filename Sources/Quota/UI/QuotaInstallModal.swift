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

struct QuotaInstallModal: View {
    let onInstall: () -> Void
    let onSkip: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Track your Claude subscription")
                .font(.title2)
                .foregroundColor(Palette.foreground)

            VStack(alignment: .leading, spacing: 8) {
                Text("nusto can show your Claude 5-hour and 7-day usage in the titlebar.")
                Text("To enable this, nusto will install a tiny script in `~/.claude/settings.json` that captures usage info each time the Claude CLI updates its statusline.")
                    .foregroundColor(Palette.subtleText)
                Text("• Tracking is local — no network calls")
                Text("• If you already have a custom `statusLine.command`, nusto preserves it (wrap mode)")
                Text("• You can uninstall at any time from Settings → Quota")
            }
            .font(Typography.body)
            .foregroundColor(Palette.foreground)

            HStack {
                Button("Skip", role: .cancel) { onSkip() }
                Spacer()
                Button("Install") { onInstall() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 480, height: 320, alignment: .topLeading)
        .background(Palette.background)
    }
}
