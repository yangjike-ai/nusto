# Settings · About — Refactor for Tactile Updates and Friendly Identity

Date: 2026-05-06
Status: Draft

## Problem

The current About pane (`Sources/Settings/UI/AboutPane.swift`) ships information that's plumbing-shaped, not user-shaped. Four concrete pain points motivate this refactor.

**Symptom 1 — Clicking "Check for updates" feels broken.** The button calls `appModel.heartbeat.triggerNow()` and returns immediately. Until the heartbeat round-trip completes (anywhere from ~80 ms to a few seconds depending on network), nothing in the UI changes — the button doesn't disable, no spinner appears, the status text doesn't move. Users report assuming the click was lost.

**Symptom 2 — `HEARTBEAT` row is internal vocabulary.** It currently shows `Last server time: 2026-05-06T09:02:47.716Z` and `Interval: 3,600s`. The label "Heartbeat" is implementation-speak; the timestamp is an ISO-8601 string the backend's clock generates, not anything a user can act on; the interval is a constant from settings, displayed verbatim in seconds. The row is two lines of jargon describing the same plumbing twice.

**Symptom 3 — There is no path from About to the product website or source.** New users discovering Nusto via the App's About pane have no way to reach `nusto-remote.alibaba-inc.com/marketing/` or `github.com/yangjike-ai/nusto`. The pane is opaque about who made the app and where to learn more.

**Symptom 4 — The "no update" state reads as failure.** The current text is `No verified update ready`. After a successful check, this phrasing implies something is missing or broken. Users have asked whether they were on the latest version after seeing it.

The four symptoms share a root cause: the About pane was built as a debug surface (heartbeat dump + raw update state) and never re-targeted at end users. The refactor turns it into a small product page that surfaces version, identity, and update status in user terms.

## Goals

1. Clicking **Check for updates** produces immediate, unambiguous tactile feedback: button morphs to `Checking…` with a small spinner and disables, with a 600 ms minimum visible duration so the click never feels lost when the heartbeat returns instantly.
2. Replace the `HEARTBEAT` row entirely. Merge its only user-relevant signal — *"how long ago did we last successfully check?"* — into the `UPDATE` card as a relative-time subtitle.
3. Add a high-discoverability link affordance for the product website (`nusto-remote.alibaba-inc.com/marketing/`) and source repository (`github.com/yangjike-ai/nusto`) without exposing raw URLs in the page chrome.
4. After a successful check with no available update, render an explicit positive confirmation: cyan `checkmark.circle` icon + `You're on the latest version`.
5. When an update **is** ready to install, present an inlined installation affordance directly in the About pane (currently only the title-bar `UpdateStatusButton` exposes install) — version delta, scrollable release notes, single primary `Install and Relaunch` button.

## Non-goals

- Not redesigning the existing title-bar `UpdateStatusButton` flow. The two install entry points (title bar popover, About card) call the same `controller.installReadyUpdate()` and remain independent surfaces.
- Not redesigning `VERSION` or `LICENSE` cards. They render exactly as today.
- Not introducing localization. All copy stays English.
- Not adding a snapshot-testing framework. SwiftUI view rendering is verified by manual smoke checklist.
- Not changing the heartbeat protocol, server contract, or installation identity logic.
- Not adding a new "checking" state to `UpdateState`. The check phase is owned by `HeartbeatController` and exposed via a new `isChecking` flag, layered on top of the existing `UpdateState` machine in the view.
- Not adding `Not Now` / `Later` / `Skip this version` semantics to the inlined install button. A user who doesn't want to install simply doesn't click; the button persists as long as the update is ready. (The title-bar popover keeps its existing `Not Now`.)
- Not touching the heartbeat scheduling cadence, interval clamping, or retry-on-failure logic.

## Architecture

The pane shifts from **four sibling cards** (Version / Heartbeat / Update / License) to **one chip row + three cards**, where the Update card subsumes Heartbeat's only user-facing signal.

