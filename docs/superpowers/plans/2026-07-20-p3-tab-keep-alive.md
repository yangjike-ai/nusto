# Tab Keep-Alive (P3) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** After a tab has been visited once in a session, switching back to it is free: no view-tree teardown, no NSView remount, no resize-induced reflow — scroll position, split dividers, and keyboard focus all behave correctly. Never-visited tabs stay lazy (no PTY spawn until first activation).

**Architecture:** `WorkspaceController` gains a runtime-only `mountedTabIdsByWorkspace: [UUID: Set<UUID>]` fed by a single private `setActiveTab(_:in:)` funnel (all runtime `activeTabId` writes converge there) plus explicit seed/cleanup paths. `ContentView` mounts every visited, non-empty tab tree per workspace in a `ZStack` — active tab gets `opacity(1)` + hit testing, the opacity flip is animation-suppressed, and a new `FirstResponderHandoff` helper moves keyboard focus to the visible pane on activation change.

**Tech Stack:** SwiftUI/AppKit, XcodeGen, xcodebuild

---

**Spec:** `docs/superpowers/specs/2026-07-20-main-ui-fixes-design.md` — implement **only** the P3 sections (P3.1–P3.9 + Resource model) and the P3 rows of Deltas / Testing / Files touched. P1/P2/P4 are out of scope (P1/P2 already merged; P4 is the next stacked PR).

**Line-number caveat:** line numbers below cite the current tree. P2 touched `ContentView.paneCardShape` / the card-outline overlay and `WorkspaceTabBar` geometry, so `ContentView.swift` line numbers may have shifted; navigate by symbol name (`paneTreeContainer`, the `EmptyWorkspaceView` if/else) rather than by line.

**Spec coverage map:**

| Spec item | Covered in |
|---|---|
| P3.1 `mountedTabIdsByWorkspace` + guarded insert | Task 1 |
| P3.2 `setActiveTab` funnel (activateTab / focusPane / closeTab neighbour) | Task 1 |
| P3.3 seeds (init=restore / `create(name:)` / `close(id:)` replacement); `createTab` does NOT insert | Task 1 |
| P3.4 removals (`closeTab` id, `close(id:)` entry) | Task 1 |
| P3.5 ContentView mount rule (mounted ∪ {active}, array order, active-only opacity/hit-testing) | Task 2 |
| P3.6 empty trees never mounted | Task 2 |
| P3.7 opacity flip not animated (`.transaction { $0.animation = nil }`) | Task 2 |
| P3.8 first-responder handoff | Task 3 |
| P3.9 no changes to registry / dismantle / restartToken / disposal | Task 3 (verification step) |
| Resource model: `opacity(0)` default, `.hidden()` as profiling option | Task 2 (default) + Task 4 (optional step) |
| Testing: `WorkspaceControllerMountedTabsTests` | Task 1 |
| Testing: smoke-test.md item 3 / item 15 / new multi-window item | Task 4 |

---

## File Structure

- `Sources/Workspace/WorkspaceController.swift` — **modified**: `mountedTabIdsByWorkspace` property + init seeding; private `setActiveTab(_:in:)` funnel; `activateTab` / `focusPane` / `closeTab` rewritten onto the funnel; `create(name:)` / `close(id:)` seed+cleanup.
- `Sources/App/ContentView.swift` — **modified**: `paneTreeContainer` mounts all visited non-empty tabs in a `ZStack`; `activeWorkspaceActiveTabId` computed property; two `onChange` hooks for the focus handoff.
- `Sources/App/FirstResponderHandoff.swift` — **new**: `FirstResponderHandoff` enum (`scheduleHandoff` / `handoffIfNeeded` / `owningPaneId`).
- `Tests/WorkspaceTests/WorkspaceControllerMountedTabsTests.swift` — **new**: controller unit tests.
- `docs/smoke-test.md` — **modified**: item 3 strengthened, item 15 extended, new item 16 (multi-window known limitation).
- `nusto.xcodeproj/project.pbxproj` — regenerated via `scripts/regenerate-xcodeproj.sh` after each new file (the project is checked in; commit the regenerated file alongside the sources).

Build: `xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'`
Test: `xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/<TestClassName>`

---

## Task 1: WorkspaceController — mounted-tab tracking + funnel (P3.1–P3.4)

**Files:**
- Modify: `Sources/Workspace/WorkspaceController.swift`
- New: `Tests/WorkspaceTests/WorkspaceControllerMountedTabsTests.swift`

- [ ] **Step 1: Write the failing tests**

