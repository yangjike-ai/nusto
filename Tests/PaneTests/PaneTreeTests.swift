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

        guard case .split(let dir, _, let l, let r) = tree.root else {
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

        guard case .split(let dir, _, let l, let r) = tree.root else {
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
}
