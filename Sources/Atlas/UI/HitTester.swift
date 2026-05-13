// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import Foundation
import simd

/// Uniform-grid spatial index for "what node is at this layout point?"
/// queries during mouse interaction. Built once per node-set change;
/// reused across the 30 Hz position publishes because per-tick drift is
/// well under a cell width.
struct HitTester {
    private struct Entry { let id: UUID; let pos: SIMD2<Float>; let radius: Float }

    private let cellSize: Float
    private let cells: [SIMD2<Int32>: [Entry]]

    init(positions: [UUID: SIMD2<Float>],
         radii: [UUID: Float],
         cellSize: Float = 50) {
        self.cellSize = max(1, cellSize)
        var bucket: [SIMD2<Int32>: [Entry]] = [:]
        for (id, pos) in positions {
            let r = radii[id] ?? 2
            let key = Self.cellKey(for: pos, cellSize: cellSize)
            bucket[key, default: []].append(Entry(id: id, pos: pos, radius: r))
        }
        self.cells = bucket
    }

    /// Returns the closest node whose disk contains `q`. Nil if none.
    func node(at q: SIMD2<Float>) -> UUID? {
        let center = Self.cellKey(for: q, cellSize: cellSize)
        var best: (UUID, Float)? = nil
        for dx in Int32(-1)...Int32(1) {
            for dy in Int32(-1)...Int32(1) {
                guard let entries = cells[SIMD2(center.x + dx, center.y + dy)] else { continue }
                for e in entries {
                    let d = simd_length(e.pos - q)
                    if d <= e.radius && (best == nil || d < best!.1) {
                        best = (e.id, d)
                    }
                }
            }
        }
        return best?.0
    }

    private static func cellKey(for p: SIMD2<Float>, cellSize: Float) -> SIMD2<Int32> {
        SIMD2(Int32(floor(p.x / cellSize)), Int32(floor(p.y / cellSize)))
    }
}
