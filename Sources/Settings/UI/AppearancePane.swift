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
        SettingsPaneShell(title: String(localized: "settings.appearance.title")) {
            SettingsSection(label: String(localized: "settings.appearance.section.background")) {
                opacityCard
                blurCard
            }
            SettingsSection(label: String(localized: "settings.appearance.section.theme")) {
                reduceMotionCard
                colorSchemeCard
            }
        }
    }

    // MARK: - Background

    private var opacityCard: some View {
        SettingsRowCard(
            label: String(localized: "settings.appearance.opacity.label"),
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
                        in: SettingsModel.Appearance.minWindowOpacity...1
                    )
                    .tint(Palette.cyan)
                    Text(String(
                        format: String(localized: "settings.appearance.opacity.hint"),
                        "\(Int(SettingsModel.Appearance.minWindowOpacity * 100))"
                    ))
                        .font(Typography.tag)
                        .foregroundColor(SettingsGlass.secondaryText)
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
            label: String(localized: "settings.appearance.blur.label"),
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
                        in: Double(SettingsModel.Appearance.minBackgroundBlur)...80, step: 1
                    )
                    .tint(Palette.cyan)
                    Text(String(localized: "settings.appearance.blur.hint"))
                        .font(Typography.tag)
                        .foregroundColor(SettingsGlass.secondaryText)
                }
            },
            trailing: {
                Text("\(appModel.settings.appearance.backgroundBlur) px")
                    .foregroundColor(Palette.cyan)
                    .font(Typography.body)
            }
        )
    }

    // MARK: - Theme

    private var reduceMotionCard: some View {
        SettingsRowCard(
            label: String(localized: "settings.appearance.reduceMotion.label"),
            content: {
                Text(String(localized: "settings.appearance.reduceMotion.hint"))
                    .font(Typography.tag)
                    .foregroundColor(SettingsGlass.secondaryText)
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
        SettingsRowCard(label: String(localized: "settings.appearance.colorScheme.label")) {
            HStack {
                Text("Tokyo Night")
                    .font(Typography.body)
                    .foregroundColor(Palette.foreground)
                Spacer()
                Text(String(localized: "settings.appearance.colorScheme.future"))
                    .font(Typography.tag)
                    .foregroundColor(SettingsGlass.secondaryText)
            }
        }
    }
}
