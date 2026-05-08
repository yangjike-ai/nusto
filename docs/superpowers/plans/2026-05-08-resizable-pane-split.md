# Resizable Pane Split — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the divider between two panes draggable so the user can resize them; persist the new ratio to `workspace.json`; reset to 50/50 on double-click; clamp to a 100pt minimum during drag.

**Architecture:** `PaneNode.split` gains a stable `UUID` so a specific divider can be addressed. A new `SplitNodeView` replaces the inline `.split` rendering inside `PaneTreeView` and owns the live drag state in local `@State` (so 60 fps drag updates stay scoped — they never republish through `WorkspaceController.@Published`). On drag-end, `SplitNodeView` calls upward through `PaneTreeView` → `ContentView` → `WorkspaceController.setSplitRatio(...)` and `appModel.saveState()`. Visual is a 1px line at `gray.opacity(0.04)` always, plus an 8pt invisible hit area; cyan `LinearGradient` glow appears only on hover/drag. `NSCursor.resizeLeftRight` / `.resizeUpDown` push/pop on hover.

**Tech Stack:** Swift 5.10+, SwiftUI (`GeometryReader`, `DragGesture`, `onTapGesture(count: 2)`, `.onHover`, `LinearGradient`), AppKit (`NSCursor`), XCTest, xcodegen.

**Spec:** `docs/superpowers/specs/2026-05-08-resizable-pane-split-design.md` (commit `275ee76`).

---

## File Structure

```
Sources/Pane/
  PaneTree.swift              [MODIFY]  PaneNode.split gains id; new setSplitRatio mutator; Codable fallback
  PaneTreeView.swift          [MODIFY]  .split branch delegates to SplitNodeView; add onSplitRatioChanged prop
  SplitNodeView.swift         [ADD]     Owns @State drag; GeometryReader + child sizing + gesture + double-tap
  SplitDividerOverlay.swift   [ADD]     1px line + 8pt hit area + cyan glow + cursor

Sources/Workspace/
  WorkspaceController.swift   [MODIFY]  Add setSplitRatio(in:splitId:to:) wrapper

Sources/App/
  ContentView.swift           [MODIFY]  Wire onSplitRatioChanged → controller.setSplitRatio + appModel.saveState

Tests/PaneTests/
  PaneTreeTests.swift         [MODIFY]  Tests for splitId, setSplitRatio mutator, Codable round-trip + legacy fallback
  SplitClampTests.swift       [ADD]     Pure-function tests for SplitNodeView.clamp

Tests/WorkspaceTests/
  WorkspaceControllerTests.swift [MODIFY] Tests for setSplitRatio wrapper

nusto.xcodeproj/project.pbxproj  [REGENERATE via xcodegen]
```

---

## Task 1: PaneNode.split gains `id: UUID` + Codable fallback

**Files:**
- Modify: `Sources/Pane/PaneTree.swift`
- Modify: `Sources/Pane/PaneTreeView.swift:164,175`
- Modify: `Sources/Workspace/WorkspaceController.swift:295`
- Test:   `Tests/PaneTests/PaneTreeTests.swift`

This task is one atomic unit because adding a new associated value to the `.split` enum case forces every pattern match in the codebase to be updated simultaneously — the build will not be green until all of them are touched. Tests are added in the same task.

- [ ] **Step 1.1: Write failing tests for split id**

Append to `Tests/PaneTests/PaneTreeTests.swift` inside the existing `final class PaneTreeTests`:

```swift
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
            "left":  { "kind": "leaf", "pane": { "id": "\(leafIdA.uuidString)", "kind": "terminal" } },
            "right": { "kind": "leaf", "pane": { "id": "\(leafIdB.uuidString)", "kind": "terminal" } }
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
```

Note: `testEncodeDecode_roundTripPreservesRatio` references `setSplitRatio` which is added in Task 2. That's intentional — Task 1's tests must compile against Task 1's changes alone, so **defer** that single test to Task 2 (it's noted again there). Remove it from this task's diff. Add only the five tests above in this step.

- [ ] **Step 1.2: Run tests to verify they fail to compile**

```bash
xcodebuild -scheme nusto -destination 'platform=macOS' test 2>&1 | tail -30
```

Expected: compile error — `case .split` pattern matches in the test file have 4 bindings, but the enum case has 4 associated values today; `id` is the new fifth binding the tests expect. Tests will not link.

- [ ] **Step 1.3: Update PaneNode enum case in `Sources/Pane/PaneTree.swift:20-23`**

Replace:
```swift
indirect enum PaneNode: Equatable {
    case leaf(Pane)
    case split(direction: SplitDirection, ratio: Double, left: PaneNode, right: PaneNode)
}
```

with:
```swift
indirect enum PaneNode: Equatable {
    case leaf(Pane)
    case split(id: UUID, direction: SplitDirection, ratio: Double, left: PaneNode, right: PaneNode)
}
```

- [ ] **Step 1.4: Fix all internal pattern matches in `Sources/Pane/PaneTree.swift`**

These match sites need an extra discard or binding for the new `id`:

`PaneTree.count(in:)` (line 111):
```swift
case .split(_, _, _, let l, let r): count(in: l) + count(in: r)
```

