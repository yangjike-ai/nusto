# Web Browser Pane: WKWebView + Custom Verbs + MCP Bridge

Date: 2026-05-08
Branch: `feat/web-browser-pane`
Affects: `Sources/Pane/Pane.swift`, `Sources/Pane/PaneTreeView.swift`,
`Sources/Pane/PaneFooterBar.swift`, new `Sources/Browser/`,
new `Sources/MCP/`, new `Tools/nusto-mcp/`,
`Sources/Workspace/WorkspacePersistence.swift`,
`Sources/Aesthetic/Palette.swift`,
`Sources/Shortcuts/ShortcutHandler.swift`,
`Sources/App/AppModel.swift`

## Why this spec exists

`Pane.Kind.browser` has been scaffolded in `Sources/Pane/Pane.swift` for
a while but never rendered. Two demands now justify shipping it:

1. **User-visible browser surface.** While running an agent in a terminal
   pane, users want a side-by-side view of localhost dev servers, docs,
   monitoring dashboards, GitHub PRs. Today they alt-tab to Safari, which
   breaks focus and forces them to remember "which window had what".

2. **Agent-driveable browser.** Claude Code / Codex running in a terminal
   pane should be able to navigate, click, fill, snapshot the DOM,
   evaluate JS, screenshot, and read console logs of *the same* visible
   browser via an open-source-ish protocol (MCP). Today they have no
   browser reach at all from inside nusto.

The single feature serves both. The browser pane is rendered like any
other pane (existing recursive split tree handles layout); the agent
control surface is added on top via a Unix-socket protocol with a thin
MCP wrapper.

## Out of scope (v1)