```
About                                         ← title (unchanged)
├── [globe Website]  [github GitHub]          ← NEW chip row, beneath title
├── VERSION    (unchanged)
├── UPDATE     (driven by 8-state display machine — see below)
└── LICENSE    (unchanged)
```

The Update card is rendered from a single `displayState` derived from three sources of truth:

```
HeartbeatController          UpdateController
  isChecking : Bool             state : UpdateState
  lastCheckedAt : Date?         (.idle / .downloading / .verifying /
  latestError : String?          .readyToInstall / .installing / .failed)
        ↓                              ↓
        └──────────── flatten ─────────┘
                       ↓
              UpdateDisplayState
            (8 mutually exclusive cases)
                       ↓
            single switch in AboutPane
```

The 8 display states share one rendering skeleton: optional **icon** · **main text** · optional **subtitle** · **button**. Only the values change per state.

| Display state | Source | Icon | Main text | Subtitle | Button |
|---|---|---|---|---|---|
| `neverChecked` | `lastCheckedAt == nil && !isChecking && state == .idle` | none | `Update status pending` | `Not checked yet` | `Check for updates`, enabled |
| `checking` | `isChecking == true && state == .idle` | none | `Checking for updates…` | `Last checked · X ago` (hidden if first run) | `Checking…`, disabled, inline spinner |
| `upToDate` | `state == .idle && lastCheckedAt != nil && !isChecking` | cyan `checkmark.circle` | `You're on the latest version` | `Last checked · X ago` | `Check for updates`, enabled |
| `downloading(v)` | `state == .downloading(v)` | none | `Downloading vX.Y` | `Last checked · X ago` | `Check for updates`, disabled |
| `verifying(v)` | `state == .verifying(v)` | none | `Verifying vX.Y` | `Last checked · X ago` | `Check for updates`, disabled |
| `readyToInstall(ready)` | `state == .readyToInstall(ready)` | cyan filled dot | `Update ready · Nusto vX.Y` | `vCurrent → vTarget · Last checked · X ago` + scrollable release notes | `Install and Relaunch`, cyan primary, enabled |
| `installing(v)` | `state == .installing(v)` | none | `Installing vX.Y` | `Last checked · X ago` | `Check for updates`, disabled |
| `failed(reason)` | `state == .failed(reason)` ∥ `latestError != nil` | red dot | `reason.localizedDescription` (or heartbeat error) | `Last checked · X ago` if any | `Check for updates`, enabled |

Precedence when multiple sources are simultaneously non-null: `state != .idle` wins over `isChecking`. Rationale — when the heartbeat returns "found update X" the controller immediately transitions to `.downloading(X)`. The user sees forward progress (`Checking… → Downloading X`), not a regression to "up to date" or a stuck "Checking…" overlay.

The 600 ms minimum visible duration is enforced inside `HeartbeatController` (next section), not at the view layer. The view trusts `isChecking` and renders accordingly.

## Components

### Modified files

**`Sources/Heartbeat/HeartbeatController.swift`** — three additions, no breaking changes.

1. Two new `@Published` properties, both `private(set)`:
   ```swift
   @Published private(set) var isChecking: Bool = false
   @Published private(set) var lastCheckedAt: Date?
   ```
2. Replace the existing zero-arg `triggerNow()` with a single function carrying a defaulted parameter (only one production caller exists today, the About pane itself, which is being rewritten in this same change; the heartbeat tests call `triggerNow()` and continue to work via the default value):
   ```swift
   func triggerNow(minimumVisibleDuration: TimeInterval = 0) {
       guard isStarted else { return }
       guard !isChecking else { return }   // ignore re-entry while checking
       isChecking = true
       let floor = max(0, minimumVisibleDuration)
       self.minimumCheckUntil = Date().addingTimeInterval(floor)
       inFlightTask?.cancel()
       inFlightTask = nil
       schedule(after: 0)
   }
   ```
