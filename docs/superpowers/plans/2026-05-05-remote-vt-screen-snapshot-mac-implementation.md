# Mac Remote VT Screen Snapshot Implementation Task

> For agentic workers: this is a standalone Mac-app implementation task. Do not modify `/Users/quying/work/gitlab/nusto-remote` in this task. That repo needs a companion protocol/rendering task before this can work end to end.

Date: 2026-05-05

## Goal

Upgrade the nusto Mac remote publisher from plain visible-text snapshots to VT/ANSI screen snapshots.

Today the Mac app reads the visible Ghostty viewport as plain text and sends it as `session.output.append`. The remote web client treats those events as append-only transcript chunks, so every changed screen is appended below the previous screen. This causes duplicated old content and loses terminal styling.

The target Mac-side behavior is:

- Read the current Ghostty viewport in a VT/ANSI-preserving format.
- Publish it as a full-screen replacement event, not an append-log event.
- Keep the existing conservative remote input model: text, enter, escape.
- Keep ordinary shell panes out of remote publishing.
- Leave a compatibility escape hatch so the Mac app can still use the old plain-text path until the remote server/web companion task is deployed.

## Non-Goals

- Do not implement a real PTY byte stream.
- Do not stream every stdout/stderr chunk from the terminal process.
- Do not make phone input a full keyboard/WebSSH surface.
- Do not add `stop`, arrows, Ctrl-key chords, resize, mouse reporting, or remote shell-pane control in this task.
- Do not change cloud auth, pairing, registration, or release update behavior.
- Do not modify `nusto-remote` in this Mac task.

## Current Evidence

Current Mac flow:

- `RemoteController.publishLoop` runs every second.
- `RemoteController.publishOnce` sends `session.list.replace`, then calls `RemoteScreenSnapshotter.makeSnapshot`.
- `RemoteScreenSnapshotter` calls `handle.visibleText()`, trims it, deduplicates it, and emits `RemoteSessionOutputAppend`.
- `GhosttyTerminalView.remoteVisibleTextSnapshot()` calls `TerminalSurface.readVisibleText()`.
- `TerminalSurface.readVisibleText()` uses `ghostty_surface_read_text` with a viewport selection.

Relevant files:

- `Sources/Remote/RemoteController.swift`
- `Sources/Remote/RemoteScreenSnapshotter.swift`
- `Sources/Remote/RemoteProtocol.swift`
- `Sources/Remote/RemoteSessionRegistry.swift`
- `Sources/Remote/RemoteModels.swift`
- `Sources/Terminal/TerminalSurface.swift`
- `Sources/Terminal/GhosttyTerminalView.swift`
- `ghostty/include/ghostty.h`
- `ghostty/src/apprt/embedded.zig`
- `ghostty/src/Surface.zig`
- `ghostty/src/terminal/formatter.zig`

Ghostty already has formatter support for styled output:

- `ghostty/src/terminal/formatter.zig` defines `Format.vt`, which emits VT sequences to preserve colors, styles, URLs, and related state.
- `ghostty/src/Surface.zig` uses `ScreenFormatter` with `.emit = .vt` when copying selection as VT.
- The embedded public API currently exposes `ghostty_surface_read_text`, but that function returns plain text through `dumpTextLocked`.

## Required Companion Contract In `nusto-remote`

This Mac task should code toward the following remote event contract. The server/web task owns implementing and documenting the contract in `nusto-remote`.

Mac to server event:

```json
{
  "type": "session.screen.replace",
  "request_id": "req_screen_pane_..._42",
  "payload": {
    "session_id": "pane_...",
    "seq": 42,
    "format": "vt",
    "data": "\u001b[0m...",
    "cols": 96,
    "rows": 32
  }
}
```

Payload fields:

- `session_id`: existing remote session id, currently `pane_<uuid>`.
- `seq`: monotonically increasing per session.
- `format`: initially `"vt"`; keep enum-like shape for possible future `"plain"` fallback.
- `data`: full current viewport encoded as VT/ANSI text.
- `cols`: terminal grid columns if available; otherwise omit until the API can expose it.
- `rows`: terminal grid rows if available; otherwise omit until the API can expose it.

Remote server behavior expected by this Mac task:

- Accept `session.screen.replace`.
- Store only the latest screen snapshot per Mac/session for reconnect.
- Broadcast it to phone clients.
- Do not append multiple screen snapshots as transcript history.

Web behavior expected by this Mac task:

- On `session.screen.replace`, clear the terminal renderer for that session and replay `data`.
- Use a VT-capable renderer such as xterm.js.
- Remove local `> text` echo, or keep it only in a separate pending-input UI that does not pollute the terminal screen.

## Compatibility Rule

Because current `nusto-remote` does not yet accept `session.screen.replace`, do not blindly switch all Mac publishes to the new event in a way that breaks current remote use.

Implement one of these safe paths:

1. Preferred: add an internal output mode enum with `.plainAppend` and `.vtScreenReplace`. Default to `.plainAppend` until settings, feature flags, or remote capability negotiation selects `.vtScreenReplace`.
2. Acceptable for a branch-only integration task: switch to `.vtScreenReplace`, but keep the old snapshotter implementation and tests available so reverting or gating is straightforward.

