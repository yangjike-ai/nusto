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
            Text(String(localized: "quota.install.title"))
                .font(.title2)
                .foregroundColor(Palette.foreground)

            VStack(alignment: .leading, spacing: 8) {
                Text(String(localized: "quota.install.body.intro"))
                Text(String(localized: "quota.install.body.detail"))
                    .foregroundColor(Palette.subtleText)
                Text(String(localized: "quota.install.body.bullet1"))
                Text(String(localized: "quota.install.body.bullet2"))
                Text(String(localized: "quota.install.body.bullet3"))
            }
            .font(Typography.body)
            .foregroundColor(Palette.foreground)

            HStack {
                Button(String(localized: "quota.install.skip"), role: .cancel) { onSkip() }
                Spacer()
                Button(String(localized: "quota.install.install")) { onInstall() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 480, height: 320, alignment: .topLeading)
        .glassSurface(cornerRadius: 12)
    }
}
