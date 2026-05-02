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

struct BottomDrawerShell: View {
    @ObservedObject var visibility: DrawerVisibility
    @ObservedObject var store: ContextInventoryStore
    let sourceLabel: String
    let reduceMotion: Bool

    var body: some View {
        VStack(spacing: 0) {
            if visibility.isVisible {
                if visibility.isExpanded {
                    ExpandedDrawerView(store: store, onApplyEvictHint: { })
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                DrawerCollapsedStrip(
                    store: store,
                    sourceLabel: sourceLabel,
                    activeTab: $visibility.activeTab,
                    onExpandRequested: { visibility.toggleExpanded() }
                )
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.8), value: visibility.isVisible)
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.8), value: visibility.isExpanded)
        .onReceive(NotificationCenter.default.publisher(for: .nustoToggleContextDrawer)) { _ in
            visibility.toggleExpanded()
        }
    }
}
