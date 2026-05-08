# Browser Binding Icon Redesign — Design

**Date:** 2026-05-08
**Status:** Approved (brainstorm complete; pending plan)
**Replaces:** the left-edge `BindingSwatchOverlay` strip on terminal panes shipped in `feat/web-browser-pane`.

## Problem

The current per-session "binding swatch" — a 3pt × 24pt colored vertical bar drawn at the bottom-left of every AI terminal pane — has two flaws the user surfaced:

1. **Too tall.** At 24pt with a 4pt blur halo, the bar is essentially as tall as the footer row itself, drawing more attention than its informational weight justifies. It reads as a misplaced cursor rather than as a binding indicator.
2. **Always on.** It renders for every AI terminal regardless of whether a browser pane has been spawned, paid for, or even installed. Users who never touch the browser feature still see the strip on every claude/codex pane.

The same swatch concept also occupies a 3pt × 24pt slot on the left of `BrowserFooterBar`, with the visible bar drawn as a same-sized overlay. The user flagged this height as well.

## Goals

- Remove the always-on cursor-like strip from AI terminal footers.
- Replace it with an explicit, low-weight affordance — a globe icon at the right edge of the terminal footer — that both surfaces the binding state and acts as the click target to open / focus a browser pane.
- Shrink the corresponding indicator on browser-pane footers so it stops competing with the footer's primary content.
- Keep all underlying mechanics (`SessionHue`, `BrowserRegistry`, `WorkspaceController.spawnBrowserPane`, `OwnerContextMenu`, ⌘B, sidebar context menu) untouched. This is a presentation-layer change.

## Non-Goals

- No changes to MCP verb dispatching, JSON-RPC framing, or auto-spawn semantics.
- No new persistence fields on `Pane.BrowserState`.
- No new keyboard shortcut. ⌘B continues to spawn a browser pane near the focused pane.
- No redesign of the browser pane's URL bar, navigation buttons, or loading stripe.

## Design

### 1. Terminal footer — globe icon

In `Sources/Pane/PaneFooterBar.swift`'s `FooterRow`, append a divider + globe button after the existing `contextSegment`. The footer reading order becomes:

```
[chip] Model · effort │ ~/path on branch  …  CTX ████░ 36%  │  🌐
```

**Component:** A new `BrowserBindingButton` view rendered alongside the context segment:

- 16pt × 16pt hit area, content shape `Rectangle()` for predictable hover.
- 14pt SVG-style globe glyph drawn with `SF Symbols` (`globe`) or, if symbol parity is needed, a `Path`-built shape matching the Lucide globe (circle + horizontal line + vertical ellipse).
- Color resolves to the agent's session hue (`SessionHue.color(for: sessionId)`) when this terminal owns a browser pane, otherwise a neutral `Color(white: 0.81).opacity(0.55)`.
- Bonded state additionally applies `.shadow(color: hue.opacity(0.55), radius: 3)` for parity with the existing swatch's halo, only on the bonded path. Unbonded state has no shadow.
- Hover bumps unbonded color to `.opacity(0.9)`; bonded state is already vivid and stays the same on hover. Optional `.background(Color.white.opacity(0.06))` rounded fill on hover for hit-area feedback, matching the existing CTX pill.

**Visibility rule.** The button renders only when `PaneFooterBar` itself renders, i.e., when `aiRegistry.aiKindByPaneId[paneId]` is non-nil. Plain shell panes have no footer at all, so the question of icon visibility on shells does not arise.

**Tooltip (`.help`):**

- Unbonded: "Open browser pane".
- Bonded: "Focus bonded browser".

### 2. Click behavior

The button's primary tap delegates to a new `WorkspaceController.openOrFocusBondedBrowser(near: UUID)` method. The semantics, which match the **B** option from brainstorming:

1. **No bonded browser, workspace has none.** Call existing `spawnBrowserPane(near: paneId, owner: .agent(sessionId))`. Existing `splitRight` placement applies. Focus moves to the new pane.
2. **No bonded browser, workspace has at least one `.free` browser.** Pick the first free browser in left-to-right tree order; call `updatePaneBrowserOwner(paneId: browserId, owner: .agent(sessionId))`; focus that pane.
3. **Already bonded.** Resolve the bonded pane id (walk `paneTree.allPaneIds`, find the browser whose `browser.owner == .agent(sessionId)`); call `focusPane(_:in:)`. No new pane spawned.

