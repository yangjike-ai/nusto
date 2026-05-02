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

/// Locked palette per spec §5.1.1.
enum Palette {
    static let background    = Color(hex: 0x0a0a0f)
    static let surface       = Color(hex: 0x15151b)
    static let surfaceLow    = Color(hex: 0x14141c)

    static let foreground    = Color(hex: 0xc0caf5)
    static let subtleText    = Color(hex: 0x565f89)
    static let mutedText     = Color(hex: 0x414868)
    static let dimText       = Color(hex: 0x2f3340)

    static let cyan          = Color(hex: 0x7dcfff)
    static let alertRed      = Color(hex: 0xf7768e)
    static let success       = Color(hex: 0x9ece6a)
    static let warning       = Color(hex: 0xe0af68)
    static let purpleClaude  = Color(hex: 0xbb9af7)
    static let blueCodex     = Color(hex: 0x7aa2f7)

    static func surface(opacity: Double) -> Color {
        surface.opacity(opacity)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red:   Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >>  8) & 0xFF) / 255.0,
            blue:  Double( hex        & 0xFF) / 255.0,
            opacity: 1.0
        )
    }
}
