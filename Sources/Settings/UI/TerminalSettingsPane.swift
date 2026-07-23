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

/// Lets the user view / edit ghostty's INI-style config at
/// `~/Library/Application Support/com.mitchellh.ghostty/config`. We
/// don't validate it (ghostty itself is the authority) — just save the
/// text and tell the user a restart is needed. Lives in the JSON
/// editor card for visual consistency even though the format is INI.
struct TerminalSettingsPane: View {
    @State private var text: String = GhosttyConfigStore.currentText()
    @State private var saveError: String?

    var body: some View {
        SettingsPaneShell(title: String(localized: "settings.terminal.title")) {
            Text(String(localized: "settings.terminal.intro"))
                .font(Typography.body)
                .foregroundColor(SettingsGlass.secondaryText)

            JSONEditorCard(
                label: String(format: String(localized: "settings.terminal.editor.label"),
                              GhosttyConfigStore.fileURL.path),
                placeholder: String(localized: "settings.editor.placeholder.restart"),
                text: $text,
                saveError: $saveError,
                onSave: { performSave() },
                onResetDefaults: { resetDefaults() }
            )
        }
    }

    private func performSave() {
        do {
            try GhosttyConfigStore.save(text)
            saveError = nil
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func resetDefaults() {
        text = GhosttyConfigStore.defaultsTemplate
    }
}

/// Reads / writes the ghostty config file. Plain text passthrough —
/// ghostty handles parsing.
enum GhosttyConfigStore {
    static var fileURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return support.appendingPathComponent("com.mitchellh.ghostty/config")
    }

    static var defaultsTemplate: String {
        """
        # ghostty config — see https://ghostty.org/docs/config
        # Examples (uncomment to use):
        # font-family = "JetBrains Mono"
        # font-size = 13
        # theme = "Tokyo Night"
        # cursor-style = block
        # window-padding-x = 8
        # window-padding-y = 8
        """
    }

    static func currentText() -> String {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let s = try? String(contentsOf: fileURL) else {
            return defaultsTemplate
        }
        return s
    }

    static func save(_ text: String) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try text.write(to: fileURL, atomically: true, encoding: .utf8)
    }
}