`PaneTree.allIds(in:)` (line 118):
```swift
case .split(_, _, _, let l, let r): allIds(in: l) + allIds(in: r)
```

`PaneTree.firstLeafId(in:)` (line 125):
```swift
case .split(_, _, _, let l, _): firstLeafId(in: l)
```

`PaneTree.containing(node:paneId:)` (line 132):
```swift
case .split(_, _, _, let l, let r):
    return containing(node: l, paneId: paneId)
        || containing(node: r, paneId: paneId)
```

`PaneTree.splitting(...)` (line 138-158): rewrite the method to assign fresh ids when constructing a new split, and to preserve existing ids when recursing through an unrelated split:

```swift
private static func splitting(
    node: PaneNode, paneId: UUID,
    direction: SplitDirection, newPane: Pane, putNewOn side: Side
) -> PaneNode {
    switch node {
    case .leaf(let pane) where pane.id == paneId:
        let newLeaf: PaneNode = .leaf(newPane)
        let existingLeaf: PaneNode = .leaf(pane)
        return side == .right
            ? .split(id: UUID(), direction: direction, ratio: 0.5, left: existingLeaf, right: newLeaf)
            : .split(id: UUID(), direction: direction, ratio: 0.5, left: newLeaf, right: existingLeaf)
    case .leaf:
        return node
    case .split(let id, let dir, let ratio, let l, let r):
        return .split(
            id: id, direction: dir, ratio: ratio,
            left: splitting(node: l, paneId: paneId, direction: direction, newPane: newPane, putNewOn: side),
            right: splitting(node: r, paneId: paneId, direction: direction, newPane: newPane, putNewOn: side)
        )
    }
}
```

`PaneTree.updating(node:transform:)` (line 160-171):
```swift
private static func updating(node: PaneNode, transform: (Pane) -> Pane) -> PaneNode {
    switch node {
    case .leaf(let p):
        return .leaf(transform(p))
    case .split(let id, let dir, let ratio, let l, let r):
        return .split(
            id: id, direction: dir, ratio: ratio,
            left: updating(node: l, transform: transform),
            right: updating(node: r, transform: transform)
        )
    }
}
```

`PaneTree.removing(node:paneId:)` (line 173-187):
```swift
private static func removing(node: PaneNode, paneId: UUID) -> PaneNode? {
    switch node {
    case .leaf(let p) where p.id == paneId: return nil
    case .leaf: return node
    case .split(let id, let dir, let ratio, let l, let r):
        let lAfter = removing(node: l, paneId: paneId)
        let rAfter = removing(node: r, paneId: paneId)
        switch (lAfter, rAfter) {
        case (nil, nil): return nil
        case (nil, let only?): return only
        case (let only?, nil): return only
        case (let l?, let r?): return .split(id: id, direction: dir, ratio: ratio, left: l, right: r)
        }
    }
}
```

- [ ] **Step 1.5: Update Codable extension in `Sources/Pane/PaneTree.swift:212-246`**

Replace the whole `extension PaneNode: Codable` with:

```swift
extension PaneNode: Codable {
    enum CodingKeys: String, CodingKey { case kind, pane, id, direction, ratio, left, right }
    enum Kind: String, Codable { case leaf, split }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(Kind.self, forKey: .kind)
        switch kind {
        case .leaf:
            self = .leaf(try c.decode(Pane.self, forKey: .pane))
        case .split:
            // Legacy workspace.json files (written before split nodes had
            // ids) have no `id` field. Synthesize a fresh UUID so they
            // load without migration; the user sees no behavior change
            // because legacy ratio is always 0.5 anyway.
            self = .split(
                id: try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
                direction: try c.decode(SplitDirection.self, forKey: .direction),
                ratio: try c.decode(Double.self, forKey: .ratio),
                left: try c.decode(PaneNode.self, forKey: .left),
                right: try c.decode(PaneNode.self, forKey: .right)
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .leaf(let p):
            try c.encode(Kind.leaf, forKey: .kind)
            try c.encode(p, forKey: .pane)
        case .split(let id, let dir, let ratio, let l, let r):
            try c.encode(Kind.split, forKey: .kind)
            try c.encode(id, forKey: .id)
            try c.encode(dir, forKey: .direction)
            try c.encode(ratio, forKey: .ratio)
            try c.encode(l, forKey: .left)
            try c.encode(r, forKey: .right)
        }
    }
}
```

- [ ] **Step 1.6: Fix pattern matches in `Sources/Pane/PaneTreeView.swift`**

Line 164:
```swift
case .split(_, .vertical, _, let l, let r):
```

Line 175:
```swift
case .split(_, .horizontal, _, let top, let bottom):
```

(The body of each case stays unchanged in this task — the `SplitNodeView` swap happens in Task 7.)

- [ ] **Step 1.7: Fix pattern match in `Sources/Workspace/WorkspaceController.swift:295`**

```swift
case .split(_, _, _, let l, let r):
    walkLeaves(in: l, visit)
    walkLeaves(in: r, visit)
```

- [ ] **Step 1.8: Run tests to verify they now pass**

