# Workspace Tabs Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Insert a `WorkspaceTab` layer between `Workspace` and `PaneTree`, with a Ghostty-style horizontal tab bar above the pane area (active-tab "spot" sharing fill + skirt fillet with the pane card), sidebar grouping under each workspace, and Lv1 lazy-mount that only spawns PTYs for the active tab.

**Architecture:** Three phases.
1. **Data + lifecycle (invisible).** New `WorkspaceTab` and `WorkspaceTabGroup` types. `Workspace.paneTree` becomes `Workspace.tabs: [WorkspaceTab]` + `activeTabId`. Persistence schema bumps to v2 with one-shot v1→v2 migration. `PaneSpawner` helper centralises PTY spawn so `WorkspaceController.activateTab(_:)` can lazy-mount the first time a tab is focused.
2. **Sidebar.** Tabs render under their workspace as small rows; `SidebarTabGroupHeader` shows `BUILD ────` divider labels with hover-only collapse chevron and red-dot attention bubbling.
3. **Tab bar.** New `WorkspaceTabBar` SwiftUI view above the pane area, with an animated active `Spot`, a `TabSkirt` `Shape` (cubic-bezier S-curve fillet at the bottom corners, W=14pt), a cyan rim light on the spot, animated pane card top corners (12⇄0pt), and the "one-side" skirt visibility rule. All transitions share one timing curve (`timingCurve(0.55, 0.05, 0.25, 1, duration: 0.18)`).

**Tech Stack:** Swift 5.10, SwiftUI, XCTest. macOS 13+. `xcodebuild -project nusto.xcodeproj -scheme Nusto`. No external dependencies.

**Spec:** `docs/superpowers/specs/2026-05-17-remote-shell-and-tabs-design.md` (commit `feac329`), section F2.

---

## File Plan

**New (Sources):**
- `Sources/Workspace/WorkspaceTab.swift` — `WorkspaceTab` + `WorkspaceTabGroup` types, Codable.
- `Sources/Pane/PaneSpawner.swift` — extracted helper `spawn(paneTree:in:)` that walks a `PaneTree` and primes `PaneTerminalRegistry` for any leaf that isn't mounted yet.
- `Sources/Sidebar/SidebarTabRow.swift` — sidebar row representing one `WorkspaceTab` inside a workspace; children panes render via the existing `PaneSubItemRow`.
- `Sources/Sidebar/SidebarTabGroupHeader.swift` — `BUILD ────` mono header with hover chevron + attention dot.
- `Sources/Workspace/UI/WorkspaceTabBar.swift` — horizontal Ghostty tab strip above the pane area.
- `Sources/Workspace/UI/WorkspaceTabBarSpot.swift` — the active tab "spot" surface (fill + rim light, no skirt).
- `Sources/Workspace/UI/WorkspaceTabBarSkirt.swift` — `TabSkirt` `Shape` for the S-curve fillet (fill + stroke variants).
- `Sources/Workspace/UI/WorkspaceTabBarAnimation.swift` — shared timing curve + animation constants.

**New (Tests):**
- `Tests/WorkspaceTests/WorkspaceTabTests.swift`
- `Tests/WorkspaceTests/WorkspacePersistenceMigrationTests.swift`
- `Tests/WorkspaceTests/PaneSpawnerTests.swift`
- `Tests/WorkspaceTests/WorkspaceTabActivationTests.swift`
- `Tests/SidebarTests/SidebarTabGroupHeaderTests.swift`
- `Tests/WorkspaceTests/TabSkirtShapeTests.swift`
- `Tests/WorkspaceTests/WorkspaceTabBarAnimationTests.swift`

**Modified (Sources):**
- `Sources/Workspace/Workspace.swift` — drop `paneTree`; add `tabs`, `activeTabId`, `tabGroups`; rewrite `paneItems` to walk the active tab.
- `Sources/Workspace/WorkspaceController.swift` — `create`, `close`, `activate` updated; add `createTab`, `closeTab`, `activateTab`. Lazy-mount via `PaneSpawner`.
- `Sources/Workspace/WorkspacePersistence.swift` — `schemaVersion`, v1→v2 decode adapter, v2-only encode.
- `Sources/Sidebar/SidebarShell.swift` — render tabs under each workspace; reuse `SidebarTabRow` + `SidebarTabGroupHeader`.

**Touched (small):**
- Any view that currently reads `workspace.paneTree` directly (e.g. `Sources/Pane/PaneTreeView.swift`, `Sources/App/AppModel.swift`) — switch to `workspace.activeTab.paneTree`. Compiler will guide each call site after the rename.

**Deletions:** none.

---

## Pre-flight

- [ ] **Step 0.1: Verify clean tree on master**

```bash
git status
git log --oneline -3
```

Expected: working tree clean; HEAD includes `feac329 docs(spec): remote shell sessions + workspace tabs design` or descendant.

- [ ] **Step 0.2: Baseline build + tests pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test 2>&1 | tail -30
```

Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 0.3: Branch / commit prefix convention**

All commits in this plan use the prefix `feat(workspace-tabs):`, `refactor(workspace-tabs):`, `test(workspace-tabs):`, or `docs(workspace-tabs):` as appropriate. The spec is the source of truth — do not re-litigate.

- [ ] **Step 0.4: Note the naming-conflict heads-up**

`Sources/Sidebar/WorkspaceTabRow.swift` already exists — it renders a *workspace* in the sidebar, despite the misleading name. **Do not rename it in this plan** (out of scope). New files use clearer names (`SidebarTabRow`, etc.) to avoid shadowing.

---

# Phase A — Data Model & Persistence

## Task A1: `WorkspaceTab` + `WorkspaceTabGroup` types

**Files:**
- Create: `Sources/Workspace/WorkspaceTab.swift`
- Create: `Tests/WorkspaceTests/WorkspaceTabTests.swift`

- [ ] **Step A1.1: Write the failing test for the new types**

`Tests/WorkspaceTests/WorkspaceTabTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
@testable import Nusto

final class WorkspaceTabTests: XCTestCase {

    func testWorkspaceTab_defaultGroupIsNil() {
        let tab = WorkspaceTab(name: "main")
        XCTAssertNil(tab.groupId)
        XCTAssertEqual(tab.name, "main")
        XCTAssertEqual(tab.paneTree.leafCount, 1)
    }

    func testWorkspaceTab_codableRoundTrip() throws {
        let tab = WorkspaceTab(name: "build", groupId: UUID())
        let data = try JSONEncoder().encode(tab)
        let decoded = try JSONDecoder().decode(WorkspaceTab.self, from: data)
        XCTAssertEqual(decoded, tab)
    }

    func testWorkspaceTabGroup_defaultsCollapsedFalse() {
        let g = WorkspaceTabGroup(name: "build")
        XCTAssertEqual(g.name, "build")
        XCTAssertFalse(g.collapsed)
    }

    func testWorkspaceTabGroup_codableRoundTrip() throws {
        let g = WorkspaceTabGroup(name: "docs", collapsed: true)
        let data = try JSONEncoder().encode(g)
        let decoded = try JSONDecoder().decode(WorkspaceTabGroup.self, from: data)
        XCTAssertEqual(decoded, g)
    }
}
```

- [ ] **Step A1.2: Run tests to verify they fail (types undefined)**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test \
  -only-testing:NustoTests/WorkspaceTabTests 2>&1 | tail -15
```

Expected: compile error `cannot find 'WorkspaceTab' in scope`.

- [ ] **Step A1.3: Create `Sources/Workspace/WorkspaceTab.swift`**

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

import Foundation

struct WorkspaceTab: Identifiable, Equatable, Codable {
    let id: UUID
    var name: String
    var paneTree: PaneTree
    var groupId: UUID?

    init(id: UUID = UUID(),
         name: String,
         paneTree: PaneTree = PaneTree(.leaf(Pane(kind: .terminal))),
         groupId: UUID? = nil) {
        self.id = id
        self.name = name
        self.paneTree = paneTree
        self.groupId = groupId
    }
}

struct WorkspaceTabGroup: Identifiable, Equatable, Codable {
    let id: UUID
    var name: String
    var collapsed: Bool

    init(id: UUID = UUID(), name: String, collapsed: Bool = false) {
        self.id = id
        self.name = name
        self.collapsed = collapsed
    }
}
```

- [ ] **Step A1.4: Run tests to verify they pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test \
  -only-testing:NustoTests/WorkspaceTabTests 2>&1 | tail -10
```

Expected: all 4 tests pass.

- [ ] **Step A1.5: Commit**

```bash
git add Sources/Workspace/WorkspaceTab.swift Tests/WorkspaceTests/WorkspaceTabTests.swift
git commit -m "feat(workspace-tabs): add WorkspaceTab + WorkspaceTabGroup types"
```

---

## Task A2: Refactor `Workspace` to own `tabs` instead of `paneTree`

**Files:**
- Modify: `Sources/Workspace/Workspace.swift`
- Modify: `Tests/WorkspaceTests/WorkspaceTests.swift` (existing — update for new API)
- Modify: every file that reads `workspace.paneTree` directly (compiler will list them).

- [ ] **Step A2.1: Write a failing test for the new shape of `Workspace`**

In `Tests/WorkspaceTests/WorkspaceTabTests.swift`, append:

```swift
    func testWorkspace_initCreatesSingleMainTabAsActive() {
        let ws = Workspace(name: "alpha")
        XCTAssertEqual(ws.tabs.count, 1)
        XCTAssertEqual(ws.tabs[0].name, "main")
        XCTAssertEqual(ws.activeTabId, ws.tabs[0].id)
        XCTAssertEqual(ws.tabGroups, [])
    }

    func testWorkspace_activeTabReturnsTheTabMatchingActiveId() {
        var ws = Workspace(name: "alpha")
        let extra = WorkspaceTab(name: "docs")
        ws.tabs.append(extra)
        ws.activeTabId = extra.id
        XCTAssertEqual(ws.activeTab?.id, extra.id)
    }
```

- [ ] **Step A2.2: Run those tests to verify they fail**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test \
  -only-testing:NustoTests/WorkspaceTabTests/testWorkspace_initCreatesSingleMainTabAsActive 2>&1 | tail -10
