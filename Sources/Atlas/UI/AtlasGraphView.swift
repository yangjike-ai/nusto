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

struct AtlasGraphView: View {
    @ObservedObject var store: MemoryStore
    @ObservedObject var engine: LiveLayoutEngine
    @Binding var selectedNodeId: UUID?
    /// IDs that should be rendered at full opacity. Empty = no filter
    /// applied; everything renders normally. When populated (search hits,
    /// project filter), nodes outside this set drop to ~15 % opacity.
    let visibleNodeIds: Set<UUID>
    let reduceMotion: Bool
    /// First-load reveal progress driven by AtlasFullMode. 0 = nodes
    /// collapsed at viewport center (loading state); 1 = nodes at their
    /// final layout positions (steady state). Default 1 means callers
    /// that don't care about the reveal animation render normally.
    let revealProgress: Double
    /// Edge opacity multiplier for the reveal. Edges only become visible
    /// after `revealProgress` reaches 1 and the AtlasFullMode state
    /// machine moves into the edge-trace phase.
    let edgesOpacity: Double
    /// True while the AtlasFullMode is in its initial loading phase.
    /// Drives the on-screen orbital indicator.
    let showLoadingIndicator: Bool

    @State private var hoveredNodeId: UUID?
    /// Internal-coordinate position of the dragged node when the drag
    /// began. Reset on drag end. We re-add the converted delta each
    /// frame so SwiftUI's cumulative translation drives the engine
    /// directly.
    @State private var dragAnchor: (id: UUID, origin: CGPoint)?
    /// Per-node degree (edges count). Walked from `store.edges` only
    /// when the edge set changes, never on every body render — the
    /// live layout engine republishes `positions` at 30 Hz, so any
    /// O(e) computation done inside `body` would run ~30 times per
    /// second for the lifetime of the overlay.
    @State private var cachedNodeDegrees: [UUID: Int] = [:]
    /// Sorted unique project keys. Same rationale as `cachedNodeDegrees`:
    /// recomputed only when `store.nodes` changes.
    @State private var cachedUniqueProjects: [String] = []

    /// How much margin (in points) to leave between the bounding box of
    /// all node positions and the viewport edge.
    private static let viewportPadding: CGFloat = 60

    init(
        store: MemoryStore,
        selectedNodeId: Binding<UUID?>,
        visibleNodeIds: Set<UUID> = [],
        reduceMotion: Bool = false,
        revealProgress: Double = 1,
        edgesOpacity: Double = 1,
        showLoadingIndicator: Bool = false
    ) {
        self.store = store
        self.engine = store.engine
        self._selectedNodeId = selectedNodeId
        self.visibleNodeIds = visibleNodeIds
        self.reduceMotion = reduceMotion
        self.revealProgress = revealProgress
        self.edgesOpacity = edgesOpacity
        self.showLoadingIndicator = showLoadingIndicator
    }

    var body: some View {
        GeometryReader { geo in
            let viewportCenter = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            ZStack {
                if showLoadingIndicator {
                    // Loading-phase short-circuit. The engine keeps
                    // ticking in the background but body returns just
                    // the orbit, so SwiftUI doesn't have to diff the
                    // heavy graph subtree on every position publish.
                    // This kills the per-frame work that was competing
                    // with the slide-up animation for GPU/CPU budget.
                    AtlasLoadingOrbit(reduceMotion: reduceMotion)
                        .position(viewportCenter)
                        .transition(.opacity)
                } else {
                    graphContent(viewport: geo.size, viewportCenter: viewportCenter)
                }
            }
        }
        // Transparent so the Atlas backdrop (windowOpacity + CGS blur)
        // shows through. Cluster glows + edges/nodes do all the visual
        // weight inside the graph area.
        .background(Color.clear)
        // Container-level hover reset: SwiftUI's per-node `.onHover`
        // sometimes misses the "exit" event when the cursor moves out of
        // the graph rapidly, leaving a node visually stuck in the
        // hovered state. `.onContinuousHover` reliably fires `.ended`
        // when the cursor leaves the entire graph rectangle, so we use
        // that as a backstop to clear `hoveredNodeId`.
        .onContinuousHover { phase in
            if case .ended = phase {
                hoveredNodeId = nil
            }
        }
        .onAppear { refreshDerivedCaches() }
        .onChange(of: store.nodes) { _ in refreshDerivedCaches() }
        .onChange(of: store.edges) { _ in refreshDerivedCaches() }
    }

