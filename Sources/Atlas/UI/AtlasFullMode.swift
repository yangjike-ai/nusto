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
    let reduceMotion: Bool
    @StateObject private var filters = AtlasFilterState()
    @State private var selectedNodeId: UUID?
    @State private var searchDebounce: Task<Void, Never>?
    let onClose: () -> Void

    var body: some View {
        ZStack {
            if store.nodes.isEmpty {
                emptyContent
                    .transition(.opacity)
            } else {
                populatedContent
                    .transition(.opacity)
            }
        }
        .background(Palette.background)
        .animation(
            nustoAnimation(.nustoBar, reduceMotion: reduceMotion),
            value: store.nodes.isEmpty
        )
        .onExitCommand { onClose() }
        .onAppear { store.engine.start() }
        .onDisappear { store.engine.stop() }
        // Keep the active project filter consistent with what's actually
        // in the store (e.g. a project's last memory got deleted).
        .onChange(of: store.nodes) { _ in
            pruneActiveProjectIfMissing()
            // Also re-evaluate the search hit count when the node set
            // changes underneath us (rescan, demo seed).
            filters.recomputeSearchHitCount(in: store.nodes)
        }
        .onChange(of: filters.searchText) { _ in scheduleSearchRecompute() }
    }

    private func scheduleSearchRecompute() {
        // Debounce so the dots actually animate even on tiny graphs and
        // we don't recompute on every keystroke for huge ones.
        searchDebounce?.cancel()
        if filters.searchText.isEmpty {
            filters.searchPending = false
            filters.recomputeSearchHitCount(in: store.nodes)
            return
        }
        filters.searchPending = true
        searchDebounce = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            if Task.isCancelled { return }
            filters.recomputeSearchHitCount(in: store.nodes)
        }
    }

    // MARK: - States

    private var emptyContent: some View {
        VStack(spacing: 0) {
            AtlasToolbar(store: store, filters: filters, onClose: onClose)
            EmptyAtlasView(
                onTryDemo: { store.seedFromDemo() },
                onCreateFirst: { onClose() }
            )
        }
    }

    private var populatedContent: some View {
        VStack(spacing: 0) {
            AtlasToolbar(store: store, filters: filters, onClose: onClose)
            HStack(spacing: 0) {
                AtlasProjectSidebar(store: store, filters: filters)
                AtlasGraphView(
                    store: store,
                    selectedNodeId: $selectedNodeId,
                    visibleNodeIds: visibleIds,
                    reduceMotion: reduceMotion
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                AtlasDetailPanel(
                    store: store,
                    selectedNodeId: selectedNodeId,
                    onJump: { id in selectedNodeId = id }
                )
            }
        }
        // Sync the legacy store-level edge toggle so EdgeRenderer sees
        // both filter knobs through one channel.
        .onChange(of: filters.showSimilarityEdges) { v in
            store.showSimilarityEdges = v
        }
        .onAppear { store.showSimilarityEdges = filters.showSimilarityEdges }
    }

    // MARK: - Filter computation

    private var visibleIds: Set<UUID> {
        AtlasFilterState.visibleIds(
            nodes: store.nodes,
            edges: store.edges,
            searchText: filters.searchText,
            activeProject: filters.activeProject,
            enabledSources: filters.enabledSources,
            orphansOnly: filters.orphansOnly,
            minHits: filters.minHits
        )
    }

    private func pruneActiveProjectIfMissing() {
        guard let proj = filters.activeProject else { return }
        if proj == "global" {
            if !store.nodes.contains(where: { $0.source == .global }) {
                filters.activeProject = nil
            }
        } else if !store.nodes.contains(where: { $0.projectCwd == proj }) {
            filters.activeProject = nil
        }
    }
}
