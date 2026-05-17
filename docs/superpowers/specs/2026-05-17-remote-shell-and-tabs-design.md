# Remote Shell Sessions + Workspace Tabs — Design

**Date:** 2026-05-17
**Status:** Design (ready for implementation plan)
**Owner:** quying

## Overview

Two features bundled into one design document because both touch session and pane semantics.

**Feature 1 — Remote shows all terminal panes.** Today `RemoteController` (`Sources/Remote/RemoteController.swift:303`) only broadcasts panes that `RemoteProcessTree.detectAI(...)` recognises as Claude/Codex; plain shells are filtered out. The remote-web protocol already declares `shell` as a first-class session kind (`nusto-remote/src/shared/protocol.ts:16`), so this is a Mac-only relaxation of `RemoteSessionRegistry.currentAISessions()` — no remote changes.

**Feature 2 — Workspace → Tab → PaneTree.** Today a `Workspace` owns a single `PaneTree` (`Sources/Workspace/Workspace.swift:24`). We insert a `Tab` layer between them so a single project (workspace) can hold multiple coexisting views (tabs), each with its own split layout. A Ghostty-style horizontal tab bar sits above the pane area; the sidebar groups tabs under each workspace using small monospace labels with horizontal divider lines (R1 from brainstorm). Lazy-mount keeps memory bounded: a Tab carries pane metadata even when its PTY has never been spawned.

Visual decisions for the tab bar were iterated through a CSS/SVG mockup (`.superpowers/brainstorm/7495-1778984863/content/tab-bar-skirt-v9.html`, ephemeral — `.superpowers/` is git-ignored). The mockup is a reference for one-time review; the design statements in this spec are the source of truth from here on. The skirt geometry section below is precise enough to reproduce the mockup without it.

## Goals

- **F1.** Every `.terminal` pane on the Mac is visible in remote-web. Shells appear as `kind = "shell"` with title taken from `Pane.title`.
- **F1.** No protocol changes; no nusto-remote code changes.
- **F2.** A single workspace can hold multiple tabs with independent split layouts.
- **F2.** Closing the last tab in a workspace closes the workspace (consistent with current "last pane closes workspace" semantics).
- **F2.** Startup cost stays bounded: opening nusto with N workspaces × M tabs spawns at most N PTYs (one per active tab per workspace), not N×M.
- **F2.** Sidebar surfaces tabs under each workspace; attention from a collapsed group bubbles to the group label.
- **F2.** The tab bar is visually integrated with the active pane card so that switching tabs reads as one continuous motion (spot slide + corner morph + skirt fade + pane card corner morph share one 6 s timeline).

## Non-goals

- **F1.** Sending non-AI pane *input* (typing into a shell from remote-web). Capabilities for shell sessions stay `[.text, .enter, .escape]` like AI sessions — but session selection / output-only viewing is the only confirmed use case for v1. (Existing input wiring already handles this generically.)
- **F1.** Re-running AI detection on a per-message basis. Today the kind is computed at snapshot time inside `currentAISessions()`; we keep that cadence.
- **F2.** Nested tabs or tab groups inside the tab bar itself. (Grouping happens only in the sidebar.)
- **F2.** Tab drag-to-reorder, tab tear-off into new window, cross-workspace tab move. v1 is keyboard + click switching, append-on-create, drag in sidebar between workspaces (later).
- **F2.** Per-tab persistence sync to remote-web. Remote still sees the *active* tab's panes only.
- **F2.** Visual reskin of the inactive tab strip beyond what the mockup specifies.
- **F2.** "Pinned" / "muted" / colour-tagged tabs — out of scope for v1.

## Decisions (recorded from brainstorm)

### Feature 1 — Remote shell sessions