```bash
xcodebuild -scheme nusto -destination 'platform=macOS' test 2>&1 | tail -20
```

Expected: build succeeds; the five new tests pass; no existing test regresses.

- [ ] **Step 1.9: Commit**

```bash
git add Sources/Pane/PaneTree.swift Sources/Pane/PaneTreeView.swift Sources/Workspace/WorkspaceController.swift Tests/PaneTests/PaneTreeTests.swift
git commit -m "$(cat <<'EOF'
feat(pane): PaneNode.split gains stable id

Adds id: UUID to the split case so a specific divider can be addressed
across tree mutations. Codable decoder synthesizes a UUID when reading
legacy workspace.json files (no id field), so existing installs load
without migration. setSplitRatio mutator and view-layer drag arrive in
follow-up commits.
EOF
)"
```

---

## Task 2: PaneTree.setSplitRatio mutator + tests

**Files:**
- Modify: `Sources/Pane/PaneTree.swift`
- Test:   `Tests/PaneTests/PaneTreeTests.swift`

- [ ] **Step 2.1: Write failing tests**

Append to `Tests/PaneTests/PaneTreeTests.swift`:

```swift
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
```

Also add the previously-deferred ratio round-trip test (it requires `setSplitRatio` to compile):

```swift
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
```

- [ ] **Step 2.2: Run tests to verify they fail to compile**

```bash
xcodebuild -scheme nusto -destination 'platform=macOS' test 2>&1 | tail -10
```

Expected: compile error — `setSplitRatio` is not a member of `PaneTree`.

- [ ] **Step 2.3: Add the mutator and helper to `Sources/Pane/PaneTree.swift`**

Insert this method on `PaneTree` near the other mutators (after `updateLeaves`, around line 102):

```swift
    /// Replace a specific split node's ratio. Identified by the split's
    /// stable UUID (added in commit 275ee76). No-op if `splitId` does not
    /// resolve to any split in the tree. Only the matching node's ratio
    /// changes; ids, directions, and child subtrees are preserved.
    mutating func setSplitRatio(splitId: UUID, to ratio: Double) {
        root = Self.settingRatio(node: root, splitId: splitId, ratio: ratio)
    }
```

Add the static helper alongside the other private helpers (e.g. after `updating`, around line 171):

```swift
    private static func settingRatio(node: PaneNode, splitId: UUID, ratio: Double) -> PaneNode {
        switch node {
        case .leaf:
            return node
        case .split(let id, let dir, let oldRatio, let l, let r):
            if id == splitId {
                return .split(id: id, direction: dir, ratio: ratio, left: l, right: r)
            }
            return .split(
                id: id, direction: dir, ratio: oldRatio,
                left: settingRatio(node: l, splitId: splitId, ratio: ratio),
                right: settingRatio(node: r, splitId: splitId, ratio: ratio)
            )
        }
    }
```

- [ ] **Step 2.4: Run tests to verify they now pass**

```bash
xcodebuild -scheme nusto -destination 'platform=macOS' test 2>&1 | tail -15
```

Expected: build succeeds; the five new tests pass; no existing test regresses.

- [ ] **Step 2.5: Commit**

```bash
git add Sources/Pane/PaneTree.swift Tests/PaneTests/PaneTreeTests.swift
git commit -m "$(cat <<'EOF'
feat(pane): PaneTree.setSplitRatio mutator

Pure-recursion mutator that replaces a single split node's ratio,
addressed by the stable UUID added in the previous commit. Preserves id,
direction, and both child subtrees. No-op for unknown splitId.
EOF
)"
```

---

## Task 3: WorkspaceController.setSplitRatio wrapper + tests

**Files:**
- Modify: `Sources/Workspace/WorkspaceController.swift`
- Test:   `Tests/WorkspaceTests/WorkspaceControllerTests.swift`

- [ ] **Step 3.1: Write failing tests**

Append to `Tests/WorkspaceTests/WorkspaceControllerTests.swift` inside the existing class:

```swift
    // MARK: - setSplitRatio

    func testSetSplitRatio_updatesWorkspaceModel() {
        let ctrl = WorkspaceController()
        let ws = ctrl.workspaces[0]
        // Create a split so a divider exists.
        ctrl.splitFocusedRight(in: ws.id)
        guard case .split(let splitId, _, let before, _, _) = ctrl.workspaces[0].paneTree.root else {
            XCTFail(); return
        }
        XCTAssertEqual(before, 0.5)

        ctrl.setSplitRatio(in: ws.id, splitId: splitId, to: 0.7)

        guard case .split(_, _, let after, _, _) = ctrl.workspaces[0].paneTree.root else {
            XCTFail(); return
        }
        XCTAssertEqual(after, 0.7, accuracy: 1e-9)
    }

    func testSetSplitRatio_unknownWorkspaceIsNoOp() {
        let ctrl = WorkspaceController()
        let ws = ctrl.workspaces[0]
        ctrl.splitFocusedRight(in: ws.id)
        guard case .split(let splitId, _, let before, _, _) = ctrl.workspaces[0].paneTree.root else {
            XCTFail(); return
        }

        ctrl.setSplitRatio(in: UUID(), splitId: splitId, to: 0.2)

        guard case .split(_, _, let after, _, _) = ctrl.workspaces[0].paneTree.root else {
            XCTFail(); return
        }
        XCTAssertEqual(before, after)
    }

    func testSetSplitRatio_unknownSplitIdIsNoOp() {
        let ctrl = WorkspaceController()
        let ws = ctrl.workspaces[0]
        ctrl.splitFocusedRight(in: ws.id)
        guard case .split(_, _, let before, _, _) = ctrl.workspaces[0].paneTree.root else {
            XCTFail(); return
        }

        ctrl.setSplitRatio(in: ws.id, splitId: UUID(), to: 0.2)

        guard case .split(_, _, let after, _, _) = ctrl.workspaces[0].paneTree.root else {
            XCTFail(); return
        }
        XCTAssertEqual(before, after)
    }
```

