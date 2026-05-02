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
    @Binding var selectedNodeId: UUID?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // Cluster glow backgrounds (one per project)
                ForEach(uniqueProjects, id: \.self) { projectKey in
                    clusterBackground(for: projectKey, in: geo.size)
                }

                EdgeRenderer(edges: store.edges, positions: store.positions, showSimilarity: store.showSimilarityEdges)

                ForEach(store.nodes) { node in
                    if let pos = store.positions[node.id] {
                        NodeView(
                            node: node,
                            position: pos,
                            isSelected: selectedNodeId == node.id,
                            onTap: { selectedNodeId = node.id },
                            onDoubleTap: { openInExternalEditor(node) }
                        )
                    }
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

    private func clusterBackground(for projectKey: String, in size: CGSize) -> some View {
        let nodesInProject = store.nodes.filter { $0.projectCwd == projectKey }
        guard !nodesInProject.isEmpty else { return AnyView(EmptyView()) }

        let positions = nodesInProject.compactMap { store.positions[$0.id] }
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
        // Plan 5 v1: open in user's $EDITOR via cmux pane (deferred wiring)
        // For now: NSWorkspace open the file URL.
        let url = URL(fileURLWithPath: node.filePath)
        NSWorkspace.shared.open(url)
    }
}
