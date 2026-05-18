# Sidebar Workspace/Tab UI Pass — Design

**Date:** 2026-05-18
**Status:** Design (ready for implementation plan)
**Owner:** quying

## Overview

A small but UX-significant pass over the workspace/tab UI. Four items bundled because they share the same files (`WorkspaceTabBar`, `WorkspaceTabRow`, `SidebarTabRow`, `TabRenameField`, `SidebarShell`):

1. **Tab bar leading inset.** Floating mode pushes the first tab 80pt from window-left to clear the traffic lights, but the traffic lights are in a separate visual row above the tab strip — the inset is visible empty space, not a clearance. Tighten it.
2. **Paste broken in rename field.** Pasting (⌘V) into `TabRenameField`'s SwiftUI `TextField(.plain)` doesn't insert text because `NSMenu.performKeyEquivalent` doesn't dispatch reliably in SwiftUI apps that declare a `Settings` Scene — the same root cause `GhosttyTerminalView.performKeyEquivalent` (`Sources/Terminal/GhosttyTerminalView.swift:312-339`) already documents. Wrap an `NSTextField` via `NSViewRepresentable` and override `performKeyEquivalent` to dispatch ⌘V/⌘X/⌘C/⌘A/⌘Z explicitly when first responder.
3. **Tab name vs workspace name confusion.** Renaming a single-tab workspace's tab in the top bar doesn't update the sidebar. Today this is a model gap (two independent name fields, sidebar hides the tab row when count == 1). After the redesign (item 4) the sidebar shows the tab name directly, so the confusion disappears without auto-syncing.
4. **Sidebar workspace/tab visual hierarchy.** Three rows of similar weight (workspace row → tab row → pane row) make it hard to tell what's clickable and easy to misclick. Collapse to two visual classes: workspace becomes a small section header, the active tab + its panes merge into one highlighted "active block", inactive tabs stay as normal rows. Validated via visual companion mockup `.superpowers/brainstorm/98952-1779095052/content/sidebar-option-c-detailed.html`.

## Goals

