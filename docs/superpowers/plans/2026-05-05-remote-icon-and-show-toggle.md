# Remote phone+terminal icon & decoupled SHOW toggle — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the procedurally-drawn chat-bubble + signal-arc remote icon with a phone-shaped icon containing a `>_` prompt, and decouple the icon's titlebar visibility from the connection's `enabled` state via a new `show` setting that auto-flips to true on first registration.

**Architecture:** Add `SettingsModel.Remote.show: Bool` (default `false`) with a careful `Codable` migration that preserves existing credentials. `RemoteController.register()` auto-sets `show=true` on success. `RemoteStatusPresentation.showsTitlebarButton` reads `show` instead of `enabled`. A new "Titlebar" card in `RemoteSettingsPane` exposes the toggle when registered. The icon is replaced with a new `PhoneTerminalIcon` SwiftUI shape that follows the same procedural pattern as the icon it replaces.

**Tech Stack:** Swift, SwiftUI, XCTest, XcodeGen, GNU AGPLv3.

**Spec:** [`docs/superpowers/specs/2026-05-05-remote-icon-and-show-toggle-design.md`](../specs/2026-05-05-remote-icon-and-show-toggle-design.md)

---

## File Structure

| File | Change | Why |
|---|---|---|
| `Sources/Settings/SettingsModel.swift` | Modify `struct Remote` (lines 61-77): add `show` field, custom `init(from:)`, memberwise init, update `defaults` | Persist visibility preference; preserve credentials across migration |
| `Sources/Remote/RemoteController.swift` | Modify `register()` (lines 50-69) | Auto-flip `show=true` on first successful registration |
| `Sources/Remote/UI/RemoteStatusButton.swift` | Modify `showsTitlebarButton` (line 5) signature; replace `TerminalSignalIcon` (lines 188-228) and remove `SignalArc` (lines 230-245) | Visibility now follows `show`; new icon design |
| `Sources/Remote/UI/RemoteSettingsPane.swift` | Add `titlebarCard` (new section), insert in body when registered | UI for toggling SHOW |
| `Sources/Window/MainWindowController.swift` | Update visibility call sites (lines 216, 235, 240, 254) | Pass `show` instead of `enabled` to the visibility function |
| `Tests/RemoteTests/RemoteStatusPresentationTests.swift` | Update `testTitlebarButtonVisibilityFollowsRemoteEnabled` (line 5-8) | New signature/semantic |
| `Tests/RemoteTests/RemoteControllerTests.swift` | Update `testRegisterStoresReturnedCredentialAndEnablesRemote` (line 22-40), add Codable migration test | Verify `show=true` after register; verify legacy JSON migrates safely |

No new files. Each task ends with a commit so `git bisect` can isolate regressions.

---

## Task 1: Add `show` field to `SettingsModel.Remote` with safe Codable migration

**Files:**
- Modify: `Sources/Settings/SettingsModel.swift:61-77`
- Test: `Tests/RemoteTests/RemoteControllerTests.swift` (add new test)

The current `Remote` struct uses synthesized `Codable`. Adding a required `show: Bool` field means existing `settings.json` files (which have no `show` key) will fail to decode — and `SettingsModel.init(from:)` line 49 catches that with `try?`, falling back to `.defaults`. **That destroys `macDeviceId` and `macAccessToken`, forcing the user to re-register.** We must add a custom `init(from:)` that tolerates the missing key.

- [ ] **Step 1: Write the failing migration test**

Add to `Tests/RemoteTests/RemoteControllerTests.swift`, at the bottom of the file, before the closing `}`:

```swift
    func testRemoteCodableTolerantOfMissingShowKey() throws {
        // Simulate a settings.json from before `show` existed.
        let legacyJSON = """
        {
          "enabled": true,
          "serverBaseURL": "https://relay.example.com",
          "deviceLabel": "Old Mac",
          "macDeviceId": "mac_legacy",
          "macAccessToken": "token_legacy"
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(SettingsModel.Remote.self, from: legacyJSON)

        XCTAssertEqual(decoded.enabled, true)
        XCTAssertEqual(decoded.show, false, "Legacy JSON must default `show` to false")
        XCTAssertEqual(decoded.serverBaseURL, "https://relay.example.com")
        XCTAssertEqual(decoded.deviceLabel, "Old Mac")
        XCTAssertEqual(decoded.macDeviceId, "mac_legacy")
        XCTAssertEqual(decoded.macAccessToken, "token_legacy")
    }
```

- [ ] **Step 2: Run the test to verify it fails**

Run:
```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:NustoTests/RemoteControllerTests/testRemoteCodableTolerantOfMissingShowKey \
  2>&1 | tail -40
```

Expected: compile error — `show` is not a member of `SettingsModel.Remote`.

- [ ] **Step 3: Add the `show` field, memberwise init, and custom decoder**

Replace `Sources/Settings/SettingsModel.swift` lines 61-77 (the entire `struct Remote` block) with:

```swift
    struct Remote: Codable, Equatable {
        var enabled: Bool
        /// User preference: should the Remote icon appear in the titlebar?
        /// Independent from `enabled` — users can keep the connection running
        /// while hiding the icon, or vice versa. Auto-flips to `true` inside
        /// `RemoteController.register()` so the icon surfaces on first pair.
        var show: Bool
        var serverBaseURL: String
        var deviceLabel: String
        var macDeviceId: String?
        var macAccessToken: String?

        init(
            enabled: Bool,
            show: Bool,
            serverBaseURL: String,
            deviceLabel: String,
            macDeviceId: String?,
            macAccessToken: String?
        ) {
            self.enabled = enabled
            self.show = show
            self.serverBaseURL = serverBaseURL
            self.deviceLabel = deviceLabel
            self.macDeviceId = macDeviceId
            self.macAccessToken = macAccessToken
        }

        enum CodingKeys: String, CodingKey {
            case enabled, show, serverBaseURL, deviceLabel, macDeviceId, macAccessToken
        }

        /// Custom decoder so older settings.json files (no `show` key) still
        /// keep their credentials. Without this, the parent `SettingsModel`
        /// decoder catches the failure and resets the whole Remote struct
        /// to `.defaults`, forcing users to re-register.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.enabled = try c.decode(Bool.self, forKey: .enabled)
            self.show = (try? c.decode(Bool.self, forKey: .show)) ?? false
            self.serverBaseURL = try c.decode(String.self, forKey: .serverBaseURL)
            self.deviceLabel = try c.decode(String.self, forKey: .deviceLabel)
            self.macDeviceId = try c.decodeIfPresent(String.self, forKey: .macDeviceId)
            self.macAccessToken = try c.decodeIfPresent(String.self, forKey: .macAccessToken)
        }

        static var defaults: Remote {
            Remote(
                enabled: false,
                show: false,
                serverBaseURL: ServerConfiguration.defaultRemoteServerBaseURL(),
                deviceLabel: Host.current().localizedName ?? "nusto Mac",
                macDeviceId: nil,
                macAccessToken: nil
            )
        }
    }
```

Note: Swift will auto-synthesize `encode(to:)` because we've supplied `CodingKeys` whose cases match stored properties one-to-one. We only need a custom `init(from:)`.

- [ ] **Step 4: Run the migration test to verify it passes**

Run:
```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:NustoTests/RemoteControllerTests/testRemoteCodableTolerantOfMissingShowKey \
  2>&1 | tail -20
```

Expected: PASS.

- [ ] **Step 5: Run the full Remote test suite to verify nothing else broke**

Run:
```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:NustoTests/RemoteControllerTests \
  -only-testing:NustoTests/RemoteStatusPresentationTests \
  2>&1 | tail -20
```

