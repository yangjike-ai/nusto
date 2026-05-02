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

struct EmptyAtlasView: View {
    let onTryDemo: () -> Void
    let onCreateFirst: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Text("No memories yet")
                .font(Typography.body.weight(.bold))
                .foregroundColor(.white)
            Text("nusto found no CLAUDE.md or auto-memory files in ~/.claude")
                .font(Typography.body)
                .foregroundColor(Palette.subtleText)
                .multilineTextAlignment(.center)

            HStack(spacing: 14) {
                Button("View demo atlas") { onTryDemo() }
                Button("Run claude for 5 min to create your first") { onCreateFirst() }
            }
            .buttonStyle(.borderedProminent)
            .tint(Palette.cyan)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background)
    }
}
