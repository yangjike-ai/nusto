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
import Combine

/// Continuously-running force-directed layout. Owned by `MemoryStore` but
/// only ticks while the atlas overlay is on screen — `start()` from
/// `AtlasFullMode.onAppear`, `stop()` from `.onDisappear`. Dropping the
/// timer when nothing is watching keeps idle CPU at zero.
///
/// The engine integrates one step per tick at low alpha so nodes
/// "breathe" near their equilibrium rather than snapping. When new nodes
/// arrive (rescan), they're seeded near a related neighbour and the alpha
/// is briefly boosted so the graph re-equilibrates quickly.
@MainActor
final class LiveLayoutEngine: ObservableObject {
    @Published private(set) var positions: [UUID: CGPoint] = [:]

    /// 30 Hz is plenty for the small graphs we render and keeps the
    /// frame budget tiny. SwiftUI re-renders on every published change.
    private let tickRate: Double = 1.0 / 30.0

    // Physics parameters tuned for ~10–200 node graphs. Stronger
    // repulsion than the one-shot layout because we run forever — we
    // need a stable equilibrium, not a wide initial spread.
    private let springLength: CGFloat = 110
    private let springStiffness: CGFloat = 0.04
    private let repulsion: CGFloat = 7000
    private let damping: CGFloat = 0.82
    /// Continuous baseline alpha — higher = more "alive" wobble, lower
    /// = stiller. 0.04 is the sweet spot in mockups.
    private let baselineAlpha: CGFloat = 0.04
    /// Alpha used right after a data change, decays back to baseline.
    private let burstAlpha: CGFloat = 0.4
    private let alphaDecay: CGFloat = 0.92
    /// Above this node count, we treat the graph as "too big for live
    /// physics": baseline alpha goes to 0, post-data burst is suppressed,
    /// and the integrator skips ticks once motion is below the publish
    /// threshold. The values seen in real use (314 obsidian nodes) put
    /// 30Hz × O(N²) physics + 314-NodeView SwiftUI rebuilds on the main
    /// thread, which the user reported as a hard freeze.
    private let largeGraphThreshold: Int = 150

