# Ghostty Feature Integration — Design

**Date:** 2026-05-05
**Status:** Spec — pending plan
**Scope:** Wire ghostty's libghostty action callback and surface APIs into nusto, picking up 12 of 17 surveyed features. Refactor the existing red-dot / desktop-notification pipeline so ghostty becomes one source among several feeding a single attention state machine.

## Background

`Sources/Terminal/GhosttyApp.swift` currently routes only `GHOSTTY_ACTION_RENDER` from ghostty's runtime callback. Every other action — link clicks, mouse shape, secure input, key tables, search results, progress, child-exited, etc. — is silently dropped. The attention pipeline (busy/idle → red dot / banner) exists only as a claude-hook reader (`NustoClaudeEventListener` → `PaneAIRegistry.setBusy` → `AppModel.handlePaneTaskFinished` → `TaskCompletionNotifier`). Codex has no busy detection at all. This spec consolidates the missing protocol surface and the existing partial pipeline into a coherent whole.

## Goals

- Restore the ghostty terminal features that nusto's upper SwiftUI layer is currently swallowing.
- Unify the busy/attention/notification state machine across claude (existing hook), codex (new), and any program that emits OSC 9 (new via ghostty).
- Match nusto's calm visual system: cyan focus, amber for mode toggles, red only for attention, all bars share one baseline grid + one transition curve.
- Reuse existing UI components where they fit (`PaneAIRegistry`, `TaskCompletionNotifier`, `AIIcon` badge); do not introduce parallel state.

## Non-goals

- OSC 133 shell prompt integration (`COMMAND_FINISHED`).
- Color palette dynamic change (`COLOR_CHANGE`) — preserve nusto's static aesthetic.
- Bell-as-attention (`RING_BELL`).
- Window/pane title from program (`SET_TITLE` / `SET_TAB_TITLE` / `PROMPT_TITLE`).
- Renderer health degradation indicator (`RENDERER_HEALTH`).
- QuickLook on selected file paths.
- Quick Terminal, Command Palette, Global Keybinds (overlapping with existing nusto features).
- Replacing user's `~/.config/ghostty/config` — that file remains the source of truth for keybinds, fonts, palette.

## Architecture: Shared Action Dispatch

Most in-scope features depend on a working `ghostty_action_s` → pane router. Today `GhosttyApp.handle(action:target:)` is a stub. The new shape:

1. **Surface → Pane lookup.** `ghostty_target_s` carries either an app target or a surface pointer. For surface-targeted actions, look up the owning pane via `TerminalSurfaceRegistry` (already exists) → `PaneTerminalRegistry`. All in-scope action-driven features are surface-targeted.
2. **Per-action case** in a switch, each producing one of three side effects:
   - Mutate registry state (`PaneAIRegistry`, new `PaneRuntimeRegistry` for non-attention pane state if needed).
   - Call back into AppModel (e.g. desktop notifications, URL opening).
   - Update the AppKit hosting view (`GhosttyTerminalView`) directly via the surface's pane reference.
3. **Tick driver.** `ghostty_app_tick` is already wired through `wakeup_cb`. Action callbacks fire from inside `ghostty_app_tick`, on the main actor — direct UI updates are safe.

The dispatcher is the precondition for the action-driven features:
- Desktop notifications (1) — `DESKTOP_NOTIFICATION`
- Clickable URLs + mouse shape (2) — `OPEN_URL`, `MOUSE_SHAPE`
- Child-exited bar (3) — `SHOW_CHILD_EXITED`
- Cmd+F search (4) — `START_SEARCH` / `END_SEARCH` / `SEARCH_TOTAL` / `SEARCH_SELECTED`
- Copy mode (6) — `KEY_TABLE`
- Progress report (8) — `PROGRESS_REPORT`
- Secure input (9) — `SECURE_INPUT`

The other in-scope features (keyboard scrolling, IME anchor, drag-out, click-count selection) are pure surface-API or NSEvent work and don't need the dispatcher; they can ship independently if the plan stages them that way.

## In-scope features

### 1. Desktop notifications + unified attention state machine (item 3)

