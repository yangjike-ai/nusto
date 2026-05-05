# Remote: phone+terminal icon + decoupled SHOW toggle

Date: 2026-05-05
Status: design / ready for implementation plan

## Goal

Replace the existing procedurally-drawn "terminal-bubble + signal-arc" remote
icon in the titlebar with a phone-shaped icon containing a CLI prompt
(`>_`), and decouple the icon's visibility from the connection's
`enabled` state. A new `show` setting controls visibility, defaults to
hidden until first registration, and is then user-controlled.

## Background

Today, `RemoteStatusPresentation.showsTitlebarButton(remoteEnabled:)` returns
`remoteEnabled`. That conflates two concerns:

- **Connection state** — does the relay connection run? (`SettingsModel.Remote.enabled`)
- **UI presence** — does the titlebar icon appear at all?

Users who turn the connection off lose the icon entirely and lose the
ability to re-enable from the popover. They also have no way to keep
the icon visible while pausing the connection.

The icon itself is also dated — a chat-bubble + Wi-Fi-arcs reads as
"messaging" more than "Mac connected to phone running a terminal," which
is what Remote actually is.

## Scope

**In scope:**
1. Replace `TerminalSignalIcon` SwiftUI shape with a new `PhoneTerminalIcon`
   shape (phone outline + speaker hint + `>_` prompt). Direction = variant B
   from brainstorming.
2. Add `SettingsModel.Remote.show: Bool` (default `false`).
3. Auto-set `show = true` inside `RemoteController.register()` on success.
4. Change `showsTitlebarButton` to read `remoteShow` instead of `remoteEnabled`.
5. Add a "Titlebar" card in `RemoteSettingsPane` containing the SHOW toggle,
   shown only when registered (so unregistered users never see it).
6. Update `RemoteStatusPresentationTests` for the new visibility rule.

**Out of scope:**
- Un-registration flow / "forget this Mac" (does not exist today).
- Changes to popover layout, ENABLE toggle behavior, badge logic, or
  `RemoteConnectionState` enum.
- Changes to the QR/pairing flow.
- Migration of existing `settings.json` files — `Codable` decoding will
  default missing `show` to `false`, which is correct: on next registration
  it auto-flips to `true`. Existing registered users will need one
  click in Settings → Remote to surface the icon (acceptable trade-off
  for a single-user OSS app; alternative below).

## Design

### 1. Icon: `PhoneTerminalIcon`

Variant B from brainstorming: phone outline + speaker hint + chevron + cursor underscore.

A new private SwiftUI `View` replacing `TerminalSignalIcon` in
`Sources/Remote/UI/RemoteStatusButton.swift`. It draws four `Path`s
inside a `GeometryReader` so it scales with the 15×15 frame:

| Element | Geometry (relative to `size`, viewBox 24×24) | Stroke / fill |
|---|---|---|
| Phone outline | rounded rect at `(0.292, 0.146)`, size `0.417 × 0.708`, corner radius `0.083` | stroke `tint × activeOpacity`, width `size/15` |
| Speaker line | hline `(0.438, 0.229) → (0.563, 0.229)` | stroke `tint × 0.55`, width `size/22` |
| Prompt chevron `>` | polyline `(0.392, 0.417) → (0.475, 0.500) → (0.392, 0.583)` | stroke `tint × activeOpacity`, width `size/16` |
| Cursor underscore `_` | hline `(0.525, 0.583) → (0.613, 0.583)` | stroke `tint × activeOpacity`, width `size/16` |

`activeOpacity = isActive ? 0.95 : 0.72` — preserves the existing dim-when-not-connected
behavior so tinting alone differentiates states without mode-specific shapes.

The previous `SignalArc` shape becomes dead code and is removed.

State coloring is unchanged — `RemoteStatusPresentation.titlebarTint(for:)`
still maps `connected→cyan`, `connecting/disconnecting→warning`,
`error→alertRed`, `unregistered/disabled→subtleText`. Badges (red dot for error,
amber for pending pairing) and the mini progress spinner overlay carry over
unchanged.

### 2. SettingsModel.Remote: add `show`

```swift
struct Remote: Codable, Equatable {
    var enabled: Bool
    var show: Bool          // NEW
    var serverBaseURL: String
    var deviceLabel: String
    var macDeviceId: String?
    var macAccessToken: String?

    static var defaults: Remote {
        Remote(
            enabled: false,
            show: false,    // NEW — hidden until first registration
            serverBaseURL: ServerConfiguration.defaultRemoteServerBaseURL(),
            deviceLabel: Host.current().localizedName ?? "nusto Mac",
            macDeviceId: nil,
            macAccessToken: nil
        )
    }
}
```

