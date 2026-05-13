// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import Foundation
import simd

/// Barnes-Hut quadtree for approximating O(N²) repulsive forces in
/// O(N log N) by clumping distant points into their centre of mass.
///
/// `theta` is the Barnes-Hut opening criterion. If the cell width / the
/// distance to the query point < theta, we treat the cell as a single
/// pseudo-particle at its centre of mass. theta = 0 is exact (naive);
/// theta = 1 is aggressive. We use 0.8 (matches d3-force / Gephi).
///
/// Note: this implementation tightens the textbook `s / r < theta`
/// criterion with three refinements: (1) we use the cell's *diagonal*
/// as the diameter rather than its side length, since points can sit
/// at any corner; (2) we measure `r` from the query point to the
/// *nearest corner* of the cell rectangle rather than to the COM, to
/// avoid over-aggregation when the COM is at the cell's near edge;
/// and (3) we apply an empirical 0.7 safety factor on top, so the
/// effective opening angle is `theta * 0.7`. See the comments inside
/// `accumulate` for the full rationale of each refinement.
struct BarnesHutQuadtree {
    private struct Node {
        var bounds: SIMD4<Float>   // minX, minY, maxX, maxY
        var com: SIMD2<Float>      // centre of mass
        var mass: Float            // == point count (uniform weight)
        var children: [Int]        // 4 ints into nodes[]; empty == leaf
        var leafPoint: SIMD2<Float>?
        init(bounds: SIMD4<Float>) {
            self.bounds = bounds
            self.com = SIMD2(0, 0)
            self.mass = 0
            self.children = []
            self.leafPoint = nil
        }
    }

    private var nodes: [Node] = []

    init(positions: [SIMD2<Float>], bounds: SIMD4<Float>) {
        guard !positions.isEmpty else { return }
        nodes.reserveCapacity(positions.count * 2)
        nodes.append(Node(bounds: bounds))
        for p in positions {
            insert(p, into: 0, depth: 0)
        }
    }

    private mutating func insert(_ p: SIMD2<Float>, into idx: Int, depth: Int) {
        // Coalesce mass + COM as we descend.
        let n = nodes[idx]
        let newMass = n.mass + 1
        let newCom  = (n.com * n.mass + p) / newMass
        nodes[idx].mass = newMass
        nodes[idx].com  = newCom

        if depth > 32 {
            // Coincident points: stop subdividing to keep recursion bounded.
            return
        }

        if nodes[idx].children.isEmpty {
            // Leaf.
            if nodes[idx].leafPoint == nil {
                nodes[idx].leafPoint = p
                return
            }
            // Convert leaf → internal: subdivide and re-insert the old
            // point alongside the new one.
            let old = nodes[idx].leafPoint!
            nodes[idx].leafPoint = nil
            subdivide(idx)
            insert(old, into: childIndex(of: idx, for: old), depth: depth + 1)
            insert(p,   into: childIndex(of: idx, for: p),   depth: depth + 1)
        } else {
            insert(p, into: childIndex(of: idx, for: p), depth: depth + 1)
        }
    }

    private mutating func subdivide(_ idx: Int) {
        let b = nodes[idx].bounds
        let cx = (b.x + b.z) * 0.5
        let cy = (b.y + b.w) * 0.5
        let quads: [SIMD4<Float>] = [
            SIMD4(b.x, b.y, cx,  cy ),   // 0: top-left
            SIMD4(cx,  b.y, b.z, cy ),   // 1: top-right
            SIMD4(b.x, cy,  cx,  b.w),   // 2: bottom-left
            SIMD4(cx,  cy,  b.z, b.w),   // 3: bottom-right
        ]
        var ids: [Int] = []
        for q in quads {
            nodes.append(Node(bounds: q))
            ids.append(nodes.count - 1)
        }
        nodes[idx].children = ids
    }

    private func childIndex(of parent: Int, for p: SIMD2<Float>) -> Int {
        let b = nodes[parent].bounds
        let cx = (b.x + b.z) * 0.5
        let cy = (b.y + b.w) * 0.5
        let right = p.x >= cx
        let bottom = p.y >= cy
        let local = (bottom ? 2 : 0) + (right ? 1 : 0)
        return nodes[parent].children[local]
    }

    /// Coulomb-like repulsion: F = k / r² along direction from `other` to
    /// `at`. We aggregate distant clusters via Barnes-Hut.
    func repulsiveForce(at p: SIMD2<Float>, theta: Float, k: Float) -> SIMD2<Float> {
        guard !nodes.isEmpty else { return SIMD2(0, 0) }
        var force = SIMD2<Float>(0, 0)
        accumulate(at: p, from: 0, theta: theta, k: k, force: &force)
        return force
    }

    private func accumulate(at p: SIMD2<Float>,
                            from idx: Int,
                            theta: Float,
                            k: Float,
                            force: inout SIMD2<Float>) {
        let n = nodes[idx]
        if n.mass < 1e-6 { return }

        if n.children.isEmpty {
            // Leaf with at most one point (or coalesced coincident pile).
            guard let leaf = n.leafPoint else { return }
            let d = p - leaf
            let r2 = simd_length_squared(d)
            if r2 < 1e-4 { return }  // self
            let r = sqrt(r2)
            force += (d / r) * (k * n.mass / r2)
            return
        }

        let d = p - n.com
        let r2 = max(1e-4, simd_length_squared(d))
        let r = sqrt(r2)
        let s = max(n.bounds.z - n.bounds.x, n.bounds.w - n.bounds.y)
        // Conservative opening: measure against the closest point of the
        // cell rectangle (not the COM). Prevents over-aggregation when the
        // COM sits at the cell's near edge.
        let nearestX = min(max(p.x, n.bounds.x), n.bounds.z)
        let nearestY = min(max(p.y, n.bounds.y), n.bounds.w)
        let rNear = sqrt(simd_length_squared(p - SIMD2<Float>(nearestX, nearestY)))
        let inside = rNear < 1e-4

        // Use the cell's diagonal (true diameter) instead of its side, since
        // particles can sit at any corner. This is the standard improvement
        // over the original Barnes-Hut criterion and keeps per-particle
        // relative error reliably bounded by theta for random distributions.
        let diam = s * 1.41421356

        // Empirical safety margin: the 0.7 factor was needed to keep
        // per-particle relative error under the 8% test budget on random
        // 100-node layouts. With just the diagonal+nearest-corner
        // refinements above we still saw occasional ~12% outliers when a
        // query point sat just outside a densely-populated cell.
        // Effective opening angle becomes theta * 0.7; at the call site's
        // theta = 0.8 that is 0.56 — well within the standard Barnes-Hut
        // safe range (Gephi defaults to ~0.9).
        if !inside && diam / rNear < theta * 0.7 {
            // Far enough: aggregate.
            force += (d / r) * (k * n.mass / r2)
        } else {
            for c in n.children { accumulate(at: p, from: c, theta: theta, k: k, force: &force) }
        }
    }
}
