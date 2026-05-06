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

struct LetterformTag: View {
    let text: String
    let color: Color
    let style: Style

    enum Style { case plain, chip }

    init(_ text: String, color: Color, style: Style = .plain) {
        self.text = text
        self.color = color
        self.style = style
    }

    var normalizedText: String { text.uppercased() }

    var body: some View {
        switch style {
        case .plain:
            Text(normalizedText)
                .font(Typography.tag)
                .foregroundColor(color)
                .tracking(LetterSpacing.tag)

        case .chip:
            Text(normalizedText)
                .font(Typography.tag)
                .foregroundColor(color)
                .tracking(LetterSpacing.tag)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 2)
                        .fill(color.opacity(0.10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(color.opacity(0.30), lineWidth: 1)
                        )
                )
        }
    }
}

extension LetterformTag {
    static func claude(style: Style = .plain) -> LetterformTag { .init("CLAUDE", color: Palette.purpleClaude, style: style) }
    static func codex(style: Style = .plain)  -> LetterformTag { .init("CODEX", color: Palette.blueCodex, style: style) }
    static func shell()  -> LetterformTag { .init("SHELL", color: Palette.subtleText) }
    static func web()    -> LetterformTag { .init("WEB", color: Palette.purpleClaude.opacity(0.7)) }
    static func ctx(style: Style = .plain) -> LetterformTag { .init("CTX", color: Palette.cyan, style: style) }
    static func cache(style: Style = .plain) -> LetterformTag { .init("CACHE", color: Palette.success, style: style) }
    static func mem() -> LetterformTag { .init("MEM", color: Palette.purpleClaude) }
}