    /// Heavy graph render path. Only invoked when `showLoadingIndicator`
    /// is false; the loading state short-circuits to just the orbit. We
    /// also gate cluster glows + the edge canvas behind `edgesOpacity > 0`
    /// so the flying phase (nodes visible, edges not yet) doesn't pay
    /// for GPU blur passes that would render at opacity 0 anyway.
    @ViewBuilder
    private func graphContent(viewport: CGSize, viewportCenter: CGPoint) -> some View {
        let layoutParams = computeFit(positions: engine.positions, viewport: viewport)
        let layout = layoutParams.mapped
        let focusId = hoveredNodeId ?? selectedNodeId
        let neighbours = neighbourSet(of: focusId)
        let dimmed = dimmedSet()

        ZStack {
            if edgesOpacity > 0 {
                ForEach(cachedUniqueProjects, id: \.self) { projectKey in
                    clusterBackground(for: projectKey, mapped: layout)
                        .opacity(edgesOpacity)
                }

                EdgeRenderer(
                    edges: store.edges,
                    positions: layout,
                    showSimilarity: store.showSimilarityEdges,
                    focusedNodeId: focusId,
                    dimmedNodeIds: dimmed
                )
                .opacity(edgesOpacity)
            }

            ForEach(store.nodes) { node in
                if let pos = layout[node.id] {
                    NodeView(
                        node: node,
                        position: pos,
                        isSelected: selectedNodeId == node.id,
                        isHovered: hoveredNodeId == node.id,
                        isNeighbour: neighbours.contains(node.id),
                        isDimmed: dimmed.contains(node.id),
                        isPinnedByDrag: engine.pinnedByDrag.contains(node.id),
                        onTap: { selectedNodeId = node.id },
                        onDoubleTap: {
                            // Double-click a pinned node to release
                            // it back into the simulation. Otherwise
                            // open the file in the user's editor.
                            if engine.pinnedByDrag.contains(node.id) {
                                engine.unpin(node.id)
                            } else {
                                openInExternalEditor(node)
                            }
                        },
                        onDragChanged: { delta in
                            handleDragChanged(node: node,
                                              delta: delta,
                                              layoutParams: layoutParams)
                        },
                        onDragEnded: { handleDragEnded(node: node) },
                        onHoverChanged: { hovering in
                            hoveredNodeId = hovering
                                ? node.id
                                : (hoveredNodeId == node.id ? nil : hoveredNodeId)
                        },
                        degree: cachedNodeDegrees[node.id] ?? 0,
                        revealProgress: revealProgress,
                        revealCenter: viewportCenter
                    )
                }
            }

            if !store.nodes.isEmpty && layout.isEmpty {
                Text(String(localized: "atlas.graph.computing"))
                    .foregroundColor(Palette.subtleText)
                    .transition(.opacity)
            }

            // Selected-node label: renders below the node so the user
            // can read the name without opening the detail panel.
            // Hidden if the selected node is filtered out (`dimmed`).
            if let id = selectedNodeId,
               !dimmed.contains(id),
               let node = store.nodes.first(where: { $0.id == id }),
               let pos = layout[id] {
                let degree = cachedNodeDegrees[id] ?? 0
                Text(node.displayName)
                    .font(.system(size: 11))
                    .foregroundColor(Color(red: 218/255, green: 220/255, blue: 223/255))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 180)
                    .fixedSize()
                    .position(
                        x: pos.x,
                        y: pos.y + selectedLabelOffset(for: degree)
                    )
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: focusId)
        .animation(.easeInOut(duration: 0.25), value: dimmed)
        .animation(
            nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
            value: layout.isEmpty
        )
    }

