# Pane UX & Platform Pass — Design Spec

**Date:** 2026-05-11
**Scope:** Five coordinated sub-projects landing in a single PR — pane close UX,
Settings restyle, i18n base build, URL click routing, Remote keep-alive.

## Background

Five user-driven concerns surfaced in one conversation. They span different
subsystems but share a single theme: **discoverability for non-power users**
and **resilience under real-world conditions**. They are deliberately bundled
into one PR (not five) because they touch overlapping files (PaneFooterBar,
SettingsRoot, AppDelegate, RemoteController) and share a single new piece of
infrastructure (i18n catalog).

1. **Pane close.** Currently the only path is `⌘W`. Users unfamiliar with
   keyboard shortcuts have no entry point. Right-click is also broken (see §A).
2. **Settings.** Window is 760×520, the `.regularMaterial + black 0.18` recipe
   kills translucency, cards melt into background, title font drifts off the
   Typography token. Not aligned with the post-refresh chrome (sidebar, popover,
   pane footer).
3. **i18n.** Zero existing localization infrastructure — every user-visible
   string is hardcoded English. Need 简体中文 + English parity.
4. **URL clicks.** Plain click on URLs in terminal does nothing (mouse-capture
   suppression). Even when fixed, system browser is the wrong default for an
   AI-pair-programming tool — users want the URL to land in nusto's own
   browser pane.
5. **Remote keep-alive.** `RemoteController.listen()` returns on first error.
   Any network blip or server hiccup kills the connection until manual
   toggle off/on. There is no auto-reconnect, network awareness, or
   sleep/wake handling.

## Goals

- Every pane type exposes a discoverable close path **without adding any
  permanent visible chrome** (see §A.5 close pill design).
- Settings window matches industry-standard size and the post-refresh visual
  language; cards and surface hierarchy read clearly through real frosted
  glass.
- All new user-facing strings are wired through `Localizable.xcstrings` from
  day one. A "Language" section in the General pane lets the user override
  the system locale (zh-Hans / English).
- URL clicks in terminal route to nusto's own browser pane (smart reuse).
  ⌘+click routes to the system browser. Plain click works without a
  modifier.
- Remote connection survives network blips, server transients, and Mac
  sleep/wake. Server-authoritative "stop" signals are honored — no zombie
  retry storms.

## Non-Goals

- Traditional Chinese (zh-Hant). Out of scope; revisit when usage warrants.
- LaunchAgent-style background daemon for Remote. The keep-alive lives only
  while nusto is running. macOS limits make a background daemon a separate
  effort.
- Confirm-on-close for arbitrary CLI processes. Only `streaming` AI
  responses get a confirm prompt (existing detection).
- Replacing the existing Cmd+W shortcut behavior. Adding paths, not
  replacing the keyboard one.
- Drag-to-detach pane gesture, swipe-to-close gesture. Considered, rejected
  as undiscoverable.

## Visual Tokens (locked, used throughout)

All new chrome must read from existing tokens. Spec lists actual values to
prevent drift in implementation review.

- Palette: `Palette.alertRed = #f7768e` (salmon, NOT pure red), `cyan = #7dcfff`,
  `foreground = #c0caf5`, `subtleText = #565f89`. Tokyo Night family.
- Typography: `Typography.tag` = mono 9pt bold, `Typography.sectionLabel` =
  mono 10pt bold, `Typography.body` = mono 12pt medium. JetBrains Mono.
- Letter-spacing: `LetterSpacing.tag = 0.5`, `sectionLabel = 1.5`.
- Corner radius: 3pt for small chrome (chips, buttons, micro-pills), 6pt
  for cards, 10pt for popovers.
- Hover treatment standard: `Color.white.opacity(0.06)` — used by
  `BrowserBindingButton`, path segment, etc. Do not invent new hover
  recipes; do not use scale or shadow expansion.

---

## §A — Pane Close UX

The keyboard shortcut `⌘W` continues to work. We expose **six discoverable
paths** plus two safety nets, **without adding any permanent visible chrome
to the pane body**. The visible close pill is hover-only.

### A.1 macOS Menu Bar (currently missing entirely)

