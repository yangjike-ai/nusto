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

final class PaneTreeTests: XCTestCase {
    func testSingleLeaf_isRoot() {
        let tree = PaneTree(.leaf(Pane(kind: .terminal)))
        XCTAssertEqual(tree.leafCount, 1)
    }

    func testSplit_horizontal_createsTwoLeaves() {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        guard case .leaf(let firstPane) = tree.root else { XCTFail(); return }
        tree.splitRight(of: firstPane.id, with: Pane(kind: .terminal))
        XCTAssertEqual(tree.leafCount, 2)
    }

    func testSplit_then_close_restoresSingleLeaf() {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        guard case .leaf(let first) = tree.root else { XCTFail(); return }
        let second = Pane(kind: .terminal)
        tree.splitRight(of: first.id, with: second)
        tree.close(paneId: second.id)
        XCTAssertEqual(tree.leafCount, 1)
    }

    func testSplit_down_keepsExistingPane_left() {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        guard case .leaf(let first) = tree.root else { XCTFail(); return }
        let second = Pane(kind: .terminal)
        tree.splitDown(of: first.id, with: second)

        let panes = tree.allPaneIds
        XCTAssertTrue(panes.contains(first.id))
        XCTAssertTrue(panes.contains(second.id))
    }

    func testFocusedPane_defaultsToFirstLeaf() {
        let tree = PaneTree(.leaf(Pane(kind: .terminal)))
        XCTAssertNotNil(tree.focusedPaneId)
    }

    func testFocusedPane_canBeChanged() {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        guard case .leaf(let first) = tree.root else { XCTFail(); return }
        let second = Pane(kind: .terminal)
        tree.splitRight(of: first.id, with: second)
        tree.focus(paneId: second.id)
        XCTAssertEqual(tree.focusedPaneId, second.id)
    }

    func testSplitLeft_putsNewPaneOnLeading() {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        guard case .leaf(let first) = tree.root else { XCTFail(); return }
        let second = Pane(kind: .terminal)
        tree.splitLeft(of: first.id, with: second)

        guard case .split(_, let dir, _, let l, let r) = tree.root else {
            XCTFail("expected split root"); return
        }
        XCTAssertEqual(dir, .vertical)
        guard case .leaf(let lp) = l, case .leaf(let rp) = r else {
            XCTFail("expected two leaves"); return
        }
        XCTAssertEqual(lp.id, second.id, "new pane should be on the leading side")
        XCTAssertEqual(rp.id, first.id)
        XCTAssertEqual(tree.focusedPaneId, second.id)
    }

    func testSplitUp_putsNewPaneOnLeading_horizontal() {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        guard case .leaf(let first) = tree.root else { XCTFail(); return }
        let second = Pane(kind: .terminal)
        tree.splitUp(of: first.id, with: second)

        guard case .split(_, let dir, _, let l, let r) = tree.root else {
            XCTFail("expected split root"); return
        }
        XCTAssertEqual(dir, .horizontal)
        guard case .leaf(let lp) = l, case .leaf(let rp) = r else {
            XCTFail("expected two leaves"); return
        }
        XCTAssertEqual(lp.id, second.id, "new pane should be on the leading side")
        XCTAssertEqual(rp.id, first.id)
    }

    func testContains_leafMatchesItsId() {
        let pane = Pane(kind: .terminal)
        let tree = PaneTree(.leaf(pane))
        XCTAssertTrue(tree.contains(pane.id))
    }

    func testContains_returnsFalseForUnknownId() {
        let pane = Pane(kind: .terminal)
        let tree = PaneTree(.leaf(pane))
        XCTAssertFalse(tree.contains(UUID()))
    }

    func testContains_findsLeafInsideSplit() {
        let a = Pane(kind: .terminal)
        let b = Pane(kind: .terminal)
        var tree = PaneTree(.leaf(a))
        tree.splitRight(of: a.id, with: b)
        XCTAssertTrue(tree.contains(a.id))
        XCTAssertTrue(tree.contains(b.id))
        XCTAssertFalse(tree.contains(UUID()))
    }

