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

import Foundation
import SwiftUI

/// All the user-controllable filters applied to the atlas. Owned by
/// AtlasFullMode so its sub-views can both mutate and read it. The
/// `apply` static computes the actual visible node set — pure function,
/// easily unit-testable.
@MainActor
final class AtlasFilterState: ObservableObject {
    /// Free-text search. Matches displayName, content, and section path
    /// (Q3=C). Empty string = no search filter applied.
    @Published var searchText: String = ""
    /// Selected project (`projectCwd`, or "global" for global memories).
    /// Nil = show all projects.
    @Published var activeProject: String?
    /// Sources allowed. Empty set = no source filter (show all).
    @Published var enabledSources: Set<MemorySource> = Set(MemorySource.allCases)
    /// Edge kinds to render.
    @Published var showExplicitEdges: Bool = true
    @Published var showSimilarityEdges: Bool = true
    /// "Show only orphans": nodes with degree 0.
    @Published var orphansOnly: Bool = false
    /// Minimum 7-day hits required to keep a node visible. 0 = no filter.
    @Published var minHits: Int = 0

    /// Reset everything to defaults.
    func resetAll() {
        searchText = ""
        activeProject = nil
        enabledSources = Set(MemorySource.allCases)
        showExplicitEdges = true
        showSimilarityEdges = true
        orphansOnly = false
        minHits = 0
    }

    /// True when the Sources section is in its "all" state — either the
    /// full set is selected or the set is empty. Both map to "no source
    /// filter" inside `visibleIds`, so the sidebar's "全部" row should
    /// light up for either.
    var isAllSourcesActive: Bool {
        enabledSources.isEmpty
            || enabledSources.count == MemorySource.allCases.count
    }

    /// Click handler for a source chip in the sidebar. Models the
    /// "全部 ⇄ specific items" mutual exclusion the user asked for:
    /// - From the all-state, a click isolates that source (drops to {src}).
    /// - From a partial set, a click toggles membership. Emptying the set
    ///   snaps back to the all-state so the user never lands in a "nothing
    ///   visible" trap.
    func toggleSource(_ src: MemorySource) {
        if isAllSourcesActive {
            enabledSources = [src]
            return
        }
        if enabledSources.contains(src) {
            var next = enabledSources
            next.remove(src)
            enabledSources = next.isEmpty
                ? Set(MemorySource.allCases)
                : next
        } else {
            enabledSources.insert(src)
        }
    }

    /// Sidebar "全部" row for the Sources section. Clears any partial
    /// selection back to the all-state.
    func selectAllSources() {
        enabledSources = Set(MemorySource.allCases)
    }

    var hasAnyActiveFilter: Bool {
        !searchText.isEmpty
            || activeProject != nil
            || enabledSources.count != MemorySource.allCases.count
            || !showExplicitEdges
            || !showSimilarityEdges
            || orphansOnly
            || minHits > 0
    }

    /// Hit count for the current search query. nil = search empty.
    /// Computed once per render via `recomputeHits(...)`.
    @Published private(set) var searchHitCount: Int?

    /// "Loading" pulse for the search hint — true between an input
    /// change and the next debounced recompute. Drives the bouncing
    /// dots in the toolbar.
    @Published var searchPending: Bool = false

    /// Recompute searchHitCount over the current node set. Caller
    /// (AtlasFullMode) invokes this on a debounce timer so the dots
    /// have a chance to animate even on small graphs.
    func recomputeSearchHitCount(in nodes: [MemoryNode]) {
        let q = searchText.lowercased()
        guard !q.isEmpty else { searchHitCount = nil; return }
        var n = 0
        for node in nodes where Self.matches(node: node, query: q) { n += 1 }
        searchHitCount = n
        searchPending = false
    }

    /// Compute the IDs that should be rendered *at full opacity*. Nodes
    /// not in the result are still drawn but dimmed by the graph view.
    /// Empty result = no filter applied (graph renders normally).
    static func visibleIds(
        nodes: [MemoryNode],
        edges: [MemoryEdge],
        searchText: String,
        activeProject: String?,
        enabledSources: Set<MemorySource>,
        orphansOnly: Bool,
        minHits: Int
    ) -> Set<UUID> {
        // Skip the dim pass entirely when nothing is filtered — gives
        // the graph view a hint to render every node fully.
        let noFilter = searchText.isEmpty
            && activeProject == nil
            && enabledSources.count == MemorySource.allCases.count
            && !orphansOnly
            && minHits <= 0
        if noFilter { return [] }

        let degree = degreeMap(edges: edges)
        let q = searchText.lowercased()
        var result: Set<UUID> = []
        for n in nodes {
            if !enabledSources.isEmpty && !enabledSources.contains(n.source) { continue }
            if let proj = activeProject {
                if proj == "global" {
                    if n.source != .global { continue }
                } else if n.projectCwd != proj {
                    continue
                }
            }
            if minHits > 0 && n.hitCount < minHits { continue }
            if orphansOnly && (degree[n.id] ?? 0) > 0 { continue }
            if !q.isEmpty {
                if !matches(node: n, query: q) { continue }
            }
            result.insert(n.id)
        }
        return result
    }

    static func matches(node: MemoryNode, query q: String) -> Bool {
        if node.displayName.lowercased().contains(q) { return true }
        if node.content.lowercased().contains(q) { return true }
        if let section = node.sectionPath {
            for s in section where s.lowercased().contains(q) { return true }
        }
        return false
    }

    private static func degreeMap(edges: [MemoryEdge]) -> [UUID: Int] {
        var out: [UUID: Int] = [:]
        for e in edges {
            out[e.from, default: 0] += 1
            out[e.to, default: 0] += 1
        }
        return out
    }
}