- [ ] **Step 3.2: Run tests to verify they fail to compile**

```bash
xcodebuild -scheme nusto -destination 'platform=macOS' test 2>&1 | tail -10
```

Expected: compile error — `setSplitRatio` not a member of `WorkspaceController`.

- [ ] **Step 3.3: Add the wrapper to `Sources/Workspace/WorkspaceController.swift`**

Insert near the other pane mutators (e.g. just after `focusPane`, around line 135):

```swift
    /// Update a specific divider's ratio in the named workspace. No-op if
    /// either id is unknown. The single `@Published workspaces` mutation
    /// here triggers exactly once per drag-end (drag-while-moving updates
    /// stay in `SplitNodeView`'s local `@State`), so observers downstream
    /// of `objectWillChange` only see one redraw per resize gesture.
    func setSplitRatio(in workspaceId: UUID, splitId: UUID, to ratio: Double) {
        guard let idx = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return }
        workspaces[idx].paneTree.setSplitRatio(splitId: splitId, to: ratio)
    }
```

- [ ] **Step 3.4: Run tests to verify they now pass**

```bash
xcodebuild -scheme nusto -destination 'platform=macOS' test 2>&1 | tail -10
```

Expected: build succeeds; the three new tests pass; no existing test regresses.

- [ ] **Step 3.5: Commit**

```bash
git add Sources/Workspace/WorkspaceController.swift Tests/WorkspaceTests/WorkspaceControllerTests.swift
git commit -m "$(cat <<'EOF'
feat(workspace): WorkspaceController.setSplitRatio wrapper

Thin pass-through to PaneTree.setSplitRatio. Mutating the @Published
workspaces array triggers exactly one redraw per call; the drag-while-
moving updates that call this on drag-end keep the per-frame churn
out of @Published entirely.
EOF
)"
```

---

## Task 4: SplitNodeView skeleton + clamp helper + tests

**Files:**
- Add:   `Sources/Pane/SplitNodeView.swift`
- Add:   `Tests/PaneTests/SplitClampTests.swift`
- Modify: `nusto.xcodeproj/project.pbxproj` (via `xcodegen generate`)

This task creates the file with the static `clamp` function only. The full SwiftUI body lands in Task 6 — separating them keeps clamp as a pure-function unit test independent of any view rendering.

- [ ] **Step 4.1: Write failing tests**

Create `Tests/PaneTests/SplitClampTests.swift`:

```swift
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

/// SplitNodeView.clamp is a pure function: given a raw ratio (mouse
/// position / container size) and a container size in points, return a
/// ratio that respects the 100pt minimum on both sides. The 100pt
/// floor is the user-facing rule from the spec.
final class SplitClampTests: XCTestCase {
    func testClamp_centerWhenContainerSmallerThanTwoMinima() {
        // 150pt < 200pt (= 2 × 100pt minimum) → clamp must force 0.5
        // regardless of raw, because there is no valid range for either side.
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.10, total: 150), 0.5)
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.50, total: 150), 0.5)
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.95, total: 150), 0.5)
    }

    func testClamp_centerExactlyAtTwoMinimaBoundary() {
        // total = 200pt: exactly the boundary. Range [100/200, 1-100/200] = [0.5, 0.5].
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.10, total: 200), 0.5)
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.95, total: 200), 0.5)
    }

    func testClamp_pinsToLowerBound() {
        // total = 400pt → lo = 100/400 = 0.25
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.10, total: 400), 0.25, accuracy: 1e-9)
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.00, total: 400), 0.25, accuracy: 1e-9)
        XCTAssertEqual(SplitNodeView.clamp(raw: -1.0, total: 400), 0.25, accuracy: 1e-9)
    }

    func testClamp_pinsToUpperBound() {
        // total = 400pt → hi = 1 - 0.25 = 0.75
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.95, total: 400), 0.75, accuracy: 1e-9)
        XCTAssertEqual(SplitNodeView.clamp(raw: 1.00, total: 400), 0.75, accuracy: 1e-9)
        XCTAssertEqual(SplitNodeView.clamp(raw: 2.00, total: 400), 0.75, accuracy: 1e-9)
    }

    func testClamp_passesThroughInsideRange() {
        // total = 1000pt → range [0.10, 0.90]
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.42, total: 1000), 0.42, accuracy: 1e-9)
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.50, total: 1000), 0.50, accuracy: 1e-9)
        XCTAssertEqual(SplitNodeView.clamp(raw: 0.80, total: 1000), 0.80, accuracy: 1e-9)
    }
}
```

