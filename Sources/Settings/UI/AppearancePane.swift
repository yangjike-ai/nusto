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
        Form {
            Section {
                opacityRow
                blurRow
                inheritsRow
            } header: {
                Text("Background")
                    .font(Typography.sectionLabel)
                    .foregroundColor(Palette.cyan)
                    .tracking(LetterSpacing.sectionLabel)
            }

            Section {
                reduceMotionRow
                themeRow
            } header: {
                Text("Theme")
                    .font(Typography.sectionLabel)
                    .foregroundColor(Palette.cyan)
                    .tracking(LetterSpacing.sectionLabel)
            }
        }
        .formStyle(.grouped)
        .background(Palette.background)
    }

    private var opacityRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Window Opacity")
                Spacer()
                Text("\(Int(appModel.settings.appearance.windowOpacity * 100))%")
                    .foregroundColor(Palette.cyan)
                    .font(Typography.body)
            }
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
    }

    private var blurRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Background Blur")
                Spacer()
                Text("\(appModel.settings.appearance.backgroundBlur) px")
                    .foregroundColor(Palette.cyan)
                    .font(Typography.body)
            }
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
    }

    private var inheritsRow: some View {
        Toggle(isOn: Binding(
            get: { appModel.settings.appearance.sidebarInheritsBackground },
            set: {
                appModel.settings.appearance.sidebarInheritsBackground = $0
                bgController.sidebarInherits = $0
                try? appModel.persist()
            }
        )) {
            VStack(alignment: .leading) {
                Text("Sidebar Inherits Background")
                Text("Sidebar uses same opacity & blur as window")
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
            }
        }
    }

    private var reduceMotionRow: some View {
        Toggle(isOn: Binding(
            get: { appModel.settings.appearance.reduceMotion },
            set: {
                appModel.settings.appearance.reduceMotion = $0
                try? appModel.persist()
            }
        )) {
            VStack(alignment: .leading) {
                Text("Reduce Motion")
                Text("Disable spring animations & cursor blink")
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
            }
        }
    }

    private var themeRow: some View {
        Picker("Color Scheme", selection: .constant("Tokyo Night")) {
            Text("Tokyo Night").tag("Tokyo Night")
        }
        .disabled(true)
        .help("More themes coming in v2")
    }
}
