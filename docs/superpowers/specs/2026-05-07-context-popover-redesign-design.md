# Context Popover Redesign + Footer Polish + Per-Item Breakdown + Attention Fix

Date: 2026-05-07
Affects: `Sources/Pane/ContextPopover/`, `Sources/Pane/PaneFooterBar.swift`,
`Sources/Pane/GitInfo.swift`, `Sources/Context/`, `Sources/App/AppModel.swift`,
`Sources/Sidebar/PaneAIRegistry.swift`

## Why this spec exists

A pile of issues that all touch the per-pane footer area, bundled into
one spec because they share data flow, surface, and triage path:

1. **Per-file / per-item breakdown is wired in the data model but never
   populated in production.** `ContextInventoryStore.ingest()` already has
   cases for `.system / .userMessage / .assistantText / .toolUse /
   .toolResult`, but `ClaudeTranscriptScanner` only emits `.usage` events.
   The popover's middle section has been silently empty since launch.

2. **Context-window ceiling is wrong for default Opus 4.7.** The store
   only flips to 1M when the model id contains the `[1m]` suffix or after
   observed total exceeds 200k. Plain `claude-opus-4-7` (no suffix) renders
   `63.5k / 200k = 31%` until usage crosses 200k, even though the model
   actually has a 1M context.

3. **The popover looks dated.** Cyan top hairline, dense list with no
   visual breakdown of category proportions. Apple-style frosted glass
   with a thin stacked bar reads cleaner.

4. **Red-dot "attention" badge appears on visible panes.** The current
   gate `isAppActive && paneIsFocused` is too narrow — only a single
   keyboard-focused pane qualifies as "user can see it". Split panes that
   are clearly on screen still trigger the badge.

5. **Footer path & branch chip aren't interactive enough.** Path can't
   be copied (only `⌘+click` reveals in Finder). Branch is plain text with
   no icon, no upstream/dirty status indicator, no copy affordance.

6. **Git status polling is wasteful and stale.** Per-cwd 5s timer fires
   forever, app-foreground or backgrounded, with up to 5s lag after a
   commit. Adding ahead/behind makes the cost worse without solving the
   freshness problem.

## Out of scope

- Codex pane breakdown (rollouts don't expose per-message content).
- Eviction logic changes — the EvictSuggestPanel keeps working as-is.
- New ingestion sources (e.g., MCP, sub-agents) — only the existing
  Claude transcript JSONL is parsed.
- Submodule status, stash count, tag info, in-progress merge/rebase
  state on the chip — keep the chip to branch + dirty + ahead/behind.

## Issue 1 — Per-item breakdown wiring

### Approach

Extend `ClaudeTranscriptScanner.processLine` to emit content events in
addition to `.usage`. The transcript JSONL already contains the full
`message.content[]` array on both `assistant` and `user` lines; we just
walk it and emit the matching `StreamEvent` cases that
`ContextInventoryStore.ingest()` already handles.

Mapping (transcript → StreamEvent):

| Transcript shape                                  | Emit                               |
| ------------------------------------------------- | ---------------------------------- |
| `assistant` line, content `text`                  | `.assistantText`                   |
| `assistant` line, content `tool_use`              | `.toolUse` (Read / Edit / Bash …)  |
| `user` line, content `text`                       | `.userMessage`                     |
| `user` line, content `tool_result`                | `.toolResult`                      |
| First `system` line per session (or system field) | `.system` (one-shot, replaceable)  |

Turn index: claude transcripts don't carry an explicit turn counter, so
we maintain a per-(cwd, session) counter that increments on each
`user` line with non-tool-result content (i.e., real user prompts, not
tool replies). This is consistent with how `ingest()` already uses
`currentTurn` to label items.

### Truth reconciliation

`totalTokens` continues to come from the API's `usage` event (ground
truth). Per-item tokens are local tokenizer estimates and **will not sum
to `totalTokens`** (system overhead, internal headers, etc. are invisible
to us). The popover header always trusts `usage`. The breakdown list is
labeled "Estimated · usage from API" in the footer to set expectations.

We do **not** add a synthetic "Other" remainder row — the visible items
are accurate as estimates; making the math add up by inflating one row
would mask whatever actually contributes the missing tokens.

### Bootstrapping existing transcripts

The current `tailScan(lines: 12)` works for usage-only events because the
last assistant turn carries cumulative usage. With per-item events we'd
miss anything in earlier turns. Bootstrap behavior:

- On first attach to a session file, scan **the whole file** end-to-end
  for content events, then continue from EOF for incremental events.
- Keep the existing 8-file recency cap so we don't replay months-old
  transcripts.

