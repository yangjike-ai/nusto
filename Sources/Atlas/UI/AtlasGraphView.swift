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

    init(store: MemoryStore, selectedNodeId: Binding<UUID?>) {
        self.store = store
        self.engine = store.engine
        self._selectedNodeId = selectedNodeId
    }

    /// How much margin (in points) to leave between the bounding box of
    /// all node positions and the viewport edge. Avoids drawing on top of
    /// the toolbar / sidebars and gives node circles room to render.
    private static let viewportPadding: CGFloat = 40

    var body: some View {
        GeometryReader { geo in
            // Layout is computed in an arbitrary 1200×800 coordinate system;
            // here we fit-to-view by computing the position bounding box and
            // scaling/translating so it fills the actual viewport with padding.
            // Without this, most nodes land outside the visible area on any
            // canvas that doesn't happen to be 1200×800.
            let layout = fitToView(positions: engine.positions, viewport: geo.size)
            ZStack {
                ForEach(uniqueProjects, id: \.self) { projectKey in
                    clusterBackground(for: projectKey, mapped: layout)
                }

                EdgeRenderer(
                    edges: store.edges,
                    positions: layout,
                    showSimilarity: store.showSimilarityEdges
                )

                ForEach(store.nodes) { node in
                    if let pos = layout[node.id] {
                        NodeView(
                            node: node,
                            position: pos,
                            isSelected: selectedNodeId == node.id,
                            onTap: { selectedNodeId = node.id },
                            onDoubleTap: { openInExternalEditor(node) }
                        )
                    }
                }

                if store.nodes.isEmpty == false && layout.isEmpty {
                    Text("Computing layout…")
                        .foregroundColor(Palette.subtleText)
                }
            }
        }
        .background(
            RadialGradient(colors: [Palette.background, .black],
                           center: .center, startRadius: 100, endRadius: 800)
        )
    }

    private var uniqueProjects: [String] {
        Array(Set(store.nodes.compactMap { $0.projectCwd })).sorted()
    }

    /// Linear fit: translate so min(x,y) → 0, scale so max extent fits
    /// `viewport - 2*padding`, then re-center inside the viewport. Single
    /// node degenerates to viewport center.
    private func fitToView(positions: [UUID: CGPoint], viewport: CGSize) -> [UUID: CGPoint] {
        guard !positions.isEmpty, viewport.width > 0, viewport.height > 0 else { return [:] }
        let xs = positions.values.map(\.x)
        let ys = positions.values.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(),
              let minY = ys.min(), let maxY = ys.max() else { return [:] }
        let rawW = maxX - minX
        let rawH = maxY - minY
        // Single-node (or all coincident): center, no scale.
        if rawW < 1 && rawH < 1 {
            return positions.mapValues { _ in CGPoint(x: viewport.width / 2, y: viewport.height / 2) }
        }
        let srcW = max(1, rawW)
        let srcH = max(1, rawH)
        let pad = Self.viewportPadding
        let dstW = max(1, viewport.width - pad * 2)
        let dstH = max(1, viewport.height - pad * 2)
        let scale = min(dstW / srcW, dstH / srcH)
        // Center the scaled bbox in the viewport.
        let scaledW = srcW * scale
        let scaledH = srcH * scale
        let originX = (viewport.width - scaledW) / 2
        let originY = (viewport.height - scaledH) / 2
        return positions.mapValues { p in
            CGPoint(
                x: originX + (p.x - minX) * scale,
                y: originY + (p.y - minY) * scale
            )
        }
    }

    private func clusterBackground(for projectKey: String, mapped: [UUID: CGPoint]) -> some View {
        let nodesInProject = store.nodes.filter { $0.projectCwd == projectKey }
        guard !nodesInProject.isEmpty else { return AnyView(EmptyView()) }

        let positions = nodesInProject.compactMap { mapped[$0.id] }
        guard !positions.isEmpty else { return AnyView(EmptyView()) }

        let cx = positions.map(\.x).reduce(0, +) / CGFloat(positions.count)
        let cy = positions.map(\.y).reduce(0, +) / CGFloat(positions.count)

        let color = nodesInProject.first!.source.color.opacity(0.06)

        return AnyView(
            Circle()
                .fill(color)
                .frame(width: 200, height: 140)
                .blur(radius: 30)
                .position(x: cx, y: cy)
        )
    }

    private func openInExternalEditor(_ node: MemoryNode) {
        let url = URL(fileURLWithPath: node.filePath)
        NSWorkspace.shared.open(url)
    }
}
