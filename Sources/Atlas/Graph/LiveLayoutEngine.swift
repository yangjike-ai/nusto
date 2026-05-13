// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import Foundation
import simd
import Combine

/// Continuously-running force-directed layout. Owned by `MemoryStore` but
/// only ticks while the atlas overlay is on screen — `start()` from
/// `AtlasFullMode.onAppear`, `stop()` from `.onDisappear`.
///
/// Internals: Barnes-Hut O(N log N) repulsion + Hookean springs along
/// edges + degree-weighted centre pull. No baseline "breathing"; the
/// graph fully settles between data changes. Post-`setData` and drag
/// events burst alpha so visible motion is preserved when the user
/// expects it.
@MainActor
final class LiveLayoutEngine: ObservableObject {
    @Published private(set) var positions: [UUID: CGPoint] = [:]
    @Published private(set) var pinnedByDrag: Set<UUID> = []

    // MARK: Tunables (hardcoded per spec Q7)
    private let tickRate: Double = 1.0 / 30.0
    private let springLength: Float = 35
    private let baseSpringStiffness: Float = 0.06
    private let repulsion: Float = 1500
    private let damping: Float = 0.82
    /// Burst alpha applied after data changes / drag. Decays each tick.
    private let burstAlpha: Float = 0.4
    private let alphaDecay: Float = 0.92
    /// Degree-weighted centre pull coefficient: pull = base * sqrt(degree).
    /// Hubs sink, leaves drift.
    private let centerPullBase: Float = 0.0006
    /// Barnes-Hut opening criterion.
    private let theta: Float = 0.8

    // MARK: State
    private var nodes: [MemoryNode] = []
    private var edges: [MemoryEdge] = []
    private var velocities: [UUID: SIMD2<Float>] = [:]
    private var alpha: Float = 0
    private var timer: Timer?
    private var activeDragId: UUID?

    /// Pre-baked adjacency for the current edge set.
    private var adjacency: [UUID: [(UUID, Float)]] = [:]
    /// Degree per node — used both for spring damping and centre pull.
    private var degrees: [UUID: Int] = [:]