3. `onSuccess` and `onFailure` set `isChecking = false` only after `Date() >= minimumCheckUntil`. Concretely, wrap the flip in:
   ```swift
   private func endChecking() {
       let remaining = max(0, minimumCheckUntil.timeIntervalSinceNow)
       if remaining > 0 {
           Task { @MainActor in
               try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
               self.isChecking = false
           }
       } else {
           self.isChecking = false
       }
   }
   ```
   `onSuccess` additionally calls `lastCheckedAt = Date()` *before* `endChecking()`, so the moment the spinner stops, the relative-time subtitle reads "Just now."
   `onFailure` calls `endChecking()` only — `lastCheckedAt` stays at the last successful value (or nil), which is the design intent (failed checks don't pollute the timestamp).

`minimumCheckUntil: Date` is a private stored property defaulting to `.distantPast`, so the legacy zero-arg `triggerNow()` codepath never sleeps.

**`Sources/Settings/UI/AboutPane.swift`** — full rewrite, single file, target ≤ 180 lines.

Top of file:

```swift
private enum AboutLinks {
    static let website = URL(string: "https://nusto-remote.alibaba-inc.com/marketing/")!
    static let github  = URL(string: "https://github.com/yangjike-ai/nusto")!
}
```

The `body` becomes:

```swift
SettingsPaneShell(title: "About") {
    headerChips
    SettingsRowCard(label: "Version") { versionLine }
    updateCard
    SettingsRowCard(label: "License") { licenseBlock }
}
```

Three private computed/sub-views:

- `headerChips: some View` — `HStack(spacing: 6)` of two `AboutHeaderChip` instances. Defined inline as a small struct in this file (no separate file unless it grows past 30 lines).
- `updateCard: some View` — `SettingsRowCard(label: "Update")` whose content is a `switch` on a `displayState: UpdateDisplayState` computed property. The `UpdateDisplayState` enum is also defined in this file and exists only to flatten the precedence rule into one branchable shape.
- `licenseBlock: some View` — identical to current rendering.

The relative-time subtitle uses:

```swift
private static let relativeFormatter: RelativeDateTimeFormatter = {
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .short
    return f
}()

private func relativeText(for date: Date, now: Date) -> String {
    "Last checked · \(Self.relativeFormatter.localizedString(for: date, relativeTo: now))"
}
```

The subtitle view wraps in `TimelineView(.periodic(from: .now, by: 30))` so the visible string updates every 30 s without a manual `Timer`.

Inline definition of `AboutHeaderChip`:

```swift
private struct AboutHeaderChip: View {
    let label: String
    let systemImage: String?      // nil → use a custom asset for github mark
    let url: URL
    let accessibilityLabel: String

    var body: some View {
        Button(action: { NSWorkspace.shared.open(url) }) {
            HStack(spacing: 6) {
                icon
                Text(label.uppercased())
                    .font(Typography.tag)
                    .tracking(LetterSpacing.tag)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(Palette.cyan.opacity(0.07))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(Palette.cyan.opacity(0.18), lineWidth: 1)
                    )
            )
            .foregroundColor(Palette.cyan)
        }
        .buttonStyle(.plain)
        .help(url.absoluteString)
        .accessibilityLabel(accessibilityLabel)
    }
    // …`icon` switches between SF Symbol (globe) and a custom GitHub-mark Image
}
```

GitHub does not have a first-party SF Symbol. A vector asset (`Resources/Icons/github-mark.pdf` or an inline SwiftUI `Path` of the standard Octocat outline) is added to the asset catalog. The chosen path is pixel-aligned at 11 pt to match the cyan-tinted globe.

The inlined release-notes block in `readyToInstall`:

```swift
ScrollView(.vertical, showsIndicators: true) {
    Text(ready.notes ?? "")
        .font(Typography.body)
        .foregroundColor(Palette.foreground)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
}
.frame(maxHeight: 100)
.background(
    RoundedRectangle(cornerRadius: 4)
        .fill(Color.black.opacity(0.25))
)
.overlay(
    Rectangle()
        .fill(Palette.cyan)
        .frame(width: 2)
        .frame(maxWidth: .infinity, alignment: .leading)
)
```

Notes-block visibility: only rendered when `ready.notes` is non-empty after trimming. Empty / nil notes → block omitted, card height drops accordingly.

### New files

None. Both modifications stay in their existing files. The chip helper is a private struct inside `AboutPane.swift`.

### New assets

**`Assets.xcassets/github-mark.imageset/`** — single-tone PDF of the GitHub Octocat sourced from GitHub's official brand kit. The catalog at the project root already exists (`Assets.xcassets/Contents.json`, alongside `AppIcon.appiconset` and `AccentColor.colorset`); the new imageset slots in next to those. Asset is rendered as a `Template Image` so it inherits `Palette.cyan` from `.foregroundColor`. Drawn at 11 pt to match the cyan-tinted globe SF Symbol.

## Data flow (concrete)

### "Check for updates" click — no available update

1. User clicks `Check for updates` in About pane.
2. `AboutPane` calls `appModel.heartbeat.triggerNow(minimumVisibleDuration: 0.6)`.
3. `HeartbeatController` sets `isChecking = true`, records `minimumCheckUntil = now + 0.6s`, fires the heartbeat scheduler with delay 0.
4. View observes `isChecking == true` → `displayState == .checking` → button morphs to `Checking…` + disabled + small `ProgressView`.
5. Heartbeat round-trip completes after, say, 80 ms with no `update.available`.
6. Controller's `onSuccess` callback writes `lastCheckedAt = Date()`, calls `endChecking()`. Floor remaining is ~520 ms; a `Task.sleep` defers the `isChecking = false` flip.
7. While the floor elapses, `displayState == .checking` continues. Subtitle still reads "Last checked · just now" (or hidden on first run).
8. After 520 ms the flip lands. `displayState == .upToDate` → button restores; status row shows cyan ✓ + `You're on the latest version`.

### "Check for updates" click — heartbeat returns "version 1.0.5 available"

1. Same as steps 1–4 above.
2. Heartbeat returns at ~120 ms. `onSuccess` writes `lastCheckedAt`, sees `update.available`, dispatches to `UpdateController.heartbeatDidFindUpdate(...)`.
3. `UpdateController` enters `.downloading("1.0.5")`. The view's display-state precedence elevates `state != .idle` over `isChecking` → `displayState == .downloading("1.0.5")`.
4. Status row immediately reads `Downloading v1.0.5`. The 600 ms floor for `isChecking` continues but is invisible — the view has already moved on.
5. `state` walks `.downloading → .verifying → .readyToInstall(...)` over the next several seconds. View follows.

### Header chip click

1. User clicks `Website` chip.
2. `Button` action calls `NSWorkspace.shared.open(AboutLinks.website)`.
3. Default browser opens `https://nusto-remote.alibaba-inc.com/marketing/`.

### Subtitle relative-time refresh

1. View body is wrapped in `TimelineView(.periodic(from: .now, by: 30))`.
2. Every 30 s the `context.date` advances; `relativeText(for: lastCheckedAt, now: context.date)` re-evaluates.
3. Text transitions naturally: `Just now → 1 min ago → 2 min ago → … → 1 hr ago → …`.

## Edge cases

| Scenario | Handling |
|---|---|
| Settings opened before first heartbeat completes | `lastCheckedAt == nil`. If heartbeat is in flight at this moment (`isChecking`), display = `checking` with hidden subtitle. Otherwise display = `neverChecked` with `Not checked yet`. |
| Heartbeat fails (network down) | `isChecking → false`, `lastCheckedAt` unchanged, `latestError` set. Display = `failed` (red dot + error). Subtitle preserves last successful timestamp ("Last checked · 2 hr ago") if any — informative, not noise. |
| Update process fails after a successful heartbeat | `update.state = .failed(reason)`. Display = `failed`. Heartbeat-level `latestError` is suppressed (update failure is more specific and more recent). |
| Both heartbeat error and update error simultaneously | Cannot occur: `update.state` only leaves `.idle` after a heartbeat success. If a subsequent heartbeat fails while `state != .idle` (e.g., during `downloading`), `state` wins display; `latestError` is not surfaced. |
| User clicks button while `isChecking == true` | Button is disabled → click cannot land. Defensive: `triggerNow(minimumVisibleDuration:)` early-returns if `isChecking`. |
| Heartbeat returns with update during the 600 ms floor | `update.state` precedence kicks in immediately; user sees `Downloading vX.Y`. Floor finishes silently. |
| `ready.notes == nil` or empty after trim | Release-notes scroll block omitted. Card height shrinks to status row + version-delta subtitle + Install button. |
| Release notes very long (e.g., 50 lines) | `ScrollView` with `maxHeight: 100` clips and shows `showsIndicators: true`. User scrolls in place. |
| User clicks `Install and Relaunch` | Calls `appModel.update.installReadyUpdate()`. Existing controller path handles staged-payload errors, missing file recovery, etc. No new error UX in About pane. |
| Two windows open, About visible in one | Both share the same `AppModel`/`HeartbeatController`/`UpdateController`. State updates render in both panes simultaneously. |
| About pane open for 5+ minutes | `TimelineView` ticks every 30 s, subtitle string updates without re-fetching anything. No memory leak — the timeline schedule is bounded by view lifetime. |
| VoiceOver | Header chips: `accessibilityLabel("Open Nusto website")` / `("Open Nusto on GitHub")`. Decorative status icons: `.accessibilityHidden(true)` (the status text is the a11y content). VoiceOver reads: *"Update card. Update ready, Nusto v1.0.5. Last checked 2 minutes ago. Install and Relaunch button."* |
| Theme / appearance | Locked palette is dark-only; no light-mode handling. |

## Risks

**Two install entry points.** Title-bar popover and About card both expose `Install and Relaunch`. Risk: divergent UX (different copy, one with notes one without, etc.). Mitigation: both call the same `controller.installReadyUpdate()`, and the visual treatments share copy strings (`"Install and Relaunch"`, `"Update ready · Nusto vX.Y"`) defined once at the top of each file. If a future developer changes the wording in one place, code review should catch the drift; no shared-string extraction in this refactor.

**`isChecking` flag exposed across actors.** `HeartbeatController` is `@MainActor`; the new property is `@Published` and read from SwiftUI on the main actor. No cross-actor concern. The `Task.sleep` inside `endChecking()` runs on `@MainActor` and writes back on the main actor — verified pattern.

**GitHub mark licensing.** GitHub's brand assets allow use of the Octocat silhouette in third-party UIs that link to GitHub. Confirm the asset is sourced from GitHub's official brand kit before bundling.

**Relative time formatter locale.** `RelativeDateTimeFormatter` follows the user's system locale. On a Chinese-locale system the subtitle reads `"上次检查 · 2 分钟前"`. This is correct behavior — the formatter localizes automatically — but worth noting that the spec intentionally does not constrain the language.

## Testing

### Unit tests (extend `Tests/HeartbeatTests/HeartbeatControllerTests.swift`)

- `testTriggerNowWithFloorSetsIsChecking` — calling `triggerNow(minimumVisibleDuration: 0.6)` synchronously sets `isChecking == true`.
- `testHeartbeatSuccessSetsLastCheckedAt` — after `onSuccess`, `lastCheckedAt` is non-nil and within the test's wall-clock window.
- `testHeartbeatFailureDoesNotSetLastCheckedAt` — pre-existing `lastCheckedAt` (or nil) is preserved; `isChecking` flips false.
- `testFloorPostponesIsCheckingFalse` — using a fake clock + suspended client, verify `isChecking` stays true until floor elapses even when the heartbeat would otherwise complete.
- `testReentrantTriggerIgnoredWhileChecking` — calling `triggerNow(minimumVisibleDuration:)` twice in rapid succession results in exactly one heartbeat scheduled.
- `testZeroFloorDoesNotPostponeIsChecking` — calling `triggerNow()` (default floor 0, the path internal callers and existing tests use) flips `isChecking` immediately on completion, no sleep.

These additions follow the existing `FakeHeartbeatScheduler` + `SuspendedHeartbeatClient` patterns in the file. A new fake clock protocol may be required; if so, add a minimal `protocol HeartbeatClock { func now() -> Date }` and inject through `HeartbeatController.init`. Production uses `Date.init`.

### Visual smoke test (additions to `docs/smoke-test.md`)

1. Cold-launch nusto. Open Settings → About **before** the first heartbeat completes. Confirm display = `Update status pending` / `Not checked yet`.
2. Wait until first heartbeat lands. Display becomes either `You're on the latest version` (with cyan ✓) or one of the in-progress update states.
3. Click **Check for updates** while online with no update available. Confirm:
   - Button morphs to `Checking…` with inline spinner, disables.
   - Status row reads `Checking for updates…`.
   - After ≥ 600 ms (even on fast networks), state transitions to `You're on the latest version` with cyan ✓.
   - Subtitle reads `Last checked · just now`, then ticks to `1 min ago`, `2 min ago` over time.
4. Disable network. Click **Check for updates**. Confirm: `Checking…` for ~600 ms, then red dot + descriptive error string. Subtitle preserves the last successful timestamp.
5. Use a development heartbeat fixture that returns `update.available` for a fake new version. Click **Check for updates**. Confirm:
   - `Checking…` → `Downloading vX.Y` → `Verifying vX.Y` → `Update ready · Nusto vX.Y`.
   - The ready-to-install layout: cyan dot, version text, `vCurrent → vTarget` subtitle, scrollable notes block (paste a 50-line note in the fixture to confirm `maxHeight: 100` clipping + scroll), single `Install and Relaunch` button.
6. Click **Install and Relaunch**. Confirm app relaunches on the staged version (existing flow).
7. Click the **Website** chip. Confirm default browser opens `https://nusto-remote.alibaba-inc.com/marketing/`. Hover the chip first — confirm tooltip shows the URL.
8. Click the **GitHub** chip. Confirm `https://github.com/yangjike-ai/nusto` opens.
9. Tab to each chip and trigger via Return. Confirm keyboard navigation works.
10. Run VoiceOver. Confirm the labels described in the Edge cases table.
11. Leave About open for ~3 minutes; verify subtitle text updates from `just now` to `2 min ago` to `3 min ago` without manual interaction.

### Regression checks

- **Title-bar `UpdateStatusButton`**: still shows on `.readyToInstall`, popover still installs. The two install paths must coexist.
- **Heartbeat scheduler**: existing 1-hour cadence and retry-on-failure interval-clamping behavior unchanged. Verify by leaving the app running > 1 hour and checking the next heartbeat fires.
- **Settings persistence**: opening / closing Settings does not modify any `settings.json` field (this pane is read-only).
- **Multi-window**: `Cmd+Shift+N` opens a second window; About in either window reflects the same shared state.

## Open questions

None. All decisions resolved during brainstorming on 2026-05-06:

- HEARTBEAT row → merged into UPDATE as relative-time subtitle (option B).
- Loading state → button morphs with 600 ms floor (option A).
- Links presentation → cyan-bordered chips beneath the page title (option B).
- Up-to-date icon → outlined cyan `checkmark.circle` (option B).
- Ready-to-install affordance → inlined card with version delta + scrollable release notes + single primary button, no `Not Now` (variant B with two adjustments).