This is a one-time cost per session file; subsequent FSEvents only
process appended bytes.

## Issue 2 — Context-window default for Opus 4.7

### Approach

Replace the `[1m]` substring check in `applyClaudeModelContextWindow`
with a lookup based on family + version:

```
opus-4-y, y ≥ 7         → 1_000_000   // default tier raised to 1M
opus-4-y, y < 7         → 200_000    unless [1m] suffix
sonnet-*                → 200_000    unless [1m] suffix
haiku-*                 → 200_000
unknown                 → 200_000    (existing fallback)
```

Family + minor parsing is best-effort string slicing: split the post-
`claude-` portion by `-`, take the first as family and the next two
joined as `<major>.<minor>`. If parsing fails, fall back to 200k.

Implementation: small private static func `defaultContextWindow(forModelId:)`
returning Int. The runtime "snap up if observed exceeds ceiling" logic
in `ingest(.usage)` stays as a defense in depth for unknown models.

### Edge cases

- **Custom model id with no recognizable family** → 200k; bar will snap
  up the first time observed exceeds 200k, same as today.
- **`opus[1m]` alias** → still 1M (subset of "opus family ≥ 4.7").
- **`opusplan`** → matches "opus", but Anthropic routes it to opus → sonnet,
  so observed-snap will correct to whatever the larger of the two
  actually delivers. Acceptable.

## Issue 3 — Popover redesign (visual)

Variant chosen: **A3 (Compact density)** — see brainstorm mocks.

### Geometry

| Property      | Value                                            |
| ------------- | ------------------------------------------------ |
| Width         | 320pt (locked)                                   |
| Min height    | 200pt — sparse / no-data state pinned here       |
| Max height    | 460pt — body scrolls beyond this                 |
| Corner radius | 14pt                                             |
| Background    | `NSVisualEffectView` material `.hudWindow`,      |
|               | blending `.behindWindow` (existing utility)      |
| Border        | 0.5pt `rgba(255,255,255,0.10)` hairline          |
|               | + 1pt `rgba(255,255,255,0.06)` inset highlight   |
| Shadow        | `0 24 50 / 0.45` + `0 8 16 / 0.30`               |

Cyan top hairline (`Rectangle().fill(Palette.cyan)`) is **removed**.

### Sections (top → bottom)

1. **Header (pinned)** — `[total]   [pct%]              / [max]`
   - 22pt semibold token total, tabular numerals
   - 12pt secondary `pct%`, system blue (`#5ea7ff` ish)
   - 11.5pt tertiary `/ max` right-aligned

2. **Stacked bar (pinned)** — 3pt tall, 4 segments using current
   ContextCategory colors but de-saturated to fit the calmer palette.
   Background `rgba(255,255,255,0.07)`.

3. **Ticks (pinned)** — single row of `<Cat> <pct%>` labels at 9.5pt,
   space-between justified, color `rgba(255,255,255,0.45)`.
   Categories with 0 tokens are omitted.

4. **Hairline separator (pinned)** — 0.5pt at 8% alpha.

5. **Body (scrollable)** — flex region between header and footer.
   - Top-level rows: 3pt × 14pt vertical color "swatch" on the left edge,
     category name, category total in tabular numerals on the right.
   - Click a category → expand/collapse children inline (preserves
     existing `expanded: Set<ContextCategory>` state).
   - Children: indented 30pt, no swatch, name truncates with ellipsis,
     value right-aligned. Files use `lastPathComponent`.
   - Soft `mask-image` linear gradient at top/bottom 8pt of scroll area
     so list fades into the chrome edges.
   - 6pt scrollbar, `rgba(255,255,255,0.14)` thumb.

6. **Hairline separator (pinned)** — when body content exceeds visible
   area or the footer has content.

7. **Footer (pinned)** — `[Model · context-tier]    [hint] [⇧E]`
   - Left: e.g. `Opus 4.7 · 1M`, 10px, 42% alpha
   - Right: keyboard hint `⇧E expand`, kbd-styled

### Sparse-state body

When `allItems` is empty but `totalTokens > 0` (we have totals but no
breakdown yet), the body shows a centered two-line message:

```
NO PER-FILE DATA YET
Send the first message to populate the breakdown.
```

Width / overall height stay at 200pt min. Once Issue 1 lands, this state
will be transient (only between first usage event and first content
ingestion).

### Empty state (no data at all)

When both `allItems` is empty AND `totalTokens == 0`, keep the existing
"NO CONTEXT YET" empty state but restyled to match the new visual
language (lighter weight, no cyan).