`NustoApp.swift` only declares a `Settings` scene; there is no `WindowGroup`
and no menu commands. Result: the top-of-screen menu bar shows a near-empty
Apple-default menu. **First Mac instinct ("look at the menu bar") finds
nothing.** This is the single most-impactful discovery surface and must be
added.

**File:** Implement programmatically in `AppDelegate.applicationDidFinishLaunching`
because we use `NSApplicationDelegateAdaptor` rather than a SwiftUI `WindowGroup`.
Build the main menu via `NSMenu` / `NSMenuItem` and assign to `NSApp.mainMenu`.

**Items required for this spec:**

- `nusto` — About, Settings…, Quit (`⌘Q`)
- `File` — New Window (`⌘⇧N`), New Pane (`⌘T`), Split Right (`⌘D`),
  Split Down (`⌘⇧D`), `[separator]`, Close Pane (`⌘W`),
  **Close Other Panes (`⌘⌥W`)**, **Close All Panes** (no shortcut), Close Window (`⌘⇧W`)
- `Edit` — Copy/Paste/Cut/Select All (system standards)
- `View` — placeholder for now
- `Window` — Minimize, Zoom, system standards
- `Help` — automatic Help search appears here when items have proper
  command targets, giving us a free seventh discovery surface (search
  "close" → see all close commands).

Items with `target = nil` use the `NSResponder` chain — the focused
PaneTreeView responds to `closePane:` etc. Wire the chain via existing
notifications (`.nustoSplitRight` etc.) for consistency.

### A.2 Pane Right-Click Menu (extend existing + bug fix)

`GhosttyTerminalView.menu(for:)` returns `nil` when `surface.mouseReportingActive`
is true and Ctrl isn't held. This is correct for the terminal text region (so
vim/htop can receive the right-click). It is **wrong for the surrounding
chrome** (footer, pane border).

**Fix:** Attach a SwiftUI `.contextMenu` to the pane wrapper view (Pane.swift /
PaneTreeView leaf cell), separate from the terminal's NSMenu. The wrapper
intercepts right-click on the pane chrome (footer, border) and shows the same
items even when the terminal is in mouse-reporting mode.

**Menu items:**

```
Copy                 ⌘C
Paste                ⌘V
─────────
Split Right          ⌘D
Split Down           ⌘⇧D
Rename Pane…
─────────
Close Pane           ⌘W      [Palette.alertRed text]
Close Other Panes    ⌘⌥W
Close All Panes
```

The terminal text region keeps the existing NSMenu (Copy/Paste/Splits/Reset)
which gracefully degrades when the terminal app captures mouse. Result:
right-click works _somewhere_ on every pane, every time.

### A.3 Sidebar Pane Row Right-Click

`PaneSubItemRow` currently supports plain click (focus pane) and ⌘+click
(reveal in Finder / copy URL). It does not have a context menu. Add one.

**Items:** Focus / Reveal cwd / Rename… / `[separator]` / Close Pane (`⌘W`).

This is a separate management surface — users navigating from the sidebar
don't have to switch to the pane to close it.

### A.4 Command Palette `pane:` route extension

`PaletteHostController` already routes the `pane:` prefix. Register two
new actions:

- `Close pane: <name>` (one entry per pane in current workspace)
- `Close all panes in this workspace except focused`

Visible in palette when query matches "close" or `pane: close`. Searchable
via the always-on palette (`⌘K` or whatever the binding is).

### A.5 Pane-Internal Visible Close Pill (β-style overlay)

A unified hover-only close affordance appears at the bottom-left of every
pane. It is a separate element from the chip — not a chip extension.

**Pill spec:**

- Size: **22 × 14 pt** (matches `PaneFooterBar.chip` exactly so it
  overlays the chip slot in AI panes pixel-perfect).
- Corner radius: **3 pt**.
- Background: `rgba(247, 118, 142, 0.16)` (alertRed at 16%).
- Border: 0.5pt `rgba(247, 118, 142, 0.24)`.
- Glyph: `×` in mono 10pt bold, color `Palette.alertRed`.
- Position: absolute, `bottom: 5pt; left: 10pt` relative to the pane.
- Z-index above chip / OwnerSwatch.

**Animation:**