- [ ] **Step 4.2: Run tests to verify they fail to compile**

```bash
xcodebuild -scheme nusto -destination 'platform=macOS' test 2>&1 | tail -10
```

Expected: compile error — `SplitNodeView` is undefined; the test target cannot find the symbol.

- [ ] **Step 4.3: Create the SplitNodeView skeleton**

Create `Sources/Pane/SplitNodeView.swift`:

```swift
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

import SwiftUI

/// A single split node in `PaneTree`, rendered with a draggable divider
/// between its two children. Owns the live drag state in local `@State`
/// so dragging updates re-render only this subtree — they never travel
/// through `WorkspaceController.@Published`. On drag-end the final ratio
/// is committed upward via `onCommitRatio`.
///
/// Body, gestures, and visuals are filled in in a follow-up commit. This
/// initial drop carries only the pure `clamp` helper so it can be unit-
/// tested independently of view rendering.
struct SplitNodeView: View {
    let splitId: UUID
    let direction: SplitDirection
    let modelRatio: Double
    let left: PaneNode
    let right: PaneNode
    let renderChild: (PaneNode) -> AnyView
    let onCommitRatio: (UUID, Double) -> Void

    var body: some View {
        // Body lands in the next commit; for now mirror the pre-existing
        // 50/50 layout so the view compiles and renders unchanged.
        GeometryReader { geo in
            if direction == .vertical {
                HStack(spacing: 1) {
                    renderChild(left).frame(maxWidth: .infinity)
                    Color.gray.opacity(0.04).frame(width: 1)
                    renderChild(right).frame(maxWidth: .infinity)
                }
            } else {
                VStack(spacing: 1) {
                    renderChild(left).frame(maxHeight: .infinity)
                    Color.gray.opacity(0.04).frame(height: 1)
                    renderChild(right).frame(maxHeight: .infinity)
                }
            }
        }
    }

    /// Pure mapping from raw ratio (mouse position / container size) to
    /// a ratio that respects a 100pt minimum on both sides. When the
    /// container itself is smaller than 200pt the clamp range collapses
    /// to a single point and we return 0.5 — drags effectively do
    /// nothing in that degenerate case.
    static func clamp(raw: Double, total: CGFloat) -> Double {
        let minPt: CGFloat = 100
        if total < minPt * 2 {
            return 0.5
        }
        let lo = Double(minPt / total)
        let hi = 1.0 - lo
        return min(max(raw, lo), hi)
    }
}
```

- [ ] **Step 4.4: Regenerate the Xcode project to pick up the two new files**

```bash
xcodegen generate
```

Expected output: `Loaded project / Generated project nusto.xcodeproj` (no errors). The new `Sources/Pane/SplitNodeView.swift` and `Tests/PaneTests/SplitClampTests.swift` are now in `nusto.xcodeproj/project.pbxproj`.

- [ ] **Step 4.5: Run tests to verify they now pass**

```bash
xcodebuild -scheme nusto -destination 'platform=macOS' test 2>&1 | tail -15
```

Expected: build succeeds; the five SplitClampTests pass; no existing test regresses; the two new files are included in the build.

- [ ] **Step 4.6: Commit**

```bash
git add Sources/Pane/SplitNodeView.swift Tests/PaneTests/SplitClampTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
feat(pane): SplitNodeView skeleton + clamp helper

Pure clamp(raw:total:) static function with the 100pt-per-side floor
rule. The view body still mirrors the pre-existing 50/50 layout — the
draggable divider arrives in a follow-up commit. Splitting these makes
clamp testable as a pure unit independent of any SwiftUI rendering.
EOF
)"
```

---

## Task 5: SplitDividerOverlay (visual only)

**Files:**
- Add: `Sources/Pane/SplitDividerOverlay.swift`
- Modify: `nusto.xcodeproj/project.pbxproj` (via `xcodegen generate`)

This task adds the standalone divider-visual view. No tests — SwiftUI gradient/cursor behavior is verified manually in the smoke test (Task 9). Build success is the only automated gate.

- [ ] **Step 5.1: Create the file**

Create `Sources/Pane/SplitDividerOverlay.swift`:

