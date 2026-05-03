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

struct AtlasFullMode: View {
    @ObservedObject var store: MemoryStore
    @State private var selectedNodeId: UUID?
    @State private var searchText: String = ""
    @State private var activeProject: String?
    let onClose: () -> Void

    var body: some View {
        if store.nodes.isEmpty {
            VStack(spacing: 0) {
                AtlasToolbar(store: store, searchText: $searchText, onClose: onClose)
                EmptyAtlasView(
                    onTryDemo: { store.seedFromDemo() },
                    onCreateFirst: { onClose() }
                )
            }
            .background(Palette.background)
            .onExitCommand { onClose() }
            .onAppear { store.engine.start() }
            .onDisappear { store.engine.stop() }
        } else {
            VStack(spacing: 0) {
                AtlasToolbar(store: store, searchText: $searchText, onClose: onClose)
                HStack(spacing: 0) {
                    AtlasProjectSidebar(store: store, activeProject: $activeProject)
                    AtlasGraphView(store: store, selectedNodeId: $selectedNodeId)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    AtlasDetailPanel(store: store, selectedNodeId: selectedNodeId)
                }
            }
            .background(Palette.background)
            .onExitCommand { onClose() }
            .onAppear { store.engine.start() }
            .onDisappear { store.engine.stop() }
        }
    }
}