```

Expected: compile error `value of type 'Workspace' has no member 'tabs'`.

- [ ] **Step A2.3: Rewrite `Sources/Workspace/Workspace.swift`**

Replace the entire body (lines 17–101) with:

```swift
import Foundation

struct Workspace: Identifiable, Equatable, Codable {
    let id: UUID
    var name: String
    var cwd: URL?
    var createdAt: Date
    var tabs: [WorkspaceTab]
    var activeTabId: UUID
    var tabGroups: [WorkspaceTabGroup]

    enum NameError: LocalizedError {
        case empty
        case tooLong(maxLength: Int)

        var errorDescription: String? {
            switch self {
            case .empty: "Workspace name cannot be empty."
            case .tooLong(let max): "Workspace name must be \(max) characters or fewer."
            }
        }
    }

    static let maxNameLength = 40

    init(id: UUID = UUID(),
         name: String,
         cwd: URL? = nil,
         createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.cwd = cwd
        self.createdAt = createdAt
        let mainTab = WorkspaceTab(
            name: "main",
            paneTree: PaneTree(.leaf(Pane(kind: .terminal, cwd: cwd?.path)))
        )
        self.tabs = [mainTab]
        self.activeTabId = mainTab.id
        self.tabGroups = []
    }

    /// The tab matching `activeTabId`. Returns nil only if persistence
    /// somehow points to a missing tab; callers should treat that as a
    /// recoverable bug and fall back to `tabs.first`.
    var activeTab: WorkspaceTab? {
        tabs.first(where: { $0.id == activeTabId })
    }

    static func validateName(_ name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { throw NameError.empty }
        if trimmed.count > maxNameLength {
            throw NameError.tooLong(maxLength: maxNameLength)
        }
    }

    private static func walkLeaves(node: PaneNode, _ visit: (Pane) -> Void) {
        switch node {
        case .leaf(let p): visit(p)
        case .split(_, _, _, let l, let r):
            walkLeaves(node: l, visit)
            walkLeaves(node: r, visit)
        }
    }
}

struct PaneItem: Identifiable, Equatable {
    let pane: Pane
    let aiKind: AIKind?
    let cwd: String?
    var id: UUID { pane.id }
}

extension Workspace {
    /// Walks the active tab's pane tree in left-to-right order. Mirrors
    /// the pre-tabs behaviour: when the user closes the last pane we keep
    /// `root` as an undo placeholder but mark the tree empty.
    @MainActor
    func paneItems(using registry: PaneAIRegistry = .shared) -> [PaneItem] {
        guard let tree = activeTab?.paneTree, !tree.isEmpty else { return [] }
        var out: [PaneItem] = []
        Self.walkLeaves(node: tree.root) { pane in
            let ai = pane.kind == .terminal ? registry.aiKind(for: pane) : nil
            let cwd = registry.cwd(for: pane)
            out.append(PaneItem(pane: pane, aiKind: ai, cwd: cwd))
        }
        return out
    }

    /// Leaf count of the active tab. Used by sidebar to hide chevrons.
    var leafCount: Int { activeTab?.paneTree.leafCount ?? 0 }
}
```

- [ ] **Step A2.4: Compile and address every call site that breaks**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' build 2>&1 | grep "error:" | head -30
```

For each error of the form `'Workspace' has no member 'paneTree'`:
- If the file READS the tree (display, walk, render): replace `workspace.paneTree` with `workspace.activeTab?.paneTree ?? PaneTree(.leaf(Pane(kind: .terminal)))` *only* if the call site needs a non-optional. Otherwise inline `if let tree = workspace.activeTab?.paneTree { … }`.
- If the file MUTATES the tree (e.g. split, close): replace `workspace.paneTree = …` with `workspace.tabs[idx].paneTree = …` where `idx = workspace.tabs.firstIndex { $0.id == workspace.activeTabId }`. Add a helper if more than three call sites do this.

Likely files to touch (full list comes from the compiler):
- `Sources/App/AppModel.swift`
- `Sources/Pane/PaneTreeView.swift`
- `Sources/Pane/PaneRuntimeRegistry.swift`
- `Sources/App/PaneUndoBuffer.swift`
- `Sources/Pane/PaneFooterBar.swift`
- `Sources/Workspace/WorkspaceController.swift` (Task A4)

Iterate `build` → fix → `build` until clean. **Do not commit yet** — pile the call-site updates into the same commit as Task A2.

- [ ] **Step A2.5: Add an active-tab convenience to `WorkspaceController` (small helper used by call sites)**

In `Sources/Workspace/WorkspaceController.swift`, immediately after `init`, insert:

```swift
    /// Index of the active workspace in `workspaces`, or nil if there is
    /// no active workspace (e.g. transient state during close + recreate).
    private func activeWorkspaceIndex() -> Int? {
        guard let activeId else { return nil }
        return workspaces.firstIndex(where: { $0.id == activeId })
    }

    /// Index of the active tab inside the active workspace, or nil. Used
    /// by mutation helpers so a single subscript update is `workspaces[w].tabs[t].paneTree = …`.
    private func activeTabIndex() -> (workspace: Int, tab: Int)? {
        guard let w = activeWorkspaceIndex() else { return nil }
        let ws = workspaces[w]
        guard let t = ws.tabs.firstIndex(where: { $0.id == ws.activeTabId }) else { return nil }
        return (w, t)
    }
```

(These are private; their usage is added in later tasks. They unblock the call-site rewrites in A2.4.)

- [ ] **Step A2.6: Run the full suite**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test 2>&1 | tail -30
```

Expected: `** TEST SUCCEEDED **`. Any test that asserted on the old `workspace.paneTree` API needs the same `activeTab?.paneTree` adjustment.

- [ ] **Step A2.7: Commit**

```bash
git add Sources/Workspace/ Sources/Pane/ Sources/App/ Sources/Sidebar/ Tests/
git commit -m "refactor(workspace-tabs): pivot Workspace from paneTree to tabs[]

Workspace now owns [WorkspaceTab] + activeTabId + [WorkspaceTabGroup].
Every workspace.paneTree call site moves to workspace.activeTab?.paneTree
(reads) or workspaces[w].tabs[t].paneTree (mutations via private helpers
on WorkspaceController). New workspaces still start with a single 'main'
tab + leaf placeholder, so first-launch UX is unchanged."
```

---

## Task A3: Persistence v2 with v1 migration

**Files:**
- Modify: `Sources/Workspace/WorkspacePersistence.swift`
- Create: `Tests/WorkspaceTests/WorkspacePersistenceMigrationTests.swift`

- [ ] **Step A3.1: Write the failing migration test (decodes a v1 file)**

`Tests/WorkspaceTests/WorkspacePersistenceMigrationTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
@testable import Nusto

final class WorkspacePersistenceMigrationTests: XCTestCase {

