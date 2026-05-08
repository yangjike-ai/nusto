# Sidebar Workspace Pane Sub-Items — Design

**Date:** 2026-05-08
**Status:** Approved (brainstorm complete; pending plan)
**Extends:** the workspace-row + AI-subtitle structure shipped in `feat/web-browser-pane` and refined by `feat/browser-binding-icon`.

## Problem

The sidebar today shows one row per workspace plus a sub-row for each *AI* pane (`Sources/Sidebar/AISubtitleRow.swift`, fed by `Workspace.aiSessions(using:)`). Plain shell panes and browser panes are invisible from the sidebar — to see what a workspace contains, you have to switch to it. With the user mixing AI sessions, `zsh` panes, and browser panes inside one workspace, this hides too much.

The user wants drill-down visibility for *every* pane, not only AI panes — and called out specifically that the icon style for terminal vs. browser sub-items needs explicit design treatment so the sidebar doesn't turn into noise.

## Goals

- Render every leaf pane (AI / plain terminal / browser) of every workspace as a sub-row beneath its workspace row.
- Keep the existing AI sub-row behavior (click-to-focus, ⌘+click reveal, busy spinner, attention dot, hue-aware visuals) **bit-for-bit** intact.
- Add a per-workspace fold control so users with many panes per workspace can collapse a workspace's children.
- Give plain-terminal and browser sub-rows visual treatment consistent with the existing AI sub-row layout (same indentation, same row height, same hover semantics) but distinct enough that pane type is identifiable at a glance.

## Non-Goals

- No changes to pane-tree layout, `WorkspaceController` spawn logic, or `PaneAIRegistry` pane lifecycle.
- No new keyboard shortcuts.
- No drag-to-reorder of sub-items inside a workspace.
- No close/rename/spawn affordance on sub-rows themselves — pane closure remains in the pane footer; pane spawning remains in the workspace context menu.
- No "loading" indicator for browser sub-rows. WebView already renders its own progress bar.
- No status indicator (busy / attention) for plain terminal sub-rows. The user explicitly preferred sidebar quiet over command-line busy tracking.

## Design

### 1. Decision summary

The product shape was settled in brainstorming. Recorded here so the plan / implementer doesn't need to re-derive it:

| Topic | Decision |
|---|---|
| Scope | All leaf panes (AI + plain terminal + browser) appear as sub-rows. |
| Folding | Default expanded; chevron on workspace row toggles; state persisted per-workspace. |
| Row primary text | Browser → URL host (e.g. `github.com`). Terminal → cwd with `~` substitution (matches AI rows). |
| Ordering | Pane-tree leaf order (left → right). Same as `aiSessions(using:)` today. |
| Active indicator | Cyan capsule remains on the workspace row. Focused pane sub-row gets a soft cyan-tinted background (`rgba(108,208,232,0.08)`); only renders when its workspace is the active workspace. |
| Sub-row interactions | Plain click focuses pane; ⌘+click triggers a per-kind side effect. No hover button, no context menu. |
| Status indicators | Spinner / red dot remain AI-only. Terminal & browser sub-rows have an empty trailing slot. |
| Icon style | No-chip line glyph at 14×14, stroke 1.2, color `Palette.subtleText` (matches the muted text). Static — only the row's text color brightens on hover, mirroring how `AIIcon` is fixed-color today. AI rows keep their existing brand chip. |
| Terminal glyph | macOS Terminal.app silhouette: rounded window, three "traffic light" dots, `>` prompt + cursor underline. |
| Browser glyph | `globe` — circle + horizontal equator + two vertical longitude curves. |
| ⌘+click behavior | Terminal → reveal cwd in Finder (matches AI row). Browser → copy URL to system pasteboard. AI → unchanged (reveal cwd). No-op when the relevant data is missing. |

### 2. Architecture

```
SidebarController
  ├─ collapsedWorkspaces: Set<UUID>            ← NEW; persisted via UserDefaults
  ├─ isCollapsed(_ id: UUID) -> Bool           ← NEW
  ├─ toggleCollapsed(_ id: UUID)               ← NEW
  └─ purgeCollapsedEntry(_ id: UUID)           ← NEW; called when workspace closes

SidebarShell
  └─ WorkspaceTabRow                            ← chevron added; isCollapsed wired from controller
       ├─ tabRow                                ← unchanged: rename + capsule + context menu
       └─ if !isCollapsed:
            ForEach(workspace.paneItems(...))   ← NEW source; replaces aiSessions(using:)
                 └─ PaneSubItemRow              ← AISubtitleRow renamed + branched on pane.kind / aiKind
```