**State machine (target):**

| Pane state | UI |
|---|---|
| busy | sidebar loading icon (existing `AISubtitleRow` spinner) |
| idle, pane focused | nothing |
| idle, app frontmost, pane unfocused | sidebar red dot (existing `AIIcon` badge) |
| idle, app backgrounded | sidebar red dot **+** desktop notification banner |

This differs from the current code in two places:

- `AppModel.handlePaneTaskFinished` currently *suppresses* the in-app red dot when the app is backgrounded ("the banner is the surfacing mechanism"). Change to: red dot fires whenever the pane is unfocused, notification fires *additionally* when backgrounded.
- A new entry point `AppModel.handleDesktopNotification(paneId:title:body:)` covers OSC 9 input. Same gating, but title/body come from the OSC payload instead of `kind.displayName + cwd`.

**Sources feeding the state machine:**

| Source | Status | Path |
|---|---|---|
| Claude busy/idle (hook stream) | exists | `NustoClaudeEventListener` → `PaneAIRegistry.setBusy` |
| Codex busy/idle (rollout file) | new | `CodexRolloutScanner` watches `~/.codex/sessions/.../rollout-*.jsonl`; `turn_context` line → `setBusy(true)`, terminal `assistant.message` → `setBusy(false)` |
| OSC 9 desktop notification | new | `GHOSTTY_ACTION_DESKTOP_NOTIFICATION` → `AppModel.handleDesktopNotification` |
| OSC 9;4 progress | new (item 13) | does **not** feed attention machine |

**De-dup:** claude does not currently emit OSC 9 (it uses the hook bridge). Codex does not currently emit OSC 9 in rollout-driven mode. No de-dup logic in v1; if a future wrapper double-fires for the same pane, add a `(paneId, monotonic-time-bucket)` 1.5s debounce in `AppModel.handleDesktopNotification`.

**Hook-not-installed nudge:** `AppModel` checks for the presence of `~/.claude/settings.json` claude-hook entry on startup; if claude is detected but the hook is missing, surfaces a one-shot Settings banner pointing at the existing `ClaudeHookInstaller`.

**Files touched:**
- `Sources/App/AppModel.swift` — refactor `handlePaneTaskFinished`; add `handleDesktopNotification`; add hook-installed-check on init.
- `Sources/Sidebar/TaskCompletionNotifier.swift` — `post(...)` gains optional `titleOverride: String?` / `bodyOverride: String?` (nil → existing behaviour).
- `Sources/Context/Streaming/CodexRolloutScanner.swift` — emit `setBusy` edges from existing `turn_context` parse path.
- `Sources/Terminal/GhosttyApp.swift` — route `GHOSTTY_ACTION_DESKTOP_NOTIFICATION` via the shared dispatcher.

### 2. Clickable URLs + mouse shape (items 4 + 11)

- `GHOSTTY_ACTION_OPEN_URL` → `NSWorkspace.shared.open(URL(string: ...))`. Honour `kind == GHOSTTY_ACTION_OPEN_URL_KIND_TEXT` only; defer HTML kind.
- `GHOSTTY_ACTION_MOUSE_SHAPE` → translate `ghostty_action_mouse_shape_e` to the matching `NSCursor` (text → I-beam, pointer → pointing-hand, etc.) and call `cursor.set()`. ghostty already gates the pointing-hand to `Cmd`+hover internally; nusto adds no extra logic.
- `GHOSTTY_ACTION_MOUSE_OVER_LINK` is **not** subscribed (no hover URL display).
- The user's `~/.config/ghostty/config` is the source of truth for click behaviour (`link.click = single|shift|...`); nusto's default config loader (`ghostty_config_load_default_files`) already picks it up.

### 3. Child-exited bar (item 5)

When the PTY child process exits, ghostty fires `GHOSTTY_ACTION_SHOW_CHILD_EXITED` with the exit code and a session id. The pane currently freezes on its last frame.

