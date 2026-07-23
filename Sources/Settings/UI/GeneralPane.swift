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

import AppKit
import SwiftUI

struct GeneralPane: View {
    @EnvironmentObject private var appModel: AppModel

    /// The override that was loaded when the pane appeared. Used to detect
    /// whether the picker now diverges from the persisted-and-applied value
    /// so we can surface the "Restart to apply" hint.
    @State private var loadedOverride: String = "system"
    @State private var pendingOverride: String = "system"

    var body: some View {
        SettingsPaneShell(title: String(localized: "settings.general.title")) {
            SettingsRowCard(label: String(localized: "settings.general.persistence.label")) {
                Text(String(localized: "settings.general.persistence.body"))
                    .font(Typography.body)
                    .foregroundColor(SettingsGlass.secondaryText)
            }
            SettingsRowCard(label: String(localized: "settings.general.multiWindow.label")) {
                Text(String(localized: "settings.general.multiWindow.body"))
                    .font(Typography.body)
                    .foregroundColor(SettingsGlass.secondaryText)
            }

            SettingsSection(label: String(localized: "settings.general.language.section")) {
                SettingsRowCard(label: String(localized: "settings.general.language.label")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("", selection: $pendingOverride) {
                            Text(String(localized: "settings.general.language.option.system"))
                                .tag("system")
                            Text(String(localized: "settings.general.language.option.en"))
                                .tag("en")
                            Text(String(localized: "settings.general.language.option.zhHans"))
                                .tag("zh-Hans")
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .onChange(of: pendingOverride) { newValue in
                            appModel.settings.general.languageOverride = newValue
                            try? appModel.persist()
                        }

                        if pendingOverride != loadedOverride {
                            HStack(spacing: 8) {
                                Text(String(localized: "settings.general.language.restartHint"))
                                    .font(Typography.tag)
                                    .foregroundColor(SettingsGlass.secondaryText)
                                Button(String(localized: "settings.general.language.restartButton")) {
                                    relaunchApp()
                                }
                                .buttonStyle(.borderless)
                                .foregroundColor(Palette.cyan)
                                .font(Typography.tag)
                                .tracking(LetterSpacing.tag)
                            }
                        }
                    }
                }
            }
        }
        .onAppear {
            loadedOverride = appModel.settings.general.languageOverride
            pendingOverride = loadedOverride
        }
    }

    /// Spawn a fresh instance via `/usr/bin/open -n` and exit the current
    /// process. `open -n` doesn't require any extra entitlements and is
    /// the same approach Sparkle / system updaters use.
    private func relaunchApp() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.launchPath = "/usr/bin/open"
        task.arguments = ["-n", path]
        try? task.run()
        NSApp.terminate(nil)
    }
}
