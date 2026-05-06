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

/// Locked typography per spec §5.1.2.
@MainActor
enum Typography {
    private static let monoName = "JetBrains Mono"

    static func mono(size: CGFloat, weight: Font.Weight = .medium) -> Font {
        if let _ = NSFont(name: monoName, size: size) {
            return .custom(monoName, size: size).weight(weight)
        }
        return .system(size: size, weight: weight, design: .monospaced)
    }

    static let body = mono(size: 12, weight: .medium)
    static let sectionLabel = mono(size: 10, weight: .bold)
    static let tag = mono(size: 9, weight: .bold)
    static let tabTitle = mono(size: 12, weight: .medium)
    static let drawerValue = mono(size: 10, weight: .bold)
}

/// Letter spacing per spec §5.1.2 — apply via `.tracking()`.
enum LetterSpacing {
    static let body: CGFloat = 0.3
    static let sectionLabel: CGFloat = 1.5
    static let tag: CGFloat = 0.5
    static let bigLabel: CGFloat = 2.0
}