**UI:** A 28px overlay strip above the pane content. Single baseline grid (11px / line-height 1.0). No HUD brackets. Two text buttons on the right: `RESTART` (cyan) and `CLOSE` (dim). Status dot + `Process exited` label + `code N · interrupted`/`time ago` on the left. Exit 0 → grey palette (slate dot + slate text); non-zero → red palette (red dot with halo + `#fca5a5` label/code text + faintly tinted background gradient).

**Behaviour:**
- `RESTART` re-spawns using the existing `Pane.process` (executable, args, cwd) so the same command relaunches in place. Pane id is preserved; surface is torn down and recreated.
- `CLOSE` removes the pane via the existing close path.
- Pane content underneath stays visible at 55% opacity.
- The bar's appearance/disappearance uses the shared transition (see Cross-cutting).

**Files touched:**
- `Sources/Terminal/GhosttyApp.swift` — dispatch.
- `Sources/Pane/Pane.swift` — add `exitedState: PaneExitState?`.
- `Sources/Pane/PaneTreeView.swift` (or new `Sources/Pane/PaneExitedBar.swift`) — overlay view.

### 4. Cmd+F search (item 6)

- A1 (per-pane) + B1 (top of pane) + C2 (closing with active match converts it to selection).
- Search bar height 32px, baseline 11px. Right-side fixed-width 56px status slot — toggles between match counter, "No match", and a 12px spinner.
- Debounce typing 80ms; show spinner only after the query has been outstanding ≥100ms (prevents flashing on short queries).
- Keys: `⌘F` opens, `↩` / `⌘G` next, `⇧↩` / `⇧⌘G` prev, `Esc` closes (and converts current match to selection).
- Toggles: case-sensitive `Aa` and regex `.*` are surfaced (default off and off).

**Wiring:**
- `⌘F` shortcut in nusto → `ghostty_surface_binding_action(surface, "find", ...)` to invoke the surface's search sub-system. ghostty fires `GHOSTTY_ACTION_START_SEARCH` (gives nusto the input field's anchor info), `SEARCH_TOTAL`, `SEARCH_SELECTED`. Nusto's overlay reads those into `@Published` state.
- Closing the bar: nusto sends "find_clear"-equivalent through `binding_action`, then if a match was the current one, it stays as the surface selection (the user can `⌘C` it).

**Files touched:**
- `Sources/Terminal/GhosttyApp.swift` — dispatch search actions.
- `Sources/Pane/PaneSearchOverlay.swift` (new) — SwiftUI overlay.
- `Sources/Pane/PaneTreeView.swift` — host the overlay above each `GhosttyTerminalView`.
- `Sources/Shortcuts/ShortcutHandler.swift` — register `⌘F` per pane.

### 5. Keyboard scrolling + scrollbar (item 7)

- A3 (use ghostty config). nusto does not intercept scrolling keys. The user's `~/.config/ghostty/config` `keybind = scroll_page_up=...` etc. drives scrolling via existing `surface.sendKey` path.
- B2 (macOS-style fade scrollbar). Overlay a 4px-wide cyan-30% slider on the pane's right edge. Subscribes to ghostty's viewport position (via a new `ghostty_surface_viewport_state`-style polled accessor or, if not exposed, by tracking scroll deltas). Fade in on scroll, fade out 1.2s after last scroll event using the shared transition curve.
- C1 — no jump-to-latest indicator.

**Open question (resolve in plan stage):** the C header lacks a public `ghostty_surface_viewport_position` accessor. Either (a) extend the C surface to expose it, or (b) shadow viewport state in `TerminalSurface` from `mouse_scroll` deltas + `set_size` reflows. Option (b) is approximate but probably accurate enough for a fade-out scrollbar.

**Files touched:**
- `Sources/Pane/PaneScrollbarOverlay.swift` (new).
- `Sources/Terminal/TerminalSurface.swift` — viewport state shadow.

### 6. Keyboard copy mode (item 8)

ghostty owns the state machine and key handling. nusto's job:

