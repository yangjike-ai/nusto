# Main UI Fixes — Design

**Date:** 2026-07-20
**Status:** Design (adversarially reviewed, ready for user review)
**Owner:** quying
**Supersedes/extends:** `2026-05-18-sidebar-workspace-tab-ui-pass-design.md` (approved, unimplemented)

## Overview

Four user-reported main-UI problems, sharing the same files (`ContentView`,
`WorkspaceTabBar*`, `SidebarShell`, `PaneTreeView`):

1. **Sidebar visual/interaction clutter** — three row levels (workspace / tab /
   pane) of similar weight, each with click/double-click/right-click/drag
   semantics.
2. **Active-tab "arc" chrome defects** — (A) the active spot is a solid
   `#15151b` patch while the pane card below is unfilled translucent; (B) the
   0.5pt strokes of spot outline / skirt arcs / card top edge can gap or double
   at joints; (C) floating mode indents the tab strip 80pt of dead space;
   (D) first/last tab should sit flush at the pane card's left/right edge
   **with rounded corners kept** (user-approved mockup: no corner flattening).
3. **Tab switching disturbs split layout / scroll position** — within one
   workspace only the active tab's `PaneTreeView` is mounted; every switch
   tears down and rebuilds the tree, remounts cached `GhosttyTerminalView`s,
   and applies an asynchronous one-frame-late resize
   (`GhosttyTerminalView.refreshLayoutAfterRemount`, `GhosttyTerminalView.swift:150-161`)
   → SIGWINCH → ghostty reflow → viewport/scroll jumps and visible divider
   re-layout. Split ratios themselves persist correctly
   (`SplitNodeView.swift:106-110` → `WorkspaceController.setSplitRatio`), so the
   symptom is view-level, not data loss.
4. **Top tab bar has no drag-to-reorder** — `.draggable` exists only on sidebar
   workspace rows (`SidebarShell.swift:251`).

The 2026-05-18 spec is folded in: its I1 (= 2C), I2 (rename-field ⌘V), I3/I4
(= problem 1) are implemented as specified there; this document is the source
of truth for 2A/2B/2D, 3 and 4.

Visual references (approved during brainstorming):
`.superpowers/brainstorm/48832-1784528321/content/` —
`sidebar-current-problems.html`, `tab-arc-anatomy.html`,
`tab-flush-edge-v2.html` (option A), `spot-fill-options.html` (option 1).

## Goals

- **P1.** Implement the 0518 spec's sidebar redesign (I4 hierarchy, I3
  transitive fix, I2 paste fix) unchanged.
- **P2.** Active tab + pane card read as one continuous surface on the
  translucent window: spot becomes stroke-only, the card top hairline yields a
  gap under the spot (tracking it during animations), tab strip flush-left in
  both chrome modes, no corner flattening anywhere.
- **P3.** After a tab has been visited once in a session, switching back to it
  is free: no view-tree teardown, no NSView remount, no resize-induced reflow;
  split layout, scroll position, **and keyboard focus** behave correctly.
  Never-visited tabs stay lazy (no PTY spawn until first activation).
- **P4.** Tabs can be reordered by dragging in the top tab bar; order persists
  across launches; ⌘1–9 badges follow the new order.

## Non-goals

