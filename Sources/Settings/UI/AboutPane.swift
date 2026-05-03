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

struct AboutPane: View {
    var body: some View {
        SettingsPaneShell(title: "About") {
            SettingsRowCard(label: "Version") {
                let info = Bundle.main.infoDictionary
                let version = info?["CFBundleShortVersionString"] as? String ?? "dev"
                let build = info?["CFBundleVersion"] as? String ?? "?"
                Text("nusto v\(version)  ·  build \(build)")
                    .font(Typography.body)
                    .foregroundColor(Palette.foreground)
            }
            SettingsRowCard(label: "License") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("AGPL-3.0-or-later. Source code is the executable.")
                        .font(Typography.body)
                        .foregroundColor(Palette.foreground)
                    Text("Embeds GhosttyKit (MIT, see ghostty/LICENSE in the source tree).")
                        .font(Typography.tag)
                        .foregroundColor(Palette.subtleText)
                }
            }
        }
    }
}