- `⌘⇧J` shortcut → `ghostty_surface_binding_action(surface, "toggle_copy_mode", ...)`.
- `GHOSTTY_ACTION_KEY_TABLE` action with `name == "copy"` (or the equivalent constant) → `Pane.copyModeActive = true`. Empty `name` or default table → `false`.
- While `copyModeActive`: pane border colour shifts to amber (`#f59e0b`) with a 1px outer ring at 25% alpha; right-top corner shows a 10px "COPY" label on a 12% amber background tint.
- All keystrokes pass through the existing `keyDown` → `surface.sendKey` path; ghostty does the h/j/k/l/v/y interpretation internally.

**Files touched:**
- `Sources/Terminal/GhosttyApp.swift` — dispatch.
- `Sources/Pane/Pane.swift` — `copyModeActive` state.
- `Sources/Pane/PaneTreeView.swift` — border tint + corner label, both behind a `.transition` matching the shared curve.
- `Sources/Shortcuts/ShortcutHandler.swift` — register `⌘⇧J`.

### 7. IME candidate window anchor (item 9)

`GhosttyTerminalView.firstRect(forCharacterRange:)` currently anchors at the pane's bottom-left. Replace with the cursor's real screen position:

```
ghostty_surface_ime_point(handle, &x, &y, &w, &h)  // returns view-coordinate cell rect
view.convert(rect, to: nil)                        // → window
window.convertToScreen(rect)                       // → screen
```

`ghostty_surface_ime_point` is already exported (`ghostty.h:1144`). AppKit handles screen-edge flip-up for free.

**Files touched:**
- `Sources/Terminal/GhosttyTerminalView.swift` — `firstRect` rewrite.

### 8. Progress report (item 13)

`GHOSTTY_ACTION_PROGRESS_REPORT` carries a state (`indeterminate` / `setProgress` / `removed` / `errored`) and a percentage. Render as a 1.5px horizontal line above the pane footer.

- Width animates to `percentage%` with the shared cubic-bezier transition (200ms).
- Hidden at 0%, fades out 800ms after reaching 100% or receiving `removed`.
- `errored` state: line tints red instead of cyan. `indeterminate`: a 30%-width segment slides left↔right.

**Files touched:**
- `Sources/Terminal/GhosttyApp.swift` — dispatch.
- `Sources/Pane/Pane.swift` — progress state.
- `Sources/Pane/PaneProgressLine.swift` (new) — the 1.5px overlay.

### 9. Secure input (item 14)

- `GHOSTTY_ACTION_SECURE_INPUT` → call `EnableSecureEventInput()` / `DisableSecureEventInput()` (Carbon API, available on all supported macOS).
- No pane-internal indicator; the macOS menu bar lock is sufficient (and not suppressible by app code).
- Track active count; only call `Disable` when the last requesting pane releases (avoids leaving secure input on across panes).

**Files touched:**
- `Sources/Terminal/GhosttyApp.swift` — dispatch + active counter.

### 10. Selection drag-out (item 15a)

Today `GhosttyTerminalView` is only a drag *destination*. Add drag-source behaviour: when the user starts a drag on a non-empty selection, expose the selection as `kUTTypePlainText` (and as a `.txt` file promise for Finder drops).

- Override `mouseDragged` to detect drag start (Δ > 4px) when a selection exists (`ghostty_surface_has_selection`).
- Build an `NSDraggingItem` with `ghostty_surface_read_selection` payload.
- Begin the drag session via `beginDraggingSession`.

**Files touched:**
- `Sources/Terminal/GhosttyTerminalView.swift` — `mouseDragged` extension; new `NSDraggingSource` conformance.
- `Sources/Terminal/PaneTextDragSource.swift` (new) — drag item + file promise provider.

### 11. Double-click word / triple-click line (item 16)

