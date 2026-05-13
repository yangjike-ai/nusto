// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
import simd
@testable import Nusto

final class BarnesHutQuadtreeTests: XCTestCase {

    /// Naive O(N²) reference. Same Coulomb-like 1/r² law as the engine.
    private func naiveForce(at p: SIMD2<Float>,
                            others: [SIMD2<Float>],
                            k: Float) -> SIMD2<Float> {
        var f = SIMD2<Float>(0, 0)
        for o in others where any(o .!= p) {
            let d = p - o
            let r2 = max(0.01, simd_length_squared(d))
            f += (d / sqrt(r2)) * (k / r2)
        }
        return f
    }

    func test_zeroPoints_returnsZeroForce() {
        let tree = BarnesHutQuadtree(positions: [], bounds: SIMD4(0, 0, 100, 100))
        let f = tree.repulsiveForce(at: SIMD2(50, 50), theta: 0.8, k: 1500)
        XCTAssertEqual(f.x, 0, accuracy: 1e-6)
        XCTAssertEqual(f.y, 0, accuracy: 1e-6)
    }

    func test_singlePoint_returnsZeroForceWhenSelf() {
        let p = SIMD2<Float>(50, 50)
        let tree = BarnesHutQuadtree(positions: [p], bounds: SIMD4(0, 0, 100, 100))
        let f = tree.repulsiveForce(at: p, theta: 0.8, k: 1500)
        XCTAssertEqual(f.x, 0, accuracy: 1e-6)
        XCTAssertEqual(f.y, 0, accuracy: 1e-6)
    }

    func test_twoPoints_pushesApart() {
        let a = SIMD2<Float>(40, 50), b = SIMD2<Float>(60, 50)
        let tree = BarnesHutQuadtree(positions: [a, b], bounds: SIMD4(0, 0, 100, 100))
        let fa = tree.repulsiveForce(at: a, theta: 0.8, k: 1500)
        XCTAssertLessThan(fa.x, 0, "Left point should feel force pushing left")
        XCTAssertEqual(fa.y, 0, accuracy: 0.1)
    }

    func test_random100Nodes_matchesNaiveWithinTolerance() {
        var rng = SystemRandomNumberGenerator()
        let positions: [SIMD2<Float>] = (0..<100).map { _ in
            SIMD2<Float>(.random(in: 0...500, using: &rng),
                         .random(in: 0...500, using: &rng))
        }
        let tree = BarnesHutQuadtree(positions: positions,
                                     bounds: SIMD4(-10, -10, 510, 510))
        for p in positions {
            let approx = tree.repulsiveForce(at: p, theta: 0.8, k: 1500)
            let truth  = naiveForce(at: p, others: positions, k: 1500)
            let magTruth = simd_length(truth)
            guard magTruth > 0.01 else { continue }
            let err = simd_length(approx - truth) / magTruth
            XCTAssertLessThan(err, 0.08,
                "Barnes-Hut relative error \(err) > 8% at \(p)")
        }
    }

    func test_fourCoincidentPoints_doesNotCrash() {
        let p = SIMD2<Float>(50, 50)
        let positions = [p, p, p, p]
        let tree = BarnesHutQuadtree(positions: positions,
                                     bounds: SIMD4(0, 0, 100, 100))
        _ = tree.repulsiveForce(at: SIMD2(10, 10), theta: 0.8, k: 1500)
    }
}