```swift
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

import SwiftUI
import AppKit

/// 1px hairline divider with an 8pt invisible hit area, a cyan glow
/// that fades in on hover/drag, and a resize cursor. Rendered as an
/// overlay positioned at the boundary inside `SplitNodeView`'s ZStack.
///
/// Visual style was confirmed in brainstorm (option C — cyan glow, line
/// itself static). The 1px line is `gray.opacity(0.04)` always; only
/// the glow reacts to interaction. Cursor is `resizeLeftRight` for
/// vertical splits and `resizeUpDown` for horizontal splits.
struct SplitDividerOverlay: View {
    let direction: SplitDirection
    /// Orthogonal dimension of the divider. For a vertical divider this
    /// is the full pane height (so the 1px line and the glow both span
    /// floor-to-ceiling). For a horizontal divider it is the full pane
    /// width. Required because Color/Gradient have no intrinsic size and
    /// would collapse to 0 inside a ZStack overlay otherwise.
    let span: CGFloat
    let isHovering: Bool
    let isDragging: Bool

    private static let hitWidth: CGFloat = 8

    var body: some View {
        ZStack {
            if isHovering || isDragging {
                glow.allowsHitTesting(false)
            }
            line.allowsHitTesting(false)
        }
        .frame(
            width:  direction == .vertical   ? Self.hitWidth : span,
            height: direction == .horizontal ? Self.hitWidth : span
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                (direction == .vertical
                    ? NSCursor.resizeLeftRight
                    : NSCursor.resizeUpDown).push()
            } else {
                NSCursor.pop()
            }
        }
    }

    private var line: some View {
        Color.gray.opacity(0.04)
            .frame(
                width:  direction == .vertical   ? 1    : span,
                height: direction == .horizontal ? 1    : span
            )
    }

    private var glow: some View {
        let cyan = Color(red: 110/255, green: 210/255, blue: 255/255)
        let strength: Double = isDragging ? 0.32 : 0.18
        return LinearGradient(
            colors: [.clear, cyan.opacity(strength), .clear],
            startPoint: direction == .vertical ? .leading  : .top,
            endPoint:   direction == .vertical ? .trailing : .bottom
        )
    }
}
```

- [ ] **Step 5.2: Regenerate the Xcode project**

```bash
xcodegen generate
```

- [ ] **Step 5.3: Build to verify it compiles**

```bash
xcodebuild -scheme nusto -destination 'generic/platform=macOS' build 2>&1 | tail -15
```

Expected: BUILD SUCCEEDED. No new warnings (besides the two pre-existing repo-level ones noted in `docs/superpowers/notes/2026-05-08-web-browser-pane-status.md`).

- [ ] **Step 5.4: Commit**

```bash
git add Sources/Pane/SplitDividerOverlay.swift nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
feat(pane): SplitDividerOverlay — 1px line + 8pt hit area + cyan glow

Standalone visual for the draggable divider. Renders the always-on
hairline at gray.opacity(0.04), an 8pt content-shaped hit area for
gesture capture (added in the next commit), and a cyan LinearGradient
glow that fades in on hover (strength 0.18) and drag (0.32). NSCursor
push/pop on hover gives the resize-cursor affordance.
EOF
)"
```

---

## Task 6: SplitNodeView body — drag, double-tap, hover

**Files:**
- Modify: `Sources/Pane/SplitNodeView.swift`

This task replaces the placeholder body added in Task 4 with the real composition: GeometryReader + ratio'd children + overlay divider + drag gesture + double-tap reset. Build is the gate; the smoke test in Task 9 verifies behavior.

- [ ] **Step 6.1: Replace `var body` and add private helpers**

Open `Sources/Pane/SplitNodeView.swift` and replace the existing `var body: some View { ... }` block (the placeholder from Task 4) with the following. Also delete the placeholder body's HStack/VStack legacy layout — it is fully superseded.

```swift
    @State private var dragRatio: Double? = nil
    @State private var isHovering: Bool = false

    private var effectiveRatio: Double { dragRatio ?? modelRatio }
    private var isDragging: Bool { dragRatio != nil }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                container(geo: geo)
                SplitDividerOverlay(
                    direction: direction,
                    span: direction == .vertical ? geo.size.height : geo.size.width,
                    isHovering: isHovering,
                    isDragging: isDragging
                )
                .position(dividerCenter(in: geo))
                // minimumDistance: 1 lets a true tap (no movement) bypass
                // DragGesture so the double-tap reset stays resolvable.
                .gesture(dragGesture(geo: geo))
                .onTapGesture(count: 2) {
                    onCommitRatio(splitId, 0.5)
                }
                .onHover { isHovering = $0 }
            }
        }
    }

    @ViewBuilder
    private func container(geo: GeometryProxy) -> some View {
        if direction == .vertical {
            HStack(spacing: 0) {
                renderChild(left).frame(width: geo.size.width * effectiveRatio)
                renderChild(right).frame(width: geo.size.width * (1 - effectiveRatio))
            }
        } else {
            VStack(spacing: 0) {
                renderChild(left).frame(height: geo.size.height * effectiveRatio)
                renderChild(right).frame(height: geo.size.height * (1 - effectiveRatio))
            }
        }
    }

    private func dividerCenter(in geo: GeometryProxy) -> CGPoint {
        if direction == .vertical {
            return CGPoint(x: geo.size.width * effectiveRatio, y: geo.size.height / 2)
        } else {
            return CGPoint(x: geo.size.width / 2, y: geo.size.height * effectiveRatio)
        }
    }

    private func dragGesture(geo: GeometryProxy) -> some Gesture {
        // The gesture is attached to the 8pt-wide divider overlay, so
        // `value.location` is in the OVERLAY's local space (0..8) — not
        // useful for computing a ratio. We use `value.translation`
        // (delta since drag start) and add it to `modelRatio` (the
        // divider's position when the drag began). modelRatio doesn't
        // change during the drag because we only mutate the local
        // dragRatio @State — so this formula tracks the drag correctly
        // from start to end.
        DragGesture(minimumDistance: 1, coordinateSpace: .local)
            .onChanged { value in
                let total = direction == .vertical ? geo.size.width : geo.size.height
                let delta = direction == .vertical ? value.translation.width : value.translation.height
                let newRatio = modelRatio + Double(delta) / Double(total)
                dragRatio = Self.clamp(raw: newRatio, total: total)
            }
            .onEnded { _ in
                if let final = dragRatio {
                    onCommitRatio(splitId, final)
                }
                dragRatio = nil
            }
    }
```