- Read `NSEvent.clickCount` in `mouseDown`.
- 2 → invoke `ghostty_surface_binding_action(surface, "select_word", ...)` (or the equivalent named action; verify constant against upstream's `Ghostty.Input.swift`).
- 3 → `select_line`.
- 4 → no-op (paragraph requires OSC 133).

**Files touched:**
- `Sources/Terminal/GhosttyTerminalView.swift` — `mouseDown` clickCount switch.

## Cross-cutting visual rules

These are the rules every new bar/overlay in this spec follows; they are also retroactive guidance for existing bars (search bar, child-exit bar, progress line, copy-mode label, future bars).

**Baseline grid.** All horizontal bars: 11px font, line-height 1.0, fixed pixel height (28px / 32px / 22px depending on density). Status dots are 5px and `flex-shrink: 0`-equivalent so they don't pull the baseline.

**Transition curve.** For any horizontal bar appearing/disappearing:

```
animation = .smooth(duration: 0.22)              // SwiftUI 5+ shorthand
// or equivalently:
animation = .timingCurve(0.32, 0.72, 0, 1, duration: 0.22)
```

Combined transition: `.move(edge: .top).combined(with: .opacity)`. Opacity finishes at 180ms (slightly faster than height) to avoid trailing residue. A `±4px` Y offset during the transition gives the "slide-in" direction.

**Footer animation scope.** The footer stays mounted for the pane's lifetime. Only its AI sub-section (model / effort / token chips) animates in/out when AI presence flips.

**Colour semantics.**
- Cyan `#22d3ee`: focus, normal interactive elements, search highlight, scrollbar, progress line.
- Amber `#f59e0b`: mode toggles (Copy mode border + corner label). Reserved for "the pane is in a different keyboard state".
- Red `#ef4444` (status dot) / `#fca5a5` (text): attention badges, exit-with-error, secure-input fallback.
- Slate (`#64748b` / `#94a3b8` / `#cbd5e1`): regular text, dim variants.

## Out-of-scope features (recorded for traceability)

| # | Feature | Rationale for deferring |
|---|---|---|
| 1 | `SET_TITLE` / `SET_TAB_TITLE` / `PROMPT_TITLE` | User explicitly declined; nusto's pane labels come from spawn config + AI registry. |
| 2 | `RING_BELL` | User declined visual/audible bell. |
| 10 | `COMMAND_FINISHED` (OSC 133) | Requires shell-side prompt hook install; AI-pane busy/idle covers the high-value case. |
| 12 | `COLOR_CHANGE` | Static palette is part of nusto's identity; programs cannot override. |
| 17 | `RENDERER_HEALTH` | Triggers too rarely to justify a new footer status. |

## Open questions (to resolve during plan stage)

1. **Surface viewport accessor for the scrollbar overlay.** Either extend `ghostty.h` with a `ghostty_surface_viewport_state` accessor or shadow it in `TerminalSurface` from input deltas. Plan should make this call after a quick prototype on either path.
2. **`ghostty_surface_binding_action` constant names.** The exact strings (`"find"`, `"select_word"`, `"toggle_copy_mode"`) need to be cross-checked against upstream's `Ghostty.Input.swift` keybind table; documented constants may differ.
3. **Codex busy edge in rollout files.** Confirm whether Codex always closes a turn with a recognisable `assistant.message` line, or whether some turns end on tool-call completion. The plan stage should add a small fixture-based test under `Tests/Context/Streaming/`.
4. **Hook-not-installed nudge placement.** Settings banner vs. one-shot first-launch dialog. Existing `ClaudeHookInstaller` already prompts on first launch — verify whether this would be a duplicate or a fallback for users who declined originally.

## Risk surface

- **Action callback re-entrancy.** Action dispatch happens synchronously from `ghostty_app_tick`. Calling back into AppKit (e.g. `NSWorkspace.open`) is safe; calling back into `ghostty_surface_*` from inside the same action callback is undefined per the C contract. Defer any such call by one runloop turn (`DispatchQueue.main.async`).
- **Secure input leak.** If a pane is destroyed while it holds secure-input, the active counter must decrement. `Pane` deinit must fire a release path even on crash/exit.
- **Search overlay focus.** `⌘F` should give the search input first responder while leaving keyboard scrolling working; use a child responder chain so `⇧⌘↑/↓` still reaches the surface.
- **Drag-source feedback loop.** If the drag begins from inside the pane and ends inside the same pane (user changes mind), the existing drop handler must not paste the selection back as text.