Create `Tests/WorkspaceTests/WorkspaceControllerMountedTabsTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import Combine
import XCTest
@testable import Nusto

@MainActor
final class WorkspaceControllerMountedTabsTests: XCTestCase {

    private var cancellables: Set<AnyCancellable> = []

    // P3.1/P3.3: a fresh controller seeds the initial workspace's main tab.
    func testInit_seedsInitialWorkspaceActiveTab() {
        let ctrl = WorkspaceController()
        let ws = ctrl.workspaces[0]
        XCTAssertEqual(ctrl.mountedTabIdsByWorkspace, [ws.id: [ws.activeTabId]])
    }

    // P3.3: session-restore shape — every initial workspace's active tab is
    // seeded (AppModel builds the controller with the restored array).
    func testInit_seedsEveryInitialWorkspaceActiveTab() {
        let ws1 = Workspace(name: "one")
        let ws2 = Workspace(name: "two")
        let ctrl = WorkspaceController(initial: [ws1, ws2])
        XCTAssertEqual(
            ctrl.mountedTabIdsByWorkspace,
            [ws1.id: [ws1.activeTabId], ws2.id: [ws2.activeTabId]]
        )
    }

    // P3.2: activateTab funnels through setActiveTab → insert.
    func testActivateTab_insertsIntoMountedSet() {
        let ctrl = WorkspaceController()
        let wsId = ctrl.activeId!
        let tab = ctrl.createTab(in: wsId, name: "docs")
        XCTAssertFalse(ctrl.mountedTabIdsByWorkspace[wsId]!.contains(tab.id))

        ctrl.activateTab(tabId: tab.id, in: wsId)

        XCTAssertTrue(ctrl.mountedTabIdsByWorkspace[wsId]!.contains(tab.id))
    }

    // P3.2: the focusPane cross-tab write must also mount — palette jumps and
    // notification clicks reach activeTabId only through this path.
    func testFocusPane_crossTab_insertsDestinationTab() {
        let ctrl = WorkspaceController()
        let wsId = ctrl.activeId!
        let tab = ctrl.createTab(in: wsId, name: "docs")
        let paneId = ctrl.workspaces[0].tabs[1].paneTree.allPaneIds.first!

        ctrl.focusPane(paneId, in: wsId)

        XCTAssertEqual(ctrl.workspaces[0].activeTabId, tab.id)
        XCTAssertTrue(ctrl.mountedTabIdsByWorkspace[wsId]!.contains(tab.id))
    }

    // P3.2/P3.4: closing the active tab activates the neighbour through the
    // funnel (already mounted from its first visit) and removes the closed
    // tab's id.
    func testCloseTab_activeTab_removesIdAndKeepsNeighbourMounted() {
        let ctrl = WorkspaceController()
        let wsId = ctrl.activeId!
        let mainTabId = ctrl.workspaces[0].activeTabId
        let tab = ctrl.createTab(in: wsId, name: "docs")
        ctrl.activateTab(tabId: tab.id, in: wsId)

        ctrl.closeTab(tabId: tab.id, in: wsId)

        XCTAssertEqual(ctrl.workspaces[0].activeTabId, mainTabId)
        XCTAssertEqual(ctrl.mountedTabIdsByWorkspace[wsId], Set([mainTabId]))
    }

    // P3.4: closing a mounted-but-inactive tab removes just its id.
    func testCloseTab_inactiveTab_removesId() {
        let ctrl = WorkspaceController()
        let wsId = ctrl.activeId!
        let mainTabId = ctrl.workspaces[0].activeTabId
        let tab = ctrl.createTab(in: wsId, name: "docs")
        ctrl.activateTab(tabId: tab.id, in: wsId)
        ctrl.activateTab(tabId: mainTabId, in: wsId)

        ctrl.closeTab(tabId: tab.id, in: wsId)

        XCTAssertEqual(ctrl.mountedTabIdsByWorkspace[wsId], Set([mainTabId]))
    }

    // P3.1: guarded insert — re-activating an already-mounted tab must not
    // re-publish the dictionary.
    func testActivateTab_alreadyMounted_doesNotRepublish() {
        let ctrl = WorkspaceController()
        let wsId = ctrl.activeId!
        var emissions: [[UUID: Set<UUID>]] = []
        ctrl.$mountedTabIdsByWorkspace
            .sink { emissions.append($0) }
            .store(in: &cancellables)

        let tab = ctrl.createTab(in: wsId, name: "docs")
        ctrl.activateTab(tabId: tab.id, in: wsId)
        ctrl.activateTab(tabId: tab.id, in: wsId)

        // Initial replay on subscription + exactly one insert emission.
        XCTAssertEqual(emissions.count, 2)
    }

    // P3.3: createTab does not activate → must not mount (a created-but-never-
    // activated tab keeps its PTY unspawned).
    func testCreateTab_doesNotInsert() {
        let ctrl = WorkspaceController()
        let wsId = ctrl.activeId!
        let before = ctrl.mountedTabIdsByWorkspace[wsId]

        _ = ctrl.createTab(in: wsId, name: "docs")

        XCTAssertEqual(ctrl.mountedTabIdsByWorkspace[wsId], before)
    }

    // P3.3: create(name:) activates the new workspace → seed its main tab.
    func testCreateWorkspace_seedsMainTab() {
        let ctrl = WorkspaceController()
        let ws = ctrl.create(name: "second")
        XCTAssertEqual(ctrl.mountedTabIdsByWorkspace[ws.id], Set([ws.activeTabId]))
    }

    // P3.4: closing a workspace clears its entry. P3.3: the replacement
    // workspace created when the last one closes is seeded.
    func testCloseWorkspace_clearsEntry_andSeedsReplacement() {
        let ctrl = WorkspaceController()
        let wsId = ctrl.activeId!

        ctrl.close(id: wsId)

        XCTAssertNil(ctrl.mountedTabIdsByWorkspace[wsId])
        let replacement = ctrl.workspaces[0]
        XCTAssertNotEqual(replacement.id, wsId)
        XCTAssertEqual(ctrl.mountedTabIdsByWorkspace[replacement.id], Set([replacement.activeTabId]))
    }
}
```

