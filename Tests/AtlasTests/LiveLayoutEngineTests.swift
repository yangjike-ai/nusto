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

import XCTest
@testable import Nusto

@MainActor
final class LiveLayoutEngineTests: XCTestCase {
    func testSeed_setsPositions() {
        let engine = LiveLayoutEngine()
        let id = UUID()
        engine.seed(positions: [id: CGPoint(x: 100, y: 200)])
        XCTAssertEqual(engine.positions[id], CGPoint(x: 100, y: 200))
    }

    func testSetData_keepsExistingNodePositions() {
        let engine = LiveLayoutEngine()
        let nodeA = MemoryNode(filePath: "/a.md", displayName: "A", content: "x", source: .global)
        let nodeB = MemoryNode(filePath: "/b.md", displayName: "B", content: "x", source: .global)
        engine.seed(positions: [
            nodeA.id: CGPoint(x: 100, y: 100),
            nodeB.id: CGPoint(x: 200, y: 200),
        ])
        engine.setData(nodes: [nodeA, nodeB], edges: [])
        // Positions unchanged for nodes that were already there — the
        // whole point of stable IDs + the engine is that a rescan
        // doesn't relocate anything.
        XCTAssertEqual(engine.positions[nodeA.id], CGPoint(x: 100, y: 100))
        XCTAssertEqual(engine.positions[nodeB.id], CGPoint(x: 200, y: 200))
    }

    func testSetData_dropsRemovedNodePositions() {
        let engine = LiveLayoutEngine()
        let nodeA = MemoryNode(filePath: "/a.md", displayName: "A", content: "x", source: .global)
        let nodeB = MemoryNode(filePath: "/b.md", displayName: "B", content: "x", source: .global)
        engine.seed(positions: [nodeA.id: .zero, nodeB.id: .zero])
        engine.setData(nodes: [nodeA], edges: [])
        XCTAssertNotNil(engine.positions[nodeA.id])
        XCTAssertNil(engine.positions[nodeB.id])
    }

    func testSetData_seedsNewNodeNearNeighbour() {
        let engine = LiveLayoutEngine()
        let nodeA = MemoryNode(filePath: "/a.md", displayName: "A", content: "x", source: .global)
        let nodeB = MemoryNode(filePath: "/b.md", displayName: "B", content: "x", source: .global)
        engine.seed(positions: [nodeA.id: CGPoint(x: 500, y: 500)])
        let edge = MemoryEdge(from: nodeA.id, to: nodeB.id, kind: .explicit, weight: 1.0)
        engine.setData(nodes: [nodeA, nodeB], edges: [edge])

        // B should land within ~30 px of its only neighbour A, not at
        // a random position somewhere else on the canvas.
        let posB = try! XCTUnwrap(engine.positions[nodeB.id])
        let dx = posB.x - 500, dy = posB.y - 500
        XCTAssertLessThan(sqrt(dx * dx + dy * dy), 50,
                          "new node should seed near its existing neighbour, got \(posB)")
    }

    func testStartStop_isIdempotent() {
        let engine = LiveLayoutEngine()
        // Calling start twice and stop twice shouldn't crash or leak
        // timers — covered by inspecting that no exception is thrown.
        engine.start()
        engine.start()
        engine.stop()
        engine.stop()
    }

    func testSetData_converges_smallGraph() async {
        let engine = LiveLayoutEngine()
        let nodes = (0..<10).map { i in
            MemoryNode(filePath: "/n\(i).md", displayName: "n\(i)",
                       content: "", source: .userClaudeMd)
        }
        let edges: [MemoryEdge] = zip(nodes, nodes.dropFirst()).map {
            MemoryEdge(from: $0.id, to: $1.id, kind: .explicit, weight: 1)
        }
        engine.setData(nodes: nodes, edges: edges)
        engine.start()
        try? await Task.sleep(for: .milliseconds(1100))
        engine.stop()
        XCTAssertEqual(engine.positions.count, nodes.count)
        for p in engine.positions.values {
            XCTAssertFalse(p.x.isNaN, "Position must not be NaN")
            XCTAssertFalse(p.y.isNaN, "Position must not be NaN")
            XCTAssertFalse(p.x.isInfinite)
            XCTAssertFalse(p.y.isInfinite)
        }
    }

    func testPin_keepsNodePositionAcrossTicks() async {
        let engine = LiveLayoutEngine()
        let nodes = (0..<3).map { i in
            MemoryNode(filePath: "/n\(i).md", displayName: "n\(i)",
                       content: "", source: .userClaudeMd)
        }
        engine.setData(nodes: nodes, edges: [])
        let pinTarget = CGPoint(x: 500, y: 500)
        engine.seed(positions: Dictionary(uniqueKeysWithValues:
            nodes.map { ($0.id, CGPoint(x: 100, y: 100)) }))
        engine.pin(nodes[0].id, at: pinTarget)
        engine.start()
        try? await Task.sleep(for: .milliseconds(600))
        engine.stop()
        let after = engine.positions[nodes[0].id]
        XCTAssertEqual(after?.x ?? 0, pinTarget.x, accuracy: 0.001)
        XCTAssertEqual(after?.y ?? 0, pinTarget.y, accuracy: 0.001)
    }

    func testIsolatedNode_doesNotDriftUnbounded() async {
        let engine = LiveLayoutEngine()
        // Single isolated node (no edges) seeded far from origin.
        let node = MemoryNode(filePath: "/iso.md", displayName: "iso",
                              content: "", source: .userClaudeMd)
        engine.setData(nodes: [node], edges: [])
        engine.seed(positions: [node.id: CGPoint(x: 800, y: 800)])
        engine.start()
        try? await Task.sleep(for: .milliseconds(1500))
        engine.stop()
        guard let p = engine.positions[node.id] else {
            XCTFail("Position missing"); return
        }
        // Centre pull should drag the node toward origin. With a 1.5s
        // simulation and base pull = 0.0006 * sqrt(0+1), the node should
        // move noticeably toward (0,0) — at minimum, not be farther away
        // than where it started (800√2 ≈ 1131).
        let startDist = 800.0 * sqrt(2.0)
        let dist = sqrt(p.x*p.x + p.y*p.y)
        XCTAssertLessThan(dist, startDist,
            "Isolated node drifted to \(p), distance \(dist) from origin (started at 800√2)")
    }
}
