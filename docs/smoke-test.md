# Nusto Smoke Test

Use this checklist after a local build. Automated XCTest covers the internals; this file keeps the manual app pass short.

## Core App

1. Launch `Nusto.app`.
2. Default pane runs zsh; type `echo hello` and expect output.
3. Press `Cmd+D`; expect a split to appear on the right.
4. Press `Cmd+W`; expect the focused pane to close.
5. Type `claude`; expect Claude Code to start if the CLI is installed.
6. Press `Cmd+N`; expect a new workspace.
7. Press `Cmd+Opt+1`, then `Cmd+Opt+2`; expect workspace switching. (Plain `Cmd+1`/`Cmd+2` now switch tabs within the current workspace — see Workspace Tabs below.)
8. Press `Cmd+Shift+N`; expect a new window.

## Workspace Tabs

1. In the active workspace, click the `+` button at the right end of the tab bar; expect a new tab to appear named after the workspace's cwd (e.g. `~/work/gitlab/nusto`).
2. Click the new tab; expect the pane area to switch to the new tab's tree (placeholder leaf, fresh shell).
3. **Keep-alive**: in the first tab, make a split with `⌘D` if there is none, run a command that fills the screen, then scroll up into the scrollback and note the exact viewport position and the divider position. Switch to the second tab, then switch back. Expect the scrollback viewport and divider positions to be **pixel-identical**, with no one-frame-late resize or reflow flicker. Type a command — it must land in the **visible** tab's shell (not the tab you came from). Then close panes with `⌘W`: while more than one tab remains, closing a tab's last pane also closes that tab and activates its neighbour — the undo banner still appears, and `⌘Z` recreates the tab at its old position with its pane alive. When only one tab remains, closing its last pane shows the empty-workspace view instead; type — the text must go nowhere (no hidden tab's shell receives it); open a new tab and type — it lands there.
4. Look at the sidebar's workspace list: each workspace renders as ONE rounded card — a small uppercase header (chevron + name) plus its tab rows inside. The selected workspace's card has a cyan border + faint cyan fill; background workspaces are quiet neutral cards with visible gaps between them. Tab rows are pure text rows — no leading type icon, no shortcut badge; vendor chips (Claude, Codex, shell `>_`, browser) appear only on the pane sub-rows of the selected workspace's active tab, which expands to show them under its title. Everywhere else tabs stay slim rows with `.middle` truncation and only a hover close ×. When an AI pane in a tab signals attention, a small red dot appears immediately before that tab's name.
5. **Rename**: double-click a tab name in the tab bar (or its row in the sidebar) — expect an inline text field with all text selected. Type a new name, press Enter; expect the tab name to update everywhere. Press Esc instead — expect the rename to cancel and the old name to remain.
6. **Right-click rename**: right-click a tab — expect a "Rename" menu item that opens the same inline edit.
7. **Validation**: try to rename to an empty string or > 40 characters — expect the rename to silently revert to the previous name.
8. **Keyboard shortcuts**:
   - With multiple tabs open, press `⌘1`, `⌘2`, etc. — expect to jump to the corresponding tab in the current workspace (positions 1–9).
   - Press `⌃Tab` — expect the next tab to activate (wraps to first after last). `⌃⇧Tab` goes the other way.
   - Press `⌘⌥1`, `⌘⌥2`, etc. — expect to jump to that workspace (previously `⌘1`-`⌘9` was workspaces; that binding moved here).
   - Press `⌘⌥→` / `⌘⌥←` — expect to cycle workspaces.
9. **⌘N hint visibility**: with wide tabs (window > ~600 px), each tab should display its `⌘1`–`⌘9` hint on the right. Narrow the window — at very small widths, the hint disappears (only icon-less name remains).
10. **Gallery scroll**: open many tabs (e.g. 8–10). When the tab strip overflows, expect horizontal scroll to engage and the active tab to stay centered (Ghostty-style — neighbours remain partially visible on either edge). Switching to a tab near the edges should auto-scroll it toward the centre.
11. **Attention dot**: in any non-active tab, when its AI pane (Claude / Codex) emits a "task done" signal, expect a small red dot to appear to the left of the tab name. The dot also appears on the corresponding sidebar `SidebarInactiveTabRow`. Activating the tab clears the dot.
12. **One-surface chrome**: the active tab's spot + skirt outlines and the pane card's gapped top hairline read as one visually continuous 0.5 pt line; the hairline yields under the active spot, including over the skirt arcs. The spot area is unfilled and shows the same translucent backdrop as the pane card; no doubled lines at the arc joints; no cyan rim leaking past the spot's rounded corners. Switch tabs a few times — the hairline gap slides with the spot during the 0.18 s animation instead of jumping. **Acceptance gate (owner sign-off):** the spot/skirt stroke opacity (shipped at white 0.10 in `WorkspaceTabBarSpot`) is confirmed visually by the owner; if it is tuned, the constant matches the signed-off value before merge.
13. **Floating mode**: hide the sidebar (or switch the chrome mode toggle). Expect the first tab flush against the pane card's left edge with its rounded corners kept, and the tab strip fully below the traffic-light buttons. The pane card top hairline runs the full width except the gap under the active spot. **Leftmost-tab corner rule**: while the FIRST tab is active, the pane card's top-left corner is square and the hairline runs unbroken from the card's left edge into the spot's left edge; activate any other tab and the corner rounds again (12pt) — switch back and forth to see the square ↔ rounded toggle. With many tabs open (gallery scroll), scroll the strip horizontally — the gap tracks the active spot, clamps at the card edges, and the hairline runs full-width again once the active tab is scrolled fully out of view.
14. **Close all tabs in a workspace** one by one; expect the workspace itself to close when the last tab is removed.
15. **Restart nusto**; expect the previously open workspaces + tabs to restore from `~/.config/nusto/workspaces.json` (v2 schema). Tab names persist (user renames AND default cwd-derived names). Right after relaunch, only each workspace's **active** tab is live — its shell is already spawned. Every other tab stays lazy: switching to it the first time spawns its shell then (one-time mount, same as pre-keep-alive switching); every switch after that is instant with scroll position preserved.
16. **Sidebar hierarchy (2026-07 card design)**: the selected workspace is one cyan-bordered card; inside it the active tab is a neutral pill with its pane sub-rows. Background workspaces render as neutral cards with no pane expansion — exactly one workspace reads as selected. Collapse a workspace whose pane has an attention dot — a small red bubble appears at the end of its card header. Empty a tab of all panes — an italic "Empty workspace · click + to add a tab" hint renders where the pane rows would be.
17. **Clipboard in the rename field**: double-click a workspace section label or a tab title (sidebar block title or top tab bar) to open the rename field. Press ⌘V — expect the clipboard text to paste (previously it typed a literal "v"). Also verify ⌘X (cut), ⌘C (copy), and ⌘A (select all) while the field has focus. Enter commits; Esc cancels.
18. **Rename propagation (I3)**: in a workspace with a single tab, rename that tab from the top tab bar — expect the sidebar's active-block title to show the new name immediately, while the workspace section label above it keeps its own (separate) name.
19. **Multi-window (known limitation)**: press `⌘⇧N` to open a second window, then switch tabs in one of the windows. Terminal views are shared app-wide and one NSView can only live in one window, so the other window may show a **silently blank pane area** for tabs whose views are hosted in the first window (before keep-alive mounting, the views visibly teleported between windows instead). Documented limitation — per-window view layers are a separate project, not part of this change.
20. **Drag to reorder tabs**: drag a tab sideways in the top tab bar — the dragged tab follows the cursor while the other tabs slide aside with an animation to open the landing slot; release to commit (works at the first and last positions too).
    - The `⌘1`–`⌘9` badges follow the new order immediately, and pressing `⌘1`…`⌘9` activates the tab now at that position.
    - Single-click select, second-click rename, and the right-click menu still work on every cell (plain click without moving).
    - Gallery-scroll mode (many tabs): drag reorder works; the strip does NOT auto-scroll during the drag.
    - Quit and relaunch: the new tab order persists.

## Heartbeat

Debug builds default to `http://localhost:3000`; Release builds require `NUSTO_SERVER_BASE_URL=https://...`.

1. Start a local heartbeat endpoint on port 3000, or point Settings -> Remote -> Server URL at a dev server.
2. Launch the app.
3. Open Settings -> About.
4. Expect Heartbeat to move from `Waiting for first heartbeat` to a server time.
5. Expect `Interval: 3600s` unless the server returns a different `heartbeat_interval_seconds`.
6. Register remote pairing, if available, then keep the same server running.
7. Expect later heartbeat requests to keep the same `installation_id` and include remote credentials once both token and `mac_device_id` exist.
8. After pairing, on the Mac open a brand-new pane and leave it as a plain shell
   (do not start `claude` or `codex`). In remote-web's session list, expect that
   pane to appear within ~1 s with kind label "shell" (not hidden, not labelled
   as AI). Switching to it should show the live shell prompt.

Server response for a no-update heartbeat:

```json
{
  "ok": true,
  "data": {
    "server_time": "2026-05-05T10:00:00.000Z",
    "heartbeat_interval_seconds": 3600,
    "update": {
      "update_available": false
    }
  }
}
```

## Update

The update button should appear only after download and verification are complete.

1. Serve a heartbeat response with `update_available: true`, a newer numeric-dot `version`, an HTTPS `download_url`, and a SHA-256 for the zip.
2. Zip layout must contain `Nusto.app` at the archive root.
3. The staged app must use the same bundle id as the running app.
4. The staged app version must exactly match the heartbeat `version`.
5. The running app and staged app must be signed with a matching Team ID or certificate common name.
6. Open Settings -> About and watch Update move through downloading/verifying.
7. Expect the right titlebar update button to appear only at `Ready to install <version>`.
8. Click the update button, choose `Install and Relaunch`, and expect Nusto to quit, replace the app, and relaunch.

For local ad-hoc builds, successful update verification is expected to fail with `Use a signed build to test app updates.` Heartbeat and failure diagnostics can still be tested without a signed app.

## Animation regression (added 2026-05-05)

Open the app with system Reduce-Motion **OFF**.

**Modals** — expect 0.22s scale+fade in/out:
- [ ] ⌘⇧M opens Atlas with scale-and-fade entry; scrim dims around a 28pt-inset card
- [ ] Top-left ✕ closes Atlas with scale-and-fade exit
- [ ] Click on the dim scrim outside Atlas closes it
- [ ] Esc inside Atlas closes it
- [ ] Hover the ✕: red highlight + red border appears
- [ ] Right side of Atlas toolbar shows "⌘⇧M · ESC" hint text (informational)
- [ ] ⌘P opens command palette with scale-and-fade
- [ ] Memory Picker (insert-memory shortcut) scales-and-fades in and out
- [ ] Save-Selection-As-Memory modal scales-and-fades in and out

**Inline** — expect crossfade or slide, never an instant pop:
- [ ] Double-click an active workspace tab → name fades to rename field
- [ ] Switch active workspace → cyan capsule fades, doesn't pop
- [ ] AI session start in pane → spinner fades into AI subtitle status slot
- [ ] Hold ⌘ over an AI subtitle row → cyan affordance line fades in
- [ ] Pane search overlay status: type to match → counter crossfades
- [ ] Pane search overlay status: type unmatched → "No match" crossfades
- [ ] Context popover with empty session → empty state fades to category list when context arrives
- [ ] Context popover category header click → child rows slide-in from top + fade
- [ ] Context popover (Claude only): eviction candidate fades in once available
- [ ] Atlas with no nodes → fades to populated graph when memories load
- [ ] AtlasGraphView "Computing layout…" appears/disappears via fade
- [ ] Palette result types: switch query prefix (memory: → pane: → memory:) → results crossfade

**Reduce-Motion ON** (System Settings → Accessibility → Display → Reduce motion):
- [ ] Re-test all of the above — every transition becomes instantaneous
- [ ] Nothing is stuck or missing; all three Atlas escape routes still work
- [ ] All three modals still open and close on their respective triggers

## Translucent window (Window opacity + Background blur)

Run the steps below on a Mac with a brightly colored or photographic
desktop wallpaper.

1. Launch nusto. Open Appearance settings.
2. Drag **Window opacity** to ~0.5 and **Background blur** to ~30.
   - Wallpaper colors should be visible through the entire window:
     terminal text area, sidebar, gutters, titlebar.
   - Wallpaper should look genuinely blurred (frosted glass), not
     just dimmed.
3. Inspect the four edges of the window. There should be **no** gray
   hairline border on any edge.
4. Toggle the sidebar pin (`Cmd+B`):
   - **Pinned:** sidebar shares the window backdrop with no separate
     tint.
   - **Floating** (mouse over left edge after unpinning): sidebar
     overlays the workspace area with a subtly darker tint, sidebar
     text remains readable on top of terminal content.
5. Open a second window (`Cmd+Shift+N`). Drag opacity slider in
   Settings — both windows update together (settings are global). No
   flicker; neither window should retain old values.
6. Quit and relaunch — opacity and blur values persist across launches.
7. Pre-existing settings file with `sidebarInheritsBackground` field
   loads cleanly (the field is silently ignored).

## Regression checks (translucent window)

- Memory Atlas (`Cmd+Shift+M`): overlay still renders correctly on top
  of the transparent backdrop.
- Modal scrim (palette `Cmd+K`, memory picker `Cmd+Shift+I`): scrim's
  own dim still reads correctly.
- Quota bar in titlebar: titlebar accessory continues to layout.
- PseudoFullscreen (titlebar double-click or green button): toggle
  works and transparency is preserved.

## About pane refactor

1. Cold-launch nusto. Open `Settings → About` **before** the first heartbeat
   completes (open settings within the first second). Confirm:
   - Display reads `Update status pending` with subtitle `Not checked yet`.
   - The `Check for updates` button is enabled.
2. Wait until the first heartbeat lands. Confirm display becomes either
   `You're on the latest version` (cyan ✓) or one of the in-progress update
   states.
3. Click **Check for updates** while online with no update available. Confirm:
   - Button morphs to `Checking…` with an inline spinner, becomes disabled.
   - Status row reads `Checking for updates…`.
   - After at least 600 ms (even on fast networks), state transitions to
     `You're on the latest version` with the cyan ✓.
   - Subtitle reads `Last checked · just now`.
4. Leave the pane open ~90 seconds. Confirm the subtitle text ticks naturally
   (`just now` → `1 min ago` → `2 min ago`).
5. Disable the network. Click **Check for updates**. Confirm: `Checking…` for
   ~600 ms, then a red dot + heartbeat error string. Subtitle preserves the
   last successful timestamp.
6. Use a staging fixture that returns `update.available`. Click
   **Check for updates**. Confirm:
   - State machine walks `Checking… → Downloading → Verifying → Update ready`.
   - Ready-to-install layout: cyan dot, `Update ready · Nusto vX.Y`, subtitle
     `vCurrent → vTarget · Last checked · X ago`, scrollable release notes
     (long notes scroll inside a ~100 pt height; short notes shrink the card),
     single primary cyan **Install and Relaunch** button (no `Not Now`).
7. Click **Install and Relaunch**. Confirm app relaunches on the staged
   version (existing flow, unchanged).
8. Click the **Website** chip beneath the About title. Confirm default
   browser opens `https://nusto-remote.alibaba-inc.com/marketing/`. Hover
   first; tooltip shows the URL.
9. Click the **GitHub** chip. Confirm
   `https://github.com/yangjike-ai/nusto` opens.
10. Tab to each chip and the action button; trigger via Return / Space.
    Confirm keyboard navigation works.
11. Run VoiceOver. Confirm labels read sensibly:
    - Chips: "Open Nusto website", "Open Nusto on GitHub".
    - Status icons announce nothing (decorative — `accessibilityHidden`).
    - Card reads as a coherent group: status text + subtitle + button.

## Regression checks (About pane)

- Title-bar `UpdateStatusButton` continues to display only when
  `state == .readyToInstall`, and its popover still calls
  `controller.installReadyUpdate()`. The two install entry points coexist.
- Heartbeat scheduler still fires its hourly cadence after the manual
  triggerNow path settles (leave the app running > 1 hour and verify a new
  request).
- Multi-window (`Cmd+Shift+N`): About in either window reflects the same
  shared state simultaneously.
- Settings persistence: opening / closing Settings does not modify any
  `settings.json` field (the About pane is read-only).

## Grok Build CLI

Use the official Grok Build CLI (`grok`). These checks intentionally keep
status tracking and experimental account usage as separate permissions.

1. With both Grok permissions disabled, launch Nusto and run `grok` in a pane.
   - The pane is identified as **Grok** with Nusto's uppercase `G` badge.
   - No `grok agent stdio` helper is started.
   - No managed file is added under `$GROK_HOME/hooks`.
   - The title bar does not render an empty Grok quota card.
2. In Settings → Quota → Grok Build, confirm:
   - **Show Grok in titlebar** defaults on.
   - **Track Grok session status** defaults off.
   - **Read account usage (experimental)** defaults off.
   - Diagnostics distinguish detected, hook, permission, unsupported,
     unauthenticated, unavailable, and stale states.
3. Enable only session tracking.
   - Nusto installs only its own hook file and user-private event bridge.
   - Submit a prompt: the pane becomes busy.
   - Let the model reach `Stop(reason=end_turn)`: the pane remains finishing,
     not idle.
   - The matching durable `turn_completed` record makes the pane idle.
   - A `cancelled`, refusal, or max-turn durable terminal returns the pane to
     idle without a successful-completion banner.
   - A permission notification raises attention but does not complete the turn.
   - `StopFailure` is shown as failed/attention and is not converted into a
     successful completion by a later terminal.
   - `SessionEnd` or process exit clears the Grok session without posting a
     false completion.
4. Enter a unique secret-looking string in a synthetic hook payload, then
   inspect Nusto's managed event bridge. Only the documented allowlisted
   metadata may appear; the secret, prompt, assistant text, tool payload, and
   raw JSON must be absent. Confirm file permissions are `0600`, and a bridge
   prefilled to 4 MiB rotates before the newest event is appended.
5. Background Nusto for at least the configured unfocused threshold and finish
   one semantic turn that emits both Hook and OSC notification paths.
   - Status and the red attention dot update immediately.
   - Notification Center shows one banner/sound for the turn.
   - Native OSC wording wins when it arrives during the short wording grace.
   - Permission, error, and completion remain separate semantic events.
6. Enable only experimental account usage.
   - One short-lived `grok agent stdio` request runs at a time.
   - A real percentage, period kind, and reset time render without a fake
     `5h` period.
   - Sign-out reports **Unauthenticated**; a CLI without the extension reports
     **Unsupported**; timeout reports **Unavailable** or a clearly marked
     **Stale** cached value. None of these render as `0%`.
   - Disabling the permission cancels the helper and clears the in-memory
     Grok usage result without changing the other providers.
7. Test effective `GROK_HOME` precedence:
   - Settings override wins over inherited `GROK_HOME`, which wins over
     `~/.grok`.
   - Relative, missing, root, user-home, overly broad, and symlink paths are
     rejected and never created.
   - Replacing an already selected Home with a symlink or a different inode is
     rejected before hook, session, billing, or Atlas access.
   - Switching valid home A → B stops A watchers, ignores late A results,
     reloads B memory/status/usage, and moves only the Nusto-owned hook when
     tracking is enabled.
   - A second live Nusto instance cannot replace the first instance's active
     Grok hook generation.
8. Open Memory Atlas.
   - `$GROK_HOME/memory/MEMORY.md` and one-level workspace `*/MEMORY.md` files
     appear read-only.
   - Session summaries are absent.
   - The same canonical `AGENTS.md` or memory file is not duplicated through
     aliases.
9. In a terminal, verify ordinary shell parity:
   - `grok`
   - `grok --continue`
   - `grok --resume <exact-session-UUID>`
   Nusto adds no session picker and does not launch Grok from Remote.
10. Keep the Browser feature flag off. The Browser pane and its MCP settings
    remain hidden; Nusto never edits `~/.grok/config.toml`. In a build with the
    existing Browser flag enabled, the Grok tab copies a command whose
    executable path points at the running bundle's `nusto-mcp`.

## Grok Remote compatibility

Run these checks against the corresponding Mac/Remote versions without
changing the existing terminal gestures:

1. New Mac before `server.hello`, or new Mac connected to an old Remote:
   Grok sessions publish as `other`; quota remains legacy v1 with no Grok
   provider.
2. New Remote with an old Mac: the three-provider legacy quota UI continues to
   render.
3. New Mac + new Remote: hello negotiation forces a republish; Grok session
   kind and quota v2 appear, with four horizontally snapping provider cards.
4. Roll back from a new Mac to an old Mac while the Web client remains open:
   online stale Grok cache disappears; an explicitly offline cached v2
   snapshot may remain marked stale.
5. At 390×844 and 344 px drawer widths, swipe every card, including both
   middle cards. The active dot follows the closest real card, quota swipes do
   not close the drawer or page the terminal, and the existing pull-to-refresh
   behavior is unchanged.
6. With a hardware keyboard, Left/Right moves between quota cards. With
   VoiceOver, each card announces provider, period label, percentage, reset,
   and text status once; the decorative `G` is hidden from accessibility.
7. Exercise Grok `Unauthenticated`, `Unsupported`, `Unavailable`, and `Stale`
   states in light and dark appearance. No state relies on color alone.

Real `summary.json` / `signals.json` model, effort, and context display remains
an explicit manual acceptance gate until a current-version sanitized fixture
is available; the UI must show unavailable rather than infer a schema.

## 更新链路验证

v1.0.43 → v1.0.44 为一次空变更发布，用于验证 App 内交换（in-app swap）的自动更新流程端到端可用。