- [ ] **Step 2: Regenerate the Xcode project (new test file)**

```bash
scripts/regenerate-xcodeproj.sh
```

- [ ] **Step 3: Confirm the tests fail**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/WorkspaceControllerMountedTabsTests
```

Expected: **build failure** — `WorkspaceController` has no member `mountedTabIdsByWorkspace`. That compile error is the red state (the API under test does not exist yet).

- [ ] **Step 4: Implement the controller changes**

All edits are in `Sources/Workspace/WorkspaceController.swift`.

**(a) Property + init seeding** — replace the property declarations and `init` (currently lines 22–34):

```swift
    @Published private(set) var workspaces: [Workspace]
    @Published private(set) var activeId: UUID?
    /// P3.1: ids of tabs whose pane trees ContentView keeps mounted for the
    /// rest of the session. Runtime-only on purpose — never persisted, so a
    /// relaunch starts lazy again (only each workspace's active tab is
    /// seeded; see `init`). Inserts happen through the guarded funnel
    /// `setActiveTab(_:in:)` or the seeding paths; removals happen only in
    /// `closeTab` (single id) and `close(id:)` (the whole entry).
    @Published private(set) var mountedTabIdsByWorkspace: [UUID: Set<UUID>]

    init(initial: [Workspace] = []) {
        if initial.isEmpty {
            let first = Workspace(name: "Workspace 1")
            self.workspaces = [first]
            self.activeId = first.id
        } else {
            self.workspaces = initial
            self.activeId = initial.first?.id
        }
        // P3.3 restore seed: every workspace's active tab mounts immediately
        // (its PTY spawns on first render); all other tabs stay lazy.
        var mounted: [UUID: Set<UUID>] = [:]
        for ws in workspaces { mounted[ws.id] = [ws.activeTabId] }
        self.mountedTabIdsByWorkspace = mounted
    }
```

**(b) The funnel** — add right below `activeTabIndex()` (currently ends at line 51):

```swift
    /// P3.2: the single write path for `Workspace.activeTabId` at runtime.
    /// Assigns the id and records the tab in `mountedTabIdsByWorkspace` so
    /// ContentView keeps its pane tree mounted from here on. The guarded
    /// insert keeps repeat activations from re-publishing the dictionary.
    /// Seeding paths (init / create(name:) / close(id:) replacement) insert
    /// directly instead — they set `activeTabId` without going through here.
    private func setActiveTab(_ tabId: UUID, in workspaceId: UUID) {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return }
        guard workspaces[w].tabs.contains(where: { $0.id == tabId }) else { return }
        workspaces[w].activeTabId = tabId
        var set = mountedTabIdsByWorkspace[workspaceId] ?? []
        if !set.contains(tabId) {
            set.insert(tabId)
            mountedTabIdsByWorkspace[workspaceId] = set
        }
    }
```

**(c) `create(name:)` seed** — replace the body (currently lines 53–59):

```swift
    @discardableResult
    func create(name: String, cwd: URL? = nil) -> Workspace {
        let ws = Workspace(name: name, cwd: cwd)
        workspaces.append(ws)
        activeId = ws.id
        // P3.3: the new workspace's main tab is active immediately — seed it.
        mountedTabIdsByWorkspace[ws.id] = [ws.activeTabId]
        return ws
    }
```

**(d) `close(id:)` cleanup + replacement seed** — in the body (currently lines 66–93), insert the entry removal right after `workspaces.remove(at: idx)` and seed the replacement:

```swift
        workspaces.remove(at: idx)
        // P3.4: drop the closed workspace's mounted-tab bookkeeping so the
        // dictionary can't leak entries across a long session.
        mountedTabIdsByWorkspace.removeValue(forKey: id)

        if workspaces.isEmpty {
            // Always keep at least one workspace; create a replacement.
            let replacement = Workspace(name: "Workspace 1")
            workspaces.append(replacement)
            activeId = replacement.id
            // P3.3: the replacement workspace's active tab is seeded.
            mountedTabIdsByWorkspace[replacement.id] = [replacement.activeTabId]
            return closingPaneIds
        }
