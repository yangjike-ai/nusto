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

struct OwnerSwatch: View {
    let owner: Pane.BrowserState.Owner

    var body: some View {
        switch owner {
        case .agent(let sid):
            Rectangle()
                .fill(SessionHue.color(for: sid))
                .frame(width: 3)
                .shadow(color: SessionHue.color(for: sid).opacity(0.55), radius: 4)
        case .free:
            Color.clear.frame(width: 0)
        }
    }
}
