# Nusto Titlebar, Quota, Remote, and Pane Resize Design

**Status**: design approved, pending user review of written spec
**Date**: 2026-05-04
**Scope**: titlebar pseudo-fullscreen behavior, titlebar quota refresh, Remote titlebar entry rules and icon states, Settings display controls, and the split-pane terminal layout bug.
**Out of scope**: Remote protocol changes, quota data-source changes, terminal process lifecycle changes, and macOS true fullscreen mode.

## Decisions

- Double-clicking the titlebar toggles a pseudo-fullscreen frame using the current screen `visibleFrame`. It fills the available screen area inside the menu bar and Dock, does not enter macOS fullscreen, and does not create a new Space.
- The right titlebar accessory uses the final compact order: `Quota` then `Remote`. There is no persistent Settings icon in the titlebar.
- Quota uses the selected **Inline Glyph Row** direction: Claude and Codex are represented by the existing project glyphs instead of text labels.
- Quota stays visible by default and can be hidden from the Quota settings module.
- Remote has no separate titlebar visibility toggle. It is hidden by default because `remote.enabled` defaults to `false`; enabling Remote in Settings makes the titlebar Remote button appear.
- Remote uses the selected **Terminal Signal** icon family: a small terminal prompt plus signal arcs, with state color and small status marks.
- The split-pane bug fix must preserve the original terminal process, Ghostty surface, scrollback, cursor state, and pane registry identity. It must not restart the terminal or recreate the PTY.

## Titlebar Pseudo-Fullscreen

### Behavior

Double-clicking the draggable titlebar region toggles the window between its previous frame and the current screen's `visibleFrame`.

When entering pseudo-fullscreen:

- Save the current window frame.
- Resolve the screen that currently contains the window.
- Set the window frame to `screen.visibleFrame`.
- Keep the normal macOS titlebar/window mode; do not call `toggleFullScreen`.

When leaving pseudo-fullscreen:

- Restore the saved frame.
- Clear the saved frame after a successful restore.

If the window is moved to another display while pseudo-fullscreen, restoring returns to the saved original frame. If the saved frame is invalid or the screen disappears, fall back to a centered default frame instead of trapping.

### Implementation Shape

Add the behavior at the AppKit window layer, likely in `MainWindowController`, because SwiftUI titlebar accessory views should not own frame restoration. The implementation can use a small `NSView`/event monitor attached to the titlebar content area or an `NSWindow` delegate/event path that detects double-clicks in the titlebar region.

The interaction should respect normal controls: double-clicking inside titlebar accessory controls must not toggle pseudo-fullscreen.

## Right Titlebar Accessory

### Layout

The titlebar accessory renders as:

```text
[Claude glyph] 2% / 12%  |  [Codex glyph] 2% / 16%  [Remote]
```

There is no Settings icon in this cluster. Settings remains available through the app's normal settings entrypoints, and feature-specific paths remain:

- Clicking quota text/glyphs opens Settings. Targeted navigation to the Quota pane is nice to have but is not required for this implementation.
- The Remote popover includes a shortcut to Remote settings.

The accessory should be narrower than the current fixed 420-point area. It should size to the visible content so removing Settings does not leave dead titlebar space.

### Opacity

The whole accessory is visually quiet by default:

- Default opacity: low enough to stop pulling attention from the terminal, around `0.42` to `0.50`.
- Hover opacity: near full strength, around `0.92` to `1.0`.
- Attention states can raise opacity slightly only for Remote pending/error if Remote is visible.

The hover region should cover the accessory cluster, not the whole titlebar.

## Quota Titlebar UI

### Visual Direction

Use the selected **Inline Glyph Row** direction.

Claude:

- Use the existing `ClaudeAsteriskShape` glyph inside a small muted Claude chip.
- Keep the current project color family.

Codex:

- Use the existing `CodexPromptShape` glyph inside the existing Codex gradient chip.
- Keep the current project color family.

Numbers:

- Keep percentage labels visible for both short and long windows.
- Format compactly as `2% / 12%` rather than spelling out `Claude` or `Cx`.
- Use a subtle divider between Claude and Codex.
- Keep a tooltip with detailed labels and window names.

### Progress Colors

Quota number colors should use the same threshold feel as the context progress UI:

- Low usage: cyan.
- Healthy/normal: green.
- Warning: yellow.
- Hot: orange.
- Danger: red.

The color is per number or per pair, not only one global tint for the whole quota string. This makes mixed states readable, e.g. Claude 5h healthy while Codex weekly is warning.

### Settings Control

Add a Quota settings row:

```text
Show quota in titlebar  [on/off]
```

Default: on.

Turning it off hides the titlebar quota UI only. It does not stop quota polling or remove quota data from other views.

Settings model shape:

```swift
struct Quota: Codable, Equatable {
    var showInTitlebar: Bool
}
```

Add `var quota: Quota` to `SettingsModel`, with backward-compatible decode defaulting to `.defaults`.

## Remote Titlebar UI

### Display Rule

Remote is not controlled by a separate titlebar visibility toggle.

Default:

- `remote.enabled = false`.
- The Remote titlebar button is hidden.

When the user enables Remote in Settings:

- The Remote titlebar button appears.
- The icon reflects connection state.
- The button opens the existing Remote popover.

When the user disables Remote:

- The Remote titlebar button disappears again.
- Remote state remains visible in the Remote settings pane.

If Remote is registered but disabled, the titlebar button stays hidden. This keeps the default chrome quiet and avoids a redundant "show Remote button" setting.

### Icon Family

Use the selected **Terminal Signal** SVG-style icon:

- A compact terminal rectangle.
- A small prompt mark inside the terminal.
- Two signal arcs on the right.