| # | Decision | Rationale |
|---|---|---|
| F1.1 | `RemoteSessionRegistry.currentAISessions()` becomes `currentSessions()` and returns one descriptor per `.terminal` pane, not just AI panes. | Filter is the bug; protocol already supports shell. |
| F1.2 | New value type `RemoteSessionSource = .ai(RemoteAIProcessKind) \| .shell` derived from detectAI result. | Keeps the AI-kind path untouched while adding a default for misses. |
| F1.3 | Shell title = `Pane.title` (already maintained for the sidebar); fallback `"shell"` if empty. | No new field on `Pane`; reuse what's there. |
| F1.4 | Shell status = `.waiting`. | Mac doesn't track foreground-process busy state for plain shells. `.waiting` is the same default we use for idle AI panes. |
| F1.5 | Browser panes (`Pane.kind == .browser`) remain unexported. | Out of scope; remote has no browser session protocol. |
| F1.6 | Method rename should ripple: callers in `RemoteController.swift:304` and `RemoteSessionRegistry.handle(forSessionId:)` (lines 53–61) both currently lean on the AI filter; both must drop that filter. | Otherwise the broadcast widens but session lookup still 404s for shells. |

### Feature 2 — Data model

| # | Decision | Rationale |
|---|---|---|
| F2.1 | Insert `Tab` between `Workspace` and `PaneTree`. | Workspace = project context (long-lived, expensive); Tab = view inside a project (cheap, can be many). |
| F2.2 | `Tab { id: UUID, name: String, paneTree: PaneTree, groupId: UUID? }`. | `groupId` is the sidebar grouping key; nil = ungrouped, non-nil = belongs to a named group ("BUILD", "DOCS", …). |
| F2.3 | `Workspace { id, name, cwd, createdAt, tabs: [Tab], activeTabId: UUID, tabGroups: [TabGroup] }`. `paneTree` removed from Workspace. | Tabs replace it. Active tab's tree is what the main area renders. |
| F2.4 | `TabGroup { id, name, collapsed: Bool }`. | Persisted collapse state lives on the group, not on each tab. |
| F2.5 | Persistence schema bumps to v2; one-shot migration in `WorkspacePersistence.load()` wraps each legacy `paneTree` in a single Tab named after the workspace and stamps it as `activeTabId`. | Existing `~/.config/nusto/workspaces.json` files (schema v1) must still decode. We rewrite to v2 on first save. |
| F2.6 | New workspace default: one tab named "main", ungrouped, with the leaf placeholder pane currently created in `Workspace.init`. | Preserves current first-launch UX. |

### Feature 2 — Lifecycle and lazy-mount (Lv1)

| # | Decision | Rationale |
|---|---|---|
| F2.7 | A new `Tab` does **not** spawn PTYs until its first focus. Pane metadata (`Pane.kind`, `Pane.cwd`, splits) is stored; `TerminalProcess` is not constructed. | Caps startup memory and CPU when a workspace has many tabs. Today every pane spawns eagerly (`Sources/Terminal/TerminalProcess.swift:22-75` is invoked from pane-add paths). |
| F2.8 | Resuming a tab spawns PTYs for *all* its leaves at once, then runs cwd/aiKind hints exactly like today's pane creation. | Avoids per-pane lazy-mount complexity; users perceive "switching to a fresh tab" as a single noticeable load. |
| F2.9 | Closing a tab terminates its PTYs and removes the tab from persistence. Last tab closed → workspace closes. | Mirrors today's "last pane closes workspace" rule one level up. |
| F2.10 | A "mounted" Tab badge is **not** shown in the UI. Lazy state is invisible to the user. | Lazy-mount is an optimisation, not a feature. |

### Feature 2 — Sidebar

| # | Decision | Rationale |
|---|---|---|
| F2.11 | Tabs render inside their workspace section. Ungrouped tabs sit directly under the workspace row; grouped tabs sit under their group header. | Brainstorm R1 design. |
| F2.12 | Group header = small mono uppercase label + horizontal divider line on its right (`BUILD ────`). Font: `ui-monospace 8.5px / letter-spacing 1.6px / colour #4f5468`. | Calm, sci-fi-restrained; matches existing sidebar typography for divider rows. |
| F2.13 | Collapse chevron sits to the left of the group label, **hidden by default**, revealed on hover of the group's tab row. | Avoids visual clutter; chevron is interaction surface only. |
| F2.14 | Group collapsed state is per-(workspace, group); persisted in `WorkspacePersistence` as part of `TabGroup.collapsed`. | Survives restart. |
| F2.15 | When a collapsed group contains a tab with attention (red dot, AI ready state, etc.), the dot bubbles up to the group header label row. | User must never lose a notification because a group is closed. |
| F2.16 | Inside a tab row, panes still render as today (`PaneSubItemRow`). | No change at the leaf level. |