## Issue 4 — Open / close animation

Variant chosen: **Slide-up reveal**.

```
open:  220ms · cubic-bezier(0.22, 1, 0.36, 1)  ·  translateY 10pt + opacity
close: 160ms · cubic-bezier(0.4, 0, 1, 1)      ·  translateY 6pt  + opacity
```

Reduce-motion fallback: 120ms pure opacity fade, no translate.

Implementation note: SwiftUI's native `.popover()` doesn't expose its
own enter/exit transition cleanly enough to override. We'll keep using
`.popover()` for positioning/dismiss-on-outside-click, but wrap the
inner content in a custom `transition(.asymmetric(...))` controlled by
an internal `@State var presented: Bool` that flips one runloop after
the popover appears. This piggybacks on the popover machinery while
giving us authored animation control.

If that proves janky, the fallback is to drop `.popover()` and render an
overlay anchored to the chip via `GeometryReader`/`anchorPreference`,
managing dismiss-on-click ourselves. Decided in implementation, not in
spec.

## Issue 5 — Attention badge gating

### Current

```swift
AttentionDecision.compute(isAppActive: Bool, paneIsFocused: Bool)
```

`paneIsFocused` comes from `PaneAIRegistry.focusedPaneId`, synced from
`WorkspaceController` via `objectWillChange` with a `DispatchQueue.main.async`
hop. Two failure modes:

- **Stale focus**: registry hasn't yet received the latest focus → real
  focused pane is reported as unfocused → red dot fires for a pane
  the user is actively looking at.
- **Split panes**: in a split workspace, only one pane is "focused";
  visible-but-unfocused panes get the red dot even though they're on
  screen.

### New gate

```swift
AttentionDecision.compute(isAppActive: Bool, paneIsVisible: Bool)

// no signal when app is up AND user can see the pane
if isAppActive && paneIsVisible {
    return .init(setRedDot: false, postNotification: false)
}
return .init(setRedDot: true, postNotification: !isAppActive)
```

`paneIsVisible` is computed at call site, synchronously, from authoritative
state:

```swift
let visible: Bool = {
    guard NSApp.isActive,
          let activeId = workspaces.activeId,
          let ws = workspaces.workspaces.first(where: { $0.id == activeId })
    else { return false }
    return ws.paneTree.contains(paneId)
}()
```

(`PaneTree.contains(_:)` is a small helper to add — walks the tree and
returns true if any leaf matches.)

This drops the dependency on the lagged registry mirror. The registry's
`focusedPaneId` and the `setFocusedPane` clear-on-change side effect
stay as-is — they still serve the sidebar's "which pane is currently
focused" rendering.

### Tests

Pure-function tests on `AttentionDecision.compute`:

- `(isAppActive: true,  paneIsVisible: true)`  → no dot, no notification
- `(isAppActive: true,  paneIsVisible: false)` → dot, no notification (other workspace)
- `(isAppActive: false, paneIsVisible: false)` → dot, notification (background)
- `(isAppActive: false, paneIsVisible: true)`  → dot, notification (window minimized)

Plus one integration test (`AppModelTests`) that exercises split-pane
visibility: two-leaf paneTree on the active workspace, fire `setBusy(false)`
on the non-focused leaf with `NSApp.isActive == true` → expect no
attention badge set.

## Issue 6 — Footer path: click to copy

### Behavior

- Plain click on the path text → copy the absolute (un-tildified) cwd to
  the system pasteboard via `NSPasteboard.general`.
- Show a small toast above the path: `路径已复制`. ~900ms display, fades
  in/out at 180ms with a 4pt translate (matches popover slide-up curve
  for consistency).
- Hover → subtle background `rgba(255,255,255,0.06)`, cursor switches to
  the macOS "copy" pointer.
- `⌘+click` continues to reveal in Finder (existing behavior preserved).

### Implementation

`PaneFooterBar.pathSegment` already has `onHover` and `onTapGesture`.
The tap closure currently checks `NSEvent.modifierFlags.contains(.command)`
and only acts on `⌘+click`. Add an `else` branch that copies and shows
the toast.

The toast itself is a small SwiftUI view rendered as an `.overlay` on
the path text, hidden by default, shown for 0.9s via a `@State var
toastVisible: Bool` flipped through a `Task.sleep`. One `nustoAnimation`
on the visibility binding gives the slide-up.

The pasteboard write must use the **absolute** cwd, not the tildified
display string — so the user gets a path their shell can `cd` into.

## Issue 7 — Footer branch chip: icon + state colors + copy

Designed via brainstorm session. Locked decisions:

- **Glyph**: Powerline-style branch icon (variant 5 in mocks).
  Implemented as a small Swift `Shape` (or inline SVG-style `Path` in
  a `Canvas` view), not an SF Symbol — keeps it pixel-tight at 11pt.
- **Color mapping** (icon + branch name share the same color):
  | State                                   | Color    |
  | --------------------------------------- | -------- |
  | clean & synced; ahead-only; behind-only | `#9ee37d` (green, current default)  |
  | dirty (any uncommitted changes)         | `#ffd166` (amber)                   |
  | diverged (ahead **and** behind)         | `#ff8a8a` (red)                     |
- **Ahead/behind indicators**: small `↑N` (cyan `#82d2ff`) and `↓N`
  (red `#ff8a8a`) printed after the branch name when N > 0. Each is
  hidden when its count is 0.
- **Click** → copy branch name to pasteboard, show toast `分支已复制`
  (same style/timing as path toast).
- **Hover** → same subtle background as path.
- **No upstream**: ahead/behind both nil → don't render the indicators;
  state mapping ignores them (only dirty flips the color in this case).

### Branch icon glyph

Drawn as a 14×14 viewBox shape:

```
- vertical line  (3, 2.5) → (3, 11.5)        stroke 1.3pt
- horizontal-then-up path  (3,8) → (7,8) → (9,6) → (9,3)  stroke 1.3pt
- 3 filled circles (r=1.2): (3,2.5), (3,11.5), (9,3)
```

A `Shape` struct in `Sources/Pane/BranchIconShape.swift` (new file)
implements this. `PaneFooterBar.pathSegment` consumes it as
`BranchIconShape().stroke(...).overlay(circles)` or similar.

### State machine

```swift
enum BranchState {
    case clean        // no dirty, no diverge
    case dirty        // working tree has changes (staged or unstaged)
    case diverged     // ahead > 0 AND behind > 0
}

var color: Color {
    switch self {
    case .clean:    Color(red: 158/255, green: 227/255, blue: 125/255)
    case .dirty:    Color(red: 255/255, green: 209/255, blue: 102/255)
    case .diverged: Color(red: 255/255, green: 138/255, blue: 138/255)
    }
}
```

Computed from `GitInfo.Snapshot`: dirty wins over diverged if both apply
(treat dirty as the more actionable signal).

## Issue 8 — Git status refresh strategy

### Plan: FSEvents primary + 60s safety timer + app lifecycle hooks

Replace the unconditional 5s timer with an event-driven scheme, with a
slow safety net for cases where FSEvents misses (rare on local APFS,
real on network mounts).

### Watchers

For each unique cwd, locate its git dir:

- If `<cwd>/.git` is a directory → that's the git dir.
- If `<cwd>/.git` is a file → parse the `gitdir: <relative path>` line,
  resolve relative to cwd. (Worktree case.)
- If neither exists → not a repo, skip entirely (no timer, no FSEvents).

Within the resolved git dir, watch:

- `HEAD` — branch checkouts.
- `index` — staging changes (dirty toggles).
- `refs/heads/` — local commits.
- `refs/remotes/` — fetches / push reflections.
- `packed-refs` — packing refs.
- `MERGE_HEAD`, `REBASE_HEAD`, `CHERRY_PICK_HEAD` — in-progress ops.
- `FETCH_HEAD` — last fetch metadata.

Watch the resolved git dir with `kFSEventStreamCreateFlagFileEvents` so
we get per-file events. FSEvents on macOS is recursive by default; we
filter handlers by the leaf path matching the list above so we don't
churn on every object file inside `objects/`.

We deliberately do **not** watch `<cwd>` itself for unstaged file
edits. The cost (events from `node_modules/`, build dirs, etc.) isn't
worth it. Unstaged edits surface via:
- the 60s safety refresh, or
- the app-becomes-active refresh — which is when the user is actually
  about to look at the chip.

The user perception cost is small: edit-then-glance-at-footer-immediately
might show stale "clean" state for up to 60s, but as soon as they tab
back to the app from elsewhere it refreshes.

### Refresh trigger

A debounced refresh per cwd:

- On any FSEvent above → schedule refresh after 250ms (cancel + reset
  if more events arrive within the window).
- On 60s safety timer tick → refresh if no FSEvent has fired in the
  last 60s for this cwd.
- On `applicationDidBecomeActive` → refresh all currently-active
  workspace cwds immediately.
- On new cwd registration (first call to `snapshot(for:)`) → refresh
  immediately.

### Refresh implementation

Spawn the three git commands in parallel via `async let`:

```swift
async let branch = git(["rev-parse", "--abbrev-ref", "HEAD"])
async let porcelain = git(["status", "--porcelain", "--untracked-files=no",
                            "--no-optional-locks"])
async let aheadBehind = git(["rev-list", "--left-right", "--count",
                              "@{u}...HEAD"])
let snap = Snapshot.parse(branch: await branch,
                          porcelain: await porcelain,
                          aheadBehind: await aheadBehind)
```

Wall time = max of the three subprocess invocations (~30ms typical).

### Snapshot shape

```swift
struct Snapshot: Equatable {
    var branch: String?
    var isDirty: Bool
    var ahead: Int      // 0 if no upstream or no diff
    var behind: Int     // 0 if no upstream or no diff
    var hasUpstream: Bool
    var isRepo: Bool

    var state: BranchState {
        if isDirty { return .dirty }
        if hasUpstream && ahead > 0 && behind > 0 { return .diverged }
        return .clean
    }
}
```

`hasUpstream` is true iff the `rev-list` invocation succeeded (non-zero
exit means no `@{u}` configured — common for local-only branches).

### App lifecycle

Track `NSApp.isActive` via a `NSApplication.didBecomeActiveNotification`
/ `willResignActiveNotification` pair. While inactive:

- Stop the 60s safety timer.
- Drop FSEvents subscriptions? **No** — the event stream is cheap when
  idle (kernel-driven, no work until something fires). Keep it running
  so we have fresh state the moment the app foregrounds.
- On `didBecomeActive`: trigger a refresh for all active cwds, then
  resume the 60s safety timer.

### Tests

- `Snapshot.parse(...)` from raw git command output: clean, dirty, ahead-only,
  behind-only, diverged, no-upstream, detached HEAD, non-repo cwd.
- `BranchState` derivation from a Snapshot.
- `GitInfo` integration tests using a temp-dir git repo:
  - new cwd → triggers refresh → snapshot populated within 100ms.
  - touch a tracked file → debounce window fires → snapshot flips dirty.
  - simulate `git commit` (move HEAD ref) → ahead count increments.

## File-by-file change list

| File                                                | Change                                       |
| --------------------------------------------------- | -------------------------------------------- |
| `Sources/Context/Streaming/ClaudeTranscriptScanner.swift` | Emit content events on assistant/user lines; bootstrap reads whole file |
| `Sources/Context/State/ContextInventoryStore.swift` | Replace `[1m]`-substring rule with family/version lookup; helper `defaultContextWindow(forModelId:)` |
| `Sources/Pane/ContextPopover/ContextPopoverContent.swift` | Restyle header + body; remove cyan top line; add stacked bar + ticks; sparse-state copy update |
| `Sources/Pane/ContextPopover/CategoryList.swift`    | Restyle category rows (left-edge swatch); restyle children (no swatch, indented) |
| `Sources/Pane/PaneFooterBar.swift`                  | Popover size frame (320 × 200~460), slide-up transition; new path tap → copy + toast; new branch chip with icon + state color + copy + toast |
| `Sources/Pane/BranchIconShape.swift`                | NEW — `Shape` for the Powerline-style branch glyph |
| `Sources/Pane/CopiedToast.swift`                    | NEW — small reusable toast view used by path & branch |
| `Sources/Pane/GitInfo.swift`                        | Replace timer with FSEvents + debounce + safety timer + lifecycle hooks; extend Snapshot with ahead/behind/hasUpstream/state |
| `Sources/App/AppModel.swift`                        | `AttentionDecision.compute` rename param; `handlePaneTaskFinished` / `handleDesktopNotification` compute `paneIsVisible`; wire `didBecomeActive` / `willResignActive` to GitInfo |
| `Sources/Pane/PaneTree.swift`                       | Add `contains(_ paneId: UUID) -> Bool` helper |
| `Tests/AppTests/AttentionDecisionTests.swift`       | Cover new four-quadrant matrix (existing file likely; extend) |
| `Tests/AppTests/AttentionVisibilityTests.swift`     | Split-pane integration test (new file)        |
| `Tests/ContextTests/ContextWindowDefaultTests.swift` | Test `defaultContextWindow` mapping           |
| `Tests/PaneTests/GitInfoTests.swift`                | Snapshot.parse cases; BranchState derivation; integration tests with a temp-repo |

Estimated diff size: ~900 LOC (popover restyle + scanner extension +
GitInfo rewrite are the bulk).

## Open questions

None at design-review time. Implementation may surface SwiftUI
animation quirks (Issue 4 fallback path) and FSEvents path-resolution
edge cases on worktrees; both will be resolved inline without re-spec.