    // MARK: - Split id

    func testSplit_assignsSplitId() {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        guard case .leaf(let first) = tree.root else { XCTFail(); return }
        tree.splitRight(of: first.id, with: Pane(kind: .terminal))

        guard case .split(let id, _, _, _, _) = tree.root else {
            XCTFail("expected split root"); return
        }
        // UUID() never equals .init(uuidString: "00000000-...") by construction;
        // here we just assert it differs from the leaf's id (sanity).
        XCTAssertNotEqual(id, first.id)
    }

    func testSplit_thenSplit_assignsDifferentSplitIds() {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        guard case .leaf(let a) = tree.root else { XCTFail(); return }
        let b = Pane(kind: .terminal)
        tree.splitRight(of: a.id, with: b)
        guard case .split(let outerId, _, _, _, _) = tree.root else {
            XCTFail(); return
        }
        let c = Pane(kind: .terminal)
        tree.splitDown(of: b.id, with: c)
        // Outer split's id must be untouched by the inner split mutation.
        guard case .split(let outerId2, _, _, _, _) = tree.root else {
            XCTFail(); return
        }
        XCTAssertEqual(outerId, outerId2)

        // The inner split must have a different id from the outer split.
        guard case .split(_, _, _, _, let outerRight) = tree.root,
              case .split(let innerId, _, _, _, _) = outerRight else {
            XCTFail("expected nested split on the right"); return
        }
        XCTAssertNotEqual(outerId, innerId)
    }

    func testRemove_preservesSurvivingSplitIds() {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        guard case .leaf(let a) = tree.root else { XCTFail(); return }
        let b = Pane(kind: .terminal)
        tree.splitRight(of: a.id, with: b)
        let c = Pane(kind: .terminal)
        tree.splitDown(of: b.id, with: c)

        // Capture inner split id before removal.
        guard case .split(_, _, _, _, let outerRight) = tree.root,
              case .split(let innerIdBefore, _, _, _, _) = outerRight else {
            XCTFail(); return
        }

        // Closing pane `a` collapses the outer split (a leaf disappears),
        // leaving the inner split as the new root. Its id must survive.
        tree.close(paneId: a.id)
        guard case .split(let newRootId, _, _, _, _) = tree.root else {
            XCTFail("expected inner split to become root"); return
        }
        XCTAssertEqual(newRootId, innerIdBefore)
    }

    func testEncodeDecode_roundTripPreservesSplitId() throws {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        guard case .leaf(let a) = tree.root else { XCTFail(); return }
        tree.splitRight(of: a.id, with: Pane(kind: .terminal))
        guard case .split(let originalId, _, _, _, _) = tree.root else {
            XCTFail(); return
        }

        let data = try JSONEncoder().encode(tree)
        let restored = try JSONDecoder().decode(PaneTree.self, from: data)
        guard case .split(let restoredId, _, _, _, _) = restored.root else {
            XCTFail("expected split root in restored tree"); return
        }
        XCTAssertEqual(restoredId, originalId)
    }

    func testDecodeLegacyJSON_synthesizesNewSplitId() throws {
        // Hand-crafted JSON in the pre-id schema: a `.split` root with no
        // `id` field. Codable must fall back to a fresh UUID so old
        // workspace.json files load without migration.
        let leafIdA = UUID()
        let leafIdB = UUID()
        let json = """
        {
          "focusedPaneId": "\(leafIdA.uuidString)",
          "root": {
            "kind": "split",
            "direction": "vertical",
            "ratio": 0.5,
            "left":  { "kind": "leaf", "pane": { "id": "\(leafIdA.uuidString)", "kind": "terminal", "title": "" } },
            "right": { "kind": "leaf", "pane": { "id": "\(leafIdB.uuidString)", "kind": "terminal", "title": "" } }
          }
        }
        """.data(using: .utf8)!

        let tree = try JSONDecoder().decode(PaneTree.self, from: json)
        guard case .split(let synthesizedId, let dir, let ratio, _, _) = tree.root else {
            XCTFail("expected split root"); return
        }
        XCTAssertEqual(dir, .vertical)
        XCTAssertEqual(ratio, 0.5)
        XCTAssertNotEqual(synthesizedId, UUID(uuid: (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)))
    }