### Feature 2 — Tab bar visual (Ghostty merged + nusto cyan)

| # | Decision | Rationale |
|---|---|---|
| F2.17 | Active "spot" (the visible tab body) shares fill colour with pane card (`#15151b`); spot's bottom overlaps pane card top by 1 px so the seam disappears. | "Tab IS pane" reading; Ghostty's merged style. |
| F2.18 | Spot top corners: outer radius 12 pt (matches pane card radius); inner radius 8 pt. | Outer corners feel like a continuation of the pane card; inner corners are smaller to feel "carved into" the strip. |
| F2.19 | Spot top inner edge: cyan rim light, `box-shadow: inset 0 1px 0 rgba(125,207,255,0.22)` (CSS) / equivalent SwiftUI overlay. | Echoes nusto's focus colour without being loud. |
| F2.20 | Pane card top corners are animated per active-tab position. Truth table: leftmost active → TL=`0pt`, TR=`12pt`; middle active → TL=`12pt`, TR=`12pt`; rightmost active → TL=`12pt`, TR=`0pt`. | Without it the active tab can't visually merge into the pane card at the leftmost / rightmost corner — there'd be a step. |
| F2.21 | "Skirt": S-curve fillet at the bottom corners of the active spot that flares outward and merges into the pane card top. | Removes the 90 ° external corner that would otherwise appear at the spot's BL / BR. |
| F2.22 | Skirt geometry: quarter circle of radius **W = 14 pt**, curvature centre at the **OUTER UPPER** corner of the skirt's bounding box. (For the LEFT skirt this is the corner at `(spot.left - W, spot.bottom - W)`; for the RIGHT skirt it's at `(spot.right + W, spot.bottom - W)`.) The arc tangent is vertical where the skirt meets the spot's vertical edge and horizontal where it meets the pane card top. | Smooth fillet. The "carries the wall, straight little block" version (v8) had the centre at the INNER corner — wrong tangents, 90 ° kink at the spot bottom. |
| F2.23 | Skirt rendering uses a SwiftUI `Shape` with `Path { move → arc → line → line }` so the same path can be `.fill`-ed with the spot colour AND `.stroke`-d 1 px with the spot border colour. The fill produces the lens; the stroke gives the outline its continuous segment between spot border and pane card border. | CSS `mask` could not stroke the arc; SwiftUI Path handles both layers naturally. |
| F2.24 | Skirt visibility per spot position: leftmost active → right skirt only; middle → both; rightmost → left skirt only. Floating mode (no anchor): both skirts always visible. | Skirts only exist where the spot has a 90 ° external corner against the pane card. |
| F2.25 | A trailing "+" button sits at the end of the tab strip. Right safe-area = 24 pt always reserved (no tab can encroach). | Easy reach for tab creation; right-side cluster reserved for future controls. |

### Feature 2 — Animation timeline

| # | Decision | Rationale |
|---|---|---|
| F2.26 | One driver: 6 s `cubic-bezier(.55,.05,.25,1)` (CSS curve) / `Animation.timingCurve(0.55, 0.05, 0.25, 1, duration: 0.18)` in SwiftUI (duration shorter for real interaction, curve identical). | Demo timeline is 6 s for visibility in the mockup; production duration is ~180 ms. The shared curve is the contract. |
| F2.27 | Animated under one driver: spot slide (translateX), spot top corner radii (12⇄8), pane card top corner radii (0⇄12), skirt opacity (fade in/out per "one-side" rule), tab text colour (white ⇄ 32 % grey). | All five must move together so the transition reads as one motion, not five. |
| F2.28 | Skirt fade is opacity, not size. Skirt geometry is fixed at W = 14; only its visibility animates. | Animating geometry mid-fade looks rubbery. |
| F2.29 | Cyan rim light is static (always on for the active spot). | It's an "active" marker, not a transition; animating it competes with the spot slide. |

### Feature 2 — Pinned vs floating mode positioning