Workspace gains a single new method, `paneItems(using:)`, that returns every leaf as a `PaneItem` (carrying `pane`, optional `aiKind`, optional `cwd`). Existing `aiSessions(using:)` is kept until `AppModel.swift:750` (the active-workspace AI count) is migrated, then deleted in this same PR.

### 3. `Workspace.paneItems(using:)`

```swift
struct PaneItem: Identifiable, Equatable {
    let pane: Pane
    /// Non-nil only for terminal panes that the registry has classified
    /// as an AI session OR whose `pane.aiKind` was seeded at spawn time.
    /// Browser panes are always nil here.
    let aiKind: AIKind?
    let cwd: String?
    var id: UUID { pane.id }
}

@MainActor
func paneItems(using registry: PaneAIRegistry = .shared) -> [PaneItem] {
    var out: [PaneItem] = []
    Self.walkLeaves(node: paneTree.root) { pane in
        let ai = pane.kind == .terminal ? registry.aiKind(for: pane) : nil
        let cwd = registry.cwd(for: pane)
        out.append(PaneItem(pane: pane, aiKind: ai, cwd: cwd))
    }
    return out
}
```

`walkLeaves` is the existing private helper. The new method's traversal order is identical to `aiSessions(using:)`, which existing tests already rely on; reuse the same helper and order.

### 4. `PaneSubItemRow` (evolved from `AISubtitleRow`)

`Sources/Sidebar/AISubtitleRow.swift` is renamed to `PaneSubItemRow.swift`. The view's outer scaffold (HStack, padding, hover/⌘ tracking, `.onTapGesture`, `.help`) is preserved verbatim. Three branches inside it select the icon, primary text, and ⌘+click side effect:

```swift
struct PaneSubItemRow: View {
    let pane: Pane
    let aiKind: AIKind?
    let cwd: String?
    let isFocused: Bool         // NEW — drives focused-bg
    let isBusy: Bool            // unchanged; AI-only rendering
    let hasAttention: Bool      // unchanged; AI-only rendering
    let reduceMotion: Bool
    var onFocus: () -> Void = {}
    // ...
}
```

Branching:

| `(pane.kind, aiKind)` | Icon | Primary text | ⌘+click |
|---|---|---|---|
| `(.terminal, .some(_))` | `AIIcon(kind: aiKind!)` | `displayPath(cwd) ?? aiKind!.displayName` | reveal `cwd` in Finder |
| `(.terminal, .none)` | `TerminalGlyph()` | `displayPath(cwd) ?? "Terminal"` | reveal `cwd` in Finder |
| `(.browser, _)` | `BrowserGlyph()` | `URL(string: pane.browser?.url ?? "")?.host ?? pane.title` | copy `pane.browser?.url` to `NSPasteboard.general` |

`displayPath` is the existing `~`-substitution helper.

The trailing `statusGlyph` (spinner / red dot) renders only when `aiKind != nil`. For non-AI rows the slot collapses to zero width.

The `focused-bg` background is a new layer behind `rowBackground`:

```swift
@ViewBuilder
private var rowBackground: some View {
    if isFocused {
        Rectangle().fill(Color(red: 108/255, green: 208/255, blue: 232/255).opacity(0.08))
    } else if isHovered && commandHeld {
        // existing branch
    } else if isHovered {
        // existing branch
    } else {
        Rectangle().fill(Color.clear)
    }
}
```

`isFocused` is mutually exclusive with the ⌘-hover branch by ordering — focused rows that the user happens to be ⌘-hovering still read as focused.

### 5. New shape files

Create `Sources/Sidebar/PaneTypeGlyphs.swift` (paralleling `AIIconGlyphs.swift`) with two `Shape` types:

- `TerminalGlyph` — designed at 14×14:
  - rounded rectangle window: `(0.6, 2)` to `(13.4, 12)`, corner radius 1.6, stroke 1.2
  - title bar separator: horizontal line at y=4.4
  - three "traffic light" dots filled at `(2.4, 3.1)`, `(4.0, 3.1)`, `(5.6, 3.1)`, radius 0.5
  - prompt chevron: `M 2.6 7.4 L 4.2 8.8 L 2.6 10.2`, stroke 1.1, lineCap round
- `BrowserGlyph` — designed at 14×14:
  - outer circle at `(7, 7)`, radius 6, stroke 1.2
  - equator: horizontal line `(1, 7)` → `(13, 7)`, stroke 1.1
  - meridians: two quadratic curves through `(7, 1)` → `(7, 13)`, control points at x=4.5 and x=9.5