- Default: `opacity: 0`, `transform: translateY(4pt)`, not hit-testable.
- On pane-hover: opacity → 1, translateY → 0, **220 ms `cubic-bezier(0.16, 1, 0.3, 1)`**.
- On pane-unhover: reverse, 150 ms ease-in.
- On pill self-hover: bg `rgba(247, 118, 142, 0.32)`, border alpha 0.45,
  120 ms color tween. **No scale, no shadow expansion** — matches
  `BrowserBindingButton` restraint.

**Per pane type behavior:**

- **AI terminal pane.** The pill overlays the chip (same coordinates,
  same dimensions). Chip is hidden behind the pill during hover. After
  hover ends, chip returns. No DOM/state mutation needed — the pill is
  positioned absolute and rendered above.
- **Browser pane.** Pill overlays the OwnerSwatch slot (12pt slot at
  the very left of `BrowserFooterBar`). Pill uses the
  `browser-variant`: opaque dark backdrop (`rgba(0, 0, 0, 0.50)`)
  because the browser body is variable-color webpage content; salmon
  half-tint alone wouldn't read on a light page.
- **Plain shell pane.** No footer exists today. **Add a hover-only
  mini footer**: 22pt strip at `bottom: 0`, `rgba(0, 0, 0, 0.40)` bg
  (matches existing footer color), 1pt `white 0.06` top border,
  no other elements. Default `opacity: 0`. On pane hover, fades in
  in sync with the pill (220 ms). Static layout is unchanged.

