# Grok Build integration

Nusto supports the official xAI Grok Build CLI (`grok`). The integration is
designed for the official binary and has been validated against `grok 0.2.112`;
process-name detection is a compatibility signal, not a cryptographic identity
check.

## Supported surfaces

- Local and Remote session detection with Nusto's own uppercase `G` badge.
- Launch with `grok`, continue with `grok --continue`, or resume an exact UUID
  with `grok --resume <UUID>`.
- Optional native Grok hook tracking for prompt, attention, failure, and
  session lifecycle events.
- Optional experimental account-period usage through the short-lived
  `grok agent stdio` ACP extension.
- Read-only Memory Atlas discovery from Grok's global and workspace
  `MEMORY.md` files.
- Feature-negotiated Remote session kinds and provider-specific quota periods.
- A copy-only Browser MCP setup command behind Nusto's existing Browser
  feature flag.

Nusto does not change Grok's model, reasoning effort, permission mode, memory,
or MCP configuration.

## Effective `GROK_HOME`

Nusto resolves Grok's data directory in this order:

1. The explicit path saved in Nusto Settings.
2. `GROK_HOME` inherited by the Nusto process.
3. `~/.grok`.

The selected directory must already exist, be absolute, and be narrowly
scoped. Nusto rejects root, the user home directory, other overly broad
directories, and symbolic links. It never creates a missing Grok home.
The selected directory's device/inode identity is rechecked before hook,
session, usage, and Atlas access so a later symlink or directory replacement
cannot silently redirect the integration.

Changing the effective home cancels old reads, discards late results, restarts
the Grok-only watchers, and moves only Nusto-owned hook configuration when
tracking is enabled. Third-party hooks are never removed or rewritten.

## Permissions and privacy

The title-bar visibility preference defaults on, but no empty Grok card is
shown. The two data-producing capabilities default off and are independent:

- **Track Grok session status** installs a Nusto-owned file in
  `$GROK_HOME/hooks/`.
- **Read account usage (experimental)** starts a short-lived local
  `grok agent stdio` process and calls `x.ai/billing` only after the user opts
  in.

The managed hook writes only allowlisted lifecycle metadata to a user-private
file: event/source, TTY, session and prompt identifiers, stop or notification
kind, event identifier, and timestamp. It never writes prompt text, assistant
text, tool input/output, auth material, or a raw hook payload.
The bridge file is mode `0600`, rotates before it reaches 4 MiB, and is removed
when its owning integration generation is cleanly stopped. A process-wide and
cross-process management lock prevents two live Nusto instances from replacing
each other's Grok hook generation.

For turn completion, Nusto incrementally reads complete lines from the active
session's `updates.jsonl`, accepts only the official durable
`turn_completed` record, immediately projects `eventId`, `prompt_id`, and
`stop_reason`, and discards the rest. This metadata is not persisted by Nusto,
uploaded, or sent to Remote. Nusto accepts a bounded persisted record up to
8 MiB so an unusually large provider error cannot strand a pane indefinitely;
larger records remain rejected rather than becoming an unbounded memory read.
Cancelled, refused, and max-turn terminals return the pane to idle without
posting a successful-completion notification.

The account-usage projection keeps only provider status, period kind,
percentage used, period start/reset, observation time, and stale state. It
does not expose identity, subscription tier, balances, cost, currency, auth
data, raw paths, or the raw ACP response. A failed read is never displayed as
`0%`.

## Remote compatibility

Remote quota v2 is additive and feature-negotiated:

- A new Mac sends Grok session kind as `other` and legacy quota v1 until the
  server advertises the new features.
- A new Remote accepts both v1 and v2.
- A new Mac sends Grok plus provider-specific periods only after the server
  advertises `quota_periods_v2`; receiving the hello triggers a fresh publish.
- Legacy Claude, Codex, and Kimi `five_hour` / `seven_day` fields remain in v2
  for already-open older Web clients.

No Grok external session ID or hook payload is placed on the Remote wire.

## Browser MCP

Nusto prepares this command using the `nusto-mcp` binary inside the running
app bundle:

```sh
grok mcp add --scope user --transport stdio nusto -- "/Applications/Nusto.app/Contents/Resources/nusto-mcp"
```

The Settings UI only copies the command. Nusto does not run it and does not
write `~/.grok/config.toml`. The Browser pane remains governed by its existing
feature flag.

## Current limitations

- `x.ai/billing` is experimental and may be absent in a future CLI version.
  Nusto capability-gates the call and reports unsupported, unauthenticated,
  unavailable, or stale states explicitly.
- Grok model, effort, and context values are not parsed until a real,
  current-version, sanitized `summary.json` / `signals.json` fixture has been
  validated. Nusto does not guess this schema.
- Nusto does not scrape the Grok TUI or logs, show credits/cost, write or clear
  Grok memory, synchronize memory to Remote, or launch Grok from Remote.