```

The `wasActive` branch below it (`activeId = workspaces[nextIdx].id`) is a **workspace** activation and stays unchanged — no tab id is written there, so no funnel call. (The neighbour workspace's active tab mounts via the read-side union in ContentView until it is next activated through the funnel; that degradation is per spec P3.5.)

**(e) `focusPane` onto the funnel** — replace the write inside (currently lines 224–226):

```swift
        let destinationTabId = workspaces[w].tabs[t].id
        if workspaces[w].activeTabId != destinationTabId {
            setActiveTab(destinationTabId, in: workspaceId)
        }
```

**(f) `activateTab` onto the funnel** — replace the body (currently lines 515–524). The funnel's guards cover both old guard clauses:

```swift
    func activateTab(tabId: UUID, in workspaceId: UUID) {
        // P3.2: all runtime activeTabId writes go through the funnel so the
        // newly active tab is recorded as mounted. The funnel no-ops on
        // unknown workspace / tab ids.
        setActiveTab(tabId, in: workspaceId)
        // PTY spawn for the new tab's panes happens automatically when
        // SwiftUI renders the new pane tree (TerminalPane.makeNSView
        // either reuses an existing GhosttyTerminalView from
        // PaneTerminalRegistry or creates one). No controller-driven
        // spawn helper is needed.
    }
```

**(g) `closeTab` removal + neighbour activation on the funnel** — in the body (currently lines 544–558), add the id removal after `workspaces[w].tabs.remove(at: t)` and route the neighbour write through the funnel:

```swift
        let wasActive = workspaces[w].activeTabId == tabId
        workspaces[w].tabs.remove(at: t)
        // P3.4: unmount the closed tab. Reached by both the direct and the
        // confirm-pending close paths, so a cancelled confirmation never
        // unmounts anything.
        mountedTabIdsByWorkspace[workspaceId]?.remove(tabId)

        if workspaces[w].tabs.isEmpty {
            // Closing the last tab closes the workspace. This honours the
            // F2.9 spec rule and reuses the existing close(id:) invariant
            // that the controller always keeps one workspace alive.
            close(id: workspaceId)
            return tearingDown
        }

        if wasActive {
            let nextIdx = min(t, workspaces[w].tabs.count - 1)
            setActiveTab(workspaces[w].tabs[nextIdx].id, in: workspaceId)
        }
        return tearingDown
```

No changes to `createTab` (P3.3: it must **not** insert), `activateTab(atIndex:)`, `cycleToNext/PrevTab` (they already route through `activateTab`), `reseedEmptyTree`, or `restorePane` (never touches `activeTabId`).

- [ ] **Step 5: Confirm the new tests pass, plus controller regressions**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/WorkspaceControllerMountedTabsTests -only-testing:nustoTests/WorkspaceTabActivationTests -only-testing:nustoTests/WorkspaceControllerTests -only-testing:nustoTests/WorkspaceTabBoundaryTests
```

Expected: all green.

- [ ] **Step 6: Commit**

```bash
git add Sources/Workspace/WorkspaceController.swift Tests/WorkspaceTests/WorkspaceControllerMountedTabsTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "feat(workspace-tabs): track mounted tabs via setActiveTab funnel"
```

---

## Task 2: ContentView — accumulate-on-visit mounting (P3.5–P3.7)

**Files:**
- Modify: `Sources/App/ContentView.swift`

**Context:** today `paneTreeContainer(workspace:)` renders exactly one `PaneTreeView` — the active tab's — in an if/else against `ws.activeTab?.paneTree.isEmpty ?? true` (currently lines 278–317). Switching tabs tears the old tree down. This task mounts every visited tab and keeps them all mounted.

- [ ] **Step 1: Replace the mounting block**

In `paneTreeContainer(workspace:)`, replace the whole `if ws.activeTab?.paneTree.isEmpty ?? true { … } else { … }` block (currently lines 278–317) with:

```swift
            // P3.5/P3.6: mount every visited tab's pane tree and keep it
            // mounted for the rest of the session; only the active tab is
            // visible and interactive. The mounted set is read per workspace
            // and unioned with the active tab id, so a tab that became active
            // without a funnel insert (e.g. switching to a never-visited
            // workspace) still renders — the miss degrades to today's
            // one-time mount flicker instead of a blank workspace. Tabs that
            // were never activated stay unmounted: no PTY spawn. Empty trees
            // are never mounted (P3.6) — their placeholder root would pin a
            // logically dead pane's live NSView behind EmptyWorkspaceView and
            // keep its PTY alive past the undo quarantine.
            let mountedTabIds = appModel.workspaces.mountedTabIdsByWorkspace[ws.id] ?? []
            // Filter ws.tabs in array order — never iterate the Set — so
            // child identity and z-order stay stable across renders.
            let mountedTabs = ws.tabs.filter {
                (mountedTabIds.contains($0.id) || $0.id == ws.activeTabId) && !$0.paneTree.isEmpty
            }
            ZStack {
                ForEach(mountedTabs) { tab in
                    PaneTreeView(
                        root: tab.paneTree.root,
                        focusedPaneId: tab.paneTree.focusedPaneId,
                        reduceMotion: appModel.settings.appearance.reduceMotion,
                        onPaneFocus: { paneId in
                            appModel.workspaces.focusPane(paneId, in: ws.id)
                        },
                        onTerminalReady: { pane, view in
                            appModel.remote.sessionRegistry.upsertTerminal(
                                RemoteTerminalHandle.live(
                                    paneId: pane.id,
                                    title: pane.title,
                                    workspaceName: ws.name,
                                    view: view
                                )
                            )
                        },
                        onRestart: { paneId in appModel.restartPane(paneId: paneId) },
                        onClose: { paneId in appModel.closePaneCascading(paneId: paneId) },
                        onCommandClickURL: { paneId, url in
                            appModel.workspaces.spawnBrowserPane(near: paneId, url: url.absoluteString)
                        },
                        onSplitRatioChanged: { splitId, ratio in
                            appModel.workspaces.setSplitRatio(in: ws.id, splitId: splitId, to: ratio)
                            appModel.saveState()
                        }
                    )
                    .opacity(tab.id == ws.activeTabId ? 1 : 0)
                    .allowsHitTesting(tab.id == ws.activeTabId)
                }

                // Plan 3 §A.9: an empty ACTIVE tab renders the
                // EmptyWorkspaceView on top of the tree stack (mounted-but-
                // hidden tabs stay mounted underneath at opacity 0). The CTA
                // posts .nustoNewPane, which AppModel routes to
                // splitFocusedRight — `paneTree.splitRight` reseeds the empty
                // tree with the new pane (see PaneTree.reseedRoot).
                if ws.activeTab?.paneTree.isEmpty ?? true {
                    EmptyWorkspaceView(onNewPane: {
                        appModel.workspaces.reseedEmptyTree(in: ws.id)
                    })
                }
            }
            // P3.7: the opacity flip on tab switch must NOT animate — no
            // 0.18s crossfade of two terminal surfaces. Inner
            // `.animation(value:)` modifiers (pane bars etc.) still win for
            // their own values; this only strips the ambient animation the
            // container below injects on activeTabId change.
            .transaction { $0.animation = nil }
            // No fill — share the window's translucent backdrop directly, same as
            // the pinned sidebar (see SidebarShell.sidebarBackground). The rounded
            // stroke below keeps the card outline visible against the BackgroundView.
            .clipShape(paneCardShape(workspace: ws, mode: chromeMode))
            .overlay(paneCardShape(workspace: ws, mode: chromeMode).strokeBorder(Color.white.opacity(paneCardBorderOpacity(mode: chromeMode)), lineWidth: 0.5))
```

Notes for the implementer:

- The card-chrome modifiers (`.clipShape` / `.overlay`) move onto the `ZStack` and are applied **once**, outside the `.transaction`, so the pane-card shape still animates off the existing `.animation(WorkspaceTabBarAnimation.standard, value: ws.activeTabId)` at the bottom of `paneTreeContainer`. **P2 may have replaced this clip/overlay pair with its `PaneCardOutline` gap overlay — in that case keep P2's chrome modifiers exactly as merged and apply them to the `ZStack` in the same position (after `.transaction`).** Do not reintroduce `paneCardShape` if P2 removed it.
- The workspace-level `.opacity` / `.allowsHitTesting` in `workspaceArea` (currently lines 222–223) and both `.animation` lines at the bottom of `paneTreeContainer` stay unchanged.
- Hidden trees use `opacity(0)` — this is the Resource model default. `opacity(0)` views stay in the layout pass (no SIGWINCH on unhide, which is the whole point); Task 4 has the optional `.hidden()` profiling comparison.

- [ ] **Step 2: Build**

```bash
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'
```

Expected: build succeeds.

- [ ] **Step 3: Quick manual verification (before the handoff task)**

Run the app (`⌘R` in Xcode or the built binary). With two tabs in one workspace: put output in tab A, scroll into scrollback, switch to tab B and back. Expected: tab A's viewport is where you left it (no reflow flicker). Note: **keyboard focus after the switch is still broken at this point** — that is Task 3; do not "fix" it here.