The matching `init(from:)` decoder branch in `SettingsModel` adds
`show = (try? c.decode(Bool.self, forKey: .show)) ?? false`, so existing
JSON files keep working.

### 3. `RemoteController.register()`: auto-flip `show`

In the success branch (currently lines 61–66):

```swift
var next = settings
next.serverBaseURL = normalizedBaseURL
next.deviceLabel   = deviceLabel
next.macDeviceId   = response.macDeviceId
next.macAccessToken = response.macAccessToken
next.enabled       = true
next.show          = true   // NEW — surface the icon on first registration
onSettingsChange?(next)
apply(settings: next)
```

Rule: **`register()` always sets `show = true`.** If a user disables SHOW
after registering and later re-registers (e.g. token rotation), SHOW
re-enables; this matches the spirit of "you just paired, the icon should
confirm it." There is no current un-register flow to worry about.

### 4. Visibility wiring

`RemoteStatusPresentation.showsTitlebarButton` becomes:

```swift
static func showsTitlebarButton(remoteShow: Bool) -> Bool { remoteShow }
```

The single call site (in `MainWindowController` titlebar accessory setup)
swaps `settings.remote.enabled` for `settings.remote.show`. The function
keeps a single-arg signature so the test suite's clarity is preserved;
the rename forces every call site to be reviewed.

### 5. Settings → Remote: new "Titlebar" card

`RemoteSettingsPane.swift` body becomes:

```swift
SettingsPaneShell(title: "Remote") {
    if appModel.settings.remote.macAccessToken?.isEmpty != false {
        registrationCard           // unchanged — shown when unregistered
    } else {
        titlebarCard               // NEW — show toggle
        connectionCard             // unchanged
        pairingCard                // unchanged
        approvalsCard              // unchanged
    }
}
```

`titlebarCard`:

```swift
private var titlebarCard: some View {
    SettingsRowCard(label: "Titlebar") {
        Toggle("Show in titlebar", isOn: Binding(
            get: { appModel.settings.remote.show },
            set: { newValue in
                appModel.settings.remote.show = newValue
                appModel.saveSettings()   // existing pattern — confirm in implementation
            }
        ))
    }
}
```

The exact write path follows whatever `connectionCard`'s ENABLE toggle
already uses (it goes through `appModel.remote.setEnabled` → `onSettingsChange`).
For `show`, we don't need to round-trip through `RemoteController` because
it doesn't affect the connection — the Settings model write + `saveState`
hook is sufficient. Implementation phase will confirm the cleanest pattern
matches the rest of the codebase (e.g. how `Quota.showInTitlebar` is written).

### 6. Tests

Update `Tests/RemoteTests/RemoteStatusPresentationTests.swift`:

- Existing `showsTitlebarButton` cases: change "enabled" → "show" semantics.
- Add a new test for `register()` flipping `show` to true on success
  (likely needs a stub `RemoteClientProtocol`).

No new test file needed; the existing one expands.

## Behavior matrix (regression check)

| Registered? | `show` | `enabled` | Connection state | Icon in titlebar? | Icon color |
|---|---|---|---|---|---|
| no  | false | —     | unregistered  | hidden  | — |
| yes | true  | true  | connected     | visible | cyan |
| yes | true  | true  | connecting    | visible | amber |
| yes | true  | true  | error         | visible | red + dot badge |
| yes | true  | false | disabled      | visible | grey |
| yes | false | true  | connected     | hidden  | — |
| yes | false | false | disabled      | hidden  | — |

Key change vs. today: rows 4 (`enabled=false` → was hidden, now visible
because `show=true`) and the new row 6 (`show=false` → hidden regardless
of enable state).

## Migration / rollout

Existing users with a registered Mac will hit `show=false` after the
update because their stored JSON predates the field. They lose the icon
on first launch. Options:

- **(chosen)** Default to false and require one click in Settings.
  Honest behavior, matches the new mental model, no surprise.
- Default to true at decode time only when `macAccessToken != nil`.
  Auto-restores the icon on first launch. Slightly magic; reasonable.

The chosen path keeps the rule simple: "show is only ever auto-set true
inside `register()`." If first-launch-after-update surprises feel bad,
we can switch to option 2 in the same PR.

## Open questions for implementation phase

1. Confirm the SettingsModel write idiom for non-controller-routed fields
   (mirror `Quota.showInTitlebar`).
2. Confirm `MainWindowController` reads `settings.remote.show` reactively
   (does the existing publisher already cover the new field, or does the
   titlebar accessory need a separate observation?).
3. Consider whether re-registering should respect a previously-toggled-off
   `show` (currently spec says no — re-register overrides).