    // MARK: Public API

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
        alpha = max(alpha, 0.3)
    }

    func start() {
        guard timer == nil else { return }
        alpha = max(alpha, burstAlpha * 0.4)
        timer = Timer.scheduledTimer(withTimeInterval: tickRate, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func seed(positions: [UUID: CGPoint]) {
        self.positions = positions
        self.velocities = positions.mapValues { _ in .zero }
    }

    func setData(nodes newNodes: [MemoryNode], edges newEdges: [MemoryEdge]) {
        let newIds = Set(newNodes.map { $0.id })
        positions = positions.filter { newIds.contains($0.key) }
        velocities = velocities.filter { newIds.contains($0.key) }

        adjacency = Self.buildAdjacency(edges: newEdges)
        degrees = adjacency.mapValues { $0.count }

        for node in newNodes where positions[node.id] == nil {
            positions[node.id] = seedPosition(for: node, in: newNodes)
            velocities[node.id] = .zero
        }
        nodes = newNodes
        edges = newEdges
        alpha = burstAlpha
    }

    /// Static, nonisolated warmup — replaces the deleted `ForceDirectedLayout`.
    /// Run on a background task; result is fed back to `seed(positions:)`.
    nonisolated static func warmup(
        nodes: [MemoryNode],
        edges: [MemoryEdge],
        iterations: Int = 200
    ) -> [UUID: CGPoint] {
        guard !nodes.isEmpty else { return [:] }
        var pos: [UUID: SIMD2<Float>] = [:]
        let projectBuckets = Dictionary(grouping: nodes, by: { $0.projectCwd ?? "global" })
        let bucketCount = max(1, projectBuckets.count)
        var idx = 0
        for (_, group) in projectBuckets {
            let theta = (Float(idx) / Float(bucketCount)) * 2 * .pi
            let cx = cos(theta) * 250
            let cy = sin(theta) * 250
            for n in group {
                pos[n.id] = SIMD2(cx + .random(in: -80...80),
                                  cy + .random(in: -80...80))
            }
            idx += 1
        }
        var vel = pos.mapValues { _ in SIMD2<Float>(0, 0) }
        let adj = buildAdjacency(edges: edges)
        let degs = adj.mapValues { $0.count }
        let springLen: Float = 35
        let baseStiff: Float = 0.06
        let k: Float = 1500
        let damping: Float = 0.82
        let centerBase: Float = 0.0006
        let theta_: Float = 0.8

        for _ in 0..<iterations {
            let positionsArray = nodes.compactMap { pos[$0.id] }
            let bounds = computeBounds(positionsArray)
            let tree = BarnesHutQuadtree(positions: positionsArray, bounds: bounds)
            var forces: [UUID: SIMD2<Float>] = [:]
            for n in nodes {
                guard let p = pos[n.id] else { continue }
                var f = tree.repulsiveForce(at: p, theta: theta_, k: k)
                for (other, weight) in adj[n.id] ?? [] {
                    guard let q = pos[other] else { continue }
                    let d = p - q
                    let r = max(1e-3, simd_length(d))
                    let stiff = baseStiff / sqrt(Float(degs[n.id] ?? 1))
                    let mag = -stiff * (r - springLen) * weight
                    f += (d / r) * mag
                }
                let pull = centerBase * sqrt(Float((degs[n.id] ?? 0) + 1))
                f += -p * pull
                forces[n.id] = f
            }
            for n in nodes {
                guard let p = pos[n.id], let v = vel[n.id], let f = forces[n.id] else { continue }
                let nv = (v + f) * damping
                vel[n.id] = nv
                pos[n.id] = p + nv
            }
        }
        return Dictionary(uniqueKeysWithValues: pos.map { ($0, CGPoint(x: CGFloat($1.x), y: CGFloat($1.y))) })
    }

    // MARK: Tick

    private func tick() {
        guard !nodes.isEmpty else { return }
        alpha = max(0, alpha * alphaDecay)
        if alpha < 0.001 && activeDragId == nil { return }

        var posSIMD: [UUID: SIMD2<Float>] = [:]
        for (id, p) in positions {
            posSIMD[id] = SIMD2(Float(p.x), Float(p.y))
        }
        let positionsArray = nodes.compactMap { posSIMD[$0.id] }
        let bounds = Self.computeBounds(positionsArray)
        let tree = BarnesHutQuadtree(positions: positionsArray, bounds: bounds)

        var forces: [UUID: SIMD2<Float>] = [:]
        for n in nodes {
            guard let p = posSIMD[n.id] else { continue }
            var f = tree.repulsiveForce(at: p, theta: theta, k: repulsion)
            for (other, weight) in adjacency[n.id] ?? [] {
                guard let q = posSIMD[other] else { continue }
                let d = p - q
                let r = max(1e-3, simd_length(d))
                let stiff = baseSpringStiffness / sqrt(Float(degrees[n.id] ?? 1))
                let mag = -stiff * (r - springLength) * Float(weight)
                f += (d / r) * mag
            }
            let pull = centerPullBase * sqrt(Float((degrees[n.id] ?? 0) + 1))
            f += -p * pull
            forces[n.id] = f
        }

        var newPositions = positions
        for n in nodes {
            if pinnedByDrag.contains(n.id) || activeDragId == n.id { continue }
            let v = velocities[n.id] ?? .zero
            let f = forces[n.id] ?? .zero
            let nv = (v + f * alpha) * damping
            velocities[n.id] = sanitize(nv)
            if let p = posSIMD[n.id] {
                let np = sanitize(p + nv)
                newPositions[n.id] = CGPoint(x: CGFloat(np.x), y: CGFloat(np.y))
            }
        }
        positions = newPositions
    }

    /// Replace NaN/Inf components with zero — a single bad node poisons
    /// every subsequent quadtree build and the symptom is a frozen graph.
    private func sanitize(_ v: SIMD2<Float>) -> SIMD2<Float> {
        var out = v
        if !out.x.isFinite { out.x = 0 }
        if !out.y.isFinite { out.y = 0 }
        return out
    }

    // MARK: Helpers

    nonisolated private static func buildAdjacency(edges: [MemoryEdge]) -> [UUID: [(UUID, Float)]] {
        var out: [UUID: [(UUID, Float)]] = [:]
        for e in edges {
            out[e.from, default: []].append((e.to, Float(e.weight)))
            out[e.to, default: []].append((e.from, Float(e.weight)))
        }
        return out
    }

    nonisolated private static func computeBounds(_ ps: [SIMD2<Float>]) -> SIMD4<Float> {
        guard !ps.isEmpty else { return SIMD4(-100, -100, 100, 100) }
        var minX = ps[0].x, maxX = ps[0].x
        var minY = ps[0].y, maxY = ps[0].y
        for p in ps.dropFirst() {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
        }
        let dx = (maxX - minX) * 0.05 + 1
        let dy = (maxY - minY) * 0.05 + 1
        return SIMD4(minX - dx, minY - dy, maxX + dx, maxY + dy)
    }

    private func seedPosition(for node: MemoryNode, in nodes: [MemoryNode]) -> CGPoint {
        if let neighbours = adjacency[node.id] {
            for (nid, _) in neighbours {
                if let p = positions[nid] {
                    return CGPoint(x: p.x + .random(in: -25...25),
                                   y: p.y + .random(in: -25...25))
                }
            }
        }
        return CGPoint(x: .random(in: -150...150), y: .random(in: -150...150))
    }
}
