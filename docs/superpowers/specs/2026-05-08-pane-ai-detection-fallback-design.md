# Pane AI Detection: Layered Fallback

Footer (`PaneFooterBar`) and sidebar AI subtitle rows currently fail to render whenever the foreground process of a pane's PTY is `node` (or another runtime) hosting an in-process AI CLI — the most common case being `claude` installed via nvm / fnm / volta / asdf, where `proc_pidpath` returns the node binary path and `AIKind.detect("node")` returns nil. A first-time user whose claude install resolves through a Node version manager sees no footer at all, even though the AI session is running fine.

This spec adds three additional detection layers so the footer surfaces under every realistic install configuration.

## Goals

- Footer must render within ≤2s of a recognized AI CLI starting in a pane, regardless of how the user installed it (Homebrew, npm-global, nvm, fnm, volta, asdf, pnpm dlx, bun, custom shim).
- Recovery is automatic — no user-visible install-step delta required.
- Detection failure mode is obvious in logs (so future installation pathologies are diagnosable).
- No regression for the existing process-name + child-walk path.

## Non-goals

- AI kinds beyond the existing `AIKind` enum (claude / codex / gemini / cursor / aider / copilot / continue).
- Detection of plain shells running long-lived AI-adjacent commands (e.g., `npm test` in a non-AI pane).
- Detection across SSH / tmux / docker session indirection.
- Visual scrollback fingerprinting (L7 in the brainstorm) — speculative payoff, costly read path.
- Reverse-mapping `~/.claude/projects/<hash>/` SHA back to a cwd (L6 in the brainstorm) — defer to a follow-up.

## Existing detection chain (recap)

`PaneFooterBar.swift:23` only renders when `aiRegistry.aiKindByPaneId[paneId]` is non-nil. Today that dict is populated by exactly one path:

`PaneAIPoller.resolve(pids:)`:

1. `processName(pid)` → `AIKind.detect(basename)`. (L1)
2. If nil, walk one level of children, run `AIKind.detect` on each. (L2 — added in commit `0036df1` to fix codex's node wrapper.)

`NustoClaudeEventListener` watches `/tmp/nusto-cc-events.jsonl` (written by the installed claude hook) and currently only flips the **busy** flag on the registry — it never sets `aiKind`.

## New detection layers

### L3 — argv scan via `KERN_PROCARGS2`

Add `ProcUtils.processArgs(pid:) -> [String]` that calls `sysctl(KERN_PROCARGS2)` to read the full argv of a PID. Run `AIKind.detect` against the basename of every arg. First match wins; the `cwd` for the registry comes from the matched-arg-bearing PID.

This catches the in-process Node case: `argv = ["node", "/path/to/.nvm/.../node_modules/.bin/claude", ...]` → `AIKind.detect("claude")` matches.

Order in `PaneAIPoller.resolve`: L1 → L2 → **L3 fallback on the original PID's argv**. If L3 also misses, the pane stays unclassified for now.

### L4 — hook-driven kind elevation

Modify `NustoClaudeEventListener.dispatch(line:)` so any of `SessionStart` / `UserPromptSubmit` / `Stop` / `Notification` events for a recognized TTY ALSO set `aiKind = .claudeCode` on the matching pane (in addition to the existing `setBusy` calls). Add `PaneAIRegistry.setKind(_:for:)` if it doesn't already exist; it should be additive (only fills nil entries — don't override a kind already discovered by the poller).

Effect: if the user installed the hook (already promoted on first launch via `applicationDidFinishLaunching` → `maybePromptHookInstall`), the **first message they send to claude** flips the footer on, even if process detection failed completely.

This is the architectural bug fix: today the hook listener is wired as a polling accelerator only, but its TTY signal is strong enough to be a primary source of truth.

### L5 — status-line as a detection probe

Modify the installed `nusto-statusline` script to append a `StatusLine` event line to `/tmp/nusto-cc-events.jsonl` (same TTY-resolution helper as `nusto-claude-hook`). Add a `case "StatusLine"` to `NustoClaudeEventListener.dispatch` that sets `aiKind = .claudeCode` for the matched TTY (does NOT change busy state).

Effect: claude calls statusLine on every prompt redraw — within ms of the user seeing claude's first UI frame, the footer flips on. Faster than L4 (which needs the user to send a message first), provided the user accepted the status-line install prompt.

### Codex parity

Codex doesn't have a hook protocol equivalent to claude's, but the existing `CodexRolloutScanner` already watches `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl` for context inventory. Extend it: when a new rollout file appears, resolve its cwd → match a pane by cwd → `setKind(.codex, for: paneId)`. This gives codex a parallel L4-equivalent without needing a new file watcher.

