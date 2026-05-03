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

/// Common header + ScrollView around a stack of settings cards.
struct SettingsPaneShell<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.bottom, 4)
                content()
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }
}

/// One labeled card. Use for any single setting.
struct SettingsRowCard<Content: View>: View {
    let label: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label.uppercased())
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .tracking(LetterSpacing.sectionLabel)
            content()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.white.opacity(0.025))
        )
    }
}

/// Multi-line monospaced JSON-style editor used by Shortcuts and Terminal panes.
struct JSONEditorCard: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    @Binding var saveError: String?
    let onSave: () -> Void
    let onResetDefaults: () -> Void

    var body: some View {
        SettingsRowCard(label: label) {
            VStack(alignment: .leading, spacing: 8) {
                TextEditor(text: $text)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(Palette.foreground)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 220)
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color.black.opacity(0.25))
                            .overlay(
                                RoundedRectangle(cornerRadius: 5)
                                    .strokeBorder(Color.white.opacity(0.06), lineWidth: 1)
                            )
                    )
                if let err = saveError {
                    Text(err)
                        .font(Typography.tag)
                        .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.45))
                }
                HStack {
                    Button("Save") { onSave() }
                    Button("Reset to defaults") { onResetDefaults() }
                    Spacer()
                    Text(placeholder)
                        .font(Typography.tag)
                        .foregroundColor(Palette.subtleText)
                }
                .buttonStyle(.borderless)
                .foregroundColor(Palette.cyan)
                .font(Typography.body)
            }
        }
    }
}