- [ ] **Step 4: Commit**

```bash
git add Sources/App/ContentView.swift
git commit -m "feat(workspace-tabs): keep visited tabs mounted in ContentView"
```

---

## Task 3: First-responder handoff (P3.8) + no-touch verification (P3.9)

**Files:**
- New: `Sources/App/FirstResponderHandoff.swift`
- Modify: `Sources/App/ContentView.swift`

**Why:** with accumulate-mounting, the hidden tab's `GhosttyTerminalView` stays mounted and keeps first-responder status after a switch — nothing else moves it (`makeFirstResponder` today only happens in `mouseDown`, `GhosttyTerminalView.swift:447,495`). Typing and ⌘V (`performKeyEquivalent` gates on `window?.firstResponder === self`, `GhosttyTerminalView.swift:320-338`) would go into a hidden PTY. The same pre-existing bug exists on workspace switches; this fixes both.

**Responder-ownership decision (locked):** unwrap the field editor, then walk the superview chain to the first ancestor whose subtree contains registered `GhosttyTerminalView`s, accepting the attribution only when every hit lives in **one** tab. Rationale: for a terminal responder the first hit is the view itself; for a pane search field (a SwiftUI `TextField` → `NSTextField`, a *sibling* of the terminal view inside the pane leaf, `PaneSearchOverlay.swift:39`) the first hit is the leaf container that also holds the pane's terminal view, attributing it to the right tab; for a browser-only tab there is no terminal in the subtree, so the first hit would be a higher container mixing several tabs — the single-tab guard rejects the guess and focus is left alone (typing into a hidden browser URL field is harmless next to pasting into a hidden PTY). Pure "is the responder inside a registered view" ancestry was rejected because it never catches the search field; SwiftUI `opacity(0)` layer introspection was rejected as undocumented-behaviour-dependent.

- [ ] **Step 1: Create the handoff helper**

Create `Sources/App/FirstResponderHandoff.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import AppKit

/// P3.8: first-responder handoff on tab / workspace activation change.
///
/// Before accumulate-mounting, switching tabs unmounted the old pane tree
/// and AppKit picked a new first responder on its own. With P3 the hidden
/// tab's `GhosttyTerminalView` stays mounted and stays first responder, so
/// keystrokes — and ⌘V, which GhosttyTerminalView gates on
/// `window?.firstResponder === self` — would go into a hidden PTY. On every
/// activation change we inspect each window's first responder; if it belongs
/// to a pane that is no longer visible, focus moves to the newly active
/// tab's focused pane.
@MainActor
enum FirstResponderHandoff {

    /// Entry point for ContentView's onChange handlers. Defers one runloop
    /// turn: on a tab's first activation the new tree's NSViews are only
    /// realized during the same view update that fired the onChange, so
    /// `PaneTerminalRegistry.view(for:)` can still be stale if we ran
    /// synchronously.
    static func scheduleHandoff(
        workspaces: WorkspaceController,
        registry: PaneTerminalRegistry = .shared
    ) {
        DispatchQueue.main.async {
            for window in NSApp.windows {
                handoffIfNeeded(in: window, workspaces: workspaces, registry: registry)
            }
        }
    }

    /// Moves `window`'s first responder to the active tab's focused pane view
    /// when the current responder belongs to a now-hidden pane. No-op when
    /// the responder is unrelated to any terminal (palette, sidebar rename
    /// field, settings) or already inside the visible tab.
    static func handoffIfNeeded(
        in window: NSWindow,
        workspaces: WorkspaceController,
        registry: PaneTerminalRegistry
    ) {
        guard let responder = window.firstResponder,
              let ownerPaneId = owningPaneId(of: responder, workspaces: workspaces, registry: registry)
        else { return }
        guard let ws = workspaces.workspaces.first(where: { $0.id == workspaces.activeId }),
              let tab = ws.activeTab else { return }
        let visiblePaneIds = Set(tab.paneTree.allPaneIds)
        guard !visiblePaneIds.contains(ownerPaneId) else { return }
        let targetPaneId = tab.paneTree.focusedPaneId ?? tab.paneTree.allPaneIds.first
        guard let target = targetPaneId.flatMap({ registry.view(for: $0) }) else {
            // Active tab is empty (EmptyWorkspaceView) or its view isn't
            // realized yet — just resign so nothing hidden keeps focus.
            window.makeFirstResponder(nil)
            return
        }
        window.makeFirstResponder(target)
    }

    /// Maps a responder to the pane whose terminal view hosts it, or nil when
    /// the responder has nothing to do with any terminal surface.
    ///
    /// The responder is unwrapped through the shared field editor first:
    /// while a text field (e.g. the pane search field) is being edited,
    /// `window.firstResponder` is the field editor NSTextView and its
    /// delegate is the view being edited.
    ///
    /// We then walk the superview chain and stop at the first ancestor whose
    /// subtree contains registered terminal views. For a terminal responder
    /// that's the view itself (`isDescendant(of:)` counts identity); for a
    /// pane search field it's the leaf container that also holds the pane's
    /// GhosttyTerminalView, which attributes the field to the right tab. The
    /// attribution is only accepted when every hit lives in ONE tab — a
    /// browser-only tab has no terminal in its subtree, so the first hit
    /// would be a higher container mixing several tabs' views and ownership
    /// would be a guess. In that case we leave focus alone (typing into a
    /// hidden browser URL field is harmless compared to pasting into a
    /// hidden PTY).
    static func owningPaneId(
        of responder: NSResponder,
        workspaces: WorkspaceController,
        registry: PaneTerminalRegistry
    ) -> UUID? {
        let start: NSView?
        if let editor = responder as? NSTextView, editor.isFieldEditor,
           let edited = editor.delegate as? NSView {
            start = edited
        } else {
            start = responder as? NSView
        }
        guard var cursor = start else { return nil }
        while true {
            var hits: [UUID] = []
            for paneId in registry.paneIds {
                if let view = registry.view(for: paneId), view.isDescendant(of: cursor) {
                    hits.append(paneId)
                }
            }
            if !hits.isEmpty {
                let tabIds = Set(hits.compactMap { paneId -> UUID? in
                    for ws in workspaces.workspaces {
                        if let tab = ws.tabs.first(where: { $0.paneTree.allPaneIds.contains(paneId) }) {
                            return tab.id
                        }
                    }
                    return nil
                })
                guard tabIds.count == 1, let owner = hits.first else { return nil }
                return owner
            }
            guard let next = cursor.superview else { return nil }
            cursor = next
        }
    }
}
```