Expected: All pass. The other call sites of `Remote(...)` will fail to compile because the new memberwise initializer requires `show:` — fix any compile error by passing `show: false` (or whatever the original test's intent was) at the call site. Search:

```bash
grep -rn "Remote(" Sources Tests | grep -v "SettingsModel.Remote.defaults" | grep -v "//"
```

If any production call site builds a `SettingsModel.Remote` directly, add `show: false` to its argument list. The struct is currently constructed via `.defaults` everywhere except inside the spec's `init(from:)`, but verify.

- [ ] **Step 6: Commit**

```bash
git add Sources/Settings/SettingsModel.swift Tests/RemoteTests/RemoteControllerTests.swift
git commit -m "$(cat <<'EOF'
feat(remote): add Remote.show with safe Codable migration

Adds a `show` boolean (default false) controlling whether the titlebar
remote icon appears, independent from `enabled`. Custom `init(from:)`
preserves credentials when decoding older settings.json files that
don't have the new key.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 2: `RemoteController.register()` auto-flips `show=true`

**Files:**
- Modify: `Sources/Remote/RemoteController.swift:50-69`
- Test: `Tests/RemoteTests/RemoteControllerTests.swift:22-40`

- [ ] **Step 1: Update the existing register test to assert `show` flips**

In `Tests/RemoteTests/RemoteControllerTests.swift`, replace the body of `testRegisterStoresReturnedCredentialAndEnablesRemote` (lines 22-40) with:

```swift
    @MainActor
    func testRegisterStoresReturnedCredentialAndEnablesRemote() async throws {
        let fake = FakeRemoteClient()
        let controller = RemoteController(client: fake)
        var saved: SettingsModel.Remote?
        controller.onSettingsChange = { saved = $0 }

        try await controller.register(
            settings: .defaults,
            inviteToken: "invite",
            deviceLabel: "Quying MacBook Pro"
        )

        XCTAssertEqual(saved?.macDeviceId, "mac_fake")
        XCTAssertEqual(saved?.macAccessToken, "token_fake")
        XCTAssertEqual(saved?.deviceLabel, "Quying MacBook Pro")
        XCTAssertEqual(saved?.enabled, true)
        XCTAssertEqual(saved?.show, true,
                       "register() must auto-surface the titlebar icon on first pair")

        controller.setEnabled(false)
    }
```

- [ ] **Step 2: Run the test to verify it fails**

Run:
```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:NustoTests/RemoteControllerTests/testRegisterStoresReturnedCredentialAndEnablesRemote \
  2>&1 | tail -20
```

Expected: FAIL — `saved?.show` is `false` (the default from `.defaults`).

- [ ] **Step 3: Add `next.show = true` in register()**

Edit `Sources/Remote/RemoteController.swift`. Replace lines 50-69 (the whole `register(settings:inviteToken:deviceLabel:)` function body) with:

```swift
    func register(settings: SettingsModel.Remote, inviteToken: String, deviceLabel: String) async throws {
        let normalizedBaseURL = settings.serverBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedInviteToken = inviteToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let baseURL = URL(string: normalizedBaseURL) else {
            throw RemoteClientError.invalidBaseURL
        }
        let response = try await client.register(
            baseURL: baseURL,
            inviteToken: normalizedInviteToken,
            deviceLabel: deviceLabel
        )
        var next = settings
        next.serverBaseURL = normalizedBaseURL
        next.deviceLabel = deviceLabel
        next.macDeviceId = response.macDeviceId
        next.macAccessToken = response.macAccessToken
        next.enabled = true
        next.show = true
        onSettingsChange?(next)
        apply(settings: next)
    }
```

The only material change is the new `next.show = true` line. Whitespace and surrounding lines are kept verbatim to keep the diff minimal.

- [ ] **Step 4: Run the test to verify it passes**

Run:
```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:NustoTests/RemoteControllerTests/testRegisterStoresReturnedCredentialAndEnablesRemote \
  2>&1 | tail -20
```

Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/Remote/RemoteController.swift Tests/RemoteTests/RemoteControllerTests.swift
git commit -m "$(cat <<'EOF'
feat(remote): auto-show titlebar icon on first registration

register() now sets `show=true` alongside `enabled=true` so the icon
surfaces immediately after pairing. Re-registration (e.g. token rotation)
also re-shows; users who dismissed the icon will see it again — that's
the simplest rule and matches the "you just paired" intent.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 3: Visibility function reads `show` instead of `enabled`

**Files:**
- Modify: `Sources/Remote/UI/RemoteStatusButton.swift:5`
- Modify: `Sources/Window/MainWindowController.swift:216, 235, 240, 254`
- Test: `Tests/RemoteTests/RemoteStatusPresentationTests.swift:5-8`

- [ ] **Step 1: Update the visibility test to use the new parameter name**

In `Tests/RemoteTests/RemoteStatusPresentationTests.swift`, replace lines 5-8 with:

```swift
    func testTitlebarButtonVisibilityFollowsShowFlag() {
        XCTAssertFalse(RemoteStatusPresentation.showsTitlebarButton(remoteShow: false))
        XCTAssertTrue(RemoteStatusPresentation.showsTitlebarButton(remoteShow: true))
    }
```

- [ ] **Step 2: Run the test to verify it fails**

Run:
```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:NustoTests/RemoteStatusPresentationTests/testTitlebarButtonVisibilityFollowsShowFlag \
  2>&1 | tail -20
```

Expected: compile error — no parameter `remoteShow` in `showsTitlebarButton`.

- [ ] **Step 3: Update the visibility function signature**

In `Sources/Remote/UI/RemoteStatusButton.swift`, replace line 5:

```swift
    static func showsTitlebarButton(remoteEnabled: Bool) -> Bool { remoteEnabled }
```

with:

```swift
    static func showsTitlebarButton(remoteShow: Bool) -> Bool { remoteShow }
```

- [ ] **Step 4: Update call sites in MainWindowController**

In `Sources/Window/MainWindowController.swift`, update four spots:

Replace line 216:
```swift
        let showsRemote = RemoteStatusPresentation.showsTitlebarButton(remoteEnabled: settings.remote.enabled)
```
with:
```swift
        let showsRemote = RemoteStatusPresentation.showsTitlebarButton(remoteShow: settings.remote.show)
```

Replace lines 233-242 (`titlebarAccessoryWidthForTesting`) with:
```swift
    static func titlebarAccessoryWidthForTesting(
        showsQuota: Bool,
        remoteShow: Bool,
        updateState: UpdateState
    ) -> CGFloat {
        var settings = SettingsModel.defaults
        settings.quota.showInTitlebar = showsQuota
        settings.remote.show = remoteShow
        return titlebarAccessoryWidth(settings: settings, updateState: updateState)
    }
```

Replace line 254:
```swift
                if RemoteStatusPresentation.showsTitlebarButton(remoteEnabled: appModel.settings.remote.enabled) {
```
with:
```swift
                if RemoteStatusPresentation.showsTitlebarButton(remoteShow: appModel.settings.remote.show) {
```

- [ ] **Step 5: Search for any remaining call sites**

Run:
```bash
grep -rn "showsTitlebarButton(remoteEnabled" Sources Tests
grep -rn "titlebarAccessoryWidthForTesting" Sources Tests
```

Expected: no matches for `remoteEnabled` in the visibility-function context. If `titlebarAccessoryWidthForTesting` is called from a test with `remoteEnabled:`, fix that call to `remoteShow:`.

- [ ] **Step 6: Run the full test suite to verify**

Run:
```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  test -only-testing:NustoTests/RemoteStatusPresentationTests \
  -only-testing:NustoTests/RemoteControllerTests \
  2>&1 | tail -30
```

Expected: all pass.

- [ ] **Step 7: Commit**

```bash
git add Sources/Remote/UI/RemoteStatusButton.swift Sources/Window/MainWindowController.swift Tests/RemoteTests/RemoteStatusPresentationTests.swift
git commit -m "$(cat <<'EOF'
feat(remote): titlebar icon visibility follows `show`, not `enabled`

Users can now keep the connection running while hiding the icon, or
keep the icon visible while pausing the connection. The single-arg
visibility function is renamed to force every call site to be reviewed.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 4: Replace `TerminalSignalIcon` with `PhoneTerminalIcon`

**Files:**
- Modify: `Sources/Remote/UI/RemoteStatusButton.swift:130-133, 188-245`

No unit tests — SwiftUI procedural shapes don't pay back for snapshot testing in this project. Visual verification happens in Task 6.

- [ ] **Step 1: Replace the icon shape**

In `Sources/Remote/UI/RemoteStatusButton.swift`, replace lines 188-245 (the `TerminalSignalIcon` struct **and** the now-unused `SignalArc` struct) with:

```swift
private struct PhoneTerminalIcon: View {
    let tint: Color
    let isActive: Bool

    var body: some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            let stroke = max(1, size / 15)
            let thinStroke = max(0.7, size / 22)
            let activeOpacity: Double = isActive ? 0.95 : 0.72

            ZStack {
                // Phone outline
                RoundedRectangle(cornerRadius: size * 0.083, style: .continuous)
                    .stroke(tint.opacity(activeOpacity), lineWidth: stroke)
                    .frame(width: size * 0.417, height: size * 0.708)
                    .position(x: size * 0.500, y: size * 0.500)

                // Speaker hint at top
                Path { path in
                    path.move(to: CGPoint(x: size * 0.438, y: size * 0.229))
                    path.addLine(to: CGPoint(x: size * 0.563, y: size * 0.229))
                }
                .stroke(tint.opacity(0.55),
                        style: StrokeStyle(lineWidth: thinStroke, lineCap: .round))

                // Prompt chevron `>`
                Path { path in
                    path.move(to: CGPoint(x: size * 0.392, y: size * 0.417))
                    path.addLine(to: CGPoint(x: size * 0.475, y: size * 0.500))
                    path.addLine(to: CGPoint(x: size * 0.392, y: size * 0.583))
                }
                .stroke(tint.opacity(activeOpacity),
                        style: StrokeStyle(lineWidth: stroke, lineCap: .round, lineJoin: .round))

                // Cursor underscore `_`
                Path { path in
                    path.move(to: CGPoint(x: size * 0.525, y: size * 0.583))
                    path.addLine(to: CGPoint(x: size * 0.613, y: size * 0.583))
                }
                .stroke(tint.opacity(activeOpacity),
                        style: StrokeStyle(lineWidth: stroke, lineCap: .round))
            }
            .frame(width: size, height: size)
        }
    }
}
```

Notes:
- The phone outline is centered at `(0.5, 0.5)` of the frame using `.position` (whereas the old code used the same trick with different coordinates) so the icon reads as centered in the 15px content frame.
- `RoundedRectangle.stroke().frame(...)` produces a rounded-rect outline with the given dimensions; `.position` centers it at the given coords.
- The previous `SignalArc` shape is removed. No external file imports it (it was `private`).

- [ ] **Step 2: Update the call site name in `RemoteStatusButton`**

In the same file, replace lines 130-133 (currently using `TerminalSignalIcon`) with:

```swift
                PhoneTerminalIcon(
                    tint: RemoteStatusPresentation.titlebarTint(for: snapshot.connectionState),
                    isActive: snapshot.connectionState == .connected
                )
                .frame(width: 15, height: 15)
                .frame(width: 24, height: 24)
```

- [ ] **Step 3: Build to confirm no compile errors**

Run:
```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' build 2>&1 | tail -15
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 4: Commit**

```bash
git add Sources/Remote/UI/RemoteStatusButton.swift
git commit -m "$(cat <<'EOF'
feat(remote): redesign titlebar icon as phone with `>_` prompt

Replaces the chat-bubble + Wi-Fi-arc shape with a phone outline
containing a CLI prompt chevron and cursor. Reads more accurately
as "phone running a terminal" — what Remote actually is.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 5: Add "Titlebar" card to Settings → Remote

**Files:**
- Modify: `Sources/Remote/UI/RemoteSettingsPane.swift:12-22, add new section`

- [ ] **Step 1: Add the `titlebarCard` view and insert it in the body**

In `Sources/Remote/UI/RemoteSettingsPane.swift`, replace lines 12-22 (the `body` block) with:

```swift
    var body: some View {
        SettingsPaneShell(title: "Remote") {
            if appModel.settings.remote.macAccessToken?.isEmpty != false {
                registrationCard
            } else {
                titlebarCard
                connectionCard
                pairingCard
                approvalsCard
            }
        }
    }
```

Then add a new `titlebarCard` view right after `registrationCard` (between the closing `}` of `registrationCard` at line 45 and the `private var connectionCard:` at line 47):

```swift
    private var titlebarCard: some View {
        SettingsRowCard(
            label: "Show in titlebar",
            content: {
                Text("Display the Remote icon next to Quota and Update. Auto-enabled on first registration.")
                    .font(Typography.tag)
                    .foregroundColor(Palette.subtleText)
            },
            trailing: {
                Toggle("", isOn: Binding(
                    get: { appModel.settings.remote.show },
                    set: { newValue in
                        appModel.settings.remote.show = newValue
                        appModel.saveState()
                    }
                ))
                .labelsHidden()
            }
        )
    }
```

This mirrors the `Quota.showInTitlebar` toggle in `Sources/Quota/UI/QuotaSettingsPane.swift:35-54` exactly — same `SettingsRowCard` two-arg shape, same `appModel.saveState()` write path. Don't route through `RemoteController`; `show` doesn't affect the connection.

- [ ] **Step 2: Build to confirm no compile errors**

Run:
```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' build 2>&1 | tail -15
```

Expected: BUILD SUCCEEDED.

- [ ] **Step 3: Commit**

```bash
git add Sources/Remote/UI/RemoteSettingsPane.swift
git commit -m "$(cat <<'EOF'
feat(remote): add SHOW toggle to Settings → Remote

New "Show in titlebar" card sits above Connection. Visible only when
registered, so unregistered users never see a toggle that controls
nothing. Writes through appModel.saveState() — same pattern as the
Quota visibility toggle.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 6: Manual smoke test

No code in this task — it verifies what the test suite can't see (visual rendering and SwiftUI reactivity).

**Files:**
- None modified.

- [ ] **Step 1: Run the full test suite once more**

Run:
```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' test 2>&1 | tail -25
```

Expected: all tests pass.

- [ ] **Step 2: Build and launch the app**

Run:
```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' build 2>&1 | tail -5
open ~/Library/Developer/Xcode/DerivedData/nusto-*/Build/Products/Debug/nusto.app
```

Or: open `nusto.xcodeproj` in Xcode and Cmd-R.

- [ ] **Step 3: Smoke-test scenario — fresh user (no settings.json)**

Move aside any existing settings.json (or use a clean macOS user):

```bash
mv ~/.config/nusto/settings.json ~/.config/nusto/settings.json.bak 2>/dev/null || true
```

Launch the app. Verify:

- [ ] No remote icon in the titlebar (because `show=false` and unregistered).
- [ ] Open Settings → Remote. Only the **Register Mac** card is visible (no Titlebar card, no Connection card).

Restore your settings:
```bash
mv ~/.config/nusto/settings.json.bak ~/.config/nusto/settings.json 2>/dev/null || true
```

- [ ] **Step 4: Smoke-test scenario — first registration (if you have a relay available)**

Register a Mac with a valid invite token. Verify:

- [ ] The new phone+terminal icon appears in the titlebar **immediately** after the registration succeeds.
- [ ] Settings → Remote now shows the **Titlebar** card with the toggle ON, plus Connection / Pairing / Approvals.
- [ ] Toggle Titlebar OFF → icon disappears. Toggle back ON → icon reappears.

If no relay is available, simulate by editing `~/.config/nusto/settings.json` directly: set `"show": true`, `"enabled": true`, `"macAccessToken": "fake"`, `"macDeviceId": "fake"`. Restart the app to load the change.

- [ ] **Step 5: Smoke-test scenario — icon decoupled from enable**

With Settings → Remote → Titlebar **ON**:

- [ ] Open the popover by clicking the icon.
- [ ] Toggle the popover's ENABLE switch OFF. Verify: connection state shows "Off" (grey), but **the icon stays visible** in the titlebar (this is the new behavior — previously it would have vanished).
- [ ] Toggle ENABLE back ON. Verify the icon recolors to amber→cyan as it reconnects.

- [ ] **Step 6: Smoke-test scenario — icon at all four state colors**

Force each state to verify the icon renders correctly tinted (cyan / amber / red / grey). Easiest way: temporarily break the relay URL in settings.json to provoke `.error`, etc. Confirm:

- [ ] **Connected** (cyan): chevron + cursor + outline all bright cyan.
- [ ] **Connecting** (amber): briefly visible during reconnects.
- [ ] **Error** (red): icon tinted red, red dot badge top-right.
- [ ] **Disabled / Unregistered** (grey): muted; for unregistered, the icon is hidden (show=false).

- [ ] **Step 7: Smoke-test scenario — legacy settings.json migration**

Edit `~/.config/nusto/settings.json` to remove the `"show"` key from the `"remote"` block (leave `"enabled": true`, `"macAccessToken": "..."`, etc). Save. Relaunch the app.

- [ ] App launches without losing macAccessToken / macDeviceId / serverBaseURL.
- [ ] Icon is hidden (because `show` defaulted to false).
- [ ] One click on Settings → Remote → Titlebar restores the icon.

This validates the migration's safety: pre-existing registered users keep their credentials but need one click to reveal the icon — the trade-off the spec acknowledged.

- [ ] **Step 8: Final commit if any tweaks needed**

If the smoke test surfaces any issues (e.g. icon too small at retina, stroke widths off), fix and commit. Otherwise, no commit needed for this task.

---

## Plan self-review

**Spec coverage check (vs. `2026-05-05-remote-icon-and-show-toggle-design.md`):**

| Spec section | Implementing task |
|---|---|
| §1 New icon `PhoneTerminalIcon` (variant B geometry) | Task 4 |
| §2 `SettingsModel.Remote.show` field | Task 1 |
| §3 `RemoteController.register()` auto-flips `show=true` | Task 2 |
| §4 `showsTitlebarButton(remoteShow:)` rename + call sites | Task 3 |
| §5 Settings → Remote "Titlebar" card | Task 5 |
| §6 Tests updated | Task 1 (migration), Task 2 (register), Task 3 (visibility) |
| Behavior matrix (7 rows) | Task 6 smoke tests |
| Migration trade-off (lose icon, click to restore) | Task 1 + Task 6 step 7 |

**Type consistency:**
- `show: Bool` used uniformly across SettingsModel / RemoteController / RemoteSettingsPane / MainWindowController / tests.
- `showsTitlebarButton(remoteShow:)` parameter label consistent in declaration and all four call sites.
- `PhoneTerminalIcon` named identically in declaration (Task 4 step 1) and call site (Task 4 step 2).
- `titlebarAccessoryWidthForTesting(showsQuota:remoteShow:updateState:)` signature self-consistent.

**Placeholder scan:** no TBD / TODO / fill-in-later / generic "add error handling" steps. Every code-changing step shows the actual code. Migration test in Task 1 specifies exact JSON; smoke test in Task 6 specifies exact verification steps.

No issues found.