The bond-target session id is `aiRegistry.aiSessionId(for: paneId)`. If — in the unusual case — no session id is available yet (a brand-new pane that hasn't received a session message), the button uses `paneId` as the fallback session id, matching `BindingSwatchOverlay`'s existing fallback.

### 3. Right-click menu

A `.contextMenu` on the globe button mirrors the existing `BrowserContextMenu` pattern but from the agent side. The menu items, presented in this order:

- **Focus bonded browser** — only when bonded; same as primary click.
- **Open new browser pane** — always; bypasses focus-existing logic and always spawns a fresh `.free` browser to the right (same workspace controller call as ⌘B with no bond).
- *(separator)*
- **Release binding** — only when bonded; calls `updatePaneBrowserOwner(paneId: bondedId, owner: .free)`.

### 4. Browser-pane footer — shorter swatch

In `Sources/Browser/BindingSwatchOverlay.swift`:

- For the `.browser` branch, change `footerHeight` from `24` to `12` and remove the `.shadow(...)` modifier. Width stays at `3pt`. The bar should be vertically centered within the footer — bump `footerBottomInset` from `6` to `12` (or whatever the actual footer height resolves to, minus 12, divided by 2 plus 6) so the swatch sits mid-footer rather than hugging the bottom edge.
- For the `.terminal` branch, the entire overlay is suppressed: return `EmptyView()` (or guard `resolvedSessionId` to nil for terminals). The terminal-side binding signal is now exclusively the globe icon.

Existing right-click hit-area logic in `BrowserFooterBar` (the 12pt-wide `Color.clear` slot with the `OwnerContextMenu`) is unchanged.

### 5. What stays untouched

- `⌘B` shortcut wiring (`Sources/Shortcuts/ShortcutHandler.swift`) — still spawns a `.free` browser near the focused pane.
- Sidebar's "spawn browser pane" item (`Sources/Sidebar/SidebarShell.swift`).
- `BrowserContextMenu` semantics (hand / release from the browser side).
- Session hue palette (`Sources/Browser/SessionHue.swift`).
- All MCP verbs, browser auto-spawn, JSON-RPC framing.
- `Pane.BrowserState` serialization shape — no new fields.

## Architecture Snapshot

```
PaneFooterBar.FooterRow
  └─ contextSegment
  └─ Text("│")               ← new divider matching the existing one
  └─ BrowserBindingButton    ← NEW
        ├─ ondle: workspaces.openOrFocusBondedBrowser(near: paneId)
        └─ contextMenu items: Focus / OpenNew / Release

WorkspaceController
  └─ openOrFocusBondedBrowser(near:)  ← NEW thin wrapper that dispatches
                                         to existing spawn / update / focus

BindingSwatchOverlay
  └─ resolvedSessionId
        ├─ .browser → unchanged
        └─ .terminal → returns nil (was: registry-derived sessionId)
  └─ footerHeight: 12 (was 24); shadow removed

BrowserFooterBar
  └─ unchanged (still holds the right-click hit zone for the swatch slot)
```

Three units, each with a focused responsibility:

- `BrowserBindingButton` — view; knows nothing about workspace mutation.
- `WorkspaceController.openOrFocusBondedBrowser` — controller method; state machine over the three cases above.
- `BindingSwatchOverlay` — pixel adjustments only; no behavior change.

## Visual Specs

| Element | Size | Color (unbonded) | Color (bonded) |
|---|---|---|---|
| Globe glyph | 14pt | `Color(white: 0.81).opacity(0.55)` | `SessionHue.color(for: sid)` |
| Globe hit area | 16pt × 16pt | `.clear` (rounded 3pt fill at 6% white on hover) | same |
| Bonded glow | — | none | `.shadow(color: hue.opacity(0.55), radius: 3)` |
| Browser-footer swatch | 3pt × 12pt, centered | — | `SessionHue.color(for: sid)` (no halo) |

Footer divider before the button reuses the existing `Text("│")` style: `Color(red: 58/255, green: 60/255, blue: 64/255)`.

## Testing

- **`WorkspaceControllerTests`** — extend with three new cases for `openOrFocusBondedBrowser`:
  - no browsers in workspace → spawns one and bonds it;
  - one `.free` browser → adopts and bonds;
  - one already-bonded browser → focus, pane count unchanged.
- **Visual smoke (manual, see plan):**
  - Plain AI terminal — globe icon present, gray, no swatch on left.
  - Bond a browser — globe colors switch to hue; browser-footer swatch is short and unobtrusive.
  - Right-click globe → menu items reflect bonded/unbonded state.
  - Release binding → globe goes gray.

No new persistence to test; serialization paths untouched.

## Risks

- **Hue contrast on dark/light themes.** `SessionHue` colors were tuned for the swatch's blurred halo. Without halo on the globe, lower-saturation hues may read as muddy. Mitigation: keep the per-session shadow on bonded state (small `radius: 3`), which preserves the visual signature.
- **Discoverability for first-time users.** The icon is small and tucked at the right edge. Mitigation: `.help` tooltips on hover; ⌘B and sidebar entry remain in place as alternative discovery paths.
- **Multiple `.free` browsers in a workspace** (case 2). The "first in left-to-right tree order" rule is opinionated. If users complain, a future iteration can switch to a popover (option C from brainstorm). Not in scope for this spec.
