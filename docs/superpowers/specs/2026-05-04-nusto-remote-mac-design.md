---
date: 2026-05-04
status: draft (pending user review)
audience: future implementers, writing-plans agent
related_remote_repo: /Users/quying/work/gitlab/nusto-remote
---

# nusto Mac Remote Control Design

## Summary

Add the Mac-side remote control feature to nusto. A registered nusto Mac keeps a remote connection online, publishes only AI terminal panes as remote sessions, lets a phone pair through the existing `nusto-remote` QR flow, and accepts a conservative input set from approved phones.

V1 is control-first, not a full terminal streaming rewrite. Because the embedded GhosttyKit API exposes screen text reads but not a stdout/stderr callback, the Mac sends visible screen snapshots for AI panes instead of promising complete terminal output history.

## Confirmed Decisions

- Build directly on the current `master` branch.
- Use the existing cloud project and protocol in `/Users/quying/work/gitlab/nusto-remote`.
- Implement full Mac registration in nusto settings: server URL + invite token + device label.
- After registration, remote is a persistent app capability. The app reconnects automatically while remote is enabled.
- The main window gets a minimal top-right remote icon. Click opens a popover with a switch, connection state, connected remote device name, AI terminal count, and a settings shortcut.
- The main icon uses the approved **Terminal Signal** visual direction: small terminal glyph plus signal arcs, with a compact status dot/spinner.
- Settings gets a Remote pane. Before registration it shows only the registration UI. After registration it shows remote controls, pairing QR/URL/code, and pending phone approvals.
- Pairing approval is manual. The Mac must approve or reject phone claims.
- Only AI terminal panes are published and controllable. AI means the pane foreground process tree contains `claude` or `codex`.
- Remote input supports only `text`, `enter`, and `escape`. `stop` is not implemented in V1.
- Mac token storage is JSON for V1, but it must be isolated behind a credential-store boundary so it can move to Keychain later.
- Implementation commits should stay local. Do not push unless the user explicitly asks.

## Goals

1. Let a user register this Mac against `nusto-remote` without editing hidden config files.
2. Let a registered Mac pair a phone by QR code, URL copy, and visible pairing code.
3. Let an approved phone select from current AI terminal panes.
4. Let the phone send text, enter, and escape to the selected AI pane.
5. Show phone users a useful current-screen snapshot for each AI pane.
6. Keep remote state visible but visually quiet in the main nusto window.
7. Refuse remote input locally if the target pane is gone, no longer AI, or unsupported.

## Non-Goals

- No remote control for ordinary shell panes.
- No `stop` / Ctrl-C remote action in V1.
- No complete stdout/stderr terminal history capture in V1.
- No cloud protocol changes unless a hard incompatibility is found.
- No Keychain migration in V1.
- No push to remote git during implementation.

## Existing Remote Protocol

The Mac client uses the implemented v1 protocol from `nusto-remote`:

- Register Mac: `POST /api/v1/mac/register`
- Create pairing challenge: `POST /api/v1/mac/pairing-challenges`
- Approve/reject pairing: `POST /api/v1/mac/pairing-challenges/{challenge_id}/approve|reject`
- Mac websocket: `/ws/v1/mac?token={mac_access_token}`
- Mac publishes sessions with `session.list.replace`
- Mac publishes screen updates with `session.output.append`
- Server forwards phone input as `phone.input.submit`

The Mac declares capabilities with `input_actions: ["text", "enter", "escape"]`.

Pairing URL comes from the server as:

```text
{PUBLIC_BASE_URL}/pair/{challenge_id}?code={pairing_code}
```

The Remote settings pane renders that URL as a QR code, shows the URL with a copy button, and displays the `code` query value as the pairing code. The code is a bearer secret and should be treated like the QR URL: visible only while the short-lived challenge is active.

## Plain Screen Replacement Rollout

Mac remote publishing has two output modes during the rollout:

- `plainAppend`: the compatibility fallback. It reads the visible Ghostty viewport as plain text and publishes `session.output.append`.
- `plainScreenReplace`: the new replacement path. It reads the visible Ghostty viewport through the existing plain-text snapshot API and publishes `session.screen.replace` with `format: "plain"`.