Both render with `currentColor` so the parent can drive the tint via `foregroundColor(Palette.subtleText)`. Hover state on `PaneSubItemRow` is purely background- and text-color-driven; the glyph color stays fixed (consistent with `AIIcon`'s current behavior).

### 6. `WorkspaceTabRow` — chevron + folding

The `tabRow` HStack gains a leading button:

```swift
HStack(spacing: 4) {
    Button(action: onToggleCollapse) {
        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
            .font(.system(size: 9, weight: .semibold))
            .foregroundColor(Palette.subtleText.opacity(0.6))
            .frame(width: 12, height: 12)
    }
    .buttonStyle(.plain)
    .opacity(leafCount > 1 ? 1 : 0)        // single-pane workspaces hide the chevron
    .allowsHitTesting(leafCount > 1)        // ...and ignore clicks
    // ... existing title content
}
```

`leafCount` is computed from the workspace's pane tree. Add a small helper next to `aiSessions(using:)`:

```swift
extension Workspace {
    var leafCount: Int {
        var n = 0
        Self.walkLeaves(node: paneTree.root) { _ in n += 1 }
        return n
    }
}
```

Two new inputs to `WorkspaceTabRow`:

```swift
let isCollapsed: Bool
let onToggleCollapse: () -> Void
```

Wired in `SidebarShell` from the new `SidebarController` API. The existing `onTapGesture` on the workspace row stays unchanged — the chevron has its own button hit area.

**Layout shift.** The chevron displaces the workspace title text ~16pt to the right (12pt chevron width + 4pt gap). To keep the visual hierarchy "workspace title > sub-row text" intact, `PaneSubItemRow`'s leading padding bumps from the existing `30` to `38`. The trailing edge stays at `12`. This is the only padding number to revise.

The pane-list `ForEach` is gated on `!isCollapsed`. SwiftUI handles enter/exit transitions automatically; no animation tuning is needed for v1.

### 7. `SidebarController` — fold-state persistence

```swift
@Published private(set) var collapsedWorkspaces: Set<UUID>

private static let collapsedKey = "nusto.sidebar.collapsedWorkspaces"

func isCollapsed(_ id: UUID) -> Bool { collapsedWorkspaces.contains(id) }

func toggleCollapsed(_ id: UUID) {
    if collapsedWorkspaces.contains(id) { collapsedWorkspaces.remove(id) }
    else { collapsedWorkspaces.insert(id) }
    persistCollapsed()
}

func purgeCollapsedEntry(_ id: UUID) {
    guard collapsedWorkspaces.contains(id) else { return }
    collapsedWorkspaces.remove(id)
    persistCollapsed()
}

private func persistCollapsed() {
    UserDefaults.standard.set(
        collapsedWorkspaces.map { $0.uuidString }.sorted(),
        forKey: Self.collapsedKey
    )
}

private static func loadCollapsed() -> Set<UUID> {
    guard let raw = UserDefaults.standard.array(forKey: collapsedKey) as? [String] else {
        return []
    }
    return Set(raw.compactMap(UUID.init(uuidString:)))
}
```

`AppModel.requestCloseWorkspace` (and any other workspace-removal path) calls `controller.purgeCollapsedEntry(_:)` after the workspace is removed so stale UUIDs don't accumulate in `UserDefaults`.

### 8. Edge cases

| Case | Behavior |
|---|---|
| Workspace with one leaf pane | Chevron is rendered as `opacity(0)` placeholder; not visible, not clickable. Sub-row still renders (one row beneath). |
| Browser pane with empty / malformed URL | `URL(string:)?.host` returns nil → fall back to `pane.title` (defaults to `"Browser"`). |
| Terminal pane with nil cwd | Display `pane.title` (defaults to `"Terminal"`). Matches AI row's existing fallback to `kind.displayName`. |
| ⌘+click on browser with empty URL | No-op. No alert, no log. |
| ⌘+click on terminal with nil cwd | No-op. Same as the existing AI-row behavior. |
| Workspace closed while collapsed | `purgeCollapsedEntry` removes its UUID from `UserDefaults`. |
| `UserDefaults` value tampered | Decode failure returns empty set; no crash. |
| Pane closed | Existing `PaneAIRegistry.releasePaneData` clears AI state; `paneItems` walks the (now-smaller) tree on next render. No new code. |
| Focus moves between workspaces | `isFocused` for sub-rows is `(workspace.id == workspaces.activeId) && pane.id == workspace.paneTree.focusedPaneId`. Non-active workspaces never light a sub-row. |

## Testing strategy

The user's primary requirement is "保证现有功能不被影响". Two test groups:

### Regression — existing AI sub-row behavior

| Scenario | Verification |
|---|---|
| AI sub-row visual | claudeCode / codex / gemini / cursorAgent / aider / ghCopilot / continueDev — all 7 chips render pixel-equivalent to pre-refactor. Manual screenshot diff against `master` branch. |
| AI single click | Click → workspace activates if needed, `onFocusPane(pane.id)` fires, focus lands on pane. |
| AI ⌘+click reveal | cwd present → Finder selects path. cwd missing → no-op. |
| AI ⌘-hover affordance | Holding ⌘ while hovering shows the cyan vertical bar + faint cyan background (`AISubtitleRow`'s existing `commandHeld && isHovered` branch). |
| AI busy → spinner | `aiRegistry.setBusy(true, for:)` shows mini ProgressView in trailing slot. |
| AI busy → idle while unfocused → red dot | `attentionByPaneId` flag drives a red 6×6 circle in the trailing slot. Clicking the pane clears it. |
| `.help` tooltip | Hovering AI row shows the existing tooltip text (`Click to focus pane · ⌘+click to reveal in Finder: <cwd>`). |

Implementation tactic: when renaming `AISubtitleRow` → `PaneSubItemRow`, retain the entire ZStack / overlay / `.help` / `.onModifierKeysChanged` scaffold. Add the three branches *inside*, not around, the existing structure.

### New functionality

| Scenario | Verification |
|---|---|
| Plain-terminal sub-row renders | Spawn a `zsh` pane (no AI) → row shows `TerminalGlyph` + cwd (or `"Terminal"` when nil). |
| Browser sub-row renders | Spawn a browser pane on `https://github.com/foo/bar` → row shows `BrowserGlyph` + `github.com`. |
| Mixed-leaf ordering | Workspace with `[AI, terminal, browser, terminal]` panes left-to-right → sub-rows in same order. |
| Chevron hidden for single pane | Workspace with one pane → no chevron visible; row click still selects workspace. |
| Chevron toggles fold | Multi-pane workspace → click chevron → sub-rows hide; click again → return. Focus state preserved across toggle. |
| Fold persistence | Collapse workspace A → quit & relaunch app → A still collapsed. |
| Fold cleanup on close | Collapse workspace A → close A via context menu → relaunch → `UserDefaults` no longer contains A's UUID. |
| Focused-bg appears | Activate workspace A pane 2 → that sub-row gets the cyan tint. Activate workspace B → A's sub-row tint clears. |
| Terminal ⌘+click | Plain terminal sub-row ⌘+click → Finder selects cwd. |
| Browser ⌘+click | Browser sub-row ⌘+click → URL is on system pasteboard (verify with `pbpaste` or paste into another app). |
| Browser ⌘+click empty URL | Spawn browser pane with empty URL field → ⌘+click is no-op. |
| Workspace capsule unchanged | Active workspace still has the cyan capsule on its row; sub-rows do not have a capsule. |

### Unit tests

- `WorkspaceTests.testPaneItemsLeafOrder` — build a 4-leaf `PaneTree` (AI + plain term + browser + AI), verify `paneItems(using:)` order and `aiKind` classification.
- `WorkspaceTests.testPaneItemsBrowserHasNilAIKind` — browser pane never gets `aiKind` populated even if registry has stale data.
- `SidebarControllerTests.testCollapsedPersistRoundTrip` — toggle, re-instantiate, observe value preserved.
- `SidebarControllerTests.testCollapsedCleanupOnPurge` — collapse, purge, assert removed; re-instantiate, still removed.
- `SidebarControllerTests.testLoadCollapsedTolerantOfBadData` — write garbage strings into `UserDefaults` under the key, instantiate, expect empty set (not a crash).

UI-layer pieces (`PaneSubItemRow` branches, chevron, focused-bg) are validated via manual smoke test + screenshot diff. The project does not currently run SwiftUI snapshot tests; this design does not introduce that infra.

## Migration notes

- `AISubtitleRow.swift` → `PaneSubItemRow.swift`: rename file + type. Update the single import site (`WorkspaceTabRow.swift`).
- `Workspace.aiSessions(using:)`: keep until `AppModel.swift:750` migration in this PR. The replacement reads `paneItems(using:).filter { $0.aiKind != nil }.count`. After the migration, delete `aiSessions(using:)` and `AISessionInfo`.
- Existing `BrowserBindingButton` is unaffected (it lives in `Sources/Browser/`, not `Sources/Sidebar/`). The browser-glyph asset for the sub-row is intentionally separate from the binding-button glyph; conflating them would couple sidebar rendering to binding state, which is out of scope.

## Open questions

None outstanding. All product decisions were settled during brainstorming.