This uses only the registry's existing public surface (`paneIds`, `view(for:)`) — `PaneTerminalRegistry` itself is untouched (P3.9).

- [ ] **Step 2: Hook the handoff into ContentView**

In `Sources/App/ContentView.swift`:

**(a)** Add a computed property near the other private helpers (e.g. above `mainContent`):

```swift
    /// P3.8: the active workspace's active tab id, flattened so a single
    /// onChange can watch tab switches inside the visible workspace.
    private var activeWorkspaceActiveTabId: UUID? {
        appModel.workspaces.workspaces
            .first(where: { $0.id == appModel.workspaces.activeId })?.activeTabId
    }
```

**(b)** In `workspaceArea`, attach the two change handlers to the `ZStack` holding the per-workspace containers (the one whose `.frame(maxWidth: .infinity, maxHeight: .infinity)` follows the `ForEach`, currently lines 219–226):

```swift
            ZStack {
                ForEach(appModel.workspaces.workspaces) { ws in
                    paneTreeContainer(workspace: ws)
                        .opacity(ws.id == appModel.workspaces.activeId ? 1 : 0)
                        .allowsHitTesting(ws.id == appModel.workspaces.activeId)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // P3.8: with accumulate-mounting the hidden tab's terminal stays
            // first responder after a switch — hand keyboard focus to the
            // newly visible pane. Covers both tab switches inside the active
            // workspace and workspace switches.
            .onChange(of: appModel.workspaces.activeId) { _ in
                FirstResponderHandoff.scheduleHandoff(workspaces: appModel.workspaces)
            }
            .onChange(of: activeWorkspaceActiveTabId) { _ in
                FirstResponderHandoff.scheduleHandoff(workspaces: appModel.workspaces)
            }
```

(The single-parameter `onChange(of:perform:)` form matches the existing usage at `ContentView.swift:69` and is required by the macOS 13 deployment target.)

- [ ] **Step 3: Regenerate the Xcode project (new source file), then build**

```bash
scripts/regenerate-xcodeproj.sh
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'
```

Expected: build succeeds.

- [ ] **Step 4: P3.9 no-touch verification**

```bash
git diff --name-only main...HEAD -- Sources/Terminal/PaneTerminalRegistry.swift Sources/Terminal/TerminalPane.swift Sources/Terminal/GhosttyTerminalView.swift Sources/Pane/PaneRuntimeRegistry.swift
```