If there is no negotiated remote capability yet, prefer path 1.

## Implementation Tasks

### Task 1: Add VT Snapshot API To Embedded Ghostty Bridge

Files:

- Modify `ghostty/include/ghostty.h`
- Modify `ghostty/src/apprt/embedded.zig`
- Possibly modify `ghostty/src/Surface.zig`

Add a new C API instead of changing `ghostty_surface_read_text` behavior:

```c
GHOSTTY_API bool ghostty_surface_read_vt_text(
    ghostty_surface_t,
    ghostty_selection_s,
    ghostty_text_s*
);
```

Implementation guidance:

- Reuse the same `ghostty_selection_s` to core `terminal.Selection` conversion as `ghostty_surface_read_text`.
- Hold the renderer state mutex in the same way as `ghostty_surface_read_text`.
- Use `terminal.formatter.ScreenFormatter` with `Options.emit = .vt`.
- Use viewport selection as content, not the full scrollback.
- Preserve the current palette/foreground/background when practical, following the VT copy path in `Surface.zig`.
- Allocate result text with the same ownership model as `ghostty_surface_read_text`; the existing `ghostty_surface_free_text` must free it.
- Do not remove or alter plain-text `ghostty_surface_read_text`.

Suggested Zig helper shape:

```zig
fn readVTTextLocked(
    surface: *Surface,
    core_sel: terminal.Selection,
    result: *Text,
) bool {
    // Format active screen selection as VT into an allocating writer.
    // Convert the owned slice into the same Text shape used by readTextLocked.
}
```

Validation:

- Existing Ghostty bridge callers still compile.
- Existing plain selection/copy behavior is unchanged.
- The new function returns non-empty VT for a viewport with styled content.

### Task 2: Expose VT Snapshot Through Swift Terminal Wrappers

Files:

- Modify `Sources/Terminal/TerminalSurface.swift`
- Modify `Sources/Terminal/GhosttyTerminalView.swift`

Add a Swift method beside `readVisibleText()`:

```swift
func readVisibleVTText() -> String
```

It should:

- Use the same viewport selection shape as `readVisibleText()`.
- Call `ghostty_surface_read_vt_text`.
- Free returned text with `ghostty_surface_free_text`.
- Decode UTF-8 into `String`.
- Return `""` on missing handle, empty output, or decode failure.

Add a wrapper beside `remoteVisibleTextSnapshot()`:

```swift
func remoteVisibleVTSnapshot() -> String {
    surface?.readVisibleVTText() ?? ""
}
```

Do not change existing text injection or enter/escape behavior.

### Task 3: Add Mac Remote Screen Replacement Models

Files:

- Modify `Sources/Remote/RemoteProtocol.swift`
- Modify `Sources/Remote/RemoteSessionRegistry.swift`
- Modify `Tests/RemoteTests/RemoteProtocolTests.swift`

Add a new Codable payload:

```swift
struct RemoteSessionScreenReplace: Codable, Equatable {
    let sessionId: String
    let seq: Int
    let format: RemoteScreenFormat
    let data: String
    let cols: Int?
    let rows: Int?
}

enum RemoteScreenFormat: String, Codable, Equatable {
    case vt
    case plain
}
```

Keep `RemoteSessionOutputAppend` for compatibility.

Update `RemoteTerminalHandle` to expose both snapshot functions:

```swift
let visibleText: @MainActor () -> String
let visibleVTText: @MainActor () -> String
```

For fake handles, default `visibleVTText` to `visibleText` unless tests pass a specific VT string.

Tests:

- Encoding `RemoteOutboundEvent(type: "session.screen.replace", ...)` produces snake_case keys.
- `format` encodes as `"vt"`.
- `cols` and `rows` encode when non-nil and can be nil.

### Task 4: Replace The Snapshotter With Screen-Aware Output

Files:

- Modify `Sources/Remote/RemoteScreenSnapshotter.swift`
- Modify `Tests/RemoteTests/RemoteScreenSnapshotterTests.swift`

Rename only if it improves clarity. `RemoteScreenSnapshotter` can remain as the type name.

Add output mode:

```swift
enum RemoteScreenPublishMode: Equatable {
    case plainAppend
    case vtScreenReplace
}
```

Add a result type:

```swift
enum RemoteScreenSnapshot: Equatable {
    case plainAppend(RemoteSessionOutputAppend)
    case screenReplace(RemoteSessionScreenReplace)
}
```

Update snapshotter API:

```swift
func makeSnapshot(
    sessionId: String,
    handle: RemoteTerminalHandle,
    mode: RemoteScreenPublishMode
) -> RemoteScreenSnapshot?
```

Behavior:

- In `.plainAppend`, preserve current behavior exactly enough for backward compatibility.
- In `.vtScreenReplace`, read `handle.visibleVTText()`.
- Deduplicate by full snapshot string per session and mode.
- Do not trim VT snapshots in a way that corrupts escape sequences or intentional terminal spacing.
- Increment `seq` only when an event is emitted.
- Emit `RemoteSessionScreenReplace(format: .vt, data: vtText, cols: nil, rows: nil)` until grid size is exposed.