    /// Recomputes `cachedNodeDegrees` and `cachedUniqueProjects` from
    /// the current store state. Called from `.onAppear` and whenever
    /// `store.nodes`/`store.edges` change — never per body render.
    private func refreshDerivedCaches() {
        cachedUniqueProjects =
            Array(Set(store.nodes.compactMap { $0.projectCwd })).sorted()

        var degrees: [UUID: Int] = [:]
        for e in store.edges {
            degrees[e.from, default: 0] += 1
            degrees[e.to, default: 0] += 1
        }
        cachedNodeDegrees = degrees
    }

    // MARK: - Computed helpers

    /// Distance below the node center for the selected-node label.
    /// Computed so the gap below the selection ring is roughly constant
    /// (≈8pt) for any node radius. NodeView uses `radius * 4 + 4` for the
    /// ring outer diameter, so the ring extends `(radius*4+4)/2 = 2*radius+2`
    /// below the center; add 8pt gap + ~7pt half text height for the
    /// label center. Mirrors NodeView's `radius` formula.
    private func selectedLabelOffset(for degree: Int) -> CGFloat {
        let r: CGFloat = 2.5 + CGFloat(min(degree, 12)) * 0.35
        return 2 * r + 17
    }

    private func neighbourSet(of focus: UUID?) -> Set<UUID> {
        guard let focus else { return [] }
        var result: Set<UUID> = []
        for e in store.edges {
            if e.from == focus { result.insert(e.to) }
            if e.to == focus { result.insert(e.from) }
        }
        return result
    }

    /// Anything *not* in `visibleNodeIds` (when caller supplied one) is
    /// considered filtered out and dimmed.
    private func dimmedSet() -> Set<UUID> {
        guard !visibleNodeIds.isEmpty else { return [] }
        let allIds = Set(store.nodes.map { $0.id })
        return allIds.subtracting(visibleNodeIds)
    }

    /// Bundled fit-to-view output: the mapped point dictionary plus the
    /// scale factor we used. Inverse mapping needs the scale so a
    /// viewport-space drag delta can be turned back into engine-space.
    private struct FitParams {
        let mapped: [UUID: CGPoint]
        let scale: CGFloat
    }

    /// Linear fit: translate so min(x,y) → 0, scale so max extent fits
    /// `viewport - 2*padding`, then re-center inside the viewport.
    private func computeFit(positions: [UUID: CGPoint], viewport: CGSize) -> FitParams {
        guard !positions.isEmpty, viewport.width > 0, viewport.height > 0 else {
            return FitParams(mapped: [:], scale: 1)
        }
        let xs = positions.values.map(\.x)
        let ys = positions.values.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(),
              let minY = ys.min(), let maxY = ys.max() else {
            return FitParams(mapped: [:], scale: 1)
        }
        let rawW = maxX - minX
        let rawH = maxY - minY
        if rawW < 1 && rawH < 1 {
            return FitParams(
                mapped: positions.mapValues { _ in
                    CGPoint(x: viewport.width / 2, y: viewport.height / 2)
                },
                scale: 1
            )
        }
        let srcW = max(1, rawW)
        let srcH = max(1, rawH)
        let pad = Self.viewportPadding
        let dstW = max(1, viewport.width - pad * 2)
        let dstH = max(1, viewport.height - pad * 2)
        let scale = min(dstW / srcW, dstH / srcH)
        let scaledW = srcW * scale
        let scaledH = srcH * scale
        let originX = (viewport.width - scaledW) / 2
        let originY = (viewport.height - scaledH) / 2
        let mapped = positions.mapValues { p in
            CGPoint(
                x: originX + (p.x - minX) * scale,
                y: originY + (p.y - minY) * scale
            )
        }
        return FitParams(mapped: mapped, scale: scale)
    }