- **I1.** Floating-mode tab bar's first cell sits flush against window-left with only the minimum padding needed to clear traffic lights when they share the row, and zero padding when they don't.
- **I2.** ⌘V (and the Edit menu's Paste) insert clipboard text into the tab rename field. Cut/copy/select-all keep working.
- **I3.** A user renaming the only tab in a workspace via the top tab bar sees the new name reflected in the sidebar within one render frame. Workspace.name remains a separate, independently-renamable field.
- **I4.** Sidebar visual hierarchy reads as two clickable classes: tab (primary) and pane (secondary). Workspace name is a section label — non-clickable except for chevron toggle, double-click rename, and right-click menu.
- **I4.** Active tab + its panes are visually grouped into one rounded "active block" so users understand panes belong to a tab.
- **I4.** Both workspace headers and tab titles retain double-click-to-rename. Right-click menus remain the alternative entry point.

## Non-goals

- Drag-tab-into-sidebar-group flow (still v2, `tabGroups` data path stays but unused).
- Visual reskin of the top tab bar's tab cells, skirt geometry, or animation timing.
- Auto-syncing workspace.name to tab.name (or vice versa). They remain separate fields with separate rename paths.
- Removing the per-pane subrow rename action.
- Reworking pane icons, AIIcon chips, or attention-dot styling.
- Drag-to-reorder tabs within a workspace.
- Floating-mode sidebar / overlay behaviour beyond what items 1-4 require.

## Decisions

### I1 — Tab bar flush-left

| # | Decision | Rationale |
|---|---|---|
| I1.1 | `WorkspaceTabBar.floatingLeadingInset` drops from 80pt to 0pt. SwiftUI respects the window's safe-area inset (titlebar height) by default — no `ignoresSafeArea` is in play in `WindowRootView` (`MainWindowController.swift:130-154`) — so the tab strip already sits below the titlebar and never shares a horizontal row with the traffic lights. | The 80pt was guarding against an overlap that doesn't happen given the current window setup; it shows as visible dead space in floating mode (user's screenshot). |
| I1.2 | Pinned mode keeps its existing 0pt leading inset. | The sidebar is left of the tab bar; no change. |
| I1.3 | Update `WorkspaceTabBarLayoutTests` for the new inset constant; remove any test that exercised "leadingInset > 0 in floating mode". | Test currently asserts the 80pt value. |
| I1.4 | If, post-change, the first tab visually crowds the window's rounded-corner edge in floating mode, add a minimal cosmetic pad (≤ 4pt) — decide visually during implementation rather than guessing now. | Avoid premature precision. |

### I2 — Paste in rename field

| # | Decision | Rationale |
|---|---|---|
| I2.1 | Replace SwiftUI `TextField` in `TabRenameField` with a `NSViewRepresentable<NustoRenameTextField>` wrapper, where `NustoRenameTextField` is an `NSTextField` subclass. | SwiftUI's plain `TextField` inside a Settings-Scene SwiftUI app doesn't get ⌘V dispatched to it because `NSMenu.performKeyEquivalent` returns false up the chain — see `GhosttyTerminalView` comment. Owning the NSTextField subclass lets us mirror Ghostty's workaround. |
| I2.2 | The wrapper exposes: `text: Binding<String>`, `onCommit: () -> Void`, `onCancel: () -> Void`, `becomeFirstResponderOnAppear: Bool`. Internally it uses a Coordinator as `NSTextFieldDelegate` to bridge `controlTextDidChange`, `controlTextDidEndEditing`, and the Esc key (via `control(_:textView:doCommandBy:)` watching `cancelOperation(_:)`). | Standard NSTextField bridging. |
| I2.3 | `NustoRenameTextField` overrides `performKeyEquivalent(with:)` to detect ⌘V/⌘X/⌘C/⌘A/⌘Z when `window?.firstResponder === self.currentEditor()` and forward to the field editor: `currentEditor()?.paste(_:)` / `.cut(_:)` / `.copy(_:)` / `.selectAll(_:)`. ⌘Z is left to the responder chain (the field editor handles its own undo manager). Pattern mirrors `Sources/Terminal/GhosttyTerminalView.swift:320-339`. | Without this override the menu's key equivalent dispatch fails and the event falls through unhandled. |
| I2.4 | Existing `WorkspaceTabRenameVM` stays unchanged. The wrapper drives `vm.draft` via the binding and calls `vm.commit()` / `vm.cancel()` exactly as the SwiftUI version did. | Tests against the VM keep passing without modification. |
| I2.5 | Visual styling (background pill, cyan stroke, white text, padding) wraps the NSTextField with SwiftUI modifiers as before. The NSTextField itself uses `.bordered = false`, `.drawsBackground = false`, `.focusRingType = .none`, `.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)`. | Matches the previous appearance. |
| I2.6 | Smoke check: after the change, ⌘V, ⌘X, ⌘C, ⌘A all work in the rename field via the global keyboard shortcut while the field has focus. | Confirms `performKeyEquivalent` override is wired correctly. |

### I3 — Name model clarification

| # | Decision | Rationale |
|---|---|---|
| I3.1 | `Workspace.name` and `Tab.name` remain independent fields, both independently renamable. No auto-sync. | The user's mental model: workspace = group, tab = work unit. Forcing sync would conflate them. |
| I3.2 | The user-visible confusion in the original bug report comes from the sidebar hiding the tab row when `ws.tabs.count == 1`. The redesign in I4 always renders a tab row (inside the active block) regardless of count, so the renamed tab name is visible in the sidebar immediately. | I4 dissolves the symptom without a model change. |
| I3.3 | Onboarding (when a workspace is created via the sidebar "+ 新工作区" button) keeps initialising `tab.name` to the cwd-derived default. The user only sees divergence after they rename one of them — at which point we trust the user's intent. | Status quo. |

### I4 — Sidebar visual hierarchy

| # | Decision | Rationale |
|---|---|---|
| I4.1 | `WorkspaceTabRow` (the heavy "workspace row" with cyan accent + 34pt min height) is replaced by a **`WorkspaceSectionHeader`** view: uppercase mono-ish label, 9.5pt heavy, letter-spacing 1.4, color `#6e7592`, with a chevron prefix and a hairline divider filling remaining width. Mirrors `SidebarTabGroupHeader`'s visual idiom. | Reduces workspace's visual weight to "label", freeing tab to be the primary row. |
| I4.2 | The new section header supports: single-click on label → no-op; double-click on label → enter rename (label area swaps to `TabRenameField`); click on chevron → toggle collapse; right-click → rename / new tab / close workspace / new browser pane. | Keep the existing actions; relocate them onto a quieter visual. |
| I4.3 | The active tab (one per workspace, regardless of `ws.tabs.count`) renders inside an **`SidebarActiveTabBlock`** — one rounded-8pt rectangle containing: the tab title row + all `PaneSubItemRow`s of that tab. Subtle highlighted background. | This is the "merged block" from Option C. Visually groups the tab with its panes. |
| I4.4 | Within the active block: cyan accent bar (3pt × tall, left-anchored) + brighter background (`rgba(82,210,255,0.07)`) when the workspace is the **globally active** workspace. Otherwise (locally active in an inactive workspace): no accent, lighter neutral background (`rgba(255,255,255,0.025)`). | Today only the globally active workspace's content matters most; making other workspaces' active tabs visible but quiet is a known good pattern. |
| I4.5 | Inactive tabs (tabs other than the active one within a workspace) render as a slimmer **`SidebarInactiveTabRow`** — 12pt font, 6pt vertical pad, no background unless hovered. Attention dot + name + ⌘N badge. Single-click activates the tab; double-click renames; right-click menu = rename / close. | Visual weight: between the section header (lightest) and the active block (heaviest). |
| I4.6 | `PaneSubItemRow` is moved physically inside the active block layout, with the same content as today but: leading padding drops from 38pt to 28pt (the block's own 10pt margin contributes the rest), and the focused-bottom underline stays. | Re-uses all current AI chip / busy spinner / attention dot / hover-close logic. |
| I4.7 | "Collapsed" workspaces (chevron ▸) still show only the section header. Attention bubble appears at the end of the header when any pane inside has unread output. | Already mostly implemented in `SidebarTabGroupHeader`; reuse the same logic on `WorkspaceSectionHeader`. |
| I4.8 | "Empty" workspaces (no active tab / paneTree empty) show a small italic placeholder row inside where the active block would go: "空 workspace · 点击「+」新建 tab". | Today an empty workspace renders nothing in the sidebar; users get no feedback. |
| I4.9 | Sidebar drop-target (drag workspace to reorder) stays on the section header, carrying the workspace UUID as before. | No drag UX changes. |
| I4.10 | Persisted state: `controller.isCollapsed(ws.id)` keeps driving the chevron. No new persisted state. | Status quo. |

## Architecture

```
SidebarShell
├── SECTION: "SPACES" + pin button (unchanged)
└── ScrollView
    ├── for each workspace:
    │   ├── WorkspaceSectionHeader(ws)          ← was WorkspaceTabRow
    │   │   - uppercase label, hairline, chevron
    │   │   - double-click → rename label inline
    │   │   - right-click → workspace menu
    │   │   - .draggable(workspace.id)
    │   └── if !collapsed:
    │       └── for each tab in ws.tabs:
    │           ├── if tab.id == ws.activeTabId:
    │           │   └── SidebarActiveTabBlock(ws, tab)        ← new
    │           │       ├── tab title row (rename target)
    │           │       └── for each pane in tab.paneItems:
    │           │           └── PaneSubItemRow (existing, reskinned padding)
    │           └── else:
    │               └── SidebarInactiveTabRow(tab)             ← was SidebarTabRow
    └── NewSpaceButton (unchanged)
```

## Component contracts

### `WorkspaceSectionHeader`

- **Inputs:** `workspace: Workspace`, `isCollapsed: Bool`, `hasAttention: Bool` (true iff collapsed AND any pane inside has attention), `reduceMotion: Bool`.
- **Callbacks:** `onToggleCollapse`, `onRename(newName: String)`, `onClose`, `onNewBrowserPane`, `onRequestRename` (for right-click menu).
- **Internal state:** `@StateObject WorkspaceTabRenameVM` (existing), `lastTapAt` for double-tap detection.
- **Render:** chevron · uppercase label (or `TabRenameField` while editing) · hairline · optional attention bubble.

### `SidebarInactiveTabRow`

- **Inputs:** `workspaceId`, `tab`, `hasAttention`, `shortcutLabel: String?` (e.g. "⌘1").
- **Callbacks:** `onActivate`, `onClose`, `onRename`.
- **Internal state:** `@StateObject WorkspaceTabRenameVM`, `hovering`, `lastTapAt`.
- **Render:** small attention dot · tab name (or rename field) · ⌘N badge · hover close ×.

### `SidebarActiveTabBlock`

- **Inputs:** `workspace`, `tab`, `paneItems: [WorkspacePaneItem]`, `isGloballyActive: Bool`, `aiRegistry: PaneAIRegistry`, `reduceMotion: Bool`.
- **Callbacks:** `onRenameTab`, `onFocusPane(UUID)`, `onClosePane(UUID)`, `onCloseTab`, `onRevealCwd`, `onCopyURL`.
- **Internal state:** `@StateObject WorkspaceTabRenameVM` for the title row.
- **Render:** rounded-8pt container with conditional cyan accent + background → vstack(tab title row, pane subrows).

### `WorkspaceTabBar` (top bar)

- Only `floatingLeadingInset` changes; structurally unchanged.

### `TabRenameField`

- Internals rewritten as `NSViewRepresentable<NSTextField>` wrapper. Public surface unchanged (`vm: WorkspaceTabRenameVM`, `onCommit: (String) -> Void`).

## Data flow

```
User double-clicks workspace section header label
  → WorkspaceSectionHeader.handleTap() arms via lastTapAt
  → second click within 0.45s → renameVM.startEditing(workspace.name)
  → label area renders TabRenameField (NSTextField bridge)
  → user types / pastes; ⌘V routes via responder chain to NSTextField
  → Enter → onCommit(newName) → SidebarShell → WorkspaceController.rename(id:, to:)
  → @Published mutation → SwiftUI re-renders header with new name
```

```
User single-clicks an inactive tab in sidebar
  → SidebarInactiveTabRow.onActivate
  → WorkspaceController.activateTab(tabId:, in: ws.id)
  → @Published mutation flips ws.activeTabId
  → SidebarShell re-renders: that tab is now the active block, previous active tab is now an inactive row
  → top WorkspaceTabBar mirrors via the same observed change
```

```
User renames a tab via top tab bar (existing flow, unchanged):
  → WorkspaceTabBar cell → renameVM → WorkspaceController.renameTab
  → @Published mutation
  → sidebar's SidebarActiveTabBlock title row + top tab bar both update from same source
  → I3 fixed transitively
```

## Edge cases

| Scenario | Behaviour |
|---|---|
| Workspace has 1 tab, user renames the tab in top tab bar | Sidebar's active block title updates immediately. Workspace section header stays at its (different) name. |
| Workspace has 0 tabs / activeTab.paneTree.isEmpty | Active block renders the italic placeholder row. No pane subrows. |
| User clicks chevron while renaming the label | Click on chevron prioritises collapse; renaming exits with cancel (no commit). |
| User clicks empty space while renaming | Field commits on focus loss (existing behaviour via `controlTextDidEndEditing`). |
| Globally active workspace's active tab also has attention | Attention dot is rendered on the pane chip inside the block, not on the tab title row. Tab title gets no extra dot. |
| Locally active tab has attention | Same — dot lives on pane chip inside the (locally-active) block. |
| Workspace is collapsed AND contains tabs with attention | Section header shows the trailing bubble; nothing else renders. |
| Workspace has many tabs (≥10) | Section header + ≥10 inactive rows + 1 active block. ⌘N badge omits for index ≥ 9 (existing rule). |
| Drag a workspace section header to reorder | Drag preview uses the workspace name (existing `WorkspaceDragPreview`). |

## Files touched

- `Sources/Sidebar/SidebarShell.swift` — render path: replace `WorkspaceTabRow` + ad-hoc tab rendering with new components.
- `Sources/Sidebar/WorkspaceTabRow.swift` — **delete** (replaced by `WorkspaceSectionHeader`).
- `Sources/Sidebar/WorkspaceSectionHeader.swift` — **new**.
- `Sources/Sidebar/SidebarTabRow.swift` — rename to `SidebarInactiveTabRow.swift` and reduce content (no longer needs to handle "the only tab" case since active block handles it).
- `Sources/Sidebar/SidebarActiveTabBlock.swift` — **new**.
- `Sources/Sidebar/PaneSubItemRow.swift` — padding tweak only (leading 38 → 28).
- `Sources/Sidebar/TabRenameField.swift` — replace `TextField` with `NSViewRepresentable<NSTextField>`.
- `Sources/Workspace/UI/WorkspaceTabBar.swift` — adjust `floatingLeadingInset` policy.
- `Sources/App/ContentView.swift` — re-evaluate `workspaceArea` insets if the tab-bar inset change affects pane card left edge.
- `Tests/SidebarTests/` — add tests for the new component split; update `WorkspaceTabRenameTests` if VM contract changes (it shouldn't).
- `Tests/WorkspaceTests/WorkspaceTabBarLayoutTests.swift` — update inset assertions.

## Localization

- Existing strings reused: `sidebar.workspace.menu.rename`, `sidebar.workspace.menu.newBrowserPane`, `sidebar.workspace.menu.close`.
- New string: `sidebar.workspace.emptyHint` ("空 workspace · 点击「+」新建 tab" / "Empty workspace · click + to add a tab").
- No other new strings.

## Testing

- `WorkspaceSectionHeaderTests` — collapse toggle, attention bubble visibility under collapsed+childAttention.
- `SidebarActiveTabBlockTests` — global vs local accent decision, empty tab placeholder branch, paneItems propagation.
- `SidebarInactiveTabRowTests` — rename gating (only on active? — for tab rows, requires single-click first then re-click = current rule).
- `TabRenameFieldPasteTests` — programmatic paste via `NSText.paste(_:)` updates the bound text (smoke test through the wrapper).
- `WorkspaceTabBarLayoutTests` — assert new inset value.

## Migration / rollout

- **No** persisted-state change. All visual.
- One PR, no flag — the redesign is pure presentation.
- Localizable.xcstrings gets one new entry for the empty-hint string.

## Open questions (resolve during implementation)

None at design time. If discovered:

- If `NSTextField` first-responder hookup behaves badly on macOS 13 (pre-Sonoma), gate the bridge to macOS 14+ and keep the SwiftUI fallback for 13. Defer until reproduced.
- If `SidebarActiveTabBlock`'s background creates a visible "seam" against `PaneSubItemRow`'s hover background, drop pane-row hover background inside the block (rely on block-level hover only).

## Visual reference

Final approved mockup: `.superpowers/brainstorm/98952-1779095052/content/sidebar-option-c-detailed.html` (ephemeral; the spec text above is the source of truth from here on).