    // MARK: - setSplitRatio

    func testSetSplitRatio_updatesMatchingNode() {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        guard case .leaf(let a) = tree.root else { XCTFail(); return }
        tree.splitRight(of: a.id, with: Pane(kind: .terminal))
        guard case .split(let id, _, let initialRatio, _, _) = tree.root else {
            XCTFail(); return
        }
        XCTAssertEqual(initialRatio, 0.5)

        tree.setSplitRatio(splitId: id, to: 0.7)

        guard case .split(_, _, let updatedRatio, _, _) = tree.root else {
            XCTFail(); return
        }
        XCTAssertEqual(updatedRatio, 0.7, accuracy: 1e-9)
    }

    func testSetSplitRatio_noOpForUnknownId() {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        guard case .leaf(let a) = tree.root else { XCTFail(); return }
        tree.splitRight(of: a.id, with: Pane(kind: .terminal))
        guard case .split(_, _, let before, _, _) = tree.root else { XCTFail(); return }

        tree.setSplitRatio(splitId: UUID(), to: 0.2)

        guard case .split(_, _, let after, _, _) = tree.root else { XCTFail(); return }
        XCTAssertEqual(before, after, "ratio must not change for unknown splitId")
    }

    func testSetSplitRatio_preservesChildrenAndDirection() {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        guard case .leaf(let a) = tree.root else { XCTFail(); return }
        let b = Pane(kind: .terminal)
        tree.splitDown(of: a.id, with: b)
        guard case .split(let id, let dirBefore, _, _, _) = tree.root else { XCTFail(); return }

        tree.setSplitRatio(splitId: id, to: 0.3)

        guard case .split(_, let dirAfter, _, let l, let r) = tree.root else { XCTFail(); return }
        XCTAssertEqual(dirBefore, dirAfter)
        guard case .leaf(let lp) = l, case .leaf(let rp) = r else { XCTFail(); return }
        XCTAssertEqual(lp.id, a.id)
        XCTAssertEqual(rp.id, b.id)
    }

    func testSetSplitRatio_reachesNestedSplit() {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        guard case .leaf(let a) = tree.root else { XCTFail(); return }
        let b = Pane(kind: .terminal)
        tree.splitRight(of: a.id, with: b)
        let c = Pane(kind: .terminal)
        tree.splitDown(of: b.id, with: c)

        guard case .split(_, _, _, _, let outerRight) = tree.root,
              case .split(let innerId, _, _, _, _) = outerRight else {
            XCTFail(); return
        }

        tree.setSplitRatio(splitId: innerId, to: 0.42)

        guard case .split(_, _, _, _, let outerRightAfter) = tree.root,
              case .split(_, _, let innerRatio, _, _) = outerRightAfter else {
            XCTFail(); return
        }
        XCTAssertEqual(innerRatio, 0.42, accuracy: 1e-9)
    }

    func testEncodeDecode_roundTripPreservesRatio() throws {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        guard case .leaf(let a) = tree.root else { XCTFail(); return }
        tree.splitRight(of: a.id, with: Pane(kind: .terminal))
        guard case .split(let id, _, _, _, _) = tree.root else { XCTFail(); return }
        tree.setSplitRatio(splitId: id, to: 0.37)

        let data = try JSONEncoder().encode(tree)
        let restored = try JSONDecoder().decode(PaneTree.self, from: data)
        guard case .split(_, _, let restoredRatio, _, _) = restored.root else {
            XCTFail(); return
        }
        XCTAssertEqual(restoredRatio, 0.37, accuracy: 1e-9)
    }
}