- Bookmarks, history store, omnibar autocomplete, search-engine selection
- Profile / `WKWebsiteDataStore` isolation; browser import from Chrome/Firefox
- WebAuthn / passkey bridge
- SSH-workspace loopback proxy (cmux's `cmux-loopback.localtest.me` trick)
- Pane-internal tab strip — the split tree already handles "multi-page"
- A second engine — Chromium / CEF / `playwright-mcp` left as a future
  `--engine=chromium` opt-in if the WKWebView verb gap matters
- Agent-action pulse animation on the swatch (v2)
- Focus-mirror flash when the user clicks one half of a bonded pair (v2)
- Cross-pane drag of URLs / tabs

## Architecture

### Engine

`WKWebView`. Zero binary increase, native macOS look-and-feel preserved,
process model coexists with Ghostty. Tradeoff: CDP-only verbs (perf
trace, real network event capture, full mutation observers) are
unavailable. Acceptable for the v1 verb scope below.

### Control protocol

```
CLI ── stdio MCP ──► nusto-mcp ── Unix socket (JSON-RPC) ──► nusto ──► WKWebView
```

Two layers on purpose: **MCP** is the externally visible surface and may
evolve with Anthropic's protocol; the **Unix socket JSON-RPC** is
internal and free to evolve at our pace. Other clients (e.g., a future
TUI debugger that doesn't speak MCP) can hit the socket directly.

### Pane integration

`Pane.Kind` already has `.browser` alongside `.terminal`. `PaneTreeView`
gets a render switch on `pane.kind`:

- `.terminal` → existing `TerminalPane` (unchanged)
- `.browser` → new `BrowserPane`

One URL per browser pane (M1 model). Multiple pages → multiple browser
panes via the existing split tree. No tab strip inside the pane.

## Ownership model

Every browser pane has an `owner`:

```swift
enum Owner {
    case agent(AgentSessionID)
    case free
}
```

### Resolution rules (one rule, no fallback chain)

When an agent calls `browser.navigate(url)` (or any other verb without
an explicit `browser_id`):

- If the caller's `AgentSessionID` already has a bonded browser → use it.
- Otherwise, **only for `navigate`**, spawn a new browser pane next to
  the caller's terminal, bond it, return its id. (Other verbs return
  `no_bonded_browser` error rather than auto-spawning.)

A user-opened browser (⌘B / sidebar) is `.free`. It is never auto-bonded.

### Ownership transfer

Right-click on the session swatch:

- On a bonded browser → "Release" → becomes `.free`.
- On a free browser → "Hand to <agent label> (T<n>)" — one menu item per
  agent currently running in this workspace.

Closing a terminal pane closes its bonded browser (with a confirmation
dialog if the browser has navigated past its initial URL). Closing a
bonded browser is silent — the agent's next `navigate` re-spawns a fresh
one.

## UI design

### Browser pane structure

```
┌──────────────────────────────────────┐
│                                      │
│         WKWebView (fills)            │
│                                      │
├──────────────────────────────────────┤
│ ▍ ◀ ▶ ↻  https://example.com/path   │   ← footer (~28pt)
└──────────────────────────────────────┘
```

Footer reuses `PaneFooterBar` styling primitives (purple strokeBorder
160/140/255 @ 0.20 opacity, blurred backdrop). Layout, left to right:

1. **Session swatch** — 3pt × footer-height vertical bar, leftmost.
2. **Navigation cluster** — ◀ ▶ ↻ (back / forward / reload).
3. **URL row** — favicon + host + path; takes remaining width; click →
   editing popover.

A free browser renders the same footer with the swatch slot **empty**
(no element, no padding occupies the space — the navigation cluster
hugs the left edge).

### Session swatch

The swatch is the binding signal. It appears on:

- Browser pane footer (always, when `.agent(_)`).
- Terminal pane footer (when the pane has an AI session — i.e., where
  `PaneFooterBar` already renders).

A bonded `terminal ↔ browser` pair carries the **same swatch color**.
The eye groups them by color. Same agent type running in two terminals
gets two different colors (palette is keyed by `AgentSessionID`, not
agent type), so two simultaneous claudes are visually distinct.

#### `focusDim` escape

`Sources/Aesthetic/Modifiers/FocusDim.swift` currently desaturates and
fades inactive panes (`saturation 0.35`, `opacity 0.5`). The swatch
**must remain at full saturation and opacity even on dimmed panes** so
the binding signal is always first-glance readable.

Implementation: render the swatch as a sibling overlay anchored to the
footer's leading edge in `PaneTreeView`, *outside* the `.focusDim()`
modifier. The swatch view reads its hue from the pane model.

```swift
ZStack(alignment: .bottomLeading) {
    paneContent
        .focusDim(isFocused: ...)
    OwnerSwatch(hue: pane.sessionHue)
        .frame(width: 3, height: footerHeight)
        .padding(.leading, footerLeadingInset)
}
```

(Exact code shape decided in implementation; the constraint is that the
swatch is never inside the `focusDim` envelope.)

#### Hue palette

Six quiet hues at saturation ≈ 35%, lightness ≈ 65%. Initial proposal
(final RGB tuned in Aesthetic):

| Name  | Approx RGB |
| ----- | ---------- |
| sage  | `#8FB89A`  |
| clay  | `#C89380`  |
| slate | `#8AA4C0`  |
| dusk  | `#B097C0`  |
| fog   | `#A8B2BC`  |
| sand  | `#C9B68B`  |

Hue assignment is **deterministic from `AgentSessionID`** (e.g., stable
hash → palette index). Same session always gets the same hue across
restarts, even though session IDs are themselves regenerated per agent
invocation. Collisions (two sessions hashing to the same hue) are
acceptable in v1 — six concurrent agent sessions in one workspace is
already an outlier; collisions inside that group can be resolved in v2.

### URL editing popover

Click the URL row in the browser footer → popover appears anchored to
the row, mirroring the existing context popover pattern (frosted glass,
slide-up entrance, `Aesthetic/FrostedPopover.swift`):

- Editable text field, current URL prefilled, focused.
- ⏎ → navigate; ⎋ → close without change.
- (v2) Recent URLs visited from this pane below the field.

### DevTools

- Every `WKWebView` is created with `isInspectable = true`
  guarded by `if #available(macOS 13.3, *)` — nusto's deployment target
  is `13.0` (`project.yml`), so 13.0–13.2 falls back to no inspector
  (the rest of the browser still works).
- Right-click on the page area shows "Inspect Element" (uses WebKit's
  built-in context menu where possible; injected when needed).
- Keyboard: ⌥⌘I toggles Safari Web Inspector for the focused browser
  pane. The Inspector window is system-managed; nusto only triggers it.
- Independent of the inspector, `browser.console_logs` reads from a
  nusto-injected user script log buffer (see Verb surface below).

### Active pane indication

Unchanged. `focusDim` already handles this. The swatch escapes the dim
(see above) so binding remains visible regardless of focus.

## Lifecycle

### Creation

- **Agent → spawn**: agent calls `browser.navigate(url)` with no bonded
  browser. nusto splits the agent's terminal pane (split direction
  follows the longest dimension) and inserts a new browser pane bonded
  to the caller's session.