| # | Decision | Rationale |
|---|---|---|
| F2.30 | Pinned mode: tab strip starts at sidebar right edge; pane card fills the area to its right with 24 pt right safe-area. | The sidebar is the visual gutter on the left. |
| F2.31 | Floating mode: sidebar hidden; pane card extends to the window's left edge; traffic lights become an absolute overlay on top of the tab strip; tab strip's logical start = 80 pt after traffic lights. | Floating mode is the "minimal chrome" presentation; traffic lights must clear the tabs. 80 pt is `traffic-lights-cluster (~70 pt) + 10 pt breathing room`. |
| F2.32 | The 24 pt right safe-area applies in both modes. | Window resize handle / future right-edge controls. |

## Architecture

### Feature 1 — file diff

```
Sources/Remote/RemoteSessionRegistry.swift
  • currentAISessions() → currentSessions(); drop the `guard let kind = detectAI(...)` filter.
  • For each terminal handle:
        let source: RemoteSessionSource =
            if let aiKind = RemoteProcessTree.detectAI(...) { .ai(aiKind) } else { .shell }
        // map source → sessionKind, title, capabilities
  • handle(forSessionId:) drops its `kind == nil ? nil : handle` guard line.

Sources/Remote/RemoteProcessTree.swift
  • New enum RemoteSessionSource { case ai(RemoteAIProcessKind); case shell }
  • Add `var sessionKind`, `var defaultTitle` mirroring RemoteAIProcessKind's properties.

Sources/Remote/RemoteController.swift
  • Line 304: rename call site (currentAISessions → currentSessions).
  • snapshot.aiSessionCount keeps counting only .ai cases (it's a Quota Bar input — don't inflate it with shells).
```

Total Mac LOC change: ~40 lines. No tests need protocol-level changes; existing remote tests cover the AI path; we add a "shell pane is broadcast as kind=shell" test in `RemoteSessionRegistryTests`.

### Feature 2 — module map

```
Sources/Workspace/
  Workspace.swift            (modified — drop paneTree; add tabs, activeTabId, tabGroups)
  Tab.swift                  (new — Tab + TabGroup types)
  WorkspacePersistence.swift (modified — schema v2 + v1→v2 migration)
  WorkspaceController.swift  (modified — focus tab; lazy spawn on tab activation)

Sources/Pane/
  PaneTree.swift             (unchanged structurally; now owned by Tab)

Sources/Terminal/
  TerminalProcess.swift      (unchanged)
  PaneSpawner.swift          (new — extracted "spawn PTYs for a pane tree"
                              helper called from Tab activation)

Sources/Sidebar/
  SidebarShell.swift         (modified — iterate tabs under each workspace)
  TabGroupHeader.swift       (new — "BUILD ────" label row with hover chevron)
  TabRow.swift               (new — sidebar row for a single tab; reuses
                              PaneSubItemRow for children)
  PaneSubItemRow.swift       (unchanged)

Sources/Workspace/UI/
  WorkspaceTabBar.swift      (new — horizontal Ghostty tab strip)
  WorkspaceTabSpot.swift     (new — the active surface incl. rim light)
  WorkspaceTabSkirt.swift    (new — SwiftUI Shape: fill + 1px stroke)
  WorkspaceTabAnimation.swift(new — shared Animation/keyframe constants)
```

### Data flow for tab switch

```
User clicks tab in tab strip
   ↓
WorkspaceController.activateTab(tabId)
   ↓
   ├─ if tab.mounted == false → PaneSpawner.spawn(tab.paneTree)
   │       ↑ this is the lazy-mount Lv1 hook
   ↓
Workspace.activeTabId = tabId  (triggers @Published / Observation)
   ↓
   ├─ Tab bar animates spot to new position (shared curve)
   ├─ Pane area swaps to new tab's PaneTree root
   ├─ Sidebar rehighlights the active tab row
   └─ Remote broadcast on next publish tick (no protocol change)
```

### Persistence migration

Schema v1 (today):
```jsonc
{ "workspaces": [{ "id": …, "name": …, "paneTree": { … } }],
  "activeId": … }
```

Schema v2:
```jsonc
{ "schemaVersion": 2,
  "workspaces": [{
    "id": …, "name": …, "cwd": …, "createdAt": …,
    "tabs": [{ "id": …, "name": "main", "paneTree": { … }, "groupId": null }],
    "activeTabId": …,
    "tabGroups": []
  }],
  "activeId": … }
```

