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
    @EnvironmentObject var bgController: BackgroundController
    let reduceMotion: Bool
    @StateObject private var filters = AtlasFilterState()
    @State private var selectedNodeId: UUID?
    @State private var searchDebounce: Task<Void, Never>?
    let onClose: () -> Void

    /// First-load reveal sequence:
    /// 1. `loading` — orbital indicator visible; the LiveLayoutEngine
    ///    runs in the background but nothing else is rendered.
    /// 2. `flying` — nodes animate from the viewport center out to their
    ///    final layout positions (revealProgress 0 → 1).
    /// 3. `tracing` — edges fade in (edgesOpacity 0 → 1).
    /// 4. `done` — steady state, normal interactive graph.
    private enum LoadPhase: Equatable {
        case loading, flying, tracing, done
    }
    @State private var loadPhase: LoadPhase = .loading
    @State private var revealProgress: Double = 0
    @State private var edgesOpacity: Double = 0
    @State private var loadSequenceTask: Task<Void, Never>?
    @State private var fitPulse: Bool = false

    /// What the body should render right now. Three-way split so the
    /// first-launch "scanning but no data yet" window shows the loading
    /// orbit instead of flashing the empty-state CTA.
    private enum DisplayState: Equatable { case loading, empty, populated }
    private var displayState: DisplayState {
        if !store.nodes.isEmpty { return .populated }
        return store.isScanning ? .loading : .empty
    }

    var body: some View {
        ZStack {
            switch displayState {
            case .loading:
                loadingContent.transition(.opacity)
            case .empty:
                emptyContent.transition(.opacity)
            case .populated:
                populatedContent.transition(.opacity)
            }
        }
        // Backdrop has two stacked layers, mirroring the main-window
        // pattern but adapted for "inside the window":
        //   1. SwiftUI Material adds a real frosted-glass blur of the
        //      workspace content sitting behind the Atlas drawer (the
        //      window-level CGS blur only blurs the desktop, which can't
        //      reach through opaque workspace surfaces).
        //   2. The black tint follows the global "Window opacity" slider
        //      so the Atlas drawer dims/lightens in lockstep with the
        //      main window backdrop the user is already used to.
        .background(
            ZStack {
                Rectangle().fill(.regularMaterial)
                Palette.background.opacity(bgController.windowOpacity)
            }
        )
        .animation(
            nustoAnimation(.nustoBar, reduceMotion: reduceMotion),
            value: displayState
        )
        .onExitCommand { onClose() }
        .onAppear { startLoadSequence() }
        .onDisappear {
            store.engine.stop()
            loadSequenceTask?.cancel()
        }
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
            AtlasToolbar(store: store, filters: filters, onClose: onClose, onFit: { fitPulse.toggle() })
            EmptyAtlasView(
                onTryDemo: { store.seedFromDemo() },
                onCreateFirst: { onClose() }
            )
        }
    }

    /// "Scanning ~/.claude" placeholder for the first-launch window before
    /// MemoryStore.refresh() returns. Reuses the orbit from the populated
    /// reveal sequence so the visual idiom for "loading" stays consistent.
    private var loadingContent: some View {
        VStack(spacing: 0) {
            AtlasToolbar(store: store, filters: filters, onClose: onClose, onFit: { fitPulse.toggle() })
            AtlasLoadingOrbit(reduceMotion: reduceMotion)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var populatedContent: some View {
        VStack(spacing: 0) {
            AtlasToolbar(store: store, filters: filters, onClose: onClose, onFit: { fitPulse.toggle() })
            HStack(spacing: 0) {
                AtlasProjectSidebar(store: store, filters: filters)
                AtlasGraphView(
                    store: store,
                    selectedNodeId: $selectedNodeId,
                    visibleNodeIds: visibleIds,
                    reduceMotion: reduceMotion,
                    revealProgress: revealProgress,
                    edgesOpacity: edgesOpacity,
                    showLoadingIndicator: loadPhase == .loading,
                    fitPulse: fitPulse
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                AtlasDetailPanel(
                    store: store,
                    selectedNodeId: selectedNodeId,
                    onJump: { id in selectedNodeId = id }
                )
            }
        }
        // Sync the store-level edge toggle so GraphRenderer's per-frame
        // edge-instance fill respects both filter knobs through one channel.
        .onChange(of: filters.showSimilarityEdges) { v in
            store.showSimilarityEdges = v
        }
        .onAppear { store.showSimilarityEdges = filters.showSimilarityEdges }
    }

    // MARK: - Load sequence

    /// Drives the M2-final reveal: loading → fly → trace → done. The
    /// LiveLayoutEngine runs in the background throughout; we just gate
    /// what's visible and where nodes draw to.
    ///
    /// Re-entry note: `@State` resets every time AtlasFullModeContainer
    /// presents the overlay anew, so the animation plays on each open.
    /// That's intentional — short polish on every open, with the same
    /// loading window covering both the cold-start and warm-start paths.
    private func startLoadSequence() {
        loadSequenceTask?.cancel()
        loadPhase = .loading
        revealProgress = 0
        edgesOpacity = 0

        loadSequenceTask = Task { @MainActor in
            // Reduce-Motion path: drop straight to the steady state with
            // no animation, no orbital, no stagger. SwiftUI handles the
            // null transitions itself. We still need the engine running
            // for the steady-state graph, so kick it off here.
            guard !reduceMotion else {
                store.engine.start()
                loadPhase = .done
                revealProgress = 1
                edgesOpacity = 1
                return
            }

            // Phase 0: hold off the physics engine until the slide-up
            // animation (≈0.22s, see ModalTransition.nustoModal) has
            // finished. While the panel is sliding in, the GPU is busy
            // re-compositing the .regularMaterial blur every frame —
            // adding 30 Hz @Published position publishes on top of that
            // makes SwiftUI rebuild AtlasGraphView's body during slide
            // and visibly steals frames. The orbit alone reads as
            // "loading" while we wait.
            try? await Task.sleep(for: .milliseconds(240))
            if Task.isCancelled { return }
            store.engine.start()

            // Phase 1: orbital indicator visible while the engine settles
            // off-screen. Total loading window stays ≈1.0s so the user
            // perceives the loading step rather than a flash.
            try? await Task.sleep(for: .milliseconds(760))
            if Task.isCancelled { return }

            // Phase 1a: spiral-collapse pause — small breath before the
            // nodes start flying out, mirrors the "pull in" beat in the
            // approved prototype.
            try? await Task.sleep(for: .milliseconds(280))
            if Task.isCancelled { return }

            // Phase 2: nodes ease-out from center → final positions
            withAnimation(.easeOut(duration: 0.8)) {
                loadPhase = .flying
                revealProgress = 1
            }
            try? await Task.sleep(for: .milliseconds(820))
            if Task.isCancelled { return }

            // Phase 3: edges trace in (GraphRenderer applies edgesOpacity
            // as a global multiplier on the edge fragment shader so the
            // "wiring" layer arrives together)
            withAnimation(.easeInOut(duration: 0.7)) {
                loadPhase = .tracing
                edgesOpacity = 1
            }
            try? await Task.sleep(for: .milliseconds(720))
            if Task.isCancelled { return }

            loadPhase = .done
        }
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
