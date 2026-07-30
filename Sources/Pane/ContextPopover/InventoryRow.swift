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

struct InventoryRow: View {
    let item: ContextItem
    let isCached: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(item.displayName)
                .font(.system(size: 11.5))
                .foregroundColor(Color.white.opacity(0.65))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Text(formatK(item.tokenCount))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundColor(Color.white.opacity(0.42))
                .monospacedDigit()
        }
        .frame(height: 18)
    }

    private func formatK(_ n: Int) -> String {
        if n < 1_000 { return "\(n)" }
        let k = Double(n) / 1_000.0
        return String(format: "%.1fk", k)
    }
}
