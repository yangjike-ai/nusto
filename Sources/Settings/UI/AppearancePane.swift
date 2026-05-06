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

struct AppearancePane: View {
    @EnvironmentObject var appModel: AppModel
    @EnvironmentObject var bgController: BackgroundController

    var body: some View {
        SettingsPaneShell(title: "Appearance") {
            SettingsSection(label: "Background") {
                opacityCard
                blurCard
                inheritsCard
            }
            SettingsSection(label: "Theme") {
                reduceMotionCard
                colorSchemeCard
            }
        }
    }

    // MARK: - Background

    private var opacityCard: some View {
        SettingsRowCard(
            label: "Window opacity",
            content: {
                VStack(alignment: .leading, spacing: 6) {
                    Slider(
                        value: Binding(
                            get: { appModel.settings.appearance.windowOpacity },
                            set: {
                                appModel.settings.appearance.windowOpacity = $0
                                bgController.windowOpacity = $0
                                try? appModel.persist()
                            }),
                        in: 0...1
                    )
                    Text("0% = fully transparent · 100% = solid")
                        .font(Typography.tag)
                        .foregroundColor(Palette.subtleText)
                }
            },
            trailing: {
                Text("\(Int(appModel.settings.appearance.windowOpacity * 100))%")
                    .foregroundColor(Palette.cyan)
                    .font(Typography.body)
            }
        )
    }

    private var blurCard: some View {
        SettingsRowCard(
            label: "Background blur",
            content: {
                VStack(alignment: .leading, spacing: 6) {
                    Slider(
                        value: Binding(
                            get: { Double(appModel.settings.appearance.backgroundBlur) },
                            set: {
                                appModel.settings.appearance.backgroundBlur = Int($0)
                                bgController.blurRadius = Int($0)
                                try? appModel.persist()
                            }),
                        in: 0...40, step: 1
                    )
                    Text("Gaussian blur applied to the desktop behind")
                        .font(Typography.tag)
                        .foregroundColor(Palette.subtleText)
                }
            },
            trailing: {
                Text("\(appModel.settings.appearance.backgroundBlur) px")
                    .foregroundColor(Palette.cyan)
                    .font(Typography.body)
            }
        )
    }

    private var inheritsCard: some View {
        SettingsRowCard(
            label: "Sidebar inherits background",
            content: {
                Text("Sidebar uses same opacity & blur as window")
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
            },
            trailing: {
                Toggle("", isOn: Binding(
                    get: { appModel.settings.appearance.sidebarInheritsBackground },
                    set: {
                        appModel.settings.appearance.sidebarInheritsBackground = $0
                        bgController.sidebarInherits = $0
                        try? appModel.persist()
                    }
                ))
                .labelsHidden()
            }
        )
    }

    // MARK: - Theme

    private var reduceMotionCard: some View {
        SettingsRowCard(
            label: "Reduce motion",
            content: {
                Text("Disable spring animations & cursor blink")
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
            },
            trailing: {
                Toggle("", isOn: Binding(
                    get: { appModel.settings.appearance.reduceMotion },
                    set: {
                        appModel.settings.appearance.reduceMotion = $0
                        try? appModel.persist()
                    }
                ))
                .labelsHidden()
            }
        )
    }

    private var colorSchemeCard: some View {
        SettingsRowCard(label: "Color scheme") {
            HStack {
                Text("Tokyo Night")
                    .font(Typography.body)
                    .foregroundColor(Palette.foreground)
                Spacer()
                Text("More themes coming in v2")
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
            }
        }
    }
}