This should be implemented as SwiftUI `Shape` or inline SwiftUI vector drawing rather than relying on the current SF Symbol. The icon should fit a 15-point drawing area inside a 24-by-24 hit target.

### States

Remote titlebar states:

| State | Visibility | Visual |
| --- | --- | --- |
| Disabled because `remote.enabled == false` | hidden | no titlebar icon |
| Connecting | visible | muted amber icon plus small spinner |
| Connected | visible | cyan icon |
| Pending approval | visible | cyan or amber icon with small amber corner badge |
| Error | visible | muted/red icon with small red corner badge |

The popover remains the place for detailed text, phone names, toggles, and Remote settings navigation.

## Settings Model and Persistence

### Quota

Add persisted settings for quota titlebar visibility with backward-compatible decode defaults.

Older settings files without the new key must decode as:

```swift
quota.showInTitlebar == true
```

### Remote

Do not add a separate remote titlebar visibility property. Reuse `settings.remote.enabled` as the titlebar display gate.

Remote defaults remain:

```swift
enabled: false
serverBaseURL: "http://localhost:3000"
deviceLabel: host name fallback
macDeviceId: nil
macAccessToken: nil
```

## Split-Pane Terminal Layout Bug

### Problem

After splitting a pane, the original terminal process now survives because `PaneTerminalRegistry` strongly caches `GhosttyTerminalView`. However, the screenshot shows the original pane content visually displaced after the old view is re-mounted into a new SwiftUI layout.

The likely cause is not terminal content loss. It is a stale view/layer/surface sizing path after SwiftUI reuses an existing AppKit `NSView` in a new parent layout. The current code pushes Ghostty size through `setFrameSize`, but a cached view returning from `TerminalPane.makeNSView` can need an explicit post-remount layout sync.

### Hard Constraint

The fix must not restart terminals.

Specifically, it must not:

- Create a new `GhosttyTerminalView` for an existing pane id.
- Create a new `TerminalSurface` for an existing pane id.
- Dispose the old registry entry during split, close-sibling, workspace switch, or ordinary layout changes.
- Kill or replace the child PTY.
- Clear scrollback or reset first-responder state unless AppKit focus itself changes.

### Fix Direction

Add a light remount/layout refresh around the existing cached view:

1. Add a `GhosttyTerminalView` method such as `refreshLayoutAfterRemount()`.
2. The method coalesces onto the next main run loop, asks AppKit to layout if needed, then calls the existing size/scale sync path.
3. Reuse the existing `TerminalSurface`; only call size/scale setters.
4. Call the refresh when `TerminalPane.makeNSView` returns a cached view.
5. Call the refresh from `updateNSView` with coalescing so repeated SwiftUI updates do not spam Ghostty resize.
6. Add or override `layout()` in `GhosttyTerminalView` to keep layer/surface size synced during normal frame changes.
7. Keep `viewDidMoveToWindow` as another safety point.

The refresh should be idempotent and cheap. It should update geometry only.

### Acceptance Criteria

Manual behavior:

- Type several lines in a terminal.
- Split right.
- The original pane keeps the same shell process and scrollback.
- The original pane content remains aligned to the top-left of its new pane bounds.
- The cursor and prompt are not drawn at stale y positions.
- Split down also behaves correctly.
- Closing the new sibling keeps the original pane alive and aligned.
- Switching workspaces and returning keeps the original pane alive and aligned.

Process/lifecycle:

- The original pane id remains present in `PaneTerminalRegistry`.
- No new terminal process is spawned for the original pane on split.
- No `TerminalSurface` recreation occurs for the original pane on split.

Tests:

- Existing pane tree and workspace tests continue to pass.
- Add focused coverage where practical for registry lifetime: cached view reuse remains the split path, and explicit dispose remains limited to pane/workspace closure.
- If direct Ghostty layout testing is not feasible in unit tests, document the manual verification commands and observed behavior.

## Files Expected To Change

Likely implementation files:

- `Sources/Window/MainWindowController.swift`
- `Sources/Quota/UI/QuotaBarView.swift`
- `Sources/Quota/QuotaThresholds.swift`
- `Sources/Quota/QuotaResponsiveLayout.swift`
- `Sources/Quota/UI/QuotaSettingsPane.swift`
- `Sources/Remote/UI/RemoteStatusButton.swift`
- `Sources/Remote/UI/RemoteSettingsPane.swift`
- `Sources/Settings/SettingsModel.swift`
- `Sources/Settings/SettingsStore.swift`
- `Sources/Terminal/GhosttyTerminalView.swift`
- `Sources/Terminal/TerminalPane.swift`

Likely tests:

- `Tests/SettingsTests/SettingsModelTests.swift`
- `Tests/QuotaTests/QuotaThresholdsTests.swift`
- `Tests/QuotaTests/QuotaResponsiveLayoutTests.swift`
- `Tests/RemoteTests/RemoteStatusPresentationTests.swift`
- Existing pane/workspace tests for split lifecycle.

## Verification Plan

Run unit tests for touched areas:

```bash
swift test --filter SettingsModelTests
swift test --filter Quota
swift test --filter Remote
swift test --filter Pane
swift test --filter Workspace
```

If the app can be launched locally, also perform manual UI verification:

1. Confirm double-click titlebar expands to visible screen area and restores.
2. Confirm the window does not enter macOS true fullscreen.
3. Confirm quota shows glyph row, has lower opacity by default, and brightens on hover.
4. Confirm hiding quota in settings removes it from the titlebar.
5. Confirm Remote is hidden while disabled, appears after enabling Remote, and uses Terminal Signal state icons.
6. Confirm no Settings icon appears in the titlebar.
7. Confirm split right/down does not restart the original terminal and does not visually displace terminal content.