    /// A v1 workspaces.json snapshot, simplified. Two workspaces, one with a
    /// single pane, one with a split. activeId points to the first.
    private let v1JSON: String = #"""
    {
      "activeId": "11111111-1111-1111-1111-111111111111",
      "workspaces": [
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "name": "alpha",
          "cwd": null,
          "createdAt": "2026-05-01T00:00:00Z",
          "paneTree": {
            "root": { "leaf": { "id": "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", "kind": "terminal" } },
            "focusedPaneId": "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
          }
        },
        {
          "id": "22222222-2222-2222-2222-222222222222",
          "name": "beta",
          "cwd": null,
          "createdAt": "2026-05-02T00:00:00Z",
          "paneTree": {
            "root": { "leaf": { "id": "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB", "kind": "terminal" } },
            "focusedPaneId": "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"
          }
        }
      ]
    }
    """#

    func testLoad_migratesV1FileToV2Shape() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("workspaces.json")
        try v1JSON.data(using: .utf8)!.write(to: url)

        let p = WorkspacePersistence(directory: dir)
        let file = try p.load()

        XCTAssertEqual(file.workspaces.count, 2)
        let alpha = file.workspaces[0]
        XCTAssertEqual(alpha.name, "alpha")
        XCTAssertEqual(alpha.tabs.count, 1)
        XCTAssertEqual(alpha.tabs[0].name, "main")
        XCTAssertEqual(alpha.activeTabId, alpha.tabs[0].id)
        XCTAssertTrue(alpha.tabGroups.isEmpty)
        XCTAssertEqual(alpha.tabs[0].paneTree.focusedPaneId,
                       UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"))

        let beta = file.workspaces[1]
        XCTAssertEqual(beta.tabs.count, 1)
        XCTAssertEqual(beta.tabs[0].paneTree.focusedPaneId,
                       UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"))

        XCTAssertEqual(file.activeId,
                       UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
    }

    func testSave_writesV2Shape() throws {
        let dir = try makeTempDir()
        let p = WorkspacePersistence(directory: dir)
        let ws = Workspace(name: "alpha")
        try p.save(workspaces: [ws], activeId: ws.id)

        let raw = try String(contentsOf: dir.appendingPathComponent("workspaces.json"))
        XCTAssertTrue(raw.contains("\"schemaVersion\" : 2"))
        XCTAssertTrue(raw.contains("\"tabs\""))
        XCTAssertFalse(raw.contains("\"paneTree\" :"),
                       "v2 must not write the legacy top-level paneTree field on Workspace")
    }

    func testLoad_returnsEmptyWhenFileMissing() throws {
        let dir = try makeTempDir()
        let p = WorkspacePersistence(directory: dir)
        let file = try p.load()
        XCTAssertTrue(file.workspaces.isEmpty)
        XCTAssertNil(file.activeId)
    }

    // MARK: helpers
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-tabs-mig-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
```

- [ ] **Step A3.2: Run tests to verify they fail (no migration logic)**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test \
  -only-testing:NustoTests/WorkspacePersistenceMigrationTests 2>&1 | tail -30
```

Expected: decode error on the v1 file because the current Workspace requires `tabs`, not `paneTree`. (Failure message varies; the test should be red.)

- [ ] **Step A3.3: Rewrite `Sources/Workspace/WorkspacePersistence.swift`**

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import Foundation

struct WorkspacePersistenceFile: Codable {
    var workspaces: [Workspace]
    var activeId: UUID?
}

final class WorkspacePersistence {

    private static let currentSchemaVersion = 2

    private struct EnvelopeV2: Codable {
        let schemaVersion: Int
        let workspaces: [Workspace]
        let activeId: UUID?
    }

    /// A workspace as it appeared in v1 — `paneTree` at the top level,
    /// no `tabs` / `activeTabId` / `tabGroups`. Used only for migration.
    private struct WorkspaceV1: Codable {
        let id: UUID
        let name: String
        let cwd: URL?
        let createdAt: Date
        let paneTree: PaneTree
    }

    private struct EnvelopeV1: Codable {
        let activeId: UUID?
        let workspaces: [WorkspaceV1]
    }

    private let fileURL: URL

    init(directory: URL) {
        self.fileURL = directory.appendingPathComponent("workspaces.json")
    }

    convenience init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.init(directory: home.appendingPathComponent(".config/nusto"))
    }

    func save(workspaces: [Workspace], activeId: UUID?) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let payload = EnvelopeV2(
            schemaVersion: Self.currentSchemaVersion,
            workspaces: workspaces,
            activeId: activeId
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(payload).write(to: fileURL, options: .atomic)
    }

    func load() throws -> WorkspacePersistenceFile {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return WorkspacePersistenceFile(workspaces: [], activeId: nil)
        }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        // Try v2 first. If the JSON has no `schemaVersion` field, fall back to v1.
        if let v2 = try? decoder.decode(EnvelopeV2.self, from: data),
           v2.schemaVersion == Self.currentSchemaVersion {
            return WorkspacePersistenceFile(workspaces: v2.workspaces, activeId: v2.activeId)
        }

        let v1 = try decoder.decode(EnvelopeV1.self, from: data)
        let migrated = v1.workspaces.map { legacy -> Workspace in
            let mainTab = WorkspaceTab(name: "main", paneTree: legacy.paneTree)
            var ws = Workspace(
                id: legacy.id,
                name: legacy.name,
                cwd: legacy.cwd,
                createdAt: legacy.createdAt
            )
            ws.tabs = [mainTab]
            ws.activeTabId = mainTab.id
            return ws
        }
        return WorkspacePersistenceFile(workspaces: migrated, activeId: v1.activeId)
    }
}
```

- [ ] **Step A3.4: Run migration + save tests to verify pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test \
  -only-testing:NustoTests/WorkspacePersistenceMigrationTests 2>&1 | tail -10
```

Expected: all 3 tests pass.

- [ ] **Step A3.5: Commit**

```bash
git add Sources/Workspace/WorkspacePersistence.swift Tests/WorkspaceTests/WorkspacePersistenceMigrationTests.swift
git commit -m "feat(workspace-tabs): persistence schema v2 with v1 migration

EnvelopeV1 is decoded when 'schemaVersion' is missing; each legacy
paneTree is wrapped in a single 'main' WorkspaceTab and stamped as
activeTabId. Saves always use v2 from this point on."
```

---

# Phase B — Lifecycle & Lazy-Mount

## Task B1: `PaneSpawner` helper

**Files:**
- Create: `Sources/Pane/PaneSpawner.swift`
- Create: `Tests/WorkspaceTests/PaneSpawnerTests.swift`

The current code spawns PTYs implicitly during pane creation paths. The spawner extracts this into one entry point so Task B2 (lazy-mount) can call it deliberately.

- [ ] **Step B1.1: Write the failing test**

`Tests/WorkspaceTests/PaneSpawnerTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
@testable import Nusto

@MainActor
final class PaneSpawnerTests: XCTestCase {

    func testSpawn_mountsEveryUnmountedTerminalLeaf() {
        let registry = PaneTerminalRegistry()
        let leafA = Pane(kind: .terminal)
        let leafB = Pane(kind: .terminal)
        let tree = PaneTree(
            .split(
                id: UUID(),
                direction: .horizontal,
                ratio: 0.5,
                left: .leaf(leafA),
                right: .leaf(leafB)
            )
        )

        XCTAssertFalse(registry.isMounted(paneId: leafA.id))
        XCTAssertFalse(registry.isMounted(paneId: leafB.id))

        PaneSpawner.spawn(paneTree: tree, into: registry)

        XCTAssertTrue(registry.isMounted(paneId: leafA.id))
        XCTAssertTrue(registry.isMounted(paneId: leafB.id))
    }

    func testSpawn_isIdempotent() {
        let registry = PaneTerminalRegistry()
        let leaf = Pane(kind: .terminal)
        let tree = PaneTree(.leaf(leaf))

        PaneSpawner.spawn(paneTree: tree, into: registry)
        let firstHandle = registry.handle(forPaneId: leaf.id)
        PaneSpawner.spawn(paneTree: tree, into: registry)
        let secondHandle = registry.handle(forPaneId: leaf.id)

        XCTAssertTrue(firstHandle === secondHandle,
                      "spawn should be a no-op when the pane already has a live PTY")
    }

    func testSpawn_skipsBrowserPanes() {
        let registry = PaneTerminalRegistry()
        let browserLeaf = Pane(kind: .browser)
        let tree = PaneTree(.leaf(browserLeaf))

        PaneSpawner.spawn(paneTree: tree, into: registry)
        XCTAssertFalse(registry.isMounted(paneId: browserLeaf.id))
    }
}
```

- [ ] **Step B1.2: Run to verify failure**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test \
  -only-testing:NustoTests/PaneSpawnerTests 2>&1 | tail -10
```

Expected: compile errors `cannot find 'PaneSpawner' in scope` and possibly `'PaneTerminalRegistry' has no member 'isMounted'`.

- [ ] **Step B1.3: Add `isMounted` and `handle` accessors to `PaneTerminalRegistry`**

In `Sources/Terminal/PaneTerminalRegistry.swift`, immediately after the existing `dispose(paneId:)` method, add:

```swift
    func isMounted(paneId: UUID) -> Bool {
        terminals[paneId] != nil
    }

    /// Returns the underlying terminal handle if the pane has been mounted.
    /// Used by PaneSpawner to detect "already running" without re-spawning.
    func handle(forPaneId paneId: UUID) -> TerminalProcess? {
        terminals[paneId]
    }
```

(If `terminals` is named differently in your local copy, match the existing storage. Confirm with `grep -n "private var" Sources/Terminal/PaneTerminalRegistry.swift`.)

- [ ] **Step B1.4: Create `Sources/Pane/PaneSpawner.swift`**

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import Foundation

@MainActor
enum PaneSpawner {

    /// Walks `paneTree`'s leaves and spawns a PTY for every `.terminal`
    /// pane that isn't yet present in `registry`. Idempotent — calling
    /// `spawn` on an already-mounted tree is a no-op.
    ///
    /// Browser panes are skipped (they have no PTY). Browser lifecycle is
    /// owned by the WebKit view registry, not this spawner.
    static func spawn(paneTree: PaneTree, into registry: PaneTerminalRegistry) {
        walk(node: paneTree.root) { pane in
            guard pane.kind == .terminal else { return }
            guard !registry.isMounted(paneId: pane.id) else { return }
            let process = TerminalProcess.shell(
                startingAt: pane.cwd,
                paneId: pane.id,
                agentSessionDetected: nil
            )
            registry.adopt(paneId: pane.id, process: process)
        }
    }

    private static func walk(node: PaneNode, _ visit: (Pane) -> Void) {
        switch node {
        case .leaf(let pane): visit(pane)
        case .split(_, _, _, let left, let right):
            walk(node: left, visit)
            walk(node: right, visit)
        }
    }
}
```

`PaneTerminalRegistry.adopt(paneId:process:)` is the existing entry point. If your local copy uses a different name (e.g. `register`), match it.

- [ ] **Step B1.5: Run tests to verify pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test \
  -only-testing:NustoTests/PaneSpawnerTests 2>&1 | tail -10
```

Expected: all 3 tests pass.

- [ ] **Step B1.6: Commit**

```bash
git add Sources/Pane/PaneSpawner.swift Sources/Terminal/PaneTerminalRegistry.swift Tests/WorkspaceTests/PaneSpawnerTests.swift
git commit -m "feat(workspace-tabs): PaneSpawner helper for deterministic mount

Centralises 'spawn a PTY for every unmounted terminal leaf' so
WorkspaceController can lazy-mount a tab on first activation."
```

---

## Task B2: `WorkspaceController.activateTab(_:)` with lazy-mount

**Files:**
- Modify: `Sources/Workspace/WorkspaceController.swift`
- Create: `Tests/WorkspaceTests/WorkspaceTabActivationTests.swift`

- [ ] **Step B2.1: Write the failing test for lazy-mount semantics**

`Tests/WorkspaceTests/WorkspaceTabActivationTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
@testable import Nusto

@MainActor
final class WorkspaceTabActivationTests: XCTestCase {

    func testCreate_singleWorkspaceMountsOnlyActiveTabPTYs() {
        let registry = PaneTerminalRegistry()
        let controller = WorkspaceController(initial: [], paneRegistry: registry)

        // Active workspace has 1 tab, 1 leaf, mounted on creation.
        let ws = controller.workspaces[0]
        let activeLeafId = ws.activeTab!.paneTree.root.firstLeafId!
        XCTAssertTrue(registry.isMounted(paneId: activeLeafId))
    }

    func testCreateTab_doesNotMountUntilActivation() {
        let registry = PaneTerminalRegistry()
        let controller = WorkspaceController(initial: [], paneRegistry: registry)
        let activeWsId = controller.activeId!

        let newTab = controller.createTab(in: activeWsId, name: "docs")
        let docsLeafId = newTab.paneTree.root.firstLeafId!

        XCTAssertFalse(registry.isMounted(paneId: docsLeafId),
                       "creating a tab must not spawn PTYs")
        controller.activateTab(tabId: newTab.id, in: activeWsId)
        XCTAssertTrue(registry.isMounted(paneId: docsLeafId),
                      "activating a tab spawns PTYs for all its leaves")
    }

    func testActivateTab_isNoOpOnAlreadyMountedTab() {
        let registry = PaneTerminalRegistry()
        let controller = WorkspaceController(initial: [], paneRegistry: registry)
        let activeWsId = controller.activeId!
        let activeLeafId = controller.workspaces[0].activeTab!.paneTree.root.firstLeafId!
        let firstHandle = registry.handle(forPaneId: activeLeafId)

        controller.activateTab(tabId: controller.workspaces[0].activeTabId, in: activeWsId)
        XCTAssertTrue(firstHandle === registry.handle(forPaneId: activeLeafId))
    }

    func testCloseTab_disposesItsPTYsAndPicksNeighbor() {
        let registry = PaneTerminalRegistry()
        let controller = WorkspaceController(initial: [], paneRegistry: registry)
        let activeWsId = controller.activeId!

        let extra = controller.createTab(in: activeWsId, name: "docs")
        controller.activateTab(tabId: extra.id, in: activeWsId)
        let docsLeafId = extra.paneTree.root.firstLeafId!
        XCTAssertTrue(registry.isMounted(paneId: docsLeafId))

        controller.closeTab(tabId: extra.id, in: activeWsId)
        XCTAssertFalse(registry.isMounted(paneId: docsLeafId))
        XCTAssertEqual(controller.workspaces[0].tabs.count, 1)
    }

    func testCloseLastTab_closesWorkspace() {
        let registry = PaneTerminalRegistry()
        let controller = WorkspaceController(initial: [], paneRegistry: registry)
        let activeWsId = controller.activeId!
        let onlyTabId = controller.workspaces[0].activeTabId

        controller.closeTab(tabId: onlyTabId, in: activeWsId)

        // The controller always keeps one workspace alive — a replacement
        // is created when the user closes the very last workspace. So
        // after closing the last tab of the only workspace, we should see
        // a fresh replacement workspace with one tab.
        XCTAssertEqual(controller.workspaces.count, 1)
        XCTAssertNotEqual(controller.workspaces[0].id, activeWsId)
        XCTAssertEqual(controller.workspaces[0].tabs.count, 1)
    }
}
```

The test uses a `firstLeafId` helper on `PaneNode` that doesn't exist yet. Add it.

- [ ] **Step B2.2: Add a `firstLeafId` convenience to `PaneNode`**

In `Sources/Pane/PaneTree.swift`, inside the `PaneNode` enum's extension area, add:

```swift
extension PaneNode {
    /// First leaf in left-to-right order, or nil if the node is somehow leafless.
    var firstLeafId: UUID? {
        switch self {
        case .leaf(let pane): return pane.id
        case .split(_, _, _, let left, _): return left.firstLeafId
        }
    }
}
```

- [ ] **Step B2.3: Add `paneRegistry` dependency + tab API to `WorkspaceController`**

This is the largest single change in the plan. Apply in one edit so all the pieces line up.

In `Sources/Workspace/WorkspaceController.swift`:

(a) **Change `init` signature** to accept the registry (default to the shared instance so existing call sites keep working):

```swift
    private let paneRegistry: PaneTerminalRegistry

    init(initial: [Workspace] = [],
         paneRegistry: PaneTerminalRegistry = .shared) {
        self.paneRegistry = paneRegistry
        if initial.isEmpty {
            let first = Workspace(name: "Workspace 1")
            self.workspaces = [first]
            self.activeId = first.id
        } else {
            self.workspaces = initial
            self.activeId = initial.first?.id
        }
        // Mount the active tab of the active workspace eagerly so
        // launch-on-first-pane stays instant. Other tabs lazy-mount.
        if let (w, t) = activeTabIndex() {
            PaneSpawner.spawn(paneTree: workspaces[w].tabs[t].paneTree, into: paneRegistry)
        }
    }
```

(b) **Update `activate(id:)`** so switching workspace mounts the destination's active tab if not yet mounted:

```swift
    func activate(id: UUID) {
        guard workspaces.contains(where: { $0.id == id }) else { return }
        activeId = id
        if let (w, t) = activeTabIndex() {
            PaneSpawner.spawn(paneTree: workspaces[w].tabs[t].paneTree, into: paneRegistry)
        }
    }
```

(c) **Replace the old per-workspace `close(id:)` PTY-teardown** so it walks every TAB's tree, not just `paneTree`. Inside the existing `close(id:)`:

Find:

```swift
        let closingPaneIds = workspaces[idx].paneTree.allPaneIds
```

Replace with:

```swift
        let closingPaneIds = workspaces[idx].tabs.flatMap { $0.paneTree.allPaneIds }
```

(d) **Add tab methods** at the bottom of the class (before the closing brace):

```swift
    // MARK: - Tabs

    @discardableResult
    func createTab(in workspaceId: UUID, name: String) -> WorkspaceTab {
        let tab = WorkspaceTab(name: name)
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }) else {
            // Caller passed a stale id; return the unanchored tab so the
            // type signature is satisfied. UI shouldn't get here.
            return tab
        }
        workspaces[w].tabs.append(tab)
        return tab
    }

    func activateTab(tabId: UUID, in workspaceId: UUID) {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return }
        guard workspaces[w].tabs.contains(where: { $0.id == tabId }) else { return }
        workspaces[w].activeTabId = tabId
        if let t = workspaces[w].tabs.firstIndex(where: { $0.id == tabId }) {
            PaneSpawner.spawn(paneTree: workspaces[w].tabs[t].paneTree, into: paneRegistry)
        }
    }

    func closeTab(tabId: UUID, in workspaceId: UUID) {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return }
        guard let t = workspaces[w].tabs.firstIndex(where: { $0.id == tabId }) else { return }

        let tearingDown = workspaces[w].tabs[t].paneTree.allPaneIds
        for paneId in tearingDown {
            paneRegistry.dispose(paneId: paneId)
        }
        let wasActive = workspaces[w].activeTabId == tabId
        workspaces[w].tabs.remove(at: t)

        if workspaces[w].tabs.isEmpty {
            // Closing the last tab closes the workspace.
            close(id: workspaceId)
            return
        }

        if wasActive {
            let nextIdx = min(t, workspaces[w].tabs.count - 1)
            workspaces[w].activeTabId = workspaces[w].tabs[nextIdx].id
            PaneSpawner.spawn(paneTree: workspaces[w].tabs[nextIdx].paneTree, into: paneRegistry)
        }
    }
```

- [ ] **Step B2.4: Run new tests to verify pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test \
  -only-testing:NustoTests/WorkspaceTabActivationTests 2>&1 | tail -20
```

Expected: all 5 tests pass.

- [ ] **Step B2.5: Run the full suite (some existing controller tests may need updates)**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test 2>&1 | tail -30
```

Expected: `** TEST SUCCEEDED **`. If a pre-existing `WorkspaceController` test fails because of the new mount-on-init behaviour, pass an empty registry (`paneRegistry: PaneTerminalRegistry()`) into the constructor in that test.

- [ ] **Step B2.6: Commit**

```bash
git add Sources/Workspace/WorkspaceController.swift Sources/Pane/PaneTree.swift Tests/WorkspaceTests/WorkspaceTabActivationTests.swift
git commit -m "feat(workspace-tabs): controller activateTab + lazy-mount

Active workspace + active tab eagerly mount on init / switch. New
tabs stay un-spawned until activateTab(). Closing the last tab
cascades into close(workspace), keeping the existing 'always at
least one workspace' invariant."
```

---

# Phase C — Sidebar

## Task C1: `SidebarTabRow` + render tabs under each workspace

**Files:**
- Create: `Sources/Sidebar/SidebarTabRow.swift`
- Modify: `Sources/Sidebar/SidebarShell.swift` (insert tab iteration under each workspace)

- [ ] **Step C1.1: Survey the existing sidebar layout**

```bash
grep -n "WorkspaceTabRow\|PaneSubItemRow\|ForEach" Sources/Sidebar/SidebarShell.swift | head -20
```

Identify the block where each workspace renders. The existing structure is roughly: workspace row → for each pane → `PaneSubItemRow`. The new structure inserts a layer: workspace row → for each tab → `SidebarTabRow` → for each pane → `PaneSubItemRow`. Singleton-tab workspaces (the only case for legacy users until they create more) should collapse this layer (don't render the tab row label when `tabs.count == 1` and the tab is ungrouped — see Step C1.4).

- [ ] **Step C1.2: Create `Sources/Sidebar/SidebarTabRow.swift`**

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

struct SidebarTabRow: View {
    let workspaceId: UUID
    let tab: WorkspaceTab
    let isActive: Bool
    let onActivate: () -> Void
    let onClose: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            Text(tab.name)
                .font(.system(size: 11))
                .foregroundColor(isActive ? Color.white : Color(white: 0.55))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            if hovering {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundColor(Color(white: 0.45))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, 22) // indent under workspace row
        .padding(.trailing, 10)
        .padding(.vertical, 3)
        .background(
            isActive
                ? Color(red: 0.49, green: 0.81, blue: 1.0).opacity(0.04)
                : Color.clear
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onActivate)
    }
}
```

(Colour values mirror the mockup — `#7dcfff` at 4% alpha for the active background. Adjust to match the project `Palette` if it has a named cyan accent.)

- [ ] **Step C1.3: Insert tab iteration in `SidebarShell.swift`**

Find the existing per-workspace render block (search for `WorkspaceTabRow(` around line 223). The current shape is approximately:

```swift
ForEach(controller.workspaces) { ws in
    WorkspaceTabRow(workspace: ws, ...)
    ForEach(ws.paneItems(using: registry)) { item in
        PaneSubItemRow(item: item, ...)
    }
}
```

Replace the inner `ForEach(ws.paneItems...)` with a tabs+panes iteration:

```swift
ForEach(controller.workspaces) { ws in
    WorkspaceTabRow(workspace: ws, ...)
    ForEach(ws.tabs) { tab in
        if ws.tabs.count > 1 || tab.groupId != nil {
            SidebarTabRow(
                workspaceId: ws.id,
                tab: tab,
                isActive: ws.activeTabId == tab.id,
                onActivate: { controller.activateTab(tabId: tab.id, in: ws.id) },
                onClose:    { controller.closeTab(tabId: tab.id, in: ws.id) }
            )
        }
        if ws.activeTabId == tab.id {
            ForEach(ws.paneItems(using: registry)) { item in
                PaneSubItemRow(item: item, ...)
            }
        }
    }
}
```

(The `if ws.tabs.count > 1 || tab.groupId != nil` keeps the legacy single-tab UX — no extra row appears when the workspace has only one ungrouped "main" tab.)

- [ ] **Step C1.4: Visual smoke (manual)**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' build 2>&1 | tail -10
open ./build/Debug/Nusto.app  # or whichever path xcodebuild deposits
```

Manually verify:
1. Existing single-tab workspace: sidebar looks identical to before (no extra "main" row).
2. From a debug menu or Swift REPL, call `controller.createTab(in: activeId, name: "docs")`. The sidebar should now show TWO `SidebarTabRow`s under that workspace ("main" and "docs"), each with its own pane child rendered only when that tab is active.

- [ ] **Step C1.5: Commit**

```bash
git add Sources/Sidebar/SidebarTabRow.swift Sources/Sidebar/SidebarShell.swift
git commit -m "feat(workspace-tabs): sidebar renders tabs under each workspace"
```

---

## Task C2: `SidebarTabGroupHeader` (BUILD ──── + collapse + attention bubble)

**Files:**
- Create: `Sources/Sidebar/SidebarTabGroupHeader.swift`
- Create: `Tests/SidebarTests/SidebarTabGroupHeaderTests.swift`
- Modify: `Sources/Sidebar/SidebarShell.swift` (loop by group)

- [ ] **Step C2.1: Write the failing test for attention-bubble logic**

`Tests/SidebarTests/SidebarTabGroupHeaderTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
@testable import Nusto

final class SidebarTabGroupHeaderTests: XCTestCase {

    /// The pure helper that decides whether a collapsed group should
    /// bubble a red dot up to its header. Extracted so the SwiftUI view
    /// stays presentational.
    func testShouldBubbleAttention_whenCollapsedAndAnyChildHasAttention() {
        XCTAssertTrue(SidebarTabGroupHeader.shouldBubble(
            collapsed: true,
            childAttentionStates: [false, true, false]
        ))
    }

    func testShouldBubbleAttention_falseWhenExpandedEvenIfChildrenAttention() {
        XCTAssertFalse(SidebarTabGroupHeader.shouldBubble(
            collapsed: false,
            childAttentionStates: [true]
        ))
    }

    func testShouldBubbleAttention_falseWhenNoChildAttention() {
        XCTAssertFalse(SidebarTabGroupHeader.shouldBubble(
            collapsed: true,
            childAttentionStates: [false, false]
        ))
    }
}
```

- [ ] **Step C2.2: Run to verify failure**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test \
  -only-testing:NustoTests/SidebarTabGroupHeaderTests 2>&1 | tail -10
```

Expected: compile error `cannot find 'SidebarTabGroupHeader' in scope`.

- [ ] **Step C2.3: Create `Sources/Sidebar/SidebarTabGroupHeader.swift`**

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

struct SidebarTabGroupHeader: View {
    let groupName: String
    let collapsed: Bool
    let childAttentionStates: [Bool]
    let onToggleCollapse: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            // Chevron occupies fixed width so labels line up. Visible only on hover.
            Group {
                if hovering {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 8, weight: .medium))
                        .foregroundColor(Color(white: 0.42))
                } else {
                    Color.clear
                }
            }
            .frame(width: 10, alignment: .center)

            Text(groupName.uppercased())
                .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                .tracking(1.6)
                .foregroundColor(Color(red: 0.31, green: 0.33, blue: 0.41))

            // Horizontal hairline filling remaining width.
            Rectangle()
                .fill(Color.white.opacity(0.04))
                .frame(height: 1)

            // Attention dot bubbles from collapsed children.
            if Self.shouldBubble(collapsed: collapsed, childAttentionStates: childAttentionStates) {
                Circle()
                    .fill(Color(red: 0.97, green: 0.46, blue: 0.55))
                    .frame(width: 5, height: 5)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.top, 8)
        .padding(.bottom, 3)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onToggleCollapse)
    }

    /// Pure decision: only collapsed groups bubble attention up to the header.
    /// When expanded, the child rows are visible and surface their own dots.
    static func shouldBubble(collapsed: Bool, childAttentionStates: [Bool]) -> Bool {
        collapsed && childAttentionStates.contains(true)
    }
}
```

- [ ] **Step C2.4: Run tests to verify pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test \
  -only-testing:NustoTests/SidebarTabGroupHeaderTests 2>&1 | tail -10
```

Expected: all 3 tests pass.

- [ ] **Step C2.5: Wire group rendering in `SidebarShell.swift`**

In the same per-workspace block from Task C1, structure the inner iteration by group:

```swift
ForEach(controller.workspaces) { ws in
    WorkspaceTabRow(workspace: ws, ...)

    // Ungrouped tabs first.
    let ungroupedTabs = ws.tabs.filter { $0.groupId == nil }
    ForEach(ungroupedTabs) { tab in
        renderTab(tab, in: ws)
    }

    // Then each named group, in declaration order.
    ForEach(ws.tabGroups) { group in
        let groupTabs = ws.tabs.filter { $0.groupId == group.id }
        SidebarTabGroupHeader(
            groupName: group.name,
            collapsed: group.collapsed,
            childAttentionStates: groupTabs.map { tabHasAttention($0) },
            onToggleCollapse: { controller.toggleGroupCollapse(groupId: group.id, in: ws.id) }
        )
        if !group.collapsed {
            ForEach(groupTabs) { tab in
                renderTab(tab, in: ws)
            }
        }
    }
}
```

The helpers `renderTab(_:in:)` and `tabHasAttention(_:)` live inside `SidebarShell` as private `@ViewBuilder` / `func` members:

```swift
    @ViewBuilder
    private func renderTab(_ tab: WorkspaceTab, in ws: Workspace) -> some View {
        if ws.tabs.count > 1 || tab.groupId != nil {
            SidebarTabRow(
                workspaceId: ws.id,
                tab: tab,
                isActive: ws.activeTabId == tab.id,
                onActivate: { controller.activateTab(tabId: tab.id, in: ws.id) },
                onClose:    { controller.closeTab(tabId: tab.id, in: ws.id) }
            )
        }
        if ws.activeTabId == tab.id {
            ForEach(ws.paneItems(using: registry)) { item in
                PaneSubItemRow(item: item, ...)
            }
        }
    }

    private func tabHasAttention(_ tab: WorkspaceTab) -> Bool {
        // v1 wiring: a tab has attention if any of its leaves has a pending
        // AI ready signal in the existing PaneAIRegistry. Reuse the same
        // signal that drives the per-pane red dot today.
        tab.paneTree.allPaneIds.contains { registry.hasAttention(forPaneId: $0) }
    }
```

`PaneAIRegistry.hasAttention(forPaneId:)` is the existing API powering the red dot — call it directly.

- [ ] **Step C2.6: Add `toggleGroupCollapse(groupId:in:)` to `WorkspaceController`**

```swift
    func toggleGroupCollapse(groupId: UUID, in workspaceId: UUID) {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return }
        guard let g = workspaces[w].tabGroups.firstIndex(where: { $0.id == groupId }) else { return }
        workspaces[w].tabGroups[g].collapsed.toggle()
    }
```

- [ ] **Step C2.7: Run the full suite**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test 2>&1 | tail -20
```

Expected: `** TEST SUCCEEDED **`.

- [ ] **Step C2.8: Commit**

```bash
git add Sources/Sidebar/SidebarTabGroupHeader.swift Sources/Sidebar/SidebarShell.swift Sources/Workspace/WorkspaceController.swift Tests/SidebarTests/SidebarTabGroupHeaderTests.swift
git commit -m "feat(workspace-tabs): sidebar tab groups with collapse + attention bubble"
```

---

# Phase D — Tab Bar Visual

## Task D1: `WorkspaceTabBar` scaffold + `Spot` (no skirt yet)

**Files:**
- Create: `Sources/Workspace/UI/WorkspaceTabBar.swift`
- Create: `Sources/Workspace/UI/WorkspaceTabBarSpot.swift`
- Modify: the main pane area host (`Sources/Pane/PaneTreeView.swift` or the workspace container) to embed the tab bar above the pane area.

- [ ] **Step D1.1: Create the spot view**

`Sources/Workspace/UI/WorkspaceTabBarSpot.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

/// The active-tab surface. Sits 1pt below the tab strip's bottom so the
/// seam with the pane card disappears. Top corners are passed in (animated
/// from outside). Rim light is the only static visual marker.
struct WorkspaceTabBarSpot: View {
    let width: CGFloat
    let height: CGFloat
    let topLeadingRadius: CGFloat
    let topTrailingRadius: CGFloat

    var body: some View {
        UnevenRoundedRectangle(
            topLeadingRadius: topLeadingRadius,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: topTrailingRadius
        )
        .fill(Color(red: 0.082, green: 0.082, blue: 0.106))  // #15151b
        .overlay(
            UnevenRoundedRectangle(
                topLeadingRadius: topLeadingRadius,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: topTrailingRadius
            )
            .strokeBorder(Color.white.opacity(0.06), lineWidth: 1)
        )
        .overlay(
            // Cyan rim light: 1pt strip at the top inside.
            Rectangle()
                .fill(Color(red: 0.49, green: 0.81, blue: 1.0).opacity(0.22))
                .frame(height: 1)
                .frame(maxWidth: .infinity, alignment: .top)
                .clipShape(UnevenRoundedRectangle(
                    topLeadingRadius: topLeadingRadius,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: topTrailingRadius
                ))
        )
        .frame(width: width, height: height)
    }
}
```

- [ ] **Step D1.2: Create `Sources/Workspace/UI/WorkspaceTabBar.swift` (scaffold)**

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

struct WorkspaceTabBar: View {

    static let tabWidth: CGFloat = 110
    static let stripHeight: CGFloat = 32
    static let spotHeight: CGFloat = 31

    let workspace: Workspace
    let onSelectTab: (UUID) -> Void
    let onCloseTab:  (UUID) -> Void
    let onNewTab:    () -> Void

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            // Spot — positioned over the active tab's column.
            if let activeIdx = activeTabIndex {
                WorkspaceTabBarSpot(
                    width: Self.tabWidth,
                    height: Self.spotHeight,
                    topLeadingRadius: topLeadingRadiusFor(activeIdx),
                    topTrailingRadius: topTrailingRadiusFor(activeIdx)
                )
                .offset(x: CGFloat(activeIdx) * Self.tabWidth, y: 1)
            }
            // Tabs (text only; spot painted underneath).
            HStack(spacing: 0) {
                ForEach(Array(workspace.tabs.enumerated()), id: \.element.id) { idx, tab in
                    Text(tab.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(tab.id == workspace.activeTabId
                            ? .white
                            : Color(white: 0.32))
                        .frame(width: Self.tabWidth, height: Self.spotHeight)
                        .contentShape(Rectangle())
                        .onTapGesture { onSelectTab(tab.id) }
                }
                Button(action: onNewTab) {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .light))
                        .foregroundColor(Color(white: 0.30))
                        .frame(width: 32, height: Self.spotHeight)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 24) // right safe-area
            }
        }
        .frame(height: Self.stripHeight, alignment: .bottom)
    }

    private var activeTabIndex: Int? {
        workspace.tabs.firstIndex(where: { $0.id == workspace.activeTabId })
    }

    /// Outer corner = 12pt; inner = 8pt. Leftmost active → TL outer (12);
    /// middle / rightmost-not-touching-left → TL inner (8). Mirror for TR.
    private func topLeadingRadiusFor(_ idx: Int) -> CGFloat {
        idx == 0 ? 12 : 8
    }

    private func topTrailingRadiusFor(_ idx: Int) -> CGFloat {
        idx == workspace.tabs.count - 1 ? 12 : 8
    }
}
```

- [ ] **Step D1.3: Embed `WorkspaceTabBar` above the pane area**

In whichever view currently hosts the pane area (likely `PaneTreeView` or an enclosing workspace container), wrap the pane area in a `VStack`:

```swift
VStack(spacing: 0) {
    WorkspaceTabBar(
        workspace: workspace,
        onSelectTab: { id in controller.activateTab(tabId: id, in: workspace.id) },
        onCloseTab:  { id in controller.closeTab(tabId: id, in: workspace.id) },
        onNewTab:    { _ = controller.createTab(in: workspace.id, name: "tab") }
    )
    PaneTreeView(...)  // existing
}
```

Compile + verify the app renders with a basic tab strip + active spot. Skirt + animation come in D2 / E.

- [ ] **Step D1.4: Commit**

```bash
git add Sources/Workspace/UI/
git commit -m "feat(workspace-tabs): WorkspaceTabBar scaffold + Spot (no skirt yet)

Active tab gets a spot with cyan rim light and animated top corners.
Skirt + position transition land in the next tasks."
```

---

## Task D2: `TabSkirt` Shape (S-curve fillet via cubic bezier)

**Files:**
- Create: `Sources/Workspace/UI/WorkspaceTabBarSkirt.swift`
- Create: `Tests/WorkspaceTests/TabSkirtShapeTests.swift`

We use cubic bezier (not `Path.addArc`) so the geometry doesn't depend on getting SwiftUI's notoriously slippery `clockwise:` flag right. The Kappa magic constant `c = R × 0.5522847498` approximates a quarter circle to within ~0.027% — far below any pixel grid we care about.

- [ ] **Step D2.1: Write failing geometry tests**

`Tests/WorkspaceTests/TabSkirtShapeTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
import SwiftUI
@testable import Nusto

final class TabSkirtShapeTests: XCTestCase {

    private let W: CGFloat = 14
    private var box: CGRect { CGRect(x: 0, y: 0, width: W, height: W) }

    /// Leading-side lens fills the bottom-right wedge (closer to the spot).
    func testLeadingFill_containsPointNearBottomRightCorner() {
        let p = TabSkirt(side: .leading, role: .fill).path(in: box)
        // (12.6, 12.6) — far from the outer-upper corner (0, 0), inside the lens
        XCTAssertTrue(p.contains(CGPoint(x: 12.6, y: 12.6)))
    }

    func testLeadingFill_excludesPointNearOuterCorner() {
        let p = TabSkirt(side: .leading, role: .fill).path(in: box)
        // (1.4, 1.4) — near (0, 0), inside the mask arc, NOT in the lens
        XCTAssertFalse(p.contains(CGPoint(x: 1.4, y: 1.4)))
    }

    /// Trailing-side lens fills the bottom-left wedge (mirror).
    func testTrailingFill_containsPointNearBottomLeftCorner() {
        let p = TabSkirt(side: .trailing, role: .fill).path(in: box)
        XCTAssertTrue(p.contains(CGPoint(x: 1.4, y: 12.6)))
    }

    func testTrailingFill_excludesPointNearOuterCorner() {
        let p = TabSkirt(side: .trailing, role: .fill).path(in: box)
        XCTAssertFalse(p.contains(CGPoint(x: 12.6, y: 1.4)))
    }

    /// Stroke role yields an OPEN path (the bare arc), so `contains` is false
    /// everywhere (no enclosed area).
    func testStroke_isOpenPath() {
        let p = TabSkirt(side: .leading, role: .stroke).path(in: box)
        XCTAssertFalse(p.contains(CGPoint(x: W / 2, y: W / 2)))
        XCTAssertFalse(p.isEmpty)  // sanity: path exists, just not enclosed
    }
}
```

- [ ] **Step D2.2: Run to verify failure**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test \
  -only-testing:NustoTests/TabSkirtShapeTests 2>&1 | tail -10
```

Expected: `cannot find 'TabSkirt' in scope`.

- [ ] **Step D2.3: Create `Sources/Workspace/UI/WorkspaceTabBarSkirt.swift`**

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

/// Quarter-arc fillet at the bottom corner of the active tab spot.
///
/// Geometry (per spec, F2.22):
/// - The skirt's bounding box is W × W, attached at the spot's BL or BR.
/// - The arc's centre of curvature is at the OUTER UPPER corner of the box.
/// - Tangent is VERTICAL where the arc meets the spot's vertical edge,
///   HORIZONTAL where it meets the pane card top. No 90° kink.
///
/// We use a cubic-bezier approximation of the quarter circle (Kappa
/// constant) so the path is unambiguous and doesn't depend on the
/// SwiftUI `addArc(clockwise:)` interpretation.
struct TabSkirt: Shape {
    enum Side { case leading, trailing }
    enum Role { case fill, stroke }

    let side: Side
    let role: Role

    /// Kappa constant for cubic-bezier approximation of a quarter circle.
    /// Control points sit at distance R*kappa from the endpoints along the tangents.
    private static let kappa: CGFloat = 0.5522847498307933

    func path(in rect: CGRect) -> Path {
        let W = min(rect.width, rect.height)
        let c = W * Self.kappa
        var p = Path()

        switch (side, role) {
        case (.leading, .fill):
            // Lens vertices: (W, 0), (W, W), (0, W). Arc from (0, W) back
            // to (W, 0), passing through ~(W/√2, W/√2). Centre (0, 0).
            p.move(to: CGPoint(x: W, y: 0))
            p.addLine(to: CGPoint(x: W, y: W))
            p.addLine(to: CGPoint(x: 0, y: W))
            p.addCurve(
                to: CGPoint(x: W, y: 0),
                control1: CGPoint(x: c, y: W),
                control2: CGPoint(x: W, y: c)
            )
            p.closeSubpath()

        case (.leading, .stroke):
            // Bare arc from (W, 0) to (0, W) — same curve, opposite direction.
            p.move(to: CGPoint(x: W, y: 0))
            p.addCurve(
                to: CGPoint(x: 0, y: W),
                control1: CGPoint(x: W, y: c),
                control2: CGPoint(x: c, y: W)
            )

        case (.trailing, .fill):
            // Lens vertices: (0, 0), (0, W), (W, W). Arc from (W, W) back
            // to (0, 0). Centre (W, 0).
            p.move(to: CGPoint(x: 0, y: 0))
            p.addLine(to: CGPoint(x: 0, y: W))
            p.addLine(to: CGPoint(x: W, y: W))
            p.addCurve(
                to: CGPoint(x: 0, y: 0),
                control1: CGPoint(x: W - c, y: W),
                control2: CGPoint(x: 0, y: c)
            )
            p.closeSubpath()

        case (.trailing, .stroke):
            p.move(to: CGPoint(x: 0, y: 0))
            p.addCurve(
                to: CGPoint(x: W, y: W),
                control1: CGPoint(x: 0, y: c),
                control2: CGPoint(x: W - c, y: W)
            )
        }
        return p
    }
}
```

- [ ] **Step D2.4: Run tests to verify pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test \
  -only-testing:NustoTests/TabSkirtShapeTests 2>&1 | tail -10
```

Expected: all 5 tests pass.

- [ ] **Step D2.5: Attach the skirts to `WorkspaceTabBarSpot`**

Update `Sources/Workspace/UI/WorkspaceTabBarSpot.swift` to optionally render skirts:

```swift
struct WorkspaceTabBarSpot: View {
    let width: CGFloat
    let height: CGFloat
    let topLeadingRadius: CGFloat
    let topTrailingRadius: CGFloat
    let showsLeadingSkirt: Bool
    let showsTrailingSkirt: Bool

    static let skirtRadius: CGFloat = 14
    private static let spotFill = Color(red: 0.082, green: 0.082, blue: 0.106)
    private static let spotBorder = Color.white.opacity(0.06)

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Leading skirt sits at left: -14, bottom of the spot.
            if showsLeadingSkirt {
                ZStack {
                    TabSkirt(side: .leading, role: .fill).fill(Self.spotFill)
                    TabSkirt(side: .leading, role: .stroke).stroke(Self.spotBorder, lineWidth: 1)
                }
                .frame(width: Self.skirtRadius, height: Self.skirtRadius)
                .offset(x: -Self.skirtRadius, y: height - Self.skirtRadius)
            }
            // Trailing skirt at right: -14, bottom of the spot.
            if showsTrailingSkirt {
                ZStack {
                    TabSkirt(side: .trailing, role: .fill).fill(Self.spotFill)
                    TabSkirt(side: .trailing, role: .stroke).stroke(Self.spotBorder, lineWidth: 1)
                }
                .frame(width: Self.skirtRadius, height: Self.skirtRadius)
                .offset(x: width, y: height - Self.skirtRadius)
            }
            // Spot body.
            UnevenRoundedRectangle(
                topLeadingRadius: topLeadingRadius,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: topTrailingRadius
            )
            .fill(Self.spotFill)
            .overlay(
                UnevenRoundedRectangle(
                    topLeadingRadius: topLeadingRadius,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: topTrailingRadius
                ).strokeBorder(Self.spotBorder, lineWidth: 1)
            )
            .overlay(
                Rectangle()
                    .fill(Color(red: 0.49, green: 0.81, blue: 1.0).opacity(0.22))
                    .frame(height: 1)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .clipShape(UnevenRoundedRectangle(
                        topLeadingRadius: topLeadingRadius,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: topTrailingRadius
                    ))
            )
            .frame(width: width, height: height)
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }
}
```

- [ ] **Step D2.6: Pass skirt visibility from `WorkspaceTabBar`**

Update the spot call in `WorkspaceTabBar.body` per the "one-side" rule (F2.24):

```swift
WorkspaceTabBarSpot(
    width: Self.tabWidth,
    height: Self.spotHeight,
    topLeadingRadius: topLeadingRadiusFor(activeIdx),
    topTrailingRadius: topTrailingRadiusFor(activeIdx),
    showsLeadingSkirt:  activeIdx != 0,
    showsTrailingSkirt: activeIdx != workspace.tabs.count - 1
)
```

- [ ] **Step D2.7: Commit**

```bash
git add Sources/Workspace/UI/WorkspaceTabBarSkirt.swift Sources/Workspace/UI/WorkspaceTabBarSpot.swift Sources/Workspace/UI/WorkspaceTabBar.swift Tests/WorkspaceTests/TabSkirtShapeTests.swift
git commit -m "feat(workspace-tabs): S-curve tab skirt via cubic-bezier Shape

Quarter-arc fillet (Kappa-approximated) renders at the active spot's
bottom corners. Per F2.22 the curvature centre is at the OUTER UPPER
corner of the skirt's bounding box so tangents match the spot edge
(vertical) and pane card top (horizontal). One-side rule: skirt is
hidden on whichever side the spot is anchored to (leftmost / rightmost)."
```

---

## Task D3: Pane card top corner morph (per active position)

**Files:**
- Modify: whichever view paints the pane card (search for `border-top-left-radius` analog — in SwiftUI this is the `UnevenRoundedRectangle.topLeadingRadius` on the pane card). Likely `Sources/Pane/PaneTreeView.swift` or `Sources/Pane/PaneCard.swift`.

- [ ] **Step D3.1: Find the pane card top-corner declaration**

```bash
grep -rn "topLeadingRadius\|cornerRadius" Sources/Pane/ 2>/dev/null | head -10
```

- [ ] **Step D3.2: Make the top radii a function of active tab position**

In the pane card view, compute the radii from the workspace's active tab:

```swift
private var paneCardTopLeading: CGFloat {
    guard let active = workspace.activeTab,
          let idx = workspace.tabs.firstIndex(where: { $0.id == active.id }) else {
        return 12
    }
    return idx == 0 ? 0 : 12
}

private var paneCardTopTrailing: CGFloat {
    guard let active = workspace.activeTab,
          let idx = workspace.tabs.firstIndex(where: { $0.id == active.id }) else {
        return 12
    }
    return idx == workspace.tabs.count - 1 ? 0 : 12
}
```

Apply these radii to the pane card's `UnevenRoundedRectangle` (replace the previously-static `topLeadingRadius: 12`).

- [ ] **Step D3.3: Manual visual smoke**

Build + run. With a workspace containing three tabs, click each:
- Leftmost active: pane card top-left visually FLAT against the spot. Top-right has 12pt rounding.
- Middle active: both top corners 12pt rounded.
- Rightmost active: top-right flat, top-left 12pt rounded.

(Animation between states comes in Phase E. For now the values jump.)

- [ ] **Step D3.4: Commit**

```bash
git add Sources/Pane/
git commit -m "feat(workspace-tabs): pane card top corners morph per active tab position"
```

---

## Task D4: Pinned vs floating mode positioning (F2.30–F2.32)

The sidebar already has pinned / floating modes (`Sources/Sidebar/SidebarController.swift:103`, `Sources/App/ContentView.swift:144`). The tab bar must honour both:
- **Pinned**: tab strip starts at the sidebar's right edge (which is automatic — the tab bar lives in the same container as the pane area, and the container already starts where the sidebar ends).
- **Floating**: sidebar is hidden, pane card extends to the window's left edge, traffic lights overlay on top of the tab strip area — so the FIRST TAB needs an 80 pt leading inset to clear the lights. Pane card top corners are **always 12 pt** (the position-dependent rule from D3 only applies in pinned mode). Both skirts are **always visible** (no "one-side" rule).

**Files:**
- Modify: `Sources/Workspace/UI/WorkspaceTabBar.swift` (accept `leadingInset` + `mode` params)
- Modify: the pane card view from D3 (consume `mode` to pick the corner rule)
- Modify: `Sources/App/ContentView.swift` (wherever the tab bar + pane area are hosted) to pass the current mode through.

- [ ] **Step D4.1: Add a mode enum + extend `WorkspaceTabBar` API**

In `Sources/Workspace/UI/WorkspaceTabBar.swift`, add at the top:

```swift
enum WorkspaceChromeMode: Equatable {
    case pinned
    case floating
}
```

Update `WorkspaceTabBar`'s stored properties + spot positioning:

```swift
struct WorkspaceTabBar: View {

    static let tabWidth: CGFloat = 110
    static let stripHeight: CGFloat = 32
    static let spotHeight: CGFloat = 31
    static let floatingLeadingInset: CGFloat = 80  // clears traffic lights

    let workspace: Workspace
    let mode: WorkspaceChromeMode
    let onSelectTab: (UUID) -> Void
    let onCloseTab:  (UUID) -> Void
    let onNewTab:    () -> Void

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let activeIdx = activeTabIndex {
                WorkspaceTabBarSpot(
                    width: Self.tabWidth,
                    height: Self.spotHeight,
                    topLeadingRadius: topLeadingRadiusFor(activeIdx),
                    topTrailingRadius: topTrailingRadiusFor(activeIdx),
                    showsLeadingSkirt:  mode == .floating || activeIdx != 0,
                    showsTrailingSkirt: mode == .floating || activeIdx != workspace.tabs.count - 1
                )
                .offset(x: leadingInset + CGFloat(activeIdx) * Self.tabWidth, y: 1)
            }
            HStack(spacing: 0) {
                Spacer().frame(width: leadingInset)
                ForEach(Array(workspace.tabs.enumerated()), id: \.element.id) { idx, tab in
                    Text(tab.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(tab.id == workspace.activeTabId ? .white : Color(white: 0.32))
                        .frame(width: Self.tabWidth, height: Self.spotHeight)
                        .contentShape(Rectangle())
                        .onTapGesture { onSelectTab(tab.id) }
                }
                Button(action: onNewTab) {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .light))
                        .foregroundColor(Color(white: 0.30))
                        .frame(width: 32, height: Self.spotHeight)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 24)
            }
        }
        .frame(height: Self.stripHeight, alignment: .bottom)
    }

    private var leadingInset: CGFloat {
        mode == .floating ? Self.floatingLeadingInset : 0
    }

    // activeTabIndex, topLeadingRadiusFor, topTrailingRadiusFor — unchanged
}
```

- [ ] **Step D4.2: Pass `mode` from the host view**

In `Sources/App/ContentView.swift` (or wherever the tab bar is embedded — Task D1 Step 3 site), look up the current chrome mode and pass it through. The sidebar controller likely exposes `isFloating: Bool` or similar; map it:

```swift
let chromeMode: WorkspaceChromeMode = sidebarController.isFloating ? .floating : .pinned

WorkspaceTabBar(
    workspace: workspace,
    mode: chromeMode,
    onSelectTab: { id in controller.activateTab(tabId: id, in: workspace.id) },
    onCloseTab:  { id in controller.closeTab(tabId: id, in: workspace.id) },
    onNewTab:    { _ = controller.createTab(in: workspace.id, name: "tab") }
)
```

(If `sidebarController.isFloating` doesn't exist under that exact name, find the existing property — `SidebarController.swift:103` has the "pinned vs floating" state. Grep for `pinned` or `floating` in that file.)

- [ ] **Step D4.3: Apply the floating-always-12pt rule to the pane card view**

In the pane card view (Task D3 site), gate the radii on `mode`:

```swift
private func paneCardTopLeading(for mode: WorkspaceChromeMode) -> CGFloat {
    if mode == .floating { return 12 }
    guard let active = workspace.activeTab,
          let idx = workspace.tabs.firstIndex(where: { $0.id == active.id }) else { return 12 }
    return idx == 0 ? 0 : 12
}

private func paneCardTopTrailing(for mode: WorkspaceChromeMode) -> CGFloat {
    if mode == .floating { return 12 }
    guard let active = workspace.activeTab,
          let idx = workspace.tabs.firstIndex(where: { $0.id == active.id }) else { return 12 }
    return idx == workspace.tabs.count - 1 ? 0 : 12
}
```

Pass the same `chromeMode` from `ContentView` into the pane card view (add a parameter or environment value, whichever fits the existing pattern — read `Sources/Pane/PaneCard.swift` or its parent to see how similar mode-sensitive values are threaded today).

- [ ] **Step D4.4: Manual visual smoke (both modes)**

1. Pinned mode (sidebar visible):
   - Spot in leftmost active position: TL=12 outer, TR=8 inner, no leading skirt, has trailing skirt. Pane card TL=0, TR=12.
   - Spot in middle position: TL=TR=8, both skirts.
   - Rightmost active: TR=12, TL=8, leading skirt only. Pane card TR=0, TL=12.
2. Floating mode (sidebar hidden, hover-to-reveal):
   - First tab visually starts 80pt from window left (traffic lights visible above).
   - Both skirts always visible regardless of active position.
   - Pane card top corners always 12pt regardless of active position.

- [ ] **Step D4.5: Commit**

```bash
git add Sources/Workspace/UI/WorkspaceTabBar.swift Sources/App/ContentView.swift Sources/Pane/
git commit -m "feat(workspace-tabs): pinned vs floating mode positioning + skirt rule

Floating mode: 80pt leading inset clears traffic lights; both skirts
always shown; pane card top corners locked to 12pt. Pinned mode
keeps the position-dependent rules from D2/D3."
```

---

# Phase E — Animation

## Task E1: Shared timing curve + position transitions

**Files:**
- Create: `Sources/Workspace/UI/WorkspaceTabBarAnimation.swift`
- Create: `Tests/WorkspaceTests/WorkspaceTabBarAnimationTests.swift`
- Modify: `WorkspaceTabBar`, `WorkspaceTabBarSpot`, pane card view — wrap the value-driven changes in `.animation(WorkspaceTabBarAnimation.standard, value: workspace.activeTabId)`.

- [ ] **Step E1.1: Write the failing test (animation constants are public + stable)**

`Tests/WorkspaceTests/WorkspaceTabBarAnimationTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
import SwiftUI
@testable import Nusto

final class WorkspaceTabBarAnimationTests: XCTestCase {

    func testStandard_isStableForEqualityChecks() {
        let a = WorkspaceTabBarAnimation.standard
        let b = WorkspaceTabBarAnimation.standard
        // We can't directly compare SwiftUI.Animation, but we CAN compare
        // the underlying control points & duration via the helper.
        XCTAssertEqual(WorkspaceTabBarAnimation.controlPoints, (0.55, 0.05, 0.25, 1.0))
        XCTAssertEqual(WorkspaceTabBarAnimation.duration, 0.18, accuracy: 0.001)
    }
}
```

- [ ] **Step E1.2: Run to verify failure**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test \
  -only-testing:NustoTests/WorkspaceTabBarAnimationTests 2>&1 | tail -10
```

Expected: `cannot find 'WorkspaceTabBarAnimation' in scope`.

- [ ] **Step E1.3: Create the animation module**

`Sources/Workspace/UI/WorkspaceTabBarAnimation.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

/// Shared timing for everything that moves during a tab switch:
/// spot slide, spot corner morph, pane card corner morph, skirt opacity,
/// tab text colour. Driving them off one curve is what makes the
/// transition read as ONE motion (spec F2.26-F2.28).
enum WorkspaceTabBarAnimation {

    static let controlPoints: (Double, Double, Double, Double) = (0.55, 0.05, 0.25, 1.0)
    static let duration: TimeInterval = 0.18

    static var standard: Animation {
        .timingCurve(controlPoints.0, controlPoints.1, controlPoints.2, controlPoints.3,
                     duration: duration)
    }
}
```

- [ ] **Step E1.4: Run tests to verify pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test \
  -only-testing:NustoTests/WorkspaceTabBarAnimationTests 2>&1 | tail -10
```

Expected: pass.

- [ ] **Step E1.5: Wire the animation modifier into the tab bar**

In `WorkspaceTabBar.body`, wrap the whole `ZStack` body in:

```swift
.animation(WorkspaceTabBarAnimation.standard, value: workspace.activeTabId)
.animation(WorkspaceTabBarAnimation.standard, value: workspace.tabs.count)
```

In the pane card view (Task D3 site), add the same modifier to the `UnevenRoundedRectangle` (or its parent), driven by `workspace.activeTabId`:

```swift
.animation(WorkspaceTabBarAnimation.standard, value: workspace.activeTabId)
.animation(WorkspaceTabBarAnimation.standard, value: workspace.tabs.count)
```

- [ ] **Step E1.6: Manual visual smoke**

Build + run. Switch tabs and confirm:
- The spot **slides** to the new column (does not jump).
- The spot's top corners morph (12⇄8).
- The pane card's top corners morph (12⇄0).
- Tab text colours crossfade.

All four feel like one motion (~180 ms).

- [ ] **Step E1.7: Commit**

```bash
git add Sources/Workspace/UI/WorkspaceTabBarAnimation.swift Sources/Workspace/UI/WorkspaceTabBar.swift Sources/Pane/ Tests/WorkspaceTests/WorkspaceTabBarAnimationTests.swift
git commit -m "feat(workspace-tabs): shared timing curve drives all tab-switch motion"
```

---

## Task E2: Skirt fade per "one-side" rule

The spot has skirts shown/hidden via `showsLeadingSkirt` / `showsTrailingSkirt`. With the `.animation` modifier from Task E1, SwiftUI will already crossfade them when the active index changes. Verify, and tighten if needed.

- [ ] **Step E2.1: Verify the crossfade is correct**

Build + run. Switch through three tabs (left, middle, right) and confirm:
- Going **left → middle**: leading skirt fades IN as the spot slides into position.
- Going **middle → right**: trailing skirt fades OUT during slide.
- Skirt fade and spot slide finish at the same time (no trailing animation).

If the skirts pop in/out instead of fade, wrap them in `.transition(.opacity)` and ensure the parent has `.animation(WorkspaceTabBarAnimation.standard, ...)`.

- [ ] **Step E2.2: (only if needed) Explicit transition wrapper**

In `WorkspaceTabBarSpot.body`, change each conditional skirt block:

```swift
if showsLeadingSkirt {
    leadingSkirtView
        .transition(.opacity)
}
```

- [ ] **Step E2.3: Commit (only if changes were needed; otherwise skip)**

```bash
git add Sources/Workspace/UI/WorkspaceTabBarSpot.swift
git commit -m "feat(workspace-tabs): explicit opacity transition for skirts"
```

---

# Phase F — Smoke Test + Final Verification

## Task F1: Smoke test doc update

**Files:**
- Modify: `docs/smoke-test.md`

- [ ] **Step F1.1: Append a section on workspace tabs**

After the Core App section (around lines 5–14), insert a new "Workspace Tabs" subsection:

```markdown
## Workspace Tabs

1. In the active workspace, click the `+` button at the right end of the tab bar; expect a new tab to appear (name e.g. "tab").
2. Click the new tab; expect the pane area to switch to the new tab's tree (placeholder leaf, fresh shell).
3. Switch back to the first tab; expect the original pane state intact.
4. Hover the cursor over the workspace's row group in the sidebar; expect tab rows under the workspace.
5. Right-click a tab in the sidebar to assign it to a group (if implemented v1) — or skip if the group-assign UI isn't shipped yet; programmatically assign via debug menu instead.
6. Close all tabs in a workspace one by one; expect the workspace itself to close when the last tab is removed.
7. Restart nusto; expect the previously open workspaces + tabs to restore from `~/.config/nusto/workspaces.json` (v2 schema). Open the file and confirm it starts with `"schemaVersion" : 2`.
```

- [ ] **Step F1.2: Commit**

```bash
git add docs/smoke-test.md
git commit -m "docs(workspace-tabs): smoke checklist for tab bar + groups + persistence"
```

---

## Verification

- [ ] **Step V.1: Full test suite green**

```bash
xcodebuild -project nusto.xcodeproj -scheme Nusto -destination 'platform=macOS' test 2>&1 | tail -10
```

Expected: `** TEST SUCCEEDED **`.

- [ ] **Step V.2: Persistence migration manual check**

1. Back up your local `~/.config/nusto/workspaces.json` (v1).
2. Launch nusto. Quit. Re-open the file. Confirm:
   - Top-level field `"schemaVersion" : 2`.
   - Each workspace contains `"tabs" : [ { "name" : "main", … } ]` and `"activeTabId"`.
   - No top-level `"paneTree"` on any workspace.

- [ ] **Step V.3: Lazy-mount perf check**

1. Create a workspace with 4 tabs (via the `+` button) without clicking them. Confirm via Activity Monitor / `ps` that only ONE `zsh` child of nusto exists for that workspace (the active tab's leaf).
2. Click each of the other 3 tabs in turn. Confirm a new `zsh` appears each click.

- [ ] **Step V.4: Visual contract**

For each of the three configurations (leftmost / middle / rightmost active), screenshot the tab bar area and compare to the v9 mockup's three-up panels:
- Spot's top corners: 12pt outer / 8pt inner.
- Skirts: "one-side" rule.
- Arc visually continuous with spot border + pane card border (no kink, no double-stroke).
- Cyan rim light visible as a 1pt strip at the spot's top.

- [ ] **Step V.5: Animation contract**

Record a screen capture (or use Time Profiler) of a tab switch:
- Total motion duration ~180 ms.
- Spot slide, corner morph, skirt fade, pane card corner morph all finish in the same frame.

- [ ] **Step V.6: No leftover `workspace.paneTree` access**

```bash
grep -rn "\.paneTree" Sources Tests 2>/dev/null | grep -v "tab.paneTree\|tabs\[.\]\\.paneTree\|legacy.paneTree\|activeTab?.paneTree\|WorkspaceV1"
```

Expected: no output. (`WorkspaceV1` and `legacy.paneTree` appear inside the migration code — those are OK.)

- [ ] **Step V.7: Log final commit chain for traceability**

```bash
git log --oneline -15
```

Plan complete when V.1–V.7 all pass.

---

## Follow-ups (out of scope for this plan, recorded for later)

- ⌘1…⌘9 / ⌘⌥→← keyboard shortcuts for tab switching.
- Drag-to-reorder tabs in tab bar; drag tabs into / between sidebar groups.
- "Undo close tab" (today only "undo close pane" exists).
- Lv2 lazy-mount: unmount idle tabs after N minutes.
- Per-tab cwd inheritance.
- Sync per-tab session list to remote-web (requires nusto-remote protocol extension).