`plainScreenReplace` requires the companion `nusto-remote` server and web client to accept and render `session.screen.replace`. Until capability negotiation or a setting explicitly enables the new path, the Mac app should keep `plainAppend` as the default so existing remote sessions keep working.

The old `session.output.append` path exists only as a compatibility fallback. `session.screen.replace` is still a snapshot of the visible terminal screen, not a full PTY byte stream and not a complete stdout/stderr history.

## UI Design

### Main Window Remote Entry

Add a `RemoteStatusButton` to the main window's top-right chrome, near the existing quota titlebar area. It should be quiet enough to coexist with terminal work.

States:

- `unregistered`: muted icon; click opens popover with "Register in Settings".
- `disabled`: muted icon; popover switch is off.
- `connecting`: cyan/amber spinner; switch disabled until transition ends.
- `connected`: cyan Terminal Signal icon with success dot.
- `disconnecting`: spinner; switch disabled.
- `error`: alert dot; popover shows short error and retry/off controls.

Popover content:

- Header: `Remote`
- Switch button for enabled/disabled.
- Status line: connecting, connected, disabled, unregistered, or error.
- When connected to phone sockets, show remote device names such as `Quying iPhone`.
- Show current AI terminal count.
- Show a small `Settings` action that opens the Remote settings pane.

### Remote Settings Pane

Add a `remote` entry to `SettingsPane` and `SettingsCatalog`.

Unregistered state:

- Show only a registration card.
- Inputs: Remote server URL, invite token, device label.
- Button: Register Mac.
- On success, store returned `mac_device_id` and `mac_access_token`, then reveal registered controls.

Registered state:

- Connection card: enabled switch, current websocket state, server URL, device id, last error.
- Pairing card: create/recreate challenge, QR code, URL text, Copy URL button, pairing code, expiry countdown.
- Approval card: appears when websocket receives `pairing.requested`; shows phone display name, user agent, requested time, Approve, Reject.
- Bound devices card can be minimal in V1: show connected/known device names when available. Binding revoke is not required for this V1 unless it is needed to keep protocol state consistent.

## Architecture

### `RemoteController`

Owns the app-level remote lifecycle and is created by `AppModel`.

Responsibilities:

- Observe `SettingsModel.remote`.
- Start/stop remote according to registration and enabled state.
- Manage websocket connection and reconnect backoff.
- Coordinate session publishing and screen snapshot publishing.
- Hold current UI state for the titlebar icon and settings pane.
- Receive `pairing.requested` and `phone.input.submit` events.

### `RemoteClient`

Protocol-only layer for HTTP and WebSocket.

Responsibilities:

- Register Mac.
- Create pairing challenges.
- Approve/reject pairing requests.
- Connect/disconnect Mac websocket.
- Send `session.list.replace`.
- Send `session.output.append`.
- Decode `ack`, `error`, `pairing.requested`, and `phone.input.submit`.

It must not know about SwiftUI, pane trees, Ghostty views, or settings UI.

### `RemoteSessionRegistry`

Tracks live terminal panes and their Ghostty views.

Responsibilities:

- Register each `GhosttyTerminalView` by pane id when it is created.
- Unregister views when panes disappear.
- Expose current terminal pane descriptors.
- Detect which panes are AI panes.
- Produce protocol session descriptors for AI panes only.

AI detection should be per pane. Use `ghostty_surface_foreground_pid` from the pane's `TerminalSurface`, then scan that process and descendants for process names `claude` or `codex`. This replaces the current process-wide detector for remote publishing.

### `RemoteScreenSnapshotter`

Publishes useful visible text for AI panes.

Responsibilities:

- Use `ghostty_surface_read_text` with a viewport/screen selection to read visible terminal text.
- Throttle snapshots to avoid excess websocket traffic.
- Deduplicate unchanged snapshots.
- Send snapshots as `session.output.append` with `stream: "system"`, `style: "plain"`, and monotonically increasing `seq`.

Snapshots are screen observations, not raw process stdout, so V1 always labels them as `system`.

### `RemoteInputRouter`