The static `clamp(raw:total:)` from Task 4 is unchanged and stays where it is.

- [ ] **Step 6.2: Build to verify it compiles**

```bash
xcodebuild -scheme nusto -destination 'generic/platform=macOS' build 2>&1 | tail -15
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 6.3: Run the existing test suite as a regression gate**

```bash
xcodebuild -scheme nusto -destination 'platform=macOS' test 2>&1 | tail -15
```

Expected: all tests pass (Task 4's clamp tests still pass against the same `clamp` function; Task 1-3's tests still pass).

- [ ] **Step 6.4: Commit**

```bash
git add Sources/Pane/SplitNodeView.swift
git commit -m "$(cat <<'EOF'
feat(pane): SplitNodeView wires drag, double-tap, hover

GeometryReader hands child sizes to the ratio'd HStack/VStack and a
ZStack overlay places the divider at the boundary. Dragging updates a
local @State (dragRatio) that drives both the children's .frame and the
divider's position; on drag-end the final ratio is committed upward via
onCommitRatio. Double-tap on the divider commits 0.5 directly. The
drag-while-moving path stays out of @Published entirely, so sidebar /
quota / footer observers do not redraw at 60 fps during resize.
EOF
)"
```

---

## Task 7: PaneTreeView delegates `.split` to SplitNodeView

**Files:**
- Modify: `Sources/Pane/PaneTreeView.swift`

- [ ] **Step 7.1: Add the new prop**

Add this to the property block at the top of `struct PaneTreeView` (around line 19-28, after `onCommandClickURL`):

```swift
    var onSplitRatioChanged: (UUID, Double) -> Void = { _, _ in }
```

- [ ] **Step 7.2: Replace both `.split` case branches**

In `Sources/Pane/PaneTreeView.swift` replace the current two `.split` cases (lines 164-184 after Task 1's pattern fix):

```swift
        case .split(_, .vertical, _, let l, let r):
            return AnyView(
                HStack(spacing: 1) {
                    renderNode(l)
                        .frame(maxWidth: .infinity)
                    Color.gray.opacity(0.04).frame(width: 1)
                    renderNode(r)
                        .frame(maxWidth: .infinity)
                }
            )

        case .split(_, .horizontal, _, let top, let bottom):
            return AnyView(
                VStack(spacing: 1) {
                    renderNode(top)
                        .frame(maxHeight: .infinity)
                    Color.gray.opacity(0.04).frame(height: 1)
                    renderNode(bottom)
                        .frame(maxHeight: .infinity)
                }
            )
```

with a single combined branch:

```swift
        case .split(let id, let dir, let ratio, let l, let r):
            return AnyView(
                SplitNodeView(
                    splitId: id,
                    direction: dir,
                    modelRatio: ratio,
                    left: l,
                    right: r,
                    renderChild: { renderNode($0) },
                    onCommitRatio: onSplitRatioChanged
                )
            )
```

- [ ] **Step 7.3: Build and run the test suite**

```bash
xcodebuild -scheme nusto -destination 'platform=macOS' test 2>&1 | tail -15
```

Expected: BUILD SUCCEEDED; all tests pass.

- [ ] **Step 7.4: Commit**

```bash
git add Sources/Pane/PaneTreeView.swift
git commit -m "$(cat <<'EOF'
feat(pane): PaneTreeView delegates .split rendering to SplitNodeView

The two .split branches collapse into one call into the new component.
PaneTreeView gains an onSplitRatioChanged callback prop with a no-op
default; callers wire it up in the next commit.
EOF
)"
```

---

## Task 8: ContentView wires the drag-end callback

**Files:**
- Modify: `Sources/App/ContentView.swift`

- [ ] **Step 8.1: Add the callback argument inside `paneTreeContainer(workspace:)`**

In `Sources/App/ContentView.swift:209-241`, the `PaneTreeView(...)` initializer call has these arguments today: `root`, `focusedPaneId`, `reduceMotion`, `onPaneFocus`, `onTerminalReady`, `onRestart`, `onClose`, `onCommandClickURL`. Add one more argument right after `onCommandClickURL`:

```swift
            onCommandClickURL: { paneId, url in
                appModel.workspaces.spawnBrowserPane(near: paneId, url: url.absoluteString)
            },
            onSplitRatioChanged: { splitId, ratio in
                appModel.workspaces.setSplitRatio(in: ws.id, splitId: splitId, to: ratio)
                appModel.saveState()
            }
