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

/// Common header + ScrollView around a stack of settings sections / cards.
/// Spacing 18 between top-level children matches the section→section gap;
/// cards inside a `SettingsSection` use a tighter 6pt gap.
struct SettingsPaneShell<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title.uppercased())
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .tracking(1.5)
                        .foregroundColor(Palette.foreground)
                    RoundedRectangle(cornerRadius: 0.5)
                        .fill(Palette.cyan.opacity(0.5))
                        .frame(width: 28, height: 1)
                }
                .padding(.bottom, 2)
                content()
            }
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }
}

/// Group of related cards under a small uppercase section header.
/// Use to break panes into themed groups (e.g. "Background", "Theme").
struct SettingsSection<Content: View>: View {
    let label: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label.uppercased())
                .font(Typography.sectionLabel)
                .foregroundColor(Palette.subtleText)
                .tracking(LetterSpacing.sectionLabel)
            VStack(alignment: .leading, spacing: 6) { content() }
        }
    }
}

/// One labeled card. Default form: just label + content. Pass `trailing` to
/// put accessory views (buttons, status pills) right-aligned on the label row.
struct SettingsRowCard<Content: View, Trailing: View>: View {
    let label: String
    @ViewBuilder let content: () -> Content
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Text(label.uppercased())
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
                    .tracking(LetterSpacing.sectionLabel)
                Spacer()
                trailing()
            }
            content()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.white.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.5)
                )
                .overlay(alignment: .top) {
                    Rectangle().fill(Color.white.opacity(0.04)).frame(height: 0.5)
                        .padding(.horizontal, 0.5)
                }
        )
    }
}

extension SettingsRowCard where Trailing == EmptyView {
    init(label: String, @ViewBuilder content: @escaping () -> Content) {
        self.label = label
        self.content = content
        self.trailing = { EmptyView() }
    }
}

/// Multi-line monospaced JSON-style editor used by Shortcuts and Terminal panes.
/// Save / Reset live in the card header (top-right) so the editor itself is the
/// dominant visual element.
struct JSONEditorCard: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    @Binding var saveError: String?
    let onSave: () -> Void
    let onResetDefaults: () -> Void

    var body: some View {
        SettingsRowCard(label: label, content: {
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
                Text(placeholder)
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
            }
        }, trailing: {
            HStack(spacing: 4) {
                Button(String(localized: "settings.editor.reset")) { onResetDefaults() }
                Button(String(localized: "settings.editor.save")) { onSave() }
            }
            .buttonStyle(.borderless)
            .foregroundColor(Palette.cyan)
            .font(Typography.tag)
            .tracking(LetterSpacing.tag)
        })
    }
}