Routes forwarded phone input to the right local pane.

Responsibilities:

- Parse the `session_id` back to a pane id.
- Verify remote is enabled and registered.
- Verify target pane still exists.
- Verify target pane is still an AI pane.
- Verify input kind/action is allowed.
- Inject:
  - text: `GhosttyTerminalView.injectText(text)`
  - enter: key press/release for `GHOSTTY_KEY_ENTER`
  - escape: key press/release for `GHOSTTY_KEY_ESCAPE`

The Mac must not inject anything if any validation fails.

## Settings Model

Add `SettingsModel.Remote`:

```swift
struct Remote: Codable, Equatable {
    var enabled: Bool
    var serverBaseURL: String
    var deviceLabel: String
    var macDeviceId: String?
    var macAccessToken: String?
}
```

Defaults:

- `enabled: false`
- `serverBaseURL: "http://localhost:3000"` for development.
- `deviceLabel`: derive from host name on first render if possible, or default to `nusto Mac`.
- Tokens are optional until registration succeeds.

Even though V1 stores `macAccessToken` in JSON, access should go through a small `RemoteCredentialStore` so Keychain can replace the backing store later.

## Error Handling

Remote state should be explicit:

```swift
enum RemoteConnectionState {
    case unregistered
    case disabled
    case connecting
    case connected
    case disconnecting
    case error(String)
}
```

Expected failures:

- Invalid server URL.
- Invite invalid/expired/used up.
- Mac token unauthorized.
- Pairing challenge expired.
- WebSocket disconnected.
- Pairing claim arrived after settings pane was closed.
- Input for stale or non-AI session.

Connection failures use backoff while remote is enabled. User-initiated disable must stop reconnect attempts.

## Security Rules

- Pairing URL and pairing code are bearer secrets; do not log them.
- Do not log `mac_access_token`.
- Never publish ordinary shell panes.
- Never execute remote input for a pane that is no longer detected as AI.
- Keep accepted remote actions limited to text, enter, and escape.
- Text input should respect the server's 8000-character limit and can enforce a local limit as a second guard.
- The server-side capability check is not enough; local validation is required before injection.

## Testing Plan

Unit tests:

- `SettingsModel` decodes older settings without `remote`.
- `SettingsModel.Remote` round-trips.
- `RemoteClient` encodes registration, challenge, session list, snapshot, and approve/reject payloads.
- `RemoteSessionRegistry` includes only panes whose process tree contains `claude` or `codex`.
- `RemoteSessionRegistry` excludes ordinary shell panes.
- `RemoteInputRouter` injects text/enter/escape into the target AI pane.
- `RemoteInputRouter` rejects stale pane ids, non-AI panes, unsupported actions, and disabled remote.
- `RemoteScreenSnapshotter` deduplicates unchanged snapshots and increments sequence numbers.

Integration-style tests with fakes:

- Register success transitions settings and state from unregistered to disabled/connected-ready.
- Enabling remote opens websocket and publishes AI sessions.
- Disabling remote closes websocket and stops publishing.
- Pairing request event appears in controller state and approve calls the right endpoint.
- Phone input event routes only to the selected AI pane.

Manual smoke test:

1. Start `nusto-remote` locally.
2. Create an invite with the remote CLI.
3. Register nusto Mac from Settings.
4. Enable remote and verify titlebar icon becomes connected.
5. Open a terminal pane running `claude` or `codex`.
6. Generate QR, open URL in a browser/phone, request access.
7. Approve in Mac settings.
8. Confirm phone sees the AI session and a screen snapshot.
9. Send text, enter, and escape from phone.
10. Confirm ordinary shell panes are absent and cannot receive remote input.

## Implementation Notes

- Use CoreImage `CIQRCodeGenerator` for QR rendering unless an existing QR helper is discovered.
- The main-window icon should use SwiftUI drawing or SF Symbols only if the symbol matches the approved Terminal Signal direction. Avoid a text pill in the main chrome.
- Keep remote UI consistent with the current Tokyo Night palette and compact monospace settings style.
- Keep commits local during implementation. Do not push unless the user explicitly requests it.
