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

struct ShortcutsSettingsPane: View {
    @State private var text: String = ShortcutPersistence.currentText()
    @State private var saveError: String?

    var body: some View {
        SettingsPaneShell(title: String(localized: "settings.shortcuts.title")) {
            Text(String(localized: "settings.shortcuts.intro"))
                .font(Typography.body)
                .foregroundColor(SettingsGlass.secondaryText)

            JSONEditorCard(
                label: String(localized: "settings.shortcuts.editor.label"),
                placeholder: String(localized: "settings.editor.placeholder.restart"),
                text: $text,
                saveError: $saveError,
                onSave: { performSave() },
                onResetDefaults: { resetDefaults() },
                isSaveDisabled: false
            )
        }
    }

    private func performSave() {
        do {
            try ShortcutPersistence.save(jsonText: text)
            saveError = nil
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func resetDefaults() {
        text = ShortcutPersistence.defaultsJSON
        saveError = nil
    }
}
