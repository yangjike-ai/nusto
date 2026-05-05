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

    @State private var hoveredNodeId: UUID?
    /// Internal-coordinate position of the dragged node when the drag
    /// began. Reset on drag end. We re-add the converted delta each
    /// frame so SwiftUI's cumulative translation drives the engine
    /// directly.
    @State private var dragAnchor: (id: UUID, origin: CGPoint)?

    /// How much margin (in points) to leave between the bounding box of
    /// all node positions and the viewport edge.
    private static let viewportPadding: CGFloat = 60

    init(
        store: MemoryStore,
        selectedNodeId: Binding<UUID?>,
        visibleNodeIds: Set<UUID> = [],
        reduceMotion: Bool = false
    ) {
        self.store = store
        self.engine = store.engine
        self._selectedNodeId = selectedNodeId
        self.visibleNodeIds = visibleNodeIds
        self.reduceMotion = reduceMotion
    }

    var body: some View {
        GeometryReader { geo in
            let layoutParams = computeFit(positions: engine.positions, viewport: geo.size)
            let layout = layoutParams.mapped
            let degrees = nodeDegrees()
            let focusId = hoveredNodeId ?? selectedNodeId
            let neighbours = neighbourSet(of: focusId)
            let dimmed = dimmedSet()

            ZStack {
                ForEach(uniqueProjects, id: \.self) { projectKey in
                    clusterBackground(for: projectKey, mapped: layout)
                }

                EdgeRenderer(
                    edges: store.edges,
                    positions: layout,
                    showSimilarity: store.showSimilarityEdges,
                    focusedNodeId: focusId,
                    dimmedNodeIds: dimmed
                )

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
                            degree: degrees[node.id] ?? 0
                        )
                        .onHover { hovering in
                            hoveredNodeId = hovering ? node.id : (hoveredNodeId == node.id ? nil : hoveredNodeId)
                        }
                    }
                }

                if !store.nodes.isEmpty && layout.isEmpty {
                    Text("Computing layout…")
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
                    let degree = degrees[id] ?? 0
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
        .background(
            RadialGradient(colors: [Palette.background, .black],
                           center: .center, startRadius: 100, endRadius: 800)
        )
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

    private var uniqueProjects: [String] {
        Array(Set(store.nodes.compactMap { $0.projectCwd })).sorted()
    }

    private func nodeDegrees() -> [UUID: Int] {
        var out: [UUID: Int] = [:]
        for e in store.edges {
            out[e.from, default: 0] += 1
            out[e.to, default: 0] += 1
        }
        return out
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
