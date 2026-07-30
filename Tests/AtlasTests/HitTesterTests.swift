// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
import simd
@testable import Nusto

final class HitTesterTests: XCTestCase {

    func test_empty_returnsNil() {
        let tester = HitTester(positions: [:], radii: [:])
        XCTAssertNil(tester.node(at: SIMD2<Float>(0, 0)))
    }

    func test_singleNode_hitWithinRadius() {
        let id = UUID()
        let tester = HitTester(positions: [id: SIMD2(100, 100)],
                               radii: [id: 5])
        XCTAssertEqual(tester.node(at: SIMD2(102, 101)), id)
    }

    func test_singleNode_missOutsideRadius() {
        let id = UUID()
        let tester = HitTester(positions: [id: SIMD2(100, 100)],
                               radii: [id: 5])
        XCTAssertNil(tester.node(at: SIMD2(120, 120)))
    }

    func test_random100Nodes_matchesBruteForce() {
        var rng = SystemRandomNumberGenerator()
        var positions: [UUID: SIMD2<Float>] = [:]
        var radii: [UUID: Float] = [:]
        var allIds: [UUID] = []
        for _ in 0..<100 {
            let id = UUID()
            allIds.append(id)
            positions[id] = SIMD2(.random(in: 0...500, using: &rng),
                                  .random(in: 0...500, using: &rng))
            radii[id] = .random(in: 3...8, using: &rng)
        }
        let tester = HitTester(positions: positions, radii: radii)

        func brute(_ q: SIMD2<Float>) -> UUID? {
            var best: (UUID, Float)? = nil
            for id in allIds {
                let d = simd_length(positions[id]! - q)
                if d <= radii[id]! && (best == nil || d < best!.1) {
                    best = (id, d)
                }
            }
            return best?.0
        }

        for _ in 0..<200 {
            let q = SIMD2<Float>(.random(in: 0...500, using: &rng),
                                 .random(in: 0...500, using: &rng))
            XCTAssertEqual(tester.node(at: q), brute(q))
        }
    }

    func test_overlappingNodes_returnsClosest() {
        let a = UUID(), b = UUID()
        let tester = HitTester(positions: [a: SIMD2(100, 100), b: SIMD2(108, 100)],
                               radii: [a: 10, b: 10])
        // Query at 105 is 5 away from a, 3 away from b → b wins.
        XCTAssertEqual(tester.node(at: SIMD2(105, 100)), b)
    }
}