(If `main...HEAD` doesn't resolve in your worktree, use `git diff --name-only <base-commit> -- <paths>` against the PR base.)

Expected: **empty output** — no changes to the registry, `dismantleNSView`, `restartTokenByPaneId`, or PTY disposal paths anywhere in this PR.

- [ ] **Step 5: Manual verification of the handoff**

Run the app:

1. Two tabs, both visited. Click into tab A's terminal (caret active). Switch to tab B via the tab cell. **Type** — text lands in tab B's terminal, not A's.
2. Switch back to A, then to B again, press **⌘V** with something on the pasteboard — it pastes into the visible terminal only.
3. In tab A press **⌘F**, click into the search field, then switch to tab B with the mouse. Type — text goes to tab B's terminal, not the hidden search field.
4. Click into a terminal, then switch **workspace** (⌘⌥2 / sidebar click). Type — lands in the newly active workspace's active tab.
5. Close the last pane of the active tab so `EmptyWorkspaceView` shows, with a second (mounted) tab present: switch to the empty tab and back — no focus glitch, no dead-pane interaction.

- [ ] **Step 6: Commit**

```bash
git add Sources/App/FirstResponderHandoff.swift Sources/App/ContentView.swift nusto.xcodeproj/project.pbxproj
git commit -m "fix(workspace-tabs): hand first responder to the visible pane on tab/workspace switch"
```

---

## Task 4: Smoke-test updates, optional `.hidden()` profiling, full verification

**Files:**
- Modify: `docs/smoke-test.md`

- [ ] **Step 1: Strengthen smoke-test item 3 (Workspace Tabs section)**

Replace the current item 3 (`3. Switch back to the first tab; expect the original pane state intact.`) with:

```markdown
3. **Keep-alive**: in the first tab, make a split with `⌘D` if there is none, run a command that fills the screen, then scroll up into the scrollback and note the exact viewport position and the divider position. Switch to the second tab, then switch back. Expect the scrollback viewport and divider positions to be **pixel-identical**, with no one-frame-late resize or reflow flicker. Type a command — it must land in the **visible** tab's shell (not the tab you came from).
```

- [ ] **Step 2: Extend smoke-test item 15**

Replace the current item 15 with:

```markdown
15. **Restart nusto**; expect the previously open workspaces + tabs to restore from `~/.config/nusto/workspaces.json` (v2 schema). Tab names persist (user renames AND default cwd-derived names). Right after relaunch, only each workspace's **active** tab is live — its shell is already spawned. Every other tab stays lazy: switching to it the first time spawns its shell then (one-time mount, same as pre-keep-alive switching); every switch after that is instant with scroll position preserved.
```

- [ ] **Step 3: Add the multi-window known-limitation item**

Append to the Workspace Tabs section (after item 15):

```markdown
16. **Multi-window (known limitation)**: press `⌘⇧N` to open a second window, then switch tabs in one of the windows. Terminal views are shared app-wide and one NSView can only live in one window, so the other window may show a **silently blank pane area** for tabs whose views are hosted in the first window (before keep-alive mounting, the views visibly teleported between windows instead). Documented limitation — per-window view layers are a separate project, not part of this change.
```

- [ ] **Step 4 (optional, profiling): `opacity(0)` vs `.hidden()` for hidden trees**

Default implementation ships `opacity(0)` (Task 2). Only if GPU/CPU measurements with several mounted hidden tabs show meaningful cost from hidden surfaces drawing on PTY output: in `paneTreeContainer`, replace `.opacity(tab.id == ws.activeTabId ? 1 : 0)` with a `.hidden()`-based variant for inactive trees and re-profile. Verify ghostty surfaces still behave (no lost frames on unhide, no SIGWINCH storm — `isHidden` NSViews skip drawing but keep layout). Pick per measurements and note the outcome in the PR description. Skip this step entirely if no resource pressure is observed.

- [ ] **Step 5: Full build + full test suite**

```bash
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'
```

Expected: build succeeds; the whole `nustoTests` suite is green (not just the classes named in Task 1 — the mounting change is behavioural, so watch `AppTests` and `PaneTests` in particular).

- [ ] **Step 6: Manual acceptance pass**

Run the updated smoke checklist, at minimum:

1. Item 3 (strengthened): scroll position + divider pixel-identical across a tab round-trip; typing enters the visible tab.
2. Item 15 (extended): relaunch → only active tabs spawned; first activation of another tab spawns it; second switch is instant.
3. Item 16 (new): second window → tab switching; observe and accept the documented blank-pane limitation.
4. New tab via `+`: it is **not** activated and spawns **no** PTY until first clicked (check the shell's start time, e.g. prompt timestamp or `echo $EPOCHSECONDS` once activated).
5. Close a mounted-but-inactive tab → it disappears; switch back and forth between the remaining tabs → still instant. Close the active tab → neighbour activates instantly.
6. Right-click a tab running an AI CLI → close → **cancel** the confirmation → the tab is still there and switching is unaffected (a cancelled close must not unmount anything).
7. Empty the active tab (⌘W until `EmptyWorkspaceView`), with another mounted tab present: only `EmptyWorkspaceView` is visible (no ghost terminal behind it), its CTA spawns a fresh pane, and the other tab still round-trips instantly.

- [ ] **Step 7: Commit**

```bash
git add docs/smoke-test.md
git commit -m "docs(workspace-tabs): smoke test for tab keep-alive + multi-window note"
```
