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

enum SessionHue {
    static let palette: [Color] = [
        Color(red: 143/255, green: 184/255, blue: 154/255),  // sage
        Color(red: 200/255, green: 147/255, blue: 128/255),  // clay
        Color(red: 138/255, green: 164/255, blue: 192/255),  // slate
        Color(red: 176/255, green: 151/255, blue: 192/255),  // dusk
        Color(red: 168/255, green: 178/255, blue: 188/255),  // fog
        Color(red: 201/255, green: 182/255, blue: 139/255),  // sand
    ]

    /// Deterministic palette index from a UUID. Same UUID → same color
    /// across launches, even though session IDs themselves regenerate.
    static func paletteIndex(for sessionId: UUID) -> Int {
        let bytes = withUnsafeBytes(of: sessionId.uuid) { Array($0) }
        let hash = bytes.reduce(0 as UInt) { ($0 &* 31) &+ UInt($1) }
        return Int(hash % UInt(palette.count))
    }

    static func color(for sessionId: UUID) -> Color {
        palette[paletteIndex(for: sessionId)]
    }
}