    // MARK: - Drag handling

    private func handleDragChanged(node: MemoryNode, delta: CGSize, layoutParams: FitParams) {
        // First frame of a drag: capture the current engine-space anchor
        // so subsequent translations are deltas from where we started.
        if dragAnchor?.id != node.id {
            guard let origin = engine.positions[node.id] else { return }
            dragAnchor = (id: node.id, origin: origin)
            engine.beginDrag(node.id)
        }
        guard let anchor = dragAnchor else { return }
        let scale = max(0.001, layoutParams.scale)
        // Viewport-pixel delta → engine-coord delta via 1/scale.
        let target = CGPoint(
            x: anchor.origin.x + delta.width / scale,
            y: anchor.origin.y + delta.height / scale
        )
        engine.updateDragPosition(node.id, to: target)
    }

    private func handleDragEnded(node: MemoryNode) {
        guard dragAnchor?.id == node.id else { return }
        dragAnchor = nil
        engine.endDrag()
        // Sticky reposition (Q-C=2): release pins it where dropped.
        // Double-click the node to release back into the simulation.
        if let p = engine.positions[node.id] {
            engine.pin(node.id, at: p)
        }
    }

    private func clusterBackground(for projectKey: String, mapped: [UUID: CGPoint]) -> some View {
        let nodesInProject = store.nodes.filter { $0.projectCwd == projectKey }
        guard !nodesInProject.isEmpty else { return AnyView(EmptyView()) }
        let positions = nodesInProject.compactMap { mapped[$0.id] }
        guard !positions.isEmpty else { return AnyView(EmptyView()) }
        let cx = positions.map(\.x).reduce(0, +) / CGFloat(positions.count)
        let cy = positions.map(\.y).reduce(0, +) / CGFloat(positions.count)
        // Keep cluster glows very subtle — we don't want them competing
        // with the selected/hovered node for attention.
        let color = Palette.foreground.opacity(0.025)
        return AnyView(
            Circle()
                .fill(color)
                .frame(width: 240, height: 180)
                .blur(radius: 36)
                .position(x: cx, y: cy)
        )
    }

    private func openInExternalEditor(_ node: MemoryNode) {
        let url = URL(fileURLWithPath: node.filePath)
        NSWorkspace.shared.open(url)
    }
}

/// First-load loading indicator: 3 small dots orbiting a central pulse.
/// Matches the visual prototype the user approved (M2-final). Drives its
/// rotation off a `TimelineView` so the animation neither leaks nor
/// requires manual cancellation when the parent removes it from the view
/// tree. Honors Reduce Motion by holding a static layout.
struct AtlasLoadingOrbit: View {
    let reduceMotion: Bool

    private static let orbitRadius: CGFloat = 24
    private static let dotSize: CGFloat = 5
    private static let centerSize: CGFloat = 7

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { ctx in
            let angle = reduceMotion ? 0 : rotationAngle(at: ctx.date)
            ZStack {
                Circle()
                    .fill(Palette.purpleClaude)
                    .frame(width: Self.centerSize, height: Self.centerSize)
                    .shadow(color: Palette.purpleClaude.opacity(0.7),
                            radius: 4, x: 0, y: 0)
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .fill(Palette.purpleClaude.opacity(0.85))
                        .frame(width: Self.dotSize, height: Self.dotSize)
                        .offset(x: Self.orbitRadius)
                        .rotationEffect(.degrees(angle + Double(i) * 120))
                }
            }
            .frame(width: Self.orbitRadius * 2 + Self.dotSize,
                   height: Self.orbitRadius * 2 + Self.dotSize)
        }
    }

    /// 1.5 revolutions per second — fast enough to read as "active",
    /// slow enough not to feel jittery.
    private func rotationAngle(at date: Date) -> Double {
        let elapsed = date.timeIntervalSinceReferenceDate
        return (elapsed * 540).truncatingRemainder(dividingBy: 360)
    }
}
