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
    @EnvironmentObject var appModel: AppModel

    var body: some View {
        SettingsPaneShell(title: "About") {
            SettingsRowCard(label: "Version") {
                let info = Bundle.main.infoDictionary
                let version = info?["CFBundleShortVersionString"] as? String ?? "dev"
                let build = info?["CFBundleVersion"] as? String ?? "?"
                Text("Nusto v\(version)  ·  build \(build)")
                    .font(Typography.body)
                    .foregroundColor(Palette.foreground)
            }
            SettingsRowCard(label: "Heartbeat") {
                VStack(alignment: .leading, spacing: 4) {
                    Text(heartbeatStatusText)
                        .font(Typography.body)
                        .foregroundColor(Palette.foreground)
                    Text("Interval: \(appModel.heartbeat.latestIntervalSeconds)s")
                        .font(Typography.tag)
                        .foregroundColor(Palette.subtleText)
                    if let error = appModel.heartbeat.latestError {
                        Text(error)
                            .font(Typography.tag)
                            .foregroundColor(Palette.warning)
                    }
                }
            }
            SettingsRowCard(label: "Update") {
                VStack(alignment: .leading, spacing: 6) {
                    updateStatus
                    Button("Check for updates") {
                        appModel.heartbeat.triggerNow()
                    }
                }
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

    private var heartbeatStatusText: String {
        guard let latestServerTime = appModel.heartbeat.latestServerTime else {
            return "Waiting for first heartbeat"
        }
        return "Last server time: \(latestServerTime)"
    }

    @ViewBuilder
    private var updateStatus: some View {
        switch appModel.update.state {
        case .idle:
            Text("No verified update ready")
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
        case .downloading(let version):
            Text("Downloading \(version)")
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
        case .verifying(let version):
            Text("Verifying \(version)")
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
        case .readyToInstall(let ready):
            Text("Ready to install \(ready.targetVersion)")
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
        case .installing(let version):
            Text("Installing \(version)")
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
        case .failed(let failure):
            Text(failure.localizedDescription)
                .font(Typography.body)
                .foregroundColor(Palette.warning)
        }
    }
}