- Sidebar hover/pin/morph behaviour changes.
- Drag-to-reorder tabs in the sidebar rows (top bar only).
- Pane icons, AIIcon chips, attention-dot restyling.
- Split-ratio data model or persistence format changes.
- Eager pre-mounting of never-visited tabs (rejected by user: restore would
  spawn every tab's PTY).
- Per-window terminal view layers for multi-window correctness (pre-existing
  limitation, see Edge cases). Accumulate-mounting changes its failure mode;
  documented, not fixed.
- LRU eviction of mounted-but-hidden tab trees (follow-up if resource
  pressure materialises; see "Resource model").

## Deltas to the 0518 spec

- Everything in the 0518 spec stands, except:
- Its Non-goal "Visual reskin of the top tab bar's tab cells, skirt geometry,
  or animation timing" is superseded by P2 (spot/skirt/inset/chrome) and P4
  (drop feedback on cells).
- Its Non-goal "Drag-to-reorder tabs within a workspace" is superseded by P4.
- P2.6 additionally **overturns existing pinned-mode behaviour** not covered
  by any 0518 entry: today `ContentView.paneCardShape`
  (`ContentView.swift:342-344`) flattens the card corner adjacent to an edge
  active tab; P2.6 makes both top corners always 12. User confirmed.
- Accepted behaviour (documented, not a regression): switching tabs in the
  sidebar swaps the pane subrows inside the active block, because only the
  active tab's panes are shown. Inherent to the I4 design.

## Decisions

### P1 — Sidebar (0518 spec I2/I3/I4)

Implement exactly as specified in
`docs/superpowers/specs/2026-05-18-sidebar-workspace-tab-ui-pass-design.md`
(`WorkspaceSectionHeader`, `SidebarActiveTabBlock`, `SidebarInactiveTabRow`,
`TabRenameField` NSTextField bridge). No changes.

### P2 — Active-tab chrome: "one surface" model

| # | Decision | Rationale |
|---|---|---|
| P2.1 | `WorkspaceTabBarSpot` drops its solid `spotFill` (`#15151b`, `WorkspaceTabBarSpot.swift:27`) on the body and the two `TabSkirt(role: .fill)` overlays. Spot renders as **outline only**: `TabSpotOutline` stroke + `TabSkirt(role: .stroke)` strokes. Hit-testing is unaffected: spot has no gestures and sits behind cells, each of which has a full-frame `.contentShape` (`WorkspaceTabBar.swift:258`). | User-approved mockup `spot-fill-options.html` option 1. The pane card is unfilled (`ContentView.swift:312-314`); an unfilled spot lets tab and card read as one surface. |
| P2.2 | Spot/skirt stroke opacity becomes a tunable constant, starting at `white.opacity(0.10)` (up from 0.04), final value picked visually during implementation **with owner sign-off as the acceptance gate**. Card stroke opacity unchanged. | With no fill, the outline is the only active-tab boundary. |
| P2.3 | The pane card's top hairline is drawn with a **gap** spanning the active spot's footprint, via a new `PaneCardOutline` shape. This removes the stroke overlap directly under the spot. It does **not** by itself guarantee perfect joints at the skirt tangent points (spot verticals, arc endpoints, hairline ends remain separate paths); those are handled by P2.4's single shared geometry source plus the smoke check. Claims of "structurally eliminated seams" are scoped to the under-spot overlap only. | Root cause of problem B's under-spot double line; honest scope for the remaining joint risk. |
| P2.4 | All geometry comes from one new static helper on `WorkspaceTabBar`: `activeSpotFrame(containerWidth:tabCount:activeIndex:) -> CGRect?` which internally uses the existing `perTabWidth`/`needsGalleryScroll` formulas and the bar's width budget (`containerWidth - leadingInset - 32 - 24`, where 32 = plus-button width and 24 = trailing `Spacer(minLength:)`, `WorkspaceTabBar.swift:47,114,117`; the tab bar's width equals the card's width — same `VStack(spacing: 0)`, no intermediate padding). Returns the frame in strip-content coordinates; `nil` only when there is no active tab. In gallery-scroll mode the frame is in scroll-content coordinates and `ContentView` translates it by the strip's scroll offset (P2.10). The spot's `.offset` and `ContentView`'s gap both call this helper. The card gap spans the spot frame **extended by `skirtRadius` (14) on each side where the corresponding skirt is shown** — skirt fills previously covered the hairline there; with stroke-only skirts that strip would be exposed. | Draft formula missed the skirt overhang (review finding); helper makes "single source" literally true instead of two copies of the arithmetic. |
| P2.5 | `floatingLeadingInset`: 80 → 0. **Verify on a real window first** that the tab strip sits fully below the titlebar accessory (traffic lights) — the 0518 spec's reasoning (no `ignoresSafeArea` in `WindowRootView`, `MainWindowController.swift:130-154`) says yes, but two code comments claim the 80pt "clears traffic lights", so this is a verify-then-commit step. If the first tab then crowds the window's rounded corner, add ≤ 4pt cosmetic pad (0518 I1.4). | 0518 spec I1.1, de-risked per review. |
| P2.6 | No corner flattening anywhere: `ContentView.paneCardShape` always uses `surfaceCorner` (12) for both top corners in both modes (overturns current pinned behaviour, see Deltas). `WorkspaceTabBar.topLeadingRadiusFor/topTrailingRadiusFor` (`WorkspaceTabBar.swift:132-138`, private to the bar) unchanged: 12 at outer edge, 8 inner. | User approved mockup `tab-flush-edge-v2.html` option A. |
| P2.7 | Skirt visibility unified across modes: `showsLeadingSkirt = activeIdx != 0`, `showsTrailingSkirt = activeIdx != lastIdx` (drop the `mode == .floating ||` prefix at `WorkspaceTabBar.swift:84-85`). A skirt is only drawn when a neighbour exists on that side. | With inset 0 in both modes the floating special case collapses; a leading skirt at x=0 would paint outside the card. |
| P2.8 | `WorkspaceChromeMode` stays (still drives content insets and `paneCardBorderOpacity`). The floating 0.06 border-opacity rationale (80pt contrast, `ContentView.swift:358-361`) disappears with P2.5 — **unify both modes to 0.04** and delete the stale comments at `ContentView.swift:208-211`, `:323-333`, `:358-361`. | Keeps the diff honest; no orphaned constants. |
| P2.9 | `PaneCardOutline` implements `animatableData` (gapX + gapWidth) so the gap **slides with the spot** during the 0.18s `activeTabId` animation instead of teleporting. | Without it the hairline crosses the moving transparent spot for 3 frames (review finding). |
| P2.10 | Gallery-scroll mode: the gap is translated by the strip's scroll offset, using the existing scroll-offset PreferenceKey pattern (`SidebarShell.swift:31,166,631`) applied to the tab strip's `ScrollView`; the gap is clamped to the spot's visible intersection and omitted (`nil`) when the active tab is scrolled fully out of view. | Skipping the gap entirely would let the full hairline cross the transparent spot — the exact defect P2.3 removes (review finding). |
| P2.11 | smoke-test.md items 12 **and 13** are rewritten (current item 13 asserts the 80pt offset and a full-width hairline — both become wrong). See Testing. | Review finding: item 13 would fail after P2.5/P2.3. |

### P3 — Accumulate-on-visit tab mounting

| # | Decision | Rationale |
|---|---|---|
| P3.1 | `WorkspaceController` gains runtime-only `@Published private(set) var mountedTabIdsByWorkspace: [UUID: Set<UUID>]`. Insert is **guarded** (`if !set.contains(id)`) so repeat activations don't re-publish. | Drives mounting; runtime-only keeps restore lazy. |
| P3.2 | **All `activeTabId` writes converge into one private funnel** `setActiveTab(_ tabId:in:)` which performs the assignment and inserts into the mounted set. Today there are three write sites: `activateTab` (`WorkspaceController.swift:518` — also reached via `activateTab(atIndex:)` ⌘1-9 and `cycleToNext/PrevTab`), `focusPane` (`:225` — reached from palette jumps, notification clicks, closePane), and `closeTab`'s neighbour activation (`:557`). The funnel covers all three; the write in `focusPane` is the one a naive implementation would miss (review finding: missing it renders the workspace area blank for palette/notification-activated tabs). | Single choke point eliminates the open-ended "wherever a tab becomes active" enumeration. |
| P3.3 | Seeds: session restore (per workspace, its active tab), `create(name:)` (sets `activeId`, `:57` — seed the new workspace's main tab), and `close(id:)`'s replacement workspace (seed its active tab). `createTab` does **not** activate the new tab (`:504-513`) and does **not** insert — a created-but-never-activated tab stays unmounted (its default non-empty tree would otherwise spawn a PTY, violating the lazy goal). | Review finding: draft's "tab-creation (add)" and "undo-restore activation" were wrong — `createTab` doesn't activate and there is no tab-level undo (`restorePane` never touches `activeTabId`). |
| P3.4 | Removals: `closeTab` removes the tab id (single point reached by both the direct and the confirm-pending close paths, so a **cancelled** close confirmation never unmounts anything); `close(id:)` removes the whole dictionary entry for the closed workspace. | Prevents slow dictionary leak across long sessions (review finding). |
| P3.5 | `ContentView.paneTreeContainer` mounts, per workspace, a `PaneTreeView` for every tab in `ws.tabs.filter { mounted.contains($0.id) && !$0.paneTree.isEmpty }` — **plus the active tab unconditionally** (read-side union: `mounted ∪ {ws.activeTabId}`), ordered by `ws.tabs` (never iterate the Set — unstable z-order/diffs). Only the active tab's tree gets `opacity(1)` + hit testing. Each tree receives its own tab's `paneTree.root` / `focusedPaneId`. | Array-order filter gives stable identity/order (review finding). The union fallback degrades any missed funnel path from "blank workspace" to "today's one-time mount flicker". The `isEmpty` filter is load-bearing, see P3.6. |
| P3.6 | **Empty trees are never mounted.** `PaneTree.close` keeps the old root as a placeholder when the last pane closes (`PaneTree.swift:120-135`); mounting it would (a) render a logically dead pane's live NSView behind the unfilled `EmptyWorkspaceView`, interactive via hit-testing, and (b) pin the `GhosttyTerminalView` forever so its `deinit`-based PTY reclamation (`GhosttyTerminalView.swift:124-130`) never fires after the undo quarantine — an invisible orphan shell. With the filter, an empty active tab shows only `EmptyWorkspaceView`; `reseedEmptyTree` creates a new pane id, which mounts and spawns fresh. | Blocking review finding (dead-pane interactivity + PTY leak). |
| P3.7 | The tree-layer opacity flip is wrapped so it does **not** animate (`.transaction { $0.animation = nil }` on the trees' ZStack): switching is instant, no 0.18s crossfade of two terminal surfaces. The container's `.animation(WorkspaceTabBarAnimation.standard, value: ws.activeTabId)` (`ContentView.swift:319`) stays and still animates chrome (pane card shape etc.). | Draft wrongly claimed the animation becomes a no-op — opacity is animatable and would crossfade (review finding). Instant switching matches the "free switch" goal. |
| P3.8 | **First-responder handoff on activation change.** Today nothing moves keyboard focus on tab/workspace switch (only mouseDown does, `GhosttyTerminalView.swift:447,495`); it works today only because the old tree unmounts and AppKit picks a new responder. With accumulate-mounting, the hidden tab's terminal would stay first responder — typing and ⌘V (`performKeyEquivalent` gates on `firstResponder === self`, `:320-338`) would go into a hidden PTY. On `activeTabId`/`activeId` change: if the window's first responder is a `GhosttyTerminalView` (or its field editor / a pane search field) belonging to a now-hidden tab/workspace, resign it and `makeFirstResponder` the newly active tab's focused pane view via `PaneTerminalRegistry`. This also fixes the same pre-existing bug on workspace switches. | Blocking review finding — regression-grade (paste into the wrong terminal can execute). |
| P3.9 | No change to `PaneTerminalRegistry`, `dismantleNSView` no-op, `restartTokenByPaneId`, or PTY disposal paths. Restarting a hidden mounted pane has no UI entry point today; the token mechanism itself is visibility-agnostic. | Minimal blast radius. |

#### Resource model (P3)

- Cost scales with **visited** tabs, not total tabs: each kept-alive pane = one
  full-size ghostty surface (Metal layer) + scrollback + live PTY; each
  browser pane = one resident `WKWebView` (heavier). GPU ≈ N × single tree.
- Window resize fans out `setSize`→SIGWINCH→reflow to all mounted surfaces
  (today: same model at workspace granularity; P3 widens the multiple from
  workspace count to visited-tab count). ghostty dedups unchanged sizes
  (`ghostty/src/apprt/embedded.zig:795-800`), so SwiftUI re-render noise is
  free; real resizes are not deferred — deferring would reintroduce the
  activate-time reflow P3 exists to remove.
- Hidden-tab rendering: `opacity(0)` surfaces may still draw on PTY output.
  Implementation-time option: use `.hidden()` instead (isHidden NSViews skip
  drawing but keep layout → no SIGWINCH on unhide); verify ghostty behaves,
  profile, pick per measurements.
- Release valve: closing a tab cascades `dispose` for all its panes and
  unmounts the tree → views deinit → PTYs die. LRU eviction of hidden trees
  is a follow-up, not v1.
- Side benefit to document: browser panes keep page state (scroll/form/JS)
  across tab switches for the first time (today `BrowserPane.makeNSView`
  rebuilds the WKWebView on every switch).
- Known minor staleness: `RemoteTerminalHandle.live` captures `workspaceName`
  at mount time; previously refreshed by remount-on-switch, it now goes stale
  after a workspace rename until the pane restarts. Accepted; follow-up is
  rebuilding the handle on rename.

### P4 — Top-bar tab drag-to-reorder

| # | Decision | Rationale |
|---|---|---|
| P4.1 | Cells drag a **custom payload type** (`UTType` `app.nusto.tab`, `Transferable` wrapper around the tab id) — not a plain `String`. The sidebar's `DropGap` accepts any `String` (`SidebarShell.swift:590`) and `GhosttyTerminalView` accepts `.string` drops by pasting into the PTY (`GhosttyTerminalView.swift:964-979`); a String payload would light up sidebar gaps mid-drag and paste a UUID into the shell when dropped on a terminal. | Review finding; blocks two real mis-drop behaviours. |
| P4.2 | Drop handling follows the sidebar's actual idiom: `.dropDestination(for:)` + a gap indicator mirroring `DropGap` (`SidebarShell.swift:567-598`) at the insertion edge. No live cell shuffling (it would fight the absolute-positioned spot). | Consistent UX; simple. |
| P4.3 | `WorkspaceController.moveTab(in:fromIndex:toIndex:)` — reorders the array; no-op on out-of-range indices **or unknown workspace/tab ids**; never touches `activeTabId` (id-based). Call site wraps it in `withAnimation(WorkspaceTabBarAnimation.standard)` (reorder changes neither `activeTabId` nor `tabs.count`, so neither existing animation key would fire) and then calls `appModel.saveState()` explicitly (mutations don't autosave — `saveState()` today runs only at quit, split-ratio commit, and settings changes). | Review findings: draft claimed free animation + autosave; neither exists. |
| P4.4 | ⌘1–9 badges follow the new order automatically (index-derived, `WorkspaceTabBar.swift:157-160`). | No extra code. |
| P4.5 | Gallery-scroll mode: drag works, no auto-scroll-during-drag. | Punt; rare mode. |
| P4.6 | Tap cadence (select / second-click rename) and right-click menu unchanged — the sidebar proves `.draggable` coexists with this exact cadence implementation (`WorkspaceTabRow.swift:136-162` + `SidebarShell.swift:248-253`). | Status quo preserved. |

## Architecture

### Tab chrome (P2)

```
WorkspaceTabBar (strip 32pt, leadingInset = 0 both modes)
├── WorkspaceTabBarSpot  (stroke-only; offset from activeSpotFrame())
└── cells + plus button  (cells gain .draggable + dropDestination)

pane card (ContentView, GeometryReader for containerWidth)
├── clipShape(paneCardShape)                    ← top corners always 12/12
└── overlay(PaneCardOutline.strokeBorder)       ← top hairline gap =
      activeSpotFrame() extended by skirtRadius per skirted side,
      animatable (animatableData), scroll-offset-adjusted in gallery mode
```

### Tab mounting (P3)

```
ContentView.workspaceArea
└── ZStack
    └── ForEach(workspaces) { ws in
          ZStack {
            ForEach(ws.tabs.filter { (mounted ∪ {active}).contains($0.id)
                                     && !$0.paneTree.isEmpty }) { tab in
              PaneTreeView(root: tab.paneTree.root, focusedPaneId: ...)
                .opacity(tab.id == ws.activeTabId ? 1 : 0)   // no animation
                .allowsHitTesting(tab.id == ws.activeTabId)
            }
            if active tab's paneTree.isEmpty → EmptyWorkspaceView
          }
          .opacity(ws.id == activeWorkspaceId ? 1 : 0)   // existing layer
        }

onChange(activeTabId / activeId) → first-responder handoff (P3.8)
```

## Component / API contracts

### `WorkspaceController`

- `mountedTabIdsByWorkspace: [UUID: Set<UUID>]` — `@Published private(set)`,
  runtime-only, guarded insert.
- `setActiveTab(_:in:)` (private) — sole writer of `activeTabId` at runtime;
  assigns + inserts. Called from `activateTab`, `focusPane`, `closeTab`
  (neighbour activation). Seeding paths (restore / `create(name:)` /
  `close(id:)` replacement) insert into the set directly (restore assigns
  `activeTabId` via decoding, not via the funnel).
- `moveTab(in:fromIndex:toIndex:)` — reorder; no-op on bad indices or unknown
  ids; never touches `activeTabId`.

### `WorkspaceTabBar`

- `static func activeSpotFrame(containerWidth:tabCount:activeIndex:) -> CGRect?`
  — single source for spot offset and card gap; `nil` only when no active tab.

### `PaneCardOutline: Shape` (new, `Sources/Workspace/UI/`)

- Inputs: corner radii, `gapRect: CGRect?` (already skirt-extended and
  scroll-adjusted by the caller). Implements `animatableData`.

### `WorkspaceTabBarSpot`

- No fill anywhere (body + skirts stroke-only); stroke opacity constant (P2.2).
- `TabSkirt`'s `role: .fill` becomes unused — remove it from the shape.

### `WorkspaceTabBarCell`

- `.draggable` with the `app.nusto.tab` payload + `.dropDestination` gap
  indicator. Bar's public surface unchanged.

## Data flow

**P3 — switching to a previously visited tab:**

```
click cell → onSelectTab → activateTab → setActiveTab
  → activeTabId = id (@Published; id already in mounted set, no re-publish)
  → ContentView: opacity flips instantly on two ZStack children
  → onChange fires first-responder handoff to the visible pane
  → no tree creation/destruction, no NSView reparenting, no setSize,
    no SIGWINCH → layout & scroll position untouched
```

**P3 — first visit of a lazy tab (unchanged spawn path):**

```
setActiveTab → mounted insert (@Published) → ContentView mounts a new
PaneTreeView child → TerminalPane.makeNSView → registry miss →
new GhosttyTerminalView + PTY spawn (today's behaviour, one-time)
```

**P4 — drag reorder:**

```
drag cell A onto cell C's trailing edge → gap indicator
drop → withAnimation { moveTab(...) } → saveState()
  → tabs reorder (@Published) → cells & spot & card gap animate 0.18s
  → workspaces.json written immediately (not quit-dependent)
```

## Edge cases

| Scenario | Behaviour |
|---|---|
| Active tab is first/last | No skirt on the flush side; spot & card keep 12pt corners, vertical edges aligned (approved mockup A). |
| Only one tab | No skirts; gap still spans the spot frame. |
| Gallery-scroll mode | Gap tracks scroll offset, clamped to visible intersection, omitted when active tab fully scrolled out. Drag reorder works; no auto-scroll. |
| Window resize with N mounted tabs | All mounted surfaces resize + SIGWINCH (see Resource model); hidden tabs reflow silently, correct on switch. |
| Close a mounted-but-inactive tab | `closeTab` cascade disposes panes + id removed → tree unmounts. |
| Close confirmation cancelled | Nothing unmounts (removal only in `closeTab`). |
| Close active tab → neighbour activates | Funnel inserts neighbour (already mounted from its first visit) → instant. |
| Close workspace | Dictionary entry removed; replacement workspace's active tab seeded. |
| New workspace via sidebar | Seeded with its main tab (active immediately). |
| New tab via "+" | **Not** activated, **not** mounted, no PTY spawn until first activation. |
| Active tab's tree is empty | Tree not mounted; `EmptyWorkspaceView` alone visible; reseed mounts fresh pane. |
| Hidden tab's process exits | `PaneExitedBar` state via global runtime registry; visible on switch-back. No hidden-pane restart entry point exists. |
| Session restore | Each workspace's active tab mounted (spawned); everything else lazy. |
| Multi-window (shared AppModel) | Pre-existing: one NSView per pane can only live in one window — today views teleport between windows on switch; with P3 the failure mode becomes "silently blank in the second window" instead of teleporting. Documented limitation; per-window view layer is a separate project. Smoke item added. |
| Workspace renamed after mount | `RemoteTerminalHandle.workspaceName` goes stale until pane restart (was refreshed by remount before P3). Accepted. |
| VoiceOver | opacity(0) trees remain in the accessibility tree (pre-existing at workspace level, widened to tabs). Accepted for v1. |

## Files touched

- `Sources/Workspace/UI/WorkspaceTabBar.swift` — inset 0; skirt rule;
  `activeSpotFrame` helper; cell `.draggable` + `.dropDestination`.
- `Sources/Workspace/UI/WorkspaceTabBarSpot.swift` — remove fills; stroke
  opacity constant.
- `Sources/Workspace/UI/WorkspaceTabBarSkirt.swift` — remove now-unused
  `role: .fill`.
- `Sources/Workspace/UI/PaneCardOutline.swift` — **new** (animatable).
- `Sources/App/ContentView.swift` — `paneCardShape` always 12/12; unify border
  opacity 0.04; GeometryReader + `PaneCardOutline` overlay with gap geometry
  (+ scroll-offset tracking); accumulate-mounting; `EmptyWorkspaceView`
  layering; tree-layer animation suppression; first-responder handoff
  `onChange`; delete stale comments (`:208-211`, `:323-333`, `:358-361`).
- `Sources/Workspace/WorkspaceController.swift` — `mountedTabIdsByWorkspace`,
  `setActiveTab` funnel (activateTab/focusPane/closeTab/seeds), `close(id:)`
  cleanup, `moveTab`.
- `Sources/Sidebar/SidebarShell.swift` (+ 0518 files) — per 0518 spec.
- `docs/smoke-test.md` — rewrite items 12 & 13; strengthen item 3 (see
  Testing); extend item 15; add rename-paste item (0518 I2.6), drag-reorder
  item, multi-window note.
- `Tests/WorkspaceTests/WorkspaceTabBarLayoutTests.swift` — new inset/skirt/
  corner assertions (the file currently has only `perTabWidth` tests — no
  existing inset assertion to update; 0518 I1.3's claim otherwise is wrong).
- `Tests/WorkspaceTests/` — new controller tests (below).

## Localization

- One new string: `sidebar.workspace.emptyHint` (per 0518 spec) — bilingual
  per `docs/i18n.md` Rule 2, review-flagged per Rule 6.
- P2–P4: no new user-facing strings.

## Testing

Automated:

- `WorkspaceTabBarLayoutTests` — `floatingLeadingInset == 0`; skirt visibility
  matrix (first/middle/last × 1..n tabs); `activeSpotFrame` content-coordinate
  values incl. gallery mode; `paneCardShape` top corners always 12 in both
  modes.
- `PaneCardOutlineTests` — gap rect nil vs set; skirt-radius extension;
  clamping at card bounds.
- `WorkspaceControllerMountedTabsTests` — funnel: `activateTab`, **`focusPane`
  cross-tab**, and close-neighbour all insert; guarded insert doesn't
  re-publish; `closeTab` removes; `close(id:)` clears the entry; restore /
  `create(name:)` seed; `createTab` does **not** insert.
- `WorkspaceControllerMoveTabTests` — reorder semantics; out-of-range and
  unknown-id no-ops; `activeTabId` stability.
- `TabRenameFieldPasteTests` — per 0518 spec.

Manual (docs/smoke-test.md):

- **Item 12 (rewritten):** spot + skirt outline and the pane card's gapped top
  hairline read as one visually continuous 0.5pt line; the hairline yields
  under the active spot (including skirt overhangs); spot area is unfilled
  and shows the same translucent backdrop as the card; no doubled lines at
  arc joints; no cyan rim leaking past the spot's rounded corners.
- **Item 13 (rewritten):** floating mode — first tab flush against the pane
  card's left edge with rounded corners kept; hairline runs the full width
  except the gap under the active spot.
- **Item 3 (strengthened):** in tab A scroll into scrollback and note a
  divider position → switch to B → switch back → viewport and divider
  pixel-identical, no reflow flicker; typing goes to the visible tab.
- **Item 15 (extended):** after relaunch only each workspace's active tab is
  live; other tabs spawn on first activation.
- **New:** rename field accepts ⌘V/⌘X/⌘C/⌘A (0518 I2.6).
- **New:** drag tab to reorder — gap indicator, ⌘N badges follow, click /
  double-click cadence unaffected, order survives relaunch.
- **New:** open a second window → tab switching (documents the known
  multi-window limitation).

## Migration / rollout

- No persisted-state format change (`tabs` array order is the reorder
  payload; `mountedTabIds` is runtime-only; `moveTab` saves explicitly).
- **Four stacked PRs, in order: P1 (sidebar) → P2 (chrome) → P3 (mounting) →
  P4 (drag).** Rationale (review finding): P3 is the only behavioural
  lifecycle change with regression surface (focus, memory, multi-window);
  stacking keeps each PR independently reviewable and revertable despite
  shared files, and prevents a P3 revert from dragging P1/P2/P4 down.
- Each PR ships with its smoke-test updates.

## Open questions (resolve during implementation)

- Final spot/skirt stroke opacity (start 0.10) — owner sign-off required.
- Whether spot and card stroke opacities must match at the seam tangent
  points, or a brightness step is acceptable — decide visually.
- ≤ 4pt cosmetic leading pad for the first tab (0518 I1.4) — decide visually.
- `opacity(0)` vs `.hidden()` for hidden trees — decide by profiling
  (`.hidden()` skips drawing while keeping layout; verify ghostty surfaces
  behave).