- **User ⌘B**: split next to focused pane, free browser, blank URL
  (or a configurable home URL — v2 polish).
- **User sidebar context menu** → "New Browser Pane" → same as ⌘B.

### Navigation

- Default link click → same pane.
- `target="_blank"` / `window.open()` → same pane (M1 overrides the new-
  window semantics).
- ⌘+click on a link → split out a new free browser pane carrying the
  target URL (split direction follows pane orientation).

### Closure

- **Terminal pane closes**: its bonded browser closes too. If the
  browser has navigated past its initial URL, prompt
  `"Close browser owned by <agent> (T<n>)?"` with [Cancel] [Close].
  Plain shell terminal close is unrelated (no bonded browser).
- **Browser pane closes**: ownership released; agent's next `navigate`
  call re-spawns. Closing is silent.
- **App quit**: browser panes serialized as part of workspace tree
  (see Persistence).

## Verb surface (v1)

All verbs accept an optional `browser_id`. When omitted, resolution
follows ownership rules above. Names use snake_case to match MCP
conventions; the Unix-socket layer mirrors them.

```
browser_navigate(url, browser_id?)
browser_back(browser_id?)
browser_forward(browser_id?)
browser_reload(browser_id?)
browser_url(browser_id?)               → String
browser_title(browser_id?)             → String
browser_snapshot(browser_id?)          → AccessibilityTree
browser_click(ref, browser_id?)
browser_fill(ref, text, browser_id?)
browser_evaluate(js, browser_id?)      → JSON
browser_screenshot(browser_id?,
                   format="png")       → bytes
browser_console_logs(browser_id?,
                     since?)           → [LogEntry]
browser_list()                         → [BrowserInfo]
```

`browser_list` returns one entry per browser pane in the caller's
workspace: `{ id, url, title, owner, paired_terminal_id?, focused }`.

`AccessibilityTree` shape is inspired by `vercel-labs/agent-browser`: a
nested node structure with `ref`, `role`, `name`, `value`, `children`.
Refs are stable for the lifetime of a navigation; resetting on URL
change is acceptable. Concrete schema decided in implementation.

`browser_console_logs` reads a bounded ring buffer maintained by an
injected user script:

```js
window.__nustoConsole = [];
['log','warn','error','info','debug'].forEach(level => {
  const orig = console[level];
  console[level] = function(...args) {
    window.__nustoConsole.push({
      level, ts: Date.now(),
      args: args.map(a => { try { return JSON.parse(JSON.stringify(a)); }
                            catch { return String(a); } })
    });
    if (window.__nustoConsole.length > 1000) window.__nustoConsole.shift();
    return orig.apply(this, args);
  };
});
```

The Swift verb drains entries newer than `since` (or all 1000 if
`since` is nil).

`browser_evaluate` runs the supplied JS via `evaluateJavaScript` and
returns the JSON-serializable result. Errors come back as `evaluate_error`.

## MCP discovery & wiring

### nusto side

On app launch:

- Create `~/Library/Application Support/nusto/<pid>/` (mode 0700).
- Listen on Unix socket `~/Library/Application Support/nusto/<pid>/browser.sock`.
- Per terminal pane, when the shell starts, inject env into the PTY:
  - `NUSTO_BROWSER_SOCKET=<absolute path>`
  - `NUSTO_TERMINAL_ID=<UUID>`
  - `NUSTO_AGENT_SESSION_ID=<UUID>` — set when an AI session is detected
    (existing `PaneAIRegistry` already tracks this); updated when the
    session restarts.

On app quit, remove the pid directory.

### `nusto-mcp` binary

A separate Swift Package target compiled to a single `nusto-mcp`
executable, shipped inside `nusto.app/Contents/Resources/`.

Behavior:

- Reads `NUSTO_BROWSER_SOCKET` and `NUSTO_AGENT_SESSION_ID` from env.
- Speaks MCP over stdio to its parent CLI.
- Translates each MCP tool call → JSON-RPC request over Unix socket.
- Forwards results / errors back as MCP responses.

User wiring (one-time, in their Claude Code or Codex MCP config):

```json
{
  "mcpServers": {
    "nusto": {
      "command": "/Applications/nusto.app/Contents/Resources/nusto-mcp"
    }
  }
}
```

The Settings → Browser pane in nusto exposes a "Copy MCP config snippet"
button to make this painless.

### Wire format (Unix socket)

Length-prefixed JSON-RPC 2.0 frames. Methods mirror verb names
(`browser_navigate`, etc.). Auth: file is in the user's Library at mode
0700 — no extra credential check.

