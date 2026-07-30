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
import AppKit

struct AtlasSettingsPane: View {
    @EnvironmentObject var appModel: AppModel
    @State private var newCustomPath: String = ""

    var body: some View {
        SettingsPaneShell(title: String(localized: "settings.atlas.title")) {
            sourcesCard
            obsidianCard
            customPathsCard
            Text(String(localized: "settings.atlas.footerHint"))
                .font(Typography.tag)
                .foregroundColor(SettingsGlass.secondaryText)
        }
    }

    private var sourcesCard: some View {
        SettingsRowCard(label: String(localized: "settings.atlas.sources.label")) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(MemorySource.allCases.filter { $0 != .cmuxFork && $0 != .customPath }, id: \.self) { src in
                    sourceRow(src)
                }
            }
        }
    }

    private func sourceRow(_ src: MemorySource) -> some View {
        let isOn = Binding<Bool>(
            get: { appModel.settings.atlas.isEnabled(src) },
            set: { appModel.settings.atlas.enabledSources[src.rawValue] = $0 }
        )
        return HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: isOn).labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle().fill(src.color).frame(width: 7, height: 7)
                    Text(src.label)
                        .font(Typography.body)
                        .foregroundColor(Palette.foreground)
                }
                Text(src.settingsBlurb)
                    .font(Typography.tag)
                    .foregroundColor(SettingsGlass.secondaryText)
            }
            Spacer()
        }
    }

    private var obsidianCard: some View {
        SettingsRowCard(label: String(localized: "settings.atlas.obsidian.label")) {
            HStack(spacing: 8) {
                TextField("/path/to/vault", text: Binding(
                    get: { appModel.settings.atlas.obsidianVaultPath ?? "" },
                    set: { appModel.settings.atlas.obsidianVaultPath = $0.isEmpty ? nil : $0 }
                ))
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced))
                .padding(.horizontal, 10)
                .frame(height: 34)
                .settingsInsetSurface()
                Button(String(localized: "settings.atlas.obsidian.choose")) { pickVault() }
                if appModel.settings.atlas.obsidianVaultPath != nil {
                    Button(String(localized: "settings.atlas.obsidian.clear")) {
                        appModel.settings.atlas.obsidianVaultPath = nil
                    }
                }
            }
            .buttonStyle(.bordered)
            Text(String(localized: "settings.atlas.obsidian.hint"))
                .font(Typography.tag)
                .foregroundColor(SettingsGlass.secondaryText)
        }
    }

    private var customPathsCard: some View {
        SettingsRowCard(label: String(localized: "settings.atlas.customPaths.label")) {
            VStack(alignment: .leading, spacing: 8) {
                if appModel.settings.atlas.customPaths.isEmpty {
                    Text(String(localized: "settings.atlas.customPaths.empty"))
                        .font(Typography.body)
                        .foregroundColor(SettingsGlass.secondaryText)
                }
                ForEach(appModel.settings.atlas.customPaths, id: \.self) { path in
                    HStack {
                        Text(path)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(Palette.foreground)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button(String(localized: "settings.atlas.customPaths.remove")) {
                            appModel.settings.atlas.customPaths.removeAll { $0 == path }
                        }
                        .buttonStyle(.borderless)
                        .foregroundColor(Palette.cyan)
                        .font(Typography.tag)
                    }
                    .padding(.vertical, 2)
                }
                HStack(spacing: 6) {
                    TextField("/path/to/markdown/dir", text: $newCustomPath)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, design: .monospaced))
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .settingsInsetSurface()
                    Button(String(localized: "settings.atlas.customPaths.add")) { addCustomPath() }
                        .buttonStyle(.bordered)
                        .disabled(newCustomPath.isEmpty)
                    Button(String(localized: "settings.atlas.customPaths.browse")) { pickCustomPath() }
                        .buttonStyle(.bordered)
                }
                Text(String(
                    format: String(localized: "settings.atlas.customPaths.extensions"),
                    appModel.settings.atlas.customPathExtensions.joined(separator: ", ")
                ))
                    .font(Typography.tag)
                    .foregroundColor(SettingsGlass.secondaryText)
            }
        }
    }

    private func addCustomPath() {
        let trimmed = newCustomPath.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        if !appModel.settings.atlas.customPaths.contains(trimmed) {
            appModel.settings.atlas.customPaths.append(trimmed)
        }
        newCustomPath = ""
    }

    private func pickVault() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            appModel.settings.atlas.obsidianVaultPath = url.path
        }
    }

    private func pickCustomPath() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            newCustomPath = url.path
        }
    }
}