(L3's argv scan already handles codex's npm / bun / wrapper cases — the rollout-watch addition is purely a faster signal for the install-time and post-launch cases.)

## File-level changes

```
Sources/Terminal/ProcUtils.swift              ← add processArgs(pid:) -> [String]
Sources/Sidebar/PaneAIPoller.swift            ← L3 fallback in resolve()
Sources/Sidebar/PaneAIRegistry.swift          ← setKind(_:for:) additive setter
Sources/Sidebar/NustoClaudeEventListener.swift ← L4: setKind on hook events; L5: StatusLine case
Sources/Sidebar/CodexRolloutScanner.swift     ← codex-parity setKind on new rollout file
Sources/Quota/Install/StatusLineScript.swift  ← L5: append StatusLine event line
```

Test additions:

```
Tests/SidebarTests/PaneAIPollerArgvTests.swift          ← L3 (argv scan) — synthetic argv parsing
Tests/SidebarTests/NustoClaudeEventListenerTests.swift  ← L4/L5 (hook & statusline → kind)
Tests/SidebarTests/PaneAIRegistrySetKindTests.swift     ← additive setKind semantics
```

## Detection ordering

When multiple signals would set kind for the same pane:

- L1 / L2 / L3 run synchronously each poll tick. Whichever matches first within that pass wins.
- L4 / L5 / codex-rollout run async on FSEvent. They use **additive** `setKind(_:for:)` — the registry keeps whatever was set first and ignores later writes (until the pane resets, e.g. process exit clears the entry).
- Process exit (any of L1/L2/L3 returning empty for a pane that previously had a kind) clears the kind. The next async signal (L4/L5/rollout) re-fills it.

The "additive only" rule prevents a stale FSEvent from re-asserting a kind after the user has Ctrl-D'd out of claude.

## Edge cases

- **argv encoding**: `KERN_PROCARGS2` returns a packed buffer with `argc` (Int32) followed by argv strings. Length-prefixed parsing required. Reject malformed buffers (return empty array, fall through to L3 missing path).
- **`/tmp` symlink resolution** for the events file: already handled in `NustoClaudeEventListener.resolvedEventFilePath` — reuse for L5 (no change needed).
- **TTY unresolved**: hook script falls back to empty TTY when its parent-walk fails. `dispatch` early-returns on empty TTY today; L4/L5 inherit that guard.
- **Statusline called outside a real claude session** (manual `bash ~/.claude/scripts/nusto-statusline`): rare, harmless — it would write a StatusLine event with a TTY of whatever shell ran it. The kind elevation is gated on a successful TTY → paneId match in `PaneTerminalRegistry`, so a non-pane TTY simply yields no effect.
- **Race: poller writes `.codex` then hook fires for `.claudeCode` for the same pane**: shouldn't happen (one pane runs one AI), but `setKind` being additive means whichever landed first wins, no crash.

## Testing

- L3: synthesize an argv buffer (`Data` of `argc:Int32 + nul-separated strings`) and assert `processArgs(pid:)`-equivalent decoder returns the expected array; assert `PaneAIPoller.resolve` flags the pane when argv contains `claude` even though `processName` returns `node`.
- L4: feed JSONL lines into `NustoClaudeEventListener.dispatch` for a known TTY → paneId; assert `aiKindByPaneId` ends up `.claudeCode`. Repeat with a TTY that doesn't match any pane → no kind change.
- L5: same shape, with `event: "StatusLine"`. Assert busy state is NOT toggled.
- Idempotence: dispatch the same line twice → kind stays `.claudeCode`, no duplicate state.
- Override safety: `setKind(.codex, for: paneId)` after `setKind(.claudeCode, for: paneId)` is a no-op (additive only).

## Diagnostics (light-touch)

When a pane has been alive for ≥5s with a foreground PID and no kind has been resolved by any layer, log a single debug line:

```
[detect] pane=<UUID> pid=<PID> name=<basename> args=<first-3-argv> children=<names> – no AIKind match
```

This is enough to triage a future "footer doesn't show" report without users having to run `lldb`. Logged at the existing OSLog category (whatever PaneAIPoller already uses, or add one).

## Out of scope (defer)

- **L6**: `~/.claude/projects/<sha-of-cwd>/` FSEvent-driven detection. Requires reverse-engineering claude's cwd hashing (currently `sha256` of cwd path with some normalization, but the exact recipe isn't public-API stable). Worth doing once L3+L4+L5 are landed and we still see misses in the wild.
- **L7**: scrollback content fingerprint. Speculative; reading scrollback continuously has a real cost.
- **Settings UI for custom detection regex**: future "I have my own claude wrapper called `cclaude`" affordance. Out of scope.
- **Per-pane diagnostic surface** (a small "?" button next to an unclassified pane that shows the detection trace). Out of scope.