Tests:

- Plain append mode emits current `RemoteSessionOutputAppend` behavior.
- VT mode emits `.screenReplace` with `format == .vt`.
- Duplicate VT snapshots do not emit.
- Empty VT snapshots do not emit.
- Switching sessions maintains independent seq counters.
- `prune(activeSessionIds:)` drops dedupe and seq state for closed sessions.

### Task 5: Publish `session.screen.replace` From RemoteController

Files:

- Modify `Sources/Remote/RemoteController.swift`
- Modify or add `Tests/RemoteTests/RemoteControllerTests.swift`

Add a publish mode property to `RemoteController`, injectable for tests:

```swift
private let screenPublishMode: RemoteScreenPublishMode
```

Default:

- `.plainAppend` until the companion `nusto-remote` task is ready or a remote capability flag exists.

In `publishOnce`, switch on snapshot result:

```swift
switch snapshot {
case .plainAppend(let output):
    try? await socket.send(RemoteOutboundEvent(
        type: "session.output.append",
        requestId: "req_output_\(session.sessionId)_\(output.seq)",
        payload: output
    ))
case .screenReplace(let screen):
    try? await socket.send(RemoteOutboundEvent(
        type: "session.screen.replace",
        requestId: "req_screen_\(session.sessionId)_\(screen.seq)",
        payload: screen
    ))
}
```

Tests:

- With `.plainAppend`, controller sends existing event type.
- With `.vtScreenReplace`, controller sends `session.screen.replace`.
- Session list publishing remains unchanged.
- Failed/missing snapshots do not send screen events.

### Task 6: Keep Input Scope Conservative

Files:

- Review `Sources/Remote/RemoteModels.swift`
- Review `Sources/Remote/RemoteInputRouter.swift`
- Review `Sources/Terminal/GhosttyTerminalView.swift`

Do not expand input in this task.

Keep:

- `RemoteInputAction.enter`
- `RemoteInputAction.escape`
- text input

Do not add:

- `stop`
- arrows
- raw escape sequence input
- Ctrl/Alt/Meta chords
- remote resize

Rationale: this task targets display fidelity and duplicate-screen behavior. Expanding input belongs in a separate remote-control task.

### Task 7: Documentation Update

Files:

- Modify `docs/superpowers/specs/2026-05-04-nusto-remote-mac-design.md` or add a short addendum file.

Document:

- The Mac has two publish modes during rollout.
- VT screen replacement requires `nusto-remote` support for `session.screen.replace`.
- The old `session.output.append` path exists only as compatibility fallback.
- This is still not a full PTY byte stream.

## Suggested Test Commands

Run focused tests first:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:nustoTests/RemoteProtocolTests \
  -only-testing:nustoTests/RemoteScreenSnapshotterTests \
  -only-testing:nustoTests/RemoteControllerTests \
  -only-testing:nustoTests/RemoteInputRouterTests
```

Then run the full suite:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' test
```

Also run:

```bash
git diff --check
```

If the Ghostty embedded bridge has its own build step in this checkout, regenerate/rebuild the bridge before running Xcode tests. Do not hand-edit generated files unless this repository's existing Ghostty integration requires it.

## Acceptance Criteria

- Mac app still compiles with the old plain append path.
- A test can instantiate `RemoteController` or the snapshotter in VT mode and observe a `session.screen.replace` outbound event.
- VT snapshot strings come from the Ghostty viewport formatter, not from ad hoc ANSI wrapping in Swift.
- Plain text snapshots continue to work as compatibility fallback.
- Existing remote registration, pairing, session list publishing, and input routing tests still pass.
- Ordinary shell panes are still excluded from remote sessions.
- No remote input scope expansion occurs in this task.
- No `nusto-remote` files are changed by this task.

## Risks And Guardrails

- `ghostty_surface_read_text` is documented as expensive. Keep the existing 1-second throttle or add stricter dedupe before sending.
- VT snapshots may contain escape sequences and terminal state. Do not log snapshot data.
- Do not trim VT data with `trimmingCharacters(in:)`; that can damage intentional screen layout.
- If grid size is not easy to expose safely, leave `cols` and `rows` nil for this task.
- If the new Ghostty bridge API is hard to implement cleanly, stop and report the blocker instead of faking colors in Swift.
- If current `nusto-remote` rejects `session.screen.replace`, that is expected until the companion task lands.

## Handoff Notes For Companion Remote Task

The remote task should:

- Add `SessionScreenReplaceSchema` to `src/shared/protocol.ts`.
- Add server handling for `session.screen.replace`.
- Store latest screen snapshot per session instead of append history for that event type.
- Broadcast `session.screen.replace` to phones.
- Teach `usePhoneSocket` to replace session screen state instead of appending lines.
- Replace the `<pre>` list renderer with a VT-capable terminal renderer.
- Remove local `> text` echo from the terminal stream.

Only after the companion remote task passes should the Mac default change from `.plainAppend` to `.vtScreenReplace`.