```

(Just one comma added after the prior closing `}` of `onCommandClickURL`, then the new argument.)

- [ ] **Step 8.2: Build and run the test suite**

```bash
xcodebuild -scheme nusto -destination 'platform=macOS' test 2>&1 | tail -15
```

Expected: BUILD SUCCEEDED; all tests pass.

- [ ] **Step 8.3: Commit**

```bash
git add Sources/App/ContentView.swift
git commit -m "$(cat <<'EOF'
feat(app): wire drag-end ratio commit + saveState

ContentView routes SplitNodeView's onCommitRatio through
WorkspaceController.setSplitRatio and then immediately calls
appModel.saveState() so the new ratio reaches workspace.json without
waiting for app quit. Drag-end is sparse enough (one event per release)
that synchronous save is fine.
EOF
)"
```

---

## Task 9: Manual smoke test + final regression sweep

**Files:** none modified — verification only.

This task does not produce a commit unless a regression is found and patched. It is the final gate before declaring the feature done.

- [ ] **Step 9.1: Full test suite**

```bash
xcodebuild -scheme nusto -destination 'platform=macOS' test 2>&1 | tail -25
```

Expected: every test passes. Note the pass/fail count; compare to the historical 542+ baseline noted in `docs/superpowers/notes/2026-05-08-web-browser-pane-status.md`.

- [ ] **Step 9.2: Debug build for hand-driven smoke**

```bash
xcodebuild -scheme nusto -configuration Debug -destination 'generic/platform=macOS' build 2>&1 | tail -10
```

Then launch the built `Nusto.app` (or run via Xcode `⌘R`).

- [ ] **Step 9.3: Walk the smoke checklist**

Each of these must hold:

1. Single-pane workspace: no divider visible.
2. ⌘D (split right): a 1px hairline appears centered between the two panes. Mouse near it → cursor changes to ↔, faint cyan glow fades in.
3. Press and drag right: glow intensifies; the right pane shrinks and the left pane grows continuously; ghostty content reflows live.
4. Drag past the right edge until the right pane reaches ~100pt: divider sticks; further mouse movement past that point has no effect.
5. Release: glow falls back to hover-strength; cursor stays ↔ until the mouse leaves the 8pt hit area.
6. Double-click the divider: ratio resets to 0.5 (panes equal width).
7. ⌘D again, then ⌘⇧D (split down) on one of the children: a vertical and a horizontal divider coexist; each is independently draggable.
8. Quit & relaunch: each ratio matches what was last set before quit.
9. **Regression check**: while dragging, the sidebar pane list and the quota bar must NOT visibly tick / re-render. (If they do, drag state has leaked into `@Published` somewhere — investigate before declaring done.)
10. Resize the OS window so the workspace area is < 200pt wide: divider is still visible, cursor still changes on hover, but mouse drag does nothing.

- [ ] **Step 9.4: Capture status in a notes file**

Append a short entry to (or create) `docs/superpowers/notes/2026-05-08-resizable-pane-split-status.md` summarising the build/test result and any deviations observed in the smoke test. Mirror the format used in `docs/superpowers/notes/2026-05-08-web-browser-pane-status.md`.

- [ ] **Step 9.5: Commit (only if status notes file was created or fixes were applied)**

```bash
git add docs/superpowers/notes/2026-05-08-resizable-pane-split-status.md
git commit -m "docs(pane): smoke status for resizable split feature"
```

---

## Self-review

**Spec coverage:**
- Drag updates `ratio` live → Task 6 (SplitNodeView body, dragRatio @State)
- Persists on drag-end → Task 8 (ContentView wiring saveState)
- Double-click reset → Task 6 (`.onTapGesture(count: 2)`)
- 1px line at `gray.opacity(0.04)` always → Task 5
- Cyan glow only on hover/drag → Task 5 (`if isHovering || isDragging`)
- 8pt hit area → Task 5 (`Self.hitWidth = 8`)
- No 60fps republish → Task 6 (drag in local @State only)
- 100pt min during drag → Task 4 (clamp)
- No render-time min enforcement → confirmed by absence of clamp at render path
- Legacy workspace.json loads without migration → Task 1 (Codable fallback test)
- Recursive nesting works → Task 1 test `testSetSplitRatio_reachesNestedSplit` covers model; Task 6 GeometryReader covers view layer

**Type / signature consistency:**
- `setSplitRatio(splitId:to:)` on PaneTree (Tasks 1-2) matches the call site in `WorkspaceController.setSplitRatio(in:splitId:to:)` (Task 3).
- `onSplitRatioChanged: (UUID, Double) -> Void` on PaneTreeView (Task 7) matches `onCommitRatio: (UUID, Double) -> Void` on SplitNodeView (Task 4 skeleton + Task 6 body).
- `SplitDividerOverlay`'s `span: CGFloat` (Task 5) matches the call site `span: direction == .vertical ? geo.size.height : geo.size.width` (Task 6).
- `clamp(raw: Double, total: CGFloat) -> Double` (Task 4) matches the call site `Self.clamp(raw: Double(location / total), total: total)` in dragGesture (Task 6).

**Placeholder scan:** none — every step contains the exact code or command an engineer needs.

**Scope:** focused on a single user-facing feature (resize pane via divider). Does not touch unrelated subsystems.