**Width breakpoint:** AI pane below 220pt width — `PaneFooterBar`
already collapses model/effort segments here. The close pill remains
visible (it's at the same overlap as chip, which is always visible).
No special-case needed.

**Component:** Extract as `PaneCloseAffordance` (single SwiftUI view
parameterized on pane kind). Single source of truth for color, size,
animation curve.

### A.6 First-time Onboarding Hint

When user spawns the **second pane** ever (across app installs, tracked in
`UserDefaults` as `nusto.hint.paneClose.shown`), float a small hint above
the focused pane's footer:

```
[右键] pane 进行管理（关闭 / 拆分 / 重命名…）  ·  按 ⌘W 关闭
```

- Position: bottom of pane body, centered.
- Background: `rgba(28, 30, 34, 0.92)` + `blur(20)`, 6pt corners,
  0.5pt cyan border at 25%.
- Font: `Typography.tag`.
- Anim: fade in 200ms, hold 3s, fade out 400ms.
- Persistence: `UserDefaults` flag flips after first display, never
  shows again. (Localized — see §C.)

### A.7 Undo Close (Full-Fat — preserve PTY)

When a pane closes via any of the six paths, show a 5s toast at the bottom
of the focused window:

```
Pane closed  ·  Undo  ⌘Z   [5s countdown]
```

**Implementation: keep PTY alive for 5 seconds, do not kill child.** The
pane node is removed from the visible tree but retained in a quarantine
list keyed by paneId. After 5 seconds, the runtime is finalized and the
PTY child is killed (existing teardown path). If `⌘Z` or click-Undo
fires within 5s, restore the pane to its previous tree position.

**Tree restore:** capture `(parentNodeId, splitOrientation, ratio,
indexInChildren)` at close time. On undo, re-insert at the same
position, re-attach the surface to the existing terminal view via
PaneTerminalRegistry. The split tree must support this — verify with a
spike before final implementation.

**Edge:** if a second pane closes within the 5s window, the toast updates
to reference the most recent close, the previous pane's quarantine
expires immediately and is finalized. We do not stack undos. (Bulk
operations get a single undo for the whole batch — see §A.8.)

### A.8 Bulk Operations & Streaming Confirm

- **Close Other Panes** / **Close All Panes** route through
  `closePaneCascading` for each pane, all under one Undo toast that
  restores all of them.
- **Streaming confirm:** before any close, check
  `PaneAIRegistry.isStreaming(paneId)`. If true, show an inline
  confirm in the pane:

  ```
  Close pane while Claude is responding?
  Closing now will cancel the response and lose the in-progress
  output.
  [Cancel]  [Close anyway]
  ```

  Idle panes close immediately. Browser panes have the existing
  cascade-close confirm logic — keep it as-is.

### A.9 Edge — Last Pane Closed

When the last pane in a workspace closes:

- Workspace becomes empty. Show a centered CTA:

  ```
  This workspace is empty
  Last pane closed
  [+ New Pane  ⌘T]
  ```

- Workspace itself is **not** auto-closed.
- If user is on the last workspace and closes its last pane, same empty
  state — closing the *workspace* is `⌘⇧W` (window close).

### A.10 Right-Click Bug Fix Summary

Already explained in §A.2 — the chrome wrapper context menu is the fix.
Test cases:

- Right-click claude pane while claude is in mouse-reporting mode → menu appears.
- Right-click in terminal text region during mouse-reporting → CLI receives event (existing).
- Ctrl+right-click anywhere → existing override path (kept).

---

## §B — Settings Restyle

### B.1 Window Size

`SettingsRoot` `.frame(width: 760, height: 520)` → **`.frame(width: 960,
height: 680)`**. Industry median (VS Code 960×600, Linear 960×640, Slack
860×620). Detail-pane padding `20 → 32`, sidebar width `200 → 232`.

### B.2 Real Frosted Glass

Current background recipe:

```swift
.background(
    Rectangle()
        .fill(.regularMaterial)
        .overlay(Color.black.opacity(0.18))
)
```

The 18% black overlay kills translucency. Replace with:

```swift
.background(
    VisualEffect(material: .hudWindow, blending: .behindWindow)
        .overlay(Color(red: 0.058, green: 0.058, blue: 0.098).opacity(0.42))
)
```

**Why** `.hudWindow` + 42% surface tint:

- `.hudWindow` is what `ContextPopoverContent` already uses — visual
  consistency with the rest of nusto's floating chrome.
- 42% (vs current 96% effective) lets the desktop bleed through ~58%,
  which is the **point** of frosted glass.
- Color tint preserves Tokyo Night base hue in the glass.

Add an inset top-edge highlight to suggest the edge of glass:

```swift
.overlay(alignment: .top) {
    Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.5)
}
```

### B.3 Card Visibility

`SettingsRowCard` background `Color.white.opacity(0.025)` → **`Color.white.opacity(0.04)` + 0.5pt border `Color.white.opacity(0.06)` + inset top highlight `Color.white.opacity(0.04)`**. Cards stop melting into the glass.

### B.4 Search Bar Rebox

Current top search row is a flat `TextField` with magnifying glass + xmark.
Wrap the input in a 30pt boxed input matching `BrowserPane.URLRow`:

- 6pt corners, 0.5pt `Color.white.opacity(0.06)` border, `Color.black.opacity(0.30)` fill.
- Padded inside the existing 14pt outer padding.

### B.5 Sidebar Selection Indicator

Replace the current `.background(Color.white.opacity(0.05))` selected state
with:

- Background: `Color.white.opacity(0.04)` + 4pt corner.
- Left rule: 2pt × 14pt cyan vertical bar at `leading: -6pt`.
- Icon: cyan when active (existing), `subtleText` when inactive.

Matches the language used elsewhere (e.g. `PaneSubItemRow` hover hairline).

### B.6 Pane Title Treatment

`SettingsPaneShell` title currently `.font(.system(size: 16, weight: .semibold))`
— off-token. Replace with:

- Font: mono **13pt bold**, `tracking: 1.5`, `text.uppercase`.
- Underline: 28pt cyan at 50% opacity, 1pt height, 6pt below baseline.

Aligns with `Typography.sectionLabel` family and gives every Settings page
a hairline visual signature.

### B.7 Sidebar Background Tier

The sidebar receives a 10% darker tint than the detail pane to create a
subtle hierarchy without a hard divider:

```swift
.background(Color.black.opacity(0.10))
```

Detail keeps inheriting the glass directly. Existing 1px right border on
sidebar is replaced with `Color.white.opacity(0.05)` (already there — keep).

### B.8 i18n Hooks

Every visible Settings string moves to the i18n catalog. See §C.

---

## §C — i18n Base Build

### C.1 Language Strategy

- **Default**: follow system locale (`Locale.preferredLanguages`).
- **Override**: in-app dropdown in Settings → General → Language section.
  Persists to `SettingsModel.General.languageOverride`. Values:
  `system / "en" / "zh-Hans"`. Default `system`.
- **Languages shipped**: English (source) + 简体中文.
- **Out of scope**: zh-Hant.

### C.2 Storage Format

Use **`Localizable.xcstrings`** (Xcode 15+ catalog). Two reasons:

- Native Xcode editing, no need for command-line tooling.
- Code uses `String(localized:)` everywhere — no key lookup at runtime,
  Xcode statically extracts keys at build time.

### C.3 Scope of Strings

- **Localized**: every user-visible string — UI labels, tooltips, alerts,
  confirm dialogs, palette descriptions, menu items, helper text.
- **Not localized**: log messages, error console output, debug-only text,
  command names (`/model`, `/effort`), strings rendered by Ghostty
  (we don't control them), CLI program output, file paths, identifiers.

### C.4 Override Mechanism

Apply override at app launch:

```swift
if let override = settings.general.languageOverride, override != "system" {
    UserDefaults.standard.set([override], forKey: "AppleLanguages")
}
```

Setting `AppleLanguages` requires app restart for full effect. Show a
"Restart nusto" inline button when the user changes the dropdown,
mimicking how macOS System Settings handles language change.

### C.5 String Extraction Workflow

- Phase 1 (this PR): replace **all hardcoded strings touched by §A, §B, §D, §E**
  with `String(localized:)`. New code goes through the catalog from day one.
- Phase 2 (out of scope here, follow-up): sweep remaining hardcoded strings
  pane-by-pane in subsequent PRs. Tracked via `// FIXME: i18n` comments
  added to all currently-untouched strings as a manual TODO list.

### C.6 zh-Hans Translation

Initial pass by author. Final review pass by a native speaker before
release.

---

## §D — URL Click Routing

### D.1 Trigger Fix

Currently `GhosttyActionEvent.openURL` only fires when the user holds
modifier keys per Ghostty defaults — many users plain-click and nothing
happens. Add a startup config override in `GhosttyApp.init`:

```swift
let overrides = """
background-opacity = 0
mouse-shift-capture = false
""" + linkClickConfig
```

**`linkClickConfig`**: enable plain-click on URLs without modifier. Verify
Ghostty's actual config key for this (likely `mouse-link-trigger` or
similar — check `ghostty +show-config` output during implementation).
Spec assumes this config exists; if it doesn't, fallback is to detect URL
clicks by intercepting `mouseUp` and scanning the cell at click coordinates
ourselves. Prefer config-based; fallback only if needed.

### D.2 Sink Routing

Replace `AppModel.openURLSink`:

```swift
GhosttyActionDispatcher.shared.openURLSink = { [weak self] url in
    guard let self else { return }
    let modifiers = NSEvent.modifierFlags
    if modifiers.contains(.command) {
        NSWorkspace.shared.open(url)
        return
    }
    self.routeURLToBrowserPane(url, source: <pane id from event>)
}
```

The `openURL` event already carries the source pane id — keep it through
to the sink (currently `_` discarded in dispatcher). Update the sink
signature to `(URL, paneId: UUID)`.

### D.3 Smart Reuse Algorithm

```
Given source pane in workspace W, target URL U:

1. Find unbonded browser pane in W (owner == .free):
   - If found, navigate it to U. Done.
2. Else:
   - spawnBrowserPane(near: sourcePaneId, owner: .free)
   - Navigate the new pane to U.
```

`spawnBrowserPane(near:owner:)` already splits to the right of the source
pane. Reuse as-is.

### D.4 Modifier Behavior

- Plain click → smart reuse / right-split (D.3).
- ⌘+click → `NSWorkspace.shared.open(url)` (system default browser).
- Other modifiers (⌥, ⇧) → fall back to plain click (no special meaning).

### D.5 URL Parse Fallback

`GhosttyActionEvent.swift:66` returns nil if `URL(string: raw)` fails
(common for URLs with spaces or unicode chars). Add a fallback:

```swift
let url = URL(string: raw)
    ?? URL(string: raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
```

Drop only if both fail.

---

## §E — Remote Keep-Alive

### E.1 Settings Field

Add to `SettingsModel.Remote`:

```swift
var keepAlive: Bool = true
```

Custom decoder defaults to `true` for old `settings.json` files. Mirror
the toggle in:

- `RemoteStatusPopover` (primary entry, see E.4)
- `RemoteSettingsPane` (Settings pane, label "Auto-reconnect")

### E.2 Reconnect State Machine

`RemoteController.listen()` no longer `return`s on error. Instead it calls
`handleFailure(error)`. Same change to `publishLoop()` and
`startConnection()`'s post-WS-construction failures.

Add to `RemoteConnectionState`:

```swift
case reconnecting(attempt: Int, nextRetryAt: Date)
case revoked         // permission removed by cloud
case deviceRemoved   // device deleted by cloud
case rateLimited(until: Date)
case versionMismatch
```

Existing `.error(String)` is kept for unclassified errors, but the new
classified states take precedence for known failure kinds.

### E.3 Failure Classifier

New file `Sources/Remote/RemoteFailureClassifier.swift`:

```swift
enum RemoteFailureKind {
    case networkDown           // pause until NWPathMonitor satisfied
    case transient             // backoff retry
    case rateLimited(after: TimeInterval)
    case revoked
    case deviceRemoved
    case versionMismatch
    case unknown               // retry, but slower
}

static func classify(error: Error) -> RemoteFailureKind
static func classify(httpStatus: Int, retryAfter: String?) -> RemoteFailureKind
static func classify(wsCloseCode: Int) -> RemoteFailureKind
static func classify(appErrorCode: String, payload: Data?) -> RemoteFailureKind
```

#### Classification Matrix

| Trigger | Kind | Action |
|---|---|---|
| `NWPath unsatisfied` | `networkDown` | Pause, wait for `satisfied` |
| TCP refused / TLS handshake fail | `transient` | Backoff retry |
| HTTP `500/502/503/504` | `transient` | Backoff retry |
| HTTP `429 + Retry-After` | `rateLimited` | Honor server's seconds |
| HTTP `401` | `revoked` (token invalid) | Stop, clear token, mark unauth |
| HTTP `403` | `revoked` (perm removed) | Stop |
| HTTP `404 / 410` | `deviceRemoved` | Stop, clear creds |
| WS close `1000 / 1001` | `transient` | Backoff retry (server restart) |
| WS close `1008` | `revoked` | Stop |
| WS close `4001-4003` | `revoked / deviceRemoved / versionMismatch` | Stop |
| WS close `4101 / 4102` | `rateLimited` (server-coordinated delay) | Honor close-frame `reason` field for seconds |
| App event `unauthorized / forbidden / device_removed` | corresponding stop | Stop |
| App event `rate_limit + retryAfter` | `rateLimited` | Honor payload |
| Read 60s silence / ping timeout | `transient` | Backoff retry |

### E.4 Backoff with Jitter

```
attempt 1 → 1s ± 0.5s
attempt 2 → 2s ± 1s
attempt 3 → 5s ± 2s
attempt 4 → 15s ± 5s
attempt 5+ → 30s ± 10s (cap)
```

On successful connect, attempt counter resets to 0. The ±jitter is
random uniform — prevents thundering-herd reconnects when many clients
recover after a server outage.

### E.5 Network & Sleep Awareness

New file `Sources/Remote/NetworkPathObserver.swift`:

- Wraps `NWPathMonitor`.
- Publishes `.satisfied` / `.unsatisfied`.
- On `.unsatisfied`: notify controller, controller cancels current retry
  task and sets state to `.reconnecting(attempt: 0, nextRetryAt: .distantFuture)` with subtitle "Waiting for network…".
- On `.satisfied`: notify controller, retry **immediately** (skip current
  backoff), reset attempt counter.

New file `Sources/Remote/SystemSleepObserver.swift`:

- Subscribes to `NSWorkspace.willSleepNotification` / `didWakeNotification`.
- On `willSleep`: controller closes WS cleanly, sets state to
  `.reconnecting(0, .distantFuture)` with subtitle "Mac is asleep".
- On `didWake`: 1s buffer (let NWPathMonitor settle), then immediate
  reconnect.

### E.6 WebSocket Health Probe

Use `URLSessionWebSocketTask.sendPing(pongReceiveHandler:)`. Schedule a
ping every 30s. If no pong within 5s → treat as `transient` failure,
trigger `handleFailure`.

Side benefit: read loop no longer needs explicit timeout; ping/pong
catches dead connections fast.

### E.7 UI

`RemoteStatusPopover` adds three new states:

**`reconnecting`** — show inline banner with countdown:

```
[spinner] Lost connection. Retrying…       in 5s · attempt 3
```

**`revoked`** — red panel + "Re-pair from scratch" CTA. Uses existing
`reasonBlock` style.

**`deviceRemoved`** — red panel "This Mac was removed from your cloud
account. Local credentials cleared." + "Register again" CTA.

**`rateLimited(until:)`** — warning panel with absolute remaining time:
"Slowing down per server request. Retrying in 2m 13s."

**`versionMismatch`** — warning panel "Your nusto version is too old for
the current cloud protocol. Update to reconnect." + "Open About" CTA.

### E.8 Server Cooperation Contract

Captured here for the backend team's awareness:

- HTTP handshake uses accurate status codes. Auth revoke is `403`, not
  200-with-error-payload.
- Rate limiting always returns `429 + Retry-After: NN`. Client honors
  blindly.
- WebSocket close codes:
  - `4001` — permission revoked.
  - `4002` — device removed (cleanup credentials).
  - `4003` — protocol version mismatch (prompt update).
  - `4101` — soft retry-later (60s).
  - `4102` — maintenance (5min).
- App-level error events use codes: `"unauthorized"`, `"forbidden"`,
  `"device_removed"`, `"rate_limit"` (with `retryAfter` field),
  `"version_too_old"`.

### E.9 QPS Protection Summary

- All "stop" classifications produce **zero retries**. No reconnect task
  is ever created.
- 429 / `rate_limit` / WS 4101-4102 honor server's hint exactly.
- Unbounded retries (`transient` only) cap at 30s ± 10s = ≤ 2 attempts/min
  per client.
- `±10s` jitter at the 30s cap prevents synchronized client reconnect
  storm after a server recovery.
- Mac sleep produces zero requests during the sleep window.

### E.10 forget() Path

`RemoteController.forget()` already calls `stopConnection`. Verify it
also cancels any pending `reconnectTask` — add explicit cancel to be
safe. State after `forget()` is `.unregistered` regardless of any
prior `revoked`/`deviceRemoved` state.

---

## Implementation Phasing (within single PR)

The PR is one bundle but reviewers need a logical reading order. Suggested
commit sequence:

1. **i18n base.** Add `Localizable.xcstrings`, language override field,
   General pane Language section. No string sweeps yet.
2. **macOS menu bar.** AppDelegate menu setup + responder chain wiring.
   New shortcuts (Close Other, Close All).
3. **Pane right-click + sidebar right-click + bug fix.** Chrome
   context-menu wrapper, mouse-capture exemption for chrome.
4. **Pane close pill (§A.5)** + shell mini-footer + onboarding hint.
5. **Undo close** + bulk close + streaming confirm + last-pane empty state.
6. **Palette `pane:` close action.**
7. **Settings restyle.** Window size, glass recipe, cards, sidebar,
   title treatment, sidebar tier.
8. **URL routing.** Ghostty config override + sink rewrite +
   smart-reuse algorithm + percent-encoding fallback.
9. **Remote keep-alive.** Settings field, state machine, classifier,
   network/sleep observers, ping/pong, popover states.
10. **i18n string sweep** for all strings introduced or touched in
    above commits.

## Testing

- **Manual UI tests** for each visible change (close pill animation, glass,
  hint, undo). Visual regression via the new screenshot pipeline if
  available; otherwise manual.
- **Unit tests** for `RemoteFailureClassifier` (one test per row of the
  matrix).
- **Integration test** for keep-alive: harness the WebSocket with a
  mock that fires close codes 4001/4002/4101 etc.; assert state
  transitions and absence of reconnect tasks where required.
- **Manual sleep/wake test** via `pmset` + observable state changes.

## Open Questions

- Ghostty plain-click URL config key — verify exact key during
  implementation. If unavailable, falls back to manual click detection
  (D.1 fallback path).
- Undo close PTY-preservation requires a spike on whether
  `PaneTerminalRegistry` allows detach + reattach without re-init. If
  it doesn't, fall back to the simple-respawn variant for v1.
- Server team alignment on close codes 4001-4003 / 4101-4102. The
  client side ships its mapping; server can adopt at its own pace.
  Until adopted, those codes are simply "unknown" → transient.