### Multi-window / multi-instance

If the user runs two nusto instances simultaneously (rare but possible),
each gets its own pid directory and socket. Env injection picks the
socket of the parent nusto for that terminal. CLIs in one instance
cannot reach browsers in the other — acceptable for v1.

## Persistence

### Workspace tree

`PaneNode` JSON gains, for `.browser` panes:

```jsonc
{
  "kind": "browser",
  "url": "https://...",
  "owner": { "type": "agent", "sessionId": "..." }   // or { "type": "free" }
}
```

If a saved `sessionId` is no longer running on app restart, the pane
loads with `owner = .free` (graceful degrade — no broken bonds).

### Cookies / storage

A single static `WKProcessPool` shared by every `WKWebView`. The default
`WKWebsiteDataStore` (system-managed) handles cookies, IndexedDB,
localStorage. Login state persists across panes and across app restarts
without nusto-side storage.

### Volatile (not persisted)

- Scroll position
- Page zoom level
- Forward/back navigation history beyond the current URL
- Console log buffer

## Module layout

New code lives under `Sources/Browser/` and `Sources/MCP/`. Existing
files get small, surgical edits.

### New files

```
Sources/Browser/
    BrowserPane.swift              // NSViewRepresentable wrapping WKWebView
    BrowserModel.swift             // per-pane state: URL, owner, title, favicon
    BrowserRegistry.swift          // workspace-wide registry (mirrors PaneTerminalRegistry)
    OwnerSwatch.swift              // session swatch view
    BrowserChrome/
        BrowserFooterBar.swift     // owner / nav / URL row
        URLEditPopover.swift       // editing popover (frosted)
        NavigationButtons.swift    // ◀ ▶ ↻
    BrowserContextMenu.swift       // right-click swatch / page menus
    SessionHue.swift               // hue assignment from AgentSessionID

Sources/MCP/
    BrowserSocketServer.swift      // listener, routing, lifecycle
    BrowserVerbs.swift             // verb implementations (one func per verb)
    AccessibilitySnapshot.swift    // DOM → tree, ref stability
    ConsoleBuffer.swift            // injected user script + drainer
    JSONRPC.swift                  // length-prefixed JSON-RPC framing

Tools/nusto-mcp/
    Package.swift
    Sources/main.swift             // stdio MCP ↔ socket bridge
```

### Modified files

- `Sources/Pane/Pane.swift` — add `BrowserState` (URL, owner, title) to
  the model, alongside the existing terminal state shape.
- `Sources/Pane/PaneTreeView.swift` — render switch on `pane.kind`;
  swatch overlay outside `focusDim`.
- `Sources/Pane/PaneFooterBar.swift` — extract a small `OwnerSwatch`
  primitive used by both terminal and browser footers.
- `Sources/App/AppModel.swift` — own `BrowserRegistry` and the MCP
  socket server's lifecycle; inject env into terminal PTYs.
- `Sources/Workspace/WorkspacePersistence.swift` — extend serialization.
- `Sources/Aesthetic/Palette.swift` — add the 6-color session palette
  and the hue-from-session-id helper.
- `Sources/Shortcuts/ShortcutHandler.swift` — register ⌘B (new browser),
  ⌥⌘I (DevTools toggle).

## License consideration

- **cmux** (`manaflow-ai/cmux`) is AGPL-3.0. Read for design inspiration;
  do not vendor source.
- **vercel-labs/agent-browser** is Apache-2.0. Verb shapes (navigate,
  click, evaluate, snapshot) may be derived freely.
- WKWebView is an Apple system framework — no licensing impact.

The accessibility-tree shape and the JS console-injection script will
be written from scratch using these as references for what the agent
ergonomically needs, not as a code copy.

## Aesthetic / open polish points

Explicitly delegated to the Aesthetic module during implementation
rather than hardcoded here:

- Final RGB values of the 6-color session palette.
- Exact swatch dimensions and gap to neighbors (initial: 3pt × footer
  height, 4pt right margin).
- Loading-progress visualization (line, dot, ring) — pick whatever fits
  alongside the existing context stacked bar.
- URL editing popover entrance/exit timing (mirror existing ctx popover
  slide-up).
- DevTools right-click menu item label and ordering.

## Open questions

None at design time — all axes were resolved during brainstorming.
Implementation-level questions (exact view hierarchy, swatch escape
mechanism) are flagged inline above and decided in `writing-plans`.