`WorkspacePersistence.load()` detects v1 (missing `schemaVersion`) and one-shot-rewraps each `paneTree` as `[Tab(name: "main", paneTree: …)]`, picks the wrapped tab as `activeTabId`. The next `save()` writes v2.

If the file is unreadable / partially corrupt, fall back to the empty file behaviour already in `load()` (line 48) — i.e., return `WorkspacePersistenceFile(workspaces: [], activeId: nil)`. No silent data loss: any decode error surfaces in the UI via the existing error path.

### Skirt geometry — full statement

Place the skirt pseudo-element / Shape at the bottom-{left,right} of the spot with width = height = W (14 pt). In local coordinates with origin at the pseudo's top-left:

| Skirt | Bounding box (pseudo coords) | Curvature centre |
|---|---|---|
| Left | (0, 0) → (W, W); attached at `left: -W, bottom: 0` of spot | **(0, 0)** — TOP-LEFT of pseudo |
| Right | (0, 0) → (W, W); attached at `right: -W, bottom: 0` of spot | **(W, 0)** — TOP-RIGHT of pseudo |

For the left skirt, the visible lens (the filled fillet) is bounded by:
- the pseudo's right edge from `(W, 0)` down to `(W, W)` (touching the spot's left edge),
- the pseudo's bottom edge from `(W, W)` left to `(0, W)` (sitting at the pane card top),
- a quarter-arc from `(0, W)` back up to `(W, 0)` with centre `(0, 0)` and radius W.

Tangents:
- at `(W, 0)` the arc tangent is vertical → matches the spot's left edge,
- at `(0, W)` the arc tangent is horizontal → matches the pane card top.

The right skirt is the mirror image about the spot's vertical centre.

The 1 px stroke is applied to the arc only (not the lens's two straight sides, which are visually inside the spot / pane card and would double-stroke). Stroke colour = the same constant the pane card's outer border uses today (mockup uses `rgba(255,255,255,0.06)`; in SwiftUI use whatever `Palette` member backs the pane card `.strokeBorder(…)` call — the implementation plan will name it).

Skirts are drawn underneath the spot's text content (z-index lower than tab labels) but at the same z-index as the spot fill so that their fill blends seamlessly.

## Testing / verification

- **F1 unit:** `RemoteSessionRegistryTests` adds two cases: (a) a `.terminal` pane that fails `detectAI` is included with `kind = "shell"`; (b) `handle(forSessionId:)` succeeds for a shell pane.
- **F1 manual smoke:** Add the case "open remote-web, spawn a plain `bash` pane on Mac, confirm it appears in the session list with kind=shell" to `docs/smoke-test.md`.
- **F2 unit:** `WorkspacePersistenceTests` adds round-trip v1 → migrated → v2 case, and "tab close → workspace close when last".
- **F2 unit:** `TabSpawnerTests` covers "activating an unmounted tab spawns PTYs for all leaves; activating an already-mounted tab is a no-op".
- **F2 visual:** Manual checklist in the implementation plan, referencing `tab-bar-skirt-v9.html` static frames as the visual contract — leftmost / middle / rightmost three-up screenshots, pinned + floating, attention-bubble case for a collapsed group.
- **F2 perf:** Open 5 workspaces × 5 tabs from a saved-state file; verify only 5 PTYs spawn at launch (one per active tab); switch through all tabs and verify each tab spawns its PTYs exactly once.

## Open questions / follow-ups (not in this spec)

- Tab keyboard shortcuts (⌘1…⌘9, ⌘⌥→/←) — to design with the v1 menu pass once the data model exists.
- Drag-to-reorder tabs within a workspace, and drag-tab-into-sidebar-group — v2.
- Sync per-tab session list to remote so a remote user can switch tabs without the Mac user driving — v2; needs protocol extension on `nusto-remote` side.
- Per-tab cwd inheritance: today new panes inherit from their workspace's cwd; with tabs, do we want per-tab cwd? Defer.
- "Mounted" badge / unmount-on-idle tab eviction (Lv2 lazy-mount) — measure first.