    private var nodes: [MemoryNode] = []
    private var edges: [MemoryEdge] = []
    private var velocities: [UUID: CGPoint] = [:]
    private var alpha: CGFloat = 0
    private var timer: Timer?
    /// Coordinate space used internally; viewport mapping is the view's job.
    private let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)

    /// Nodes the user has dragged into place. Their position is fixed —
    /// the integrator skips them. Other nodes still feel their repulsion
    /// / spring forces, so the graph rearranges around them.
    @Published private(set) var pinnedByDrag: Set<UUID> = []
    /// While the user is actively dragging, we suppress integration on
    /// the dragged node and the alpha bursts to keep the rest of the
    /// graph reactive.
    private var activeDragId: UUID?

    func pin(_ id: UUID, at position: CGPoint) {
        positions[id] = position
        velocities[id] = .zero
        pinnedByDrag.insert(id)
        alpha = max(alpha, 0.25)
    }

    func unpin(_ id: UUID) {
        pinnedByDrag.remove(id)
        alpha = max(alpha, 0.25)
    }

    func beginDrag(_ id: UUID) { activeDragId = id }
    func endDrag() { activeDragId = nil }
    func updateDragPosition(_ id: UUID, to point: CGPoint) {
        positions[id] = point
        velocities[id] = .zero
        // Burst alpha so neighbours can shove out of the way smoothly.
        alpha = max(alpha, 0.3)
    }

    func start() {
        guard timer == nil else { return }
        // Boost alpha so the first frames after a long pause animate
        // visibly instead of imperceptibly creeping.
        alpha = max(alpha, baselineAlpha)
        timer = Timer.scheduledTimer(withTimeInterval: tickRate, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Inject pre-computed positions (one-shot layout, demo seed). Used
    /// once after process start so the engine doesn't have to converge
    /// from random initial conditions.
    func seed(positions: [UUID: CGPoint]) {
        self.positions = positions
        self.velocities = positions.mapValues { _ in .zero }
    }

    /// Replace the data set. Existing nodes keep their positions /
    /// velocities; new nodes are seeded near a neighbour (or a project
    /// cluster centroid if isolated). Removed nodes are dropped.
    func setData(nodes newNodes: [MemoryNode], edges newEdges: [MemoryEdge]) {
        let newIds = Set(newNodes.map { $0.id })
        // Drop positions/velocities for removed nodes.
        positions = positions.filter { newIds.contains($0.key) }
        velocities = velocities.filter { newIds.contains($0.key) }

        // Seed new nodes.
        let edgeMap = adjacency(in: newEdges)
        for node in newNodes where positions[node.id] == nil {
            positions[node.id] = seedPosition(for: node, in: newNodes, edgeMap: edgeMap)
            velocities[node.id] = .zero
        }

        nodes = newNodes
        edges = newEdges
        // For modest graphs, burst alpha so the graph rearranges visibly
        // after a rescan. For large graphs, suppressing the burst is the
        // single biggest win — the seeded positions stay put, no 70-frame
        // animation fires, and SwiftUI doesn't have to rebuild hundreds
        // of NodeViews per frame.
        if newNodes.count <= largeGraphThreshold {
            alpha = max(alpha, burstAlpha)
        }
    }

    // MARK: - Tick

    private func tick() {
        guard !nodes.isEmpty else { return }
        // For large graphs the continuous "breathing" wobble isn't visible
        // anyway, and 30Hz × O(N²) on the main thread destroys
        // responsiveness — drop to baseline=0 so the graph fully settles.
        let isLarge = nodes.count > largeGraphThreshold
        let baseline: CGFloat = isLarge ? 0 : baselineAlpha
        alpha = max(baseline, alpha * alphaDecay)
        // When alpha decays to zero, every applied force * alpha is zero,
        // so the loop produces no motion. Skip the heavy compute entirely
        // until something (drag / rescan / pin) bursts alpha back up.
        if alpha < 0.001 && activeDragId == nil {
            return
        }

        let edgeMap = adjacency(in: edges)
        var forces: [UUID: CGPoint] = [:]
        for n in nodes {
            guard let posA = positions[n.id] else { continue }
            var fx: CGFloat = 0, fy: CGFloat = 0

            // Repulsion (Coulomb-ish).
            for other in nodes where other.id != n.id {
                guard let posB = positions[other.id] else { continue }
                let dx = posA.x - posB.x
                let dy = posA.y - posB.y
                let d2 = max(0.01, dx * dx + dy * dy)
                let d = sqrt(d2)
                let f = repulsion / d2
                fx += (dx / d) * f
                fy += (dy / d) * f
            }
            // Spring along edges (Hookean).
            for (otherID, weight) in edgeMap[n.id] ?? [] {
                guard let posB = positions[otherID] else { continue }
                let dx = posA.x - posB.x
                let dy = posA.y - posB.y
                let d = sqrt(dx * dx + dy * dy)
                guard d > 0 else { continue }
                let displacement = d - springLength
                let f = springStiffness * displacement * CGFloat(weight)
                fx -= (dx / d) * f
                fy -= (dy / d) * f
            }
            // Soft pull toward center so disconnected components don't
            // drift off forever.
            let cx = bounds.midX, cy = bounds.midY
            fx += (cx - posA.x) * 0.0008
            fy += (cy - posA.y) * 0.0008

            forces[n.id] = CGPoint(x: fx, y: fy)
        }

        // Apply forces, scaled by alpha so a low-alpha tick produces
        // small motion (continuous breathing) and a burst alpha tick
        // produces visible motion (post-rescan re-equilibrate).
        var newPositions = positions
        for n in nodes {
            // Sticky-pinned nodes (user-dragged) and the actively-dragged
            // node both ignore physics — their position is owned by user
            // input. Everyone else still feels their repulsion so the
            // surrounding graph reflows around the pinned nodes.
            if pinnedByDrag.contains(n.id) || activeDragId == n.id {
                continue
            }
            let v = velocities[n.id] ?? .zero
            let f = forces[n.id] ?? .zero
            let newV = CGPoint(
                x: (v.x + f.x * alpha) * damping,
                y: (v.y + f.y * alpha) * damping
            )
            velocities[n.id] = newV
            if var p = newPositions[n.id] {
                p.x = (p.x + newV.x).clamped(to: bounds.minX + 20 ... bounds.maxX - 20)
                p.y = (p.y + newV.y).clamped(to: bounds.minY + 20 ... bounds.maxY - 20)
                newPositions[n.id] = p
            }
        }
        positions = newPositions
    }

    // MARK: - Helpers

    private func adjacency(in edges: [MemoryEdge]) -> [UUID: [(UUID, Double)]] {
        var out: [UUID: [(UUID, Double)]] = [:]
        for e in edges {
            out[e.from, default: []].append((e.to, e.weight))
            out[e.to, default: []].append((e.from, e.weight))
        }
        return out
    }

    private func seedPosition(
        for node: MemoryNode,
        in nodes: [MemoryNode],
        edgeMap: [UUID: [(UUID, Double)]]
    ) -> CGPoint {
        // Prefer placing next to an already-positioned neighbour.
        if let neighbours = edgeMap[node.id] {
            for (nid, _) in neighbours {
                if let p = positions[nid] {
                    return CGPoint(
                        x: p.x + .random(in: -25...25),
                        y: p.y + .random(in: -25...25)
                    )
                }
            }
        }
        // Else fall back to project cluster centroid.
        if let cwd = node.projectCwd {
            let kin = nodes.filter { $0.projectCwd == cwd && $0.id != node.id }
            let kinPos = kin.compactMap { positions[$0.id] }
            if !kinPos.isEmpty {
                let cx = kinPos.map(\.x).reduce(0, +) / CGFloat(kinPos.count)
                let cy = kinPos.map(\.y).reduce(0, +) / CGFloat(kinPos.count)
                return CGPoint(
                    x: cx + .random(in: -40...40),
                    y: cy + .random(in: -40...40)
                )
            }
        }
        // Else random near center.
        return CGPoint(
            x: bounds.midX + .random(in: -150...150),
            y: bounds.midY + .random(in: -150...150)
        )
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
