// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
@testable import Nusto

final class PaneTreeReorderTests: XCTestCase {

    /// Three-leaf tree: root split (a | inner), inner split (b over c).
    /// DFS leaf order is [a, b, c].
    private func makeThreePaneTree() -> (PaneTree, [Pane]) {
        let a = Pane(kind: .terminal, title: "a")
        let b = Pane(kind: .terminal, title: "b")
        let c = Pane(kind: .terminal, title: "c")
        var tree = PaneTree(.leaf(a))
        tree.splitRight(of: a.id, with: b)
        tree.splitDown(of: b.id, with: c)
        return (tree, [a, b, c])
    }

    /// Flattened split skeleton (pre-order), as strings so arrays compare.
    private func skeleton(of node: PaneNode) -> [String] {
        switch node {
        case .leaf:
            return []
        case .split(let id, let dir, let ratio, let l, let r):
            return ["\(id.uuidString):\(dir):\(ratio)"] + skeleton(of: l) + skeleton(of: r)
        }
    }

    func testReorder_validPermutation_reordersLeafOrder() {
        var (tree, panes) = makeThreePaneTree()
        let (a, b, c) = (panes[0], panes[1], panes[2])

        tree.reorderLeaves(orderedPaneIds: [c.id, a.id, b.id])

        XCTAssertEqual(tree.allPaneIds, [c.id, a.id, b.id])
        XCTAssertEqual(tree.allPanes, [c, a, b],
                       "Pane payloads move with their ids into the new DFS slots")
    }

    func testReorder_preservesSplitSkeleton() {
        var (tree, panes) = makeThreePaneTree()
        let skeletonBefore = skeleton(of: tree.root)

        tree.reorderLeaves(orderedPaneIds: [panes[2].id, panes[0].id, panes[1].id])

        XCTAssertEqual(skeleton(of: tree.root), skeletonBefore,
                       "split ids, directions, and ratios must be untouched")
        XCTAssertEqual(tree.leafCount, 3)
    }

    func testReorder_roundTrip_restoresOriginalTree() {
        let original = makeThreePaneTree().0
        var tree = original
        let ids = tree.allPaneIds

        tree.reorderLeaves(orderedPaneIds: [ids[2], ids[0], ids[1]])
        tree.reorderLeaves(orderedPaneIds: ids)

        XCTAssertEqual(tree, original)
    }

    func testReorder_rejectsNonPermutations() {
        var (tree, panes) = makeThreePaneTree()
        let ids = tree.allPaneIds

        // Wrong count (one id missing).
        tree.reorderLeaves(orderedPaneIds: [ids[0], ids[1]])
        // Unknown id mixed in.
        tree.reorderLeaves(orderedPaneIds: [ids[0], ids[1], UUID()])
        // Duplicate id.
        tree.reorderLeaves(orderedPaneIds: [ids[0], ids[1], ids[1]])

        XCTAssertEqual(tree.allPaneIds, ids)
        XCTAssertEqual(tree.allPanes, panes)
    }

    func testReorder_emptyTree_isNoOp() {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        tree.close(paneId: tree.allPaneIds[0])
        XCTAssertTrue(tree.isEmpty)

        tree.reorderLeaves(orderedPaneIds: [])
        tree.reorderLeaves(orderedPaneIds: [UUID()])

        XCTAssertTrue(tree.isEmpty)
        XCTAssertEqual(tree.allPaneIds, [])
    }

    func testReorder_preservesFocusedPaneId() {
        var (tree, panes) = makeThreePaneTree()
        tree.focus(paneId: panes[1].id)
        let ids = tree.allPaneIds

        tree.reorderLeaves(orderedPaneIds: [ids[2], ids[0], ids[1]])

        XCTAssertEqual(tree.focusedPaneId, panes[1].id)
    }
}
