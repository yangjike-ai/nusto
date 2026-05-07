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

struct SidebarSection<Trailing: View>: View {
    let label: String
    let trailing: Trailing

    init(_ label: String, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.label = label
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(label.uppercased())
                .font(Typography.sectionLabel)
                .foregroundColor(Palette.subtleText)
                .tracking(LetterSpacing.sectionLabel)
                // The trailing Rectangle is height-pinned but width-greedy,
                // so without this the HStack compresses the label and the
                // leading character ("S" of "SPACES", "Q" of "QUICK") is
                // dropped — visible at every window size, not just narrow.
                .fixedSize(horizontal: true, vertical: false)
            Rectangle()
                .fill(Color.white.opacity(0.04))
                .frame(height: 1)
            trailing
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 6)
    }
}
