# Settings · About Refactor Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn `Settings → About` from a debug surface into a small product page: tactile loading state on `Check for updates`, the `HEARTBEAT` row merged into a friendly "Last checked · X ago" subtitle on `UPDATE`, header chips for `nusto-remote.alibaba-inc.com/marketing/` + GitHub source, an outlined cyan ✓ confirming "You're on the latest version", and an inlined `Install and Relaunch` affordance with scrollable release notes when an update is ready.

**Architecture:** `HeartbeatController` gains two `@Published` flags (`isChecking`, `lastCheckedAt`) and a clock-injected floor that keeps `isChecking` visible for at least 600 ms after a button press. `AboutPane` is rewritten around an 8-case `UpdateDisplayState` derived from `(update.state, isChecking, lastCheckedAt, latestError)`. Two install entry points coexist: the existing title-bar `UpdateStatusButton` popover and the new About card button — both call `controller.installReadyUpdate()`.

**Tech Stack:** Swift 5.10, SwiftUI (`SettingsRowCard`, `TimelineView`, `RelativeDateTimeFormatter`), Combine, AppKit (`NSWorkspace.shared.open`), XCTest. No new third-party dependencies. Private `HeartbeatClock` protocol added for deterministic testing of the visible-duration floor.

**Spec:** `docs/superpowers/specs/2026-05-06-settings-about-refactor-design.md`

---

## File map

**New:**
- `Sources/Heartbeat/HeartbeatClock.swift` — `HeartbeatClock` protocol + `LiveHeartbeatClock` production impl
- `Tests/HeartbeatTests/FakeHeartbeatClock.swift` — controllable test fake (separate file because it's reused across tests)
- `Sources/Settings/UI/UpdateDisplayState.swift` — pure-data flattening of `(UpdateState, isChecking, lastCheckedAt, latestError)` → 8-case enum
- `Tests/SettingsTests/UpdateDisplayStateTests.swift` — exhaustive mapping tests
- `Assets.xcassets/github-mark.imageset/Contents.json`
- `Assets.xcassets/github-mark.imageset/github-mark.pdf` — single-tone Octocat from GitHub brand kit, rendered as Template Image

**Modified:**
- `Sources/Heartbeat/HeartbeatController.swift` — add `isChecking` + `lastCheckedAt`, inject `HeartbeatClock`, modify `triggerNow` to take `minimumVisibleDuration`, add `endChecking()` helper called from `onSuccess`/`onFailure`
- `Tests/HeartbeatTests/HeartbeatControllerTests.swift` — six new tests covering the new state machine; existing tests get a default-clock argument
- `Sources/Settings/UI/AboutPane.swift` — full rewrite around the new `UpdateDisplayState` plus the cyan chip row beneath the page title
- `nusto.xcodeproj/project.pbxproj` — register two new Swift files in the `Nusto` target and one new file in the `nustoTests` target (Xcode usually does this automatically when files are added through the IDE; if working from CLI you must edit the pbxproj)
- `docs/smoke-test.md` — add an "About pane refactor" section

**Untouched (do not modify):**
- `Sources/Update/UpdateController.swift`, `Sources/Update/UpdateModels.swift`, `Sources/Update/UI/UpdateStatusButton.swift` — the install path, `UpdateState` enum, and title-bar popover continue to work as-is.
- `Sources/App/AppModel.swift` — `HeartbeatController` is initialised with a default clock; no AppModel changes required.

---

## Task 1: Add `HeartbeatClock` protocol and inject it into `HeartbeatController`

**Why first:** Tasks 4 and 5 need deterministic control over wall-clock time to test the 600 ms floor without real `Task.sleep`. Adding the abstraction up-front lets every subsequent task use it.

**Files:**
- Create: `Sources/Heartbeat/HeartbeatClock.swift`
- Create: `Tests/HeartbeatTests/FakeHeartbeatClock.swift`
- Modify: `Sources/Heartbeat/HeartbeatController.swift` (add `clock` parameter to `init`)
- Modify: `Tests/HeartbeatTests/HeartbeatControllerTests.swift` (no behaviour change; default value keeps tests compiling)

- [ ] **Step 1: Create `HeartbeatClock.swift`**

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later. See LICENSE.

import Foundation

/// Abstraction over wall-clock and sleep, so tests can step time deterministically.
@MainActor
protocol HeartbeatClock: AnyObject {
    func now() -> Date
    func sleep(seconds: TimeInterval) async
}

@MainActor
final class LiveHeartbeatClock: HeartbeatClock {
    func now() -> Date { Date() }

    func sleep(seconds: TimeInterval) async {
        let nanos = max(0, seconds) * 1_000_000_000
        try? await Task.sleep(nanoseconds: UInt64(nanos))
    }
}
```

- [ ] **Step 2: Create `FakeHeartbeatClock.swift` in the test bundle**

```swift
@testable import Nusto
import Foundation

@MainActor
final class FakeHeartbeatClock: HeartbeatClock {
    private(set) var fakeNow: Date = Date(timeIntervalSince1970: 0)
    private var pending: [(deadline: TimeInterval, continuation: CheckedContinuation<Void, Never>)] = []

    func now() -> Date { fakeNow }

    func sleep(seconds: TimeInterval) async {
        await withCheckedContinuation { (cc: CheckedContinuation<Void, Never>) in
            pending.append((deadline: fakeNow.timeIntervalSince1970 + max(0, seconds), continuation: cc))
        }
    }

    /// Advances fake time by `seconds`. Resumes any sleep whose deadline is at or before the new time.
    func advance(by seconds: TimeInterval) {
        fakeNow = fakeNow.addingTimeInterval(seconds)
        let nowTS = fakeNow.timeIntervalSince1970
        var stillPending: [(deadline: TimeInterval, continuation: CheckedContinuation<Void, Never>)] = []
        for sleeper in pending {
            if sleeper.deadline <= nowTS {
                sleeper.continuation.resume()
            } else {
                stillPending.append(sleeper)
            }
        }
        pending = stillPending
    }
}
```

- [ ] **Step 3: Add `clock` parameter to `HeartbeatController.init`**

In `Sources/Heartbeat/HeartbeatController.swift`, modify the initialiser (currently around line 30):

```swift
private let clock: HeartbeatClock

init(
    client: HeartbeatClientProtocol = HeartbeatClient(),
    identityStore: InstallationIdentityStore = InstallationIdentityStore(),
    environmentProvider: @escaping () -> HeartbeatEnvironment = { .live() },
    scheduler: HeartbeatScheduling = TimerHeartbeatScheduler(),
    clock: HeartbeatClock = LiveHeartbeatClock(),   // ← new, default keeps existing call sites unchanged
    updateSink: HeartbeatUpdateSink? = nil
) {
    self.client = client
    self.identityStore = identityStore
    self.environmentProvider = environmentProvider
    self.scheduler = scheduler
    self.clock = clock
    self.updateSink = updateSink
}
```

- [ ] **Step 4: Verify all existing tests still compile and pass**

Run:
```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/HeartbeatControllerTests \
  -destination 'platform=macOS' 2>&1 | tail -25
```
Expected: all existing `HeartbeatControllerTests` PASS. The default `LiveHeartbeatClock()` keeps behaviour identical for current call sites — no test edits needed in this step.

- [ ] **Step 5: Commit**

```bash
git add \
  Sources/Heartbeat/HeartbeatClock.swift \
  Tests/HeartbeatTests/FakeHeartbeatClock.swift \
  Sources/Heartbeat/HeartbeatController.swift \
  nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
feat(heartbeat): inject HeartbeatClock for deterministic time-based tests

Adds a small protocol around now() + sleep() with a Live impl and a Fake
controllable from tests. HeartbeatController's init takes a defaulted clock
argument so existing call sites are untouched. No behaviour change yet.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 2: Publish `isChecking` and `lastCheckedAt` on `HeartbeatController` (TDD)

**Files:**
- Modify: `Sources/Heartbeat/HeartbeatController.swift`
- Modify: `Tests/HeartbeatTests/HeartbeatControllerTests.swift`

- [ ] **Step 1: Write the failing tests (RED)**

Append to `HeartbeatControllerTests.swift`, just before the private `makeController` helper:

```swift
func testInitialIsCheckingIsFalse() {
    let controller = makeController()
    XCTAssertFalse(controller.isChecking)
}

func testInitialLastCheckedAtIsNil() {
    let controller = makeController()
    XCTAssertNil(controller.lastCheckedAt)
}
```

- [ ] **Step 2: Run them to verify they fail**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/HeartbeatControllerTests/testInitialIsCheckingIsFalse \
  -only-testing:nustoTests/HeartbeatControllerTests/testInitialLastCheckedAtIsNil \
  -destination 'platform=macOS' 2>&1 | tail -10
```
Expected: BUILD FAILS — `value of type 'HeartbeatController' has no member 'isChecking'` / `'lastCheckedAt'`.

- [ ] **Step 3: Add the published properties**

In `Sources/Heartbeat/HeartbeatController.swift`, just below the existing `@Published private(set) var latestIntervalSeconds: Int = 3600`:

```swift
@Published private(set) var isChecking: Bool = false
@Published private(set) var lastCheckedAt: Date?
```

- [ ] **Step 4: Re-run the tests**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/HeartbeatControllerTests/testInitialIsCheckingIsFalse \
  -only-testing:nustoTests/HeartbeatControllerTests/testInitialLastCheckedAtIsNil \
  -destination 'platform=macOS' 2>&1 | tail -10
```
Expected: 2 tests PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/Heartbeat/HeartbeatController.swift Tests/HeartbeatTests/HeartbeatControllerTests.swift
git commit -m "$(cat <<'EOF'
feat(heartbeat): publish isChecking and lastCheckedAt

Two new @Published properties on HeartbeatController. Both default to the
inert values (false / nil). Wiring follows in subsequent commits.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 3: Modify `triggerNow` to take `minimumVisibleDuration` and gate re-entry (TDD)

**Files:**
- Modify: `Sources/Heartbeat/HeartbeatController.swift`
- Modify: `Tests/HeartbeatTests/HeartbeatControllerTests.swift`

- [ ] **Step 1: Write the failing tests (RED)**

Append:

```swift
func testTriggerNow_setsIsCheckingTrue() {
    let scheduler = FakeHeartbeatScheduler()
    let controller = makeController(scheduler: scheduler)
    controller.start(settings: .fixture)

    controller.triggerNow(minimumVisibleDuration: 0.6)

    XCTAssertTrue(controller.isChecking)
}

func testTriggerNow_isReentrancyGuarded() {
    let scheduler = FakeHeartbeatScheduler()
    let controller = makeController(scheduler: scheduler)
    controller.start(settings: .fixture)

    controller.triggerNow(minimumVisibleDuration: 0.6)
    let scheduledAfterFirst = scheduler.scheduledDelays.count
    controller.triggerNow(minimumVisibleDuration: 0.6)

    XCTAssertEqual(scheduler.scheduledDelays.count, scheduledAfterFirst,
                   "Second triggerNow while isChecking should be a no-op")
}

func testTriggerNow_isNoopWhenNotStarted_evenWithFloor() {
    let scheduler = FakeHeartbeatScheduler()
    let controller = makeController(scheduler: scheduler)

    controller.triggerNow(minimumVisibleDuration: 0.6)

    XCTAssertFalse(controller.isChecking)
    XCTAssertEqual(scheduler.scheduledDelays, [])
}
```

- [ ] **Step 2: Run to verify failure**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/HeartbeatControllerTests/testTriggerNow_setsIsCheckingTrue \
  -only-testing:nustoTests/HeartbeatControllerTests/testTriggerNow_isReentrancyGuarded \
  -only-testing:nustoTests/HeartbeatControllerTests/testTriggerNow_isNoopWhenNotStarted_evenWithFloor \
  -destination 'platform=macOS' 2>&1 | tail -10
```
Expected: BUILD FAILS — `argument 'minimumVisibleDuration' missing` (the existing `triggerNow()` doesn't take a parameter).

- [ ] **Step 3: Replace `triggerNow()` with the parameterised form**

In `HeartbeatController.swift`, replace the existing `triggerNow` (currently around line 59):

```swift
private var minimumCheckUntil: Date = .distantPast

/// Triggers an immediate heartbeat, bypassing the normal interval.
/// `minimumVisibleDuration` keeps `isChecking` visible for at least that many seconds
/// after the response lands — useful for tactile feedback on a button press.
/// Re-entrant calls while `isChecking` is true are no-ops.
func triggerNow(minimumVisibleDuration: TimeInterval = 0) {
    guard isStarted else { return }
    guard !isChecking else { return }
    isChecking = true
    minimumCheckUntil = clock.now().addingTimeInterval(max(0, minimumVisibleDuration))
    inFlightTask?.cancel()
    inFlightTask = nil
    schedule(after: 0)
}
```

The default value of `0` keeps the legacy zero-arg call sites in `HeartbeatControllerTests.swift` (lines 248, 260) working unchanged.

- [ ] **Step 4: Re-run the new tests**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/HeartbeatControllerTests/testTriggerNow_setsIsCheckingTrue \
  -only-testing:nustoTests/HeartbeatControllerTests/testTriggerNow_isReentrancyGuarded \
  -only-testing:nustoTests/HeartbeatControllerTests/testTriggerNow_isNoopWhenNotStarted_evenWithFloor \
  -destination 'platform=macOS' 2>&1 | tail -10
```
Expected: 3 tests PASS.

- [ ] **Step 5: Run the entire HeartbeatControllerTests suite to confirm no regressions**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/HeartbeatControllerTests \
  -destination 'platform=macOS' 2>&1 | tail -10
```
Expected: all tests PASS.

- [ ] **Step 6: Commit**

```bash
git add Sources/Heartbeat/HeartbeatController.swift Tests/HeartbeatTests/HeartbeatControllerTests.swift
git commit -m "$(cat <<'EOF'
feat(heartbeat): triggerNow accepts minimumVisibleDuration with reentrancy guard

triggerNow(minimumVisibleDuration:) sets isChecking=true and remembers the
floor deadline. Re-entrant calls while isChecking is true are no-ops. The
default value of 0 keeps existing call sites unchanged.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 4: Wire `endChecking()` into `onSuccess` / `onFailure` (TDD)

**Files:**
- Modify: `Sources/Heartbeat/HeartbeatController.swift`
- Modify: `Tests/HeartbeatTests/HeartbeatControllerTests.swift`

- [ ] **Step 1: Write the failing tests (RED)**

Append:

```swift
func testHeartbeatSuccess_clearsIsCheckingAndSetsLastCheckedAt() async {
    let client = FakeHeartbeatClient()
    let scheduler = FakeHeartbeatScheduler()
    let controller = makeController(client: client, scheduler: scheduler)

    controller.start(settings: .fixture)
    controller.triggerNow(minimumVisibleDuration: 0)   // floor 0 → no clock dependency
    scheduler.fireLast()
    await waitUntil { controller.isChecking == false }

    XCTAssertFalse(controller.isChecking)
    XCTAssertNotNil(controller.lastCheckedAt)
}

func testHeartbeatFailure_clearsIsCheckingButPreservesLastCheckedAt() async {
    let client = ThrowingHeartbeatClient()
    let scheduler = FakeHeartbeatScheduler()
    let controller = makeController(client: client, scheduler: scheduler)

    controller.start(settings: .fixture)
    controller.triggerNow(minimumVisibleDuration: 0)
    scheduler.fireLast()
    await waitUntil { controller.isChecking == false }

    XCTAssertFalse(controller.isChecking)
    XCTAssertNil(controller.lastCheckedAt)   // never succeeded → still nil
}
```

Add a new private fake helper at the bottom of the test file alongside the existing `FakeHeartbeatClient` and `SuspendedHeartbeatClient`:

```swift
private final class ThrowingHeartbeatClient: HeartbeatClientProtocol, @unchecked Sendable {
    struct Failure: Error {}
    func sendHeartbeat(baseURL: URL, token: String?, request: HeartbeatRequest) async throws -> HeartbeatResponse {
        throw Failure()
    }
}
```

- [ ] **Step 2: Run to verify failure**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/HeartbeatControllerTests/testHeartbeatSuccess_clearsIsCheckingAndSetsLastCheckedAt \
  -only-testing:nustoTests/HeartbeatControllerTests/testHeartbeatFailure_clearsIsCheckingButPreservesLastCheckedAt \
  -destination 'platform=macOS' 2>&1 | tail -10
```
Expected: both FAIL — `isChecking` stays true after a successful or failed heartbeat because nothing flips it back.

- [ ] **Step 3: Implement `endChecking` and call it from the response callbacks**

In `HeartbeatController.swift`, add this private helper at the bottom of the class (just before the closing brace):

```swift
private func endChecking() {
    let remaining = max(0, minimumCheckUntil.timeIntervalSince(clock.now()))
    if remaining <= 0 {
        isChecking = false
        return
    }
    Task { @MainActor [weak self] in
        guard let self else { return }
        await self.clock.sleep(seconds: remaining)
        self.isChecking = false
    }
}
```

Then modify the existing `schedule(after:)` body. Find these closures in the existing `performHeartbeat` setup (currently around lines 94–108) and wrap their writes:

```swift
onSuccess: { [weak self] response in
    guard let self else { return }
    self.latestServerTime = response.serverTime
    self.latestError = nil
    self.latestIntervalSeconds = Self.clampedInterval(response.heartbeatIntervalSeconds)
    self.lastCheckedAt = self.clock.now()         // ← new
    if case .available(let update) = response.update {
        self.updateSink?.heartbeatDidFindUpdate(update)
    }
    self.schedule(after: TimeInterval(self.latestIntervalSeconds))
    self.endChecking()                             // ← new
},
onFailure: { [weak self] error, intervalSeconds in
    guard let self else { return }
    self.latestError = error.localizedDescription
    self.schedule(after: TimeInterval(intervalSeconds))
    self.endChecking()                             // ← new
}
```

`lastCheckedAt` is set before `endChecking()` so when the floor expires and the view re-renders, the subtitle reads "just now." `lastCheckedAt` is **not** written in `onFailure` — preserving the previous successful timestamp is the design intent.

- [ ] **Step 4: Re-run the tests**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/HeartbeatControllerTests/testHeartbeatSuccess_clearsIsCheckingAndSetsLastCheckedAt \
  -only-testing:nustoTests/HeartbeatControllerTests/testHeartbeatFailure_clearsIsCheckingButPreservesLastCheckedAt \
  -destination 'platform=macOS' 2>&1 | tail -10
```
Expected: both PASS.

- [ ] **Step 5: Run the entire HeartbeatControllerTests suite**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/HeartbeatControllerTests \
  -destination 'platform=macOS' 2>&1 | tail -10
```
Expected: all tests PASS.

- [ ] **Step 6: Commit**

```bash
git add Sources/Heartbeat/HeartbeatController.swift Tests/HeartbeatTests/HeartbeatControllerTests.swift
git commit -m "$(cat <<'EOF'
feat(heartbeat): endChecking flips isChecking + writes lastCheckedAt on success

onSuccess writes lastCheckedAt = clock.now() and schedules endChecking, which
flips isChecking back to false. onFailure schedules endChecking only —
lastCheckedAt is preserved so the user can still see "Last checked · 2 hr ago"
context on transient failures.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 5: Implement floor enforcement via `clock.sleep` (TDD)

**Files:**
- Modify: `Tests/HeartbeatTests/HeartbeatControllerTests.swift` (add the floor test using `FakeHeartbeatClock`)

The implementation is already in place from Task 4 (`endChecking` already calls `clock.sleep` when remaining > 0). This task adds the deterministic test that proves the floor actually keeps `isChecking` visible.

- [ ] **Step 1: Write the failing test (RED)**

Append:

```swift
func testFloor_keepsIsCheckingVisibleUntilDeadline() async {
    let clock = FakeHeartbeatClock()
    let client = FakeHeartbeatClient()
    let scheduler = FakeHeartbeatScheduler()
    let controller = HeartbeatController(
        client: client,
        identityStore: InstallationIdentityStore(
            directory: makeTempIdentityDirectory(),
            idProvider: { "inst_fixture" }
        ),
        environmentProvider: { .fixture },
        scheduler: scheduler,
        clock: clock
    )
    controller.start(settings: .fixture)

    // Floor 0.6s. Heartbeat returns "instantly" (the response is wired through fakes),
    // but isChecking should stay true until clock.advance(by: 0.6).
    controller.triggerNow(minimumVisibleDuration: 0.6)
    scheduler.fireLast()
    await waitUntil { controller.lastCheckedAt != nil }   // success has landed
    XCTAssertTrue(controller.isChecking, "isChecking must remain true until the floor expires")

    clock.advance(by: 0.3)
    await Task.yield()
    XCTAssertTrue(controller.isChecking, "halfway through the floor — still checking")

    clock.advance(by: 0.4)
    await waitUntil { controller.isChecking == false }
    XCTAssertFalse(controller.isChecking, "clock advanced past floor — flag flipped")
}
```

- [ ] **Step 2: Run to verify it fails**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/HeartbeatControllerTests/testFloor_keepsIsCheckingVisibleUntilDeadline \
  -destination 'platform=macOS' 2>&1 | tail -10
```
Expected: FAIL — without `FakeHeartbeatClock` injected, `endChecking` would use the live clock and flip `isChecking` immediately. (If this test happens to pass spuriously due to timing, the assertion `XCTAssertTrue(controller.isChecking)` after `lastCheckedAt` is set still proves the path works — the deterministic clock makes the test reliable on every run.)

- [ ] **Step 3: No implementation change needed**

The `endChecking()` body added in Task 4 already does the right thing — it uses `self.clock.sleep(seconds: remaining)`. With `FakeHeartbeatClock` injected, `clock.sleep` blocks on a continuation that only resumes when `advance(by:)` crosses the deadline. This step is purely about confirming the abstraction holds.

- [ ] **Step 4: Confirm the test passes**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/HeartbeatControllerTests/testFloor_keepsIsCheckingVisibleUntilDeadline \
  -destination 'platform=macOS' 2>&1 | tail -10
```
Expected: PASS.

- [ ] **Step 5: Run the entire HeartbeatControllerTests suite**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/HeartbeatControllerTests \
  -destination 'platform=macOS' 2>&1 | tail -10
```
Expected: all tests PASS, including the existing 18 + the 6 new ones.

- [ ] **Step 6: Commit**

```bash
git add Tests/HeartbeatTests/HeartbeatControllerTests.swift
git commit -m "$(cat <<'EOF'
test(heartbeat): deterministic floor test with FakeHeartbeatClock

Proves isChecking stays true through the minimumVisibleDuration window even
when the heartbeat response itself returns synchronously.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 6: Add `UpdateDisplayState` enum and flattening factory (TDD)

**Why a separate file:** The mapping from `(UpdateState, isChecking, lastCheckedAt, latestError)` to one of 8 cases is a pure function with non-trivial precedence rules. Putting it in its own file lets it be tested as data without spinning up a SwiftUI view, and keeps the `AboutPane` view body short.

**Files:**
- Create: `Sources/Settings/UI/UpdateDisplayState.swift`
- Create: `Tests/SettingsTests/UpdateDisplayStateTests.swift`

- [ ] **Step 1: Write the failing tests (RED)**

Create `Tests/SettingsTests/UpdateDisplayStateTests.swift`:

```swift
import XCTest
@testable import Nusto

final class UpdateDisplayStateTests: XCTestCase {

    func testNeverChecked_whenIdleAndNoLastCheckedAndNotChecking() {
        let s = UpdateDisplayState.from(
            updateState: .idle,
            isChecking: false,
            lastCheckedAt: nil,
            heartbeatError: nil
        )
        XCTAssertEqual(s, .neverChecked)
    }

    func testChecking_whenIsCheckingTrueAndStateIdle() {
        let s = UpdateDisplayState.from(
            updateState: .idle,
            isChecking: true,
            lastCheckedAt: Date(),
            heartbeatError: nil
        )
        XCTAssertEqual(s, .checking)
    }

    func testUpToDate_whenIdleAndLastCheckedSetAndNotChecking() {
        let date = Date()
        let s = UpdateDisplayState.from(
            updateState: .idle,
            isChecking: false,
            lastCheckedAt: date,
            heartbeatError: nil
        )
        XCTAssertEqual(s, .upToDate)
    }

    func testDownloading_winsOverIsChecking() {
        let s = UpdateDisplayState.from(
            updateState: .downloading(version: "1.0.5"),
            isChecking: true,                  // would otherwise be .checking
            lastCheckedAt: Date(),
            heartbeatError: nil
        )
        XCTAssertEqual(s, .downloading(version: "1.0.5"))
    }

    func testVerifying_winsOverIsChecking() {
        let s = UpdateDisplayState.from(
            updateState: .verifying(version: "1.0.5"),
            isChecking: true,
            lastCheckedAt: Date(),
            heartbeatError: nil
        )
        XCTAssertEqual(s, .verifying(version: "1.0.5"))
    }

    func testReadyToInstall_carriesUpdateReady() {
        let ready = UpdateReady(
            currentVersion: "1.0.4",
            targetVersion: "1.0.5",
            notes: "Adds About refactor.",
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: URL(fileURLWithPath: "/tmp/x.app"),
            publishedAt: nil
        )
        let s = UpdateDisplayState.from(
            updateState: .readyToInstall(ready),
            isChecking: false,
            lastCheckedAt: Date(),
            heartbeatError: nil
        )
        XCTAssertEqual(s, .readyToInstall(ready))
    }

    func testInstalling_winsOverIsChecking() {
        let s = UpdateDisplayState.from(
            updateState: .installing(version: "1.0.5"),
            isChecking: true,
            lastCheckedAt: Date(),
            heartbeatError: nil
        )
        XCTAssertEqual(s, .installing(version: "1.0.5"))
    }

    func testFailedFromUpdateState_winsOverHeartbeatError() {
        let s = UpdateDisplayState.from(
            updateState: .failed(.signatureMismatch),
            isChecking: false,
            lastCheckedAt: Date(),
            heartbeatError: "DNS resolution failed"
        )
        // Expect the update failure (more specific) to win.
        XCTAssertEqual(s, .failed(message: UpdateFailure.signatureMismatch.errorDescription ?? ""))
    }

    func testFailedFromHeartbeat_whenStateIsIdle() {
        let s = UpdateDisplayState.from(
            updateState: .idle,
            isChecking: false,
            lastCheckedAt: nil,
            heartbeatError: "Network unreachable"
        )
        XCTAssertEqual(s, .failed(message: "Network unreachable"))
    }

    func testFailedFromHeartbeat_suppressedWhenStateIsActive() {
        // While downloading, a transient heartbeat error must not surface a "failed" display.
        let s = UpdateDisplayState.from(
            updateState: .downloading(version: "1.0.5"),
            isChecking: false,
            lastCheckedAt: Date(),
            heartbeatError: "Transient blip"
        )
        XCTAssertEqual(s, .downloading(version: "1.0.5"))
    }
}
```

- [ ] **Step 2: Run them to verify they fail**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/UpdateDisplayStateTests \
  -destination 'platform=macOS' 2>&1 | tail -10
```
Expected: BUILD FAILS — `cannot find 'UpdateDisplayState' in scope`.

- [ ] **Step 3: Implement the enum and factory**

Create `Sources/Settings/UI/UpdateDisplayState.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later. See LICENSE.

import Foundation

/// View-facing state for the About pane's UPDATE card.
///
/// Single source of truth derived from the three live signals
/// (`UpdateState`, `HeartbeatController.isChecking`,
/// `HeartbeatController.lastCheckedAt`, `HeartbeatController.latestError`).
/// Precedence rules are concentrated in `from(...)` so the view body is a
/// straight switch.
enum UpdateDisplayState: Equatable {
    case neverChecked
    case checking
    case upToDate
    case downloading(version: String)
    case verifying(version: String)
    case readyToInstall(UpdateReady)
    case installing(version: String)
    case failed(message: String)

    static func from(
        updateState: UpdateState,
        isChecking: Bool,
        lastCheckedAt: Date?,
        heartbeatError: String?
    ) -> UpdateDisplayState {
        // 1. Active update process trumps everything.
        switch updateState {
        case .downloading(let v):     return .downloading(version: v)
        case .verifying(let v):       return .verifying(version: v)
        case .readyToInstall(let r):  return .readyToInstall(r)
        case .installing(let v):      return .installing(version: v)
        case .failed(let reason):
            return .failed(message: reason.errorDescription ?? "")
        case .idle:
            break   // fall through
        }

        // 2. Currently checking.
        if isChecking {
            return .checking
        }

        // 3. Heartbeat error (only meaningful when state is idle).
        if let err = heartbeatError, !err.isEmpty {
            return .failed(message: err)
        }

        // 4. Idle outcomes.
        return lastCheckedAt == nil ? .neverChecked : .upToDate
    }
}
```

- [ ] **Step 4: Re-run the tests**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/UpdateDisplayStateTests \
  -destination 'platform=macOS' 2>&1 | tail -10
```
Expected: all 10 tests PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/Settings/UI/UpdateDisplayState.swift Tests/SettingsTests/UpdateDisplayStateTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
feat(settings/about): UpdateDisplayState flattens 4 signals into 8 cases

Pure-data enum + factory. Active update progress > isChecking > heartbeat
error > idle outcomes. Tests cover every precedence path.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 7: Add `github-mark` image asset

**Files:**
- Create: `Assets.xcassets/github-mark.imageset/Contents.json`
- Create: `Assets.xcassets/github-mark.imageset/github-mark.pdf`

- [ ] **Step 1: Download the Octocat mark from GitHub's brand kit**

Source: <https://github.com/logos> → "GitHub Mark" → download the SVG/PDF. Use the single-tone version (not the full-color octocat). Convert to PDF if you only have SVG (Preview can do this; or `cairosvg`).

The PDF must be a vector single-tone shape (black on transparent). At runtime SwiftUI's `Image` with `.template` rendering will tint it via `.foregroundColor(Palette.cyan)`.

- [ ] **Step 2: Place the file**

```
Assets.xcassets/github-mark.imageset/github-mark.pdf
```

- [ ] **Step 3: Create `Contents.json` next to the PDF**

```json
{
  "images" : [
    {
      "filename" : "github-mark.pdf",
      "idiom" : "universal"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  },
  "properties" : {
    "preserves-vector-representation" : true,
    "template-rendering-intent" : "template"
  }
}
```

`preserves-vector-representation: true` keeps the asset crisp at every scale; `template-rendering-intent: template` makes `.foregroundColor(...)` work.

- [ ] **Step 4: Register the imageset in Xcode**

Open `nusto.xcodeproj` in Xcode, locate `Assets.xcassets`, drag the new `github-mark` imageset folder in if it isn't already detected. (Xcode usually picks up file-system additions automatically, but it must save `project.pbxproj` to register the change for non-Xcode developers and CI.) Save and close Xcode.

- [ ] **Step 5: Verify the asset compiles into the bundle**

```bash
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' 2>&1 | tail -10
```
Expected: build succeeds. Check the build log for `Compile Asset Catalog` — `github-mark` should appear in the catalog summary with no warnings.

- [ ] **Step 6: Commit**

```bash
git add Assets.xcassets/github-mark.imageset nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
feat(assets): add github-mark template image for About pane chip

Single-tone vector asset, template-rendering enabled so the chip can tint it
via Palette.cyan at runtime. Sourced from GitHub's official brand kit.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 8: Add header chip row to `AboutPane` (HEARTBEAT card removed; old UPDATE card retained for now)

**Why HEARTBEAT goes here:** removing the row in the same commit as adding the chips keeps the diff focused. The UPDATE card rewrite is large enough to deserve its own commit (Task 9).

**Files:**
- Modify: `Sources/Settings/UI/AboutPane.swift`

- [ ] **Step 1: Replace `AboutPane.swift` with the new structure**

Open `Sources/Settings/UI/AboutPane.swift`. Replace the entire body with:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later. See LICENSE.

import AppKit
import SwiftUI

private enum AboutLinks {
    static let website = URL(string: "https://nusto-remote.alibaba-inc.com/marketing/")!
    static let github  = URL(string: "https://github.com/yangjike-ai/nusto")!
}

struct AboutPane: View {
    @EnvironmentObject var appModel: AppModel

    var body: some View {
        SettingsPaneShell(title: "About") {
            headerChips
            SettingsRowCard(label: "Version") { versionLine }
            legacyUpdateCard   // replaced in Task 9
            SettingsRowCard(label: "License") { licenseBlock }
        }
    }

    private var headerChips: some View {
        HStack(spacing: 6) {
            AboutHeaderChip(
                label: "Website",
                kind: .systemImage("globe"),
                url: AboutLinks.website,
                accessibilityLabel: "Open Nusto website"
            )
            AboutHeaderChip(
                label: "GitHub",
                kind: .asset("github-mark"),
                url: AboutLinks.github,
                accessibilityLabel: "Open Nusto on GitHub"
            )
            Spacer(minLength: 0)
        }
    }

    private var versionLine: some View {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return Text("Nusto v\(version)  ·  build \(build)")
            .font(Typography.body)
            .foregroundColor(Palette.foreground)
    }

    private var licenseBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("AGPL-3.0-or-later. Source code is the executable.")
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
            Text("Embeds GhosttyKit (MIT, see ghostty/LICENSE in the source tree).")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
        }
    }

    /// Temporary preserved rendering — replaced wholesale in the next task.
    /// Drops the old HEARTBEAT row but keeps UPDATE compatibility while we build out
    /// the state-machine-driven rewrite.
    @ViewBuilder
    private var legacyUpdateCard: some View {
        SettingsRowCard(label: "Update") {
            VStack(alignment: .leading, spacing: 6) {
                legacyUpdateStatus
                Button("Check for updates") {
                    appModel.heartbeat.triggerNow()
                }
            }
        }
    }

    @ViewBuilder
    private var legacyUpdateStatus: some View {
        switch appModel.update.state {
        case .idle:
            Text("No verified update ready")
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
        case .downloading(let v):
            Text("Downloading \(v)").font(Typography.body).foregroundColor(Palette.foreground)
        case .verifying(let v):
            Text("Verifying \(v)").font(Typography.body).foregroundColor(Palette.foreground)
        case .readyToInstall(let r):
            Text("Ready to install \(r.targetVersion)").font(Typography.body).foregroundColor(Palette.foreground)
        case .installing(let v):
            Text("Installing \(v)").font(Typography.body).foregroundColor(Palette.foreground)
        case .failed(let f):
            Text(f.localizedDescription).font(Typography.body).foregroundColor(Palette.warning)
        }
    }
}

private struct AboutHeaderChip: View {
    enum IconKind {
        case systemImage(String)
        case asset(String)
    }

    let label: String
    let kind: IconKind
    let url: URL
    let accessibilityLabel: String

    var body: some View {
        Button(action: { NSWorkspace.shared.open(url) }) {
            HStack(spacing: 6) {
                icon
                    .frame(width: 11, height: 11)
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

    @ViewBuilder
    private var icon: some View {
        switch kind {
        case .systemImage(let name):
            Image(systemName: name).resizable().scaledToFit()
        case .asset(let name):
            Image(name).resizable().renderingMode(.template).scaledToFit()
        }
    }
}
```

- [ ] **Step 2: Build and run**

```bash
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' 2>&1 | tail -10
```
Expected: build succeeds.

Launch the app from Xcode (`Cmd+R`). Open Settings → About. Verify:
- Two cyan chip buttons appear under the "About" title — `WEBSITE` (with globe SF Symbol) and `GITHUB` (with the Octocat mark).
- HEARTBEAT card is gone.
- VERSION, UPDATE (still showing the legacy text), LICENSE render correctly.
- Hover each chip; tooltip shows the URL.
- Click `WEBSITE`; default browser opens `https://nusto-remote.alibaba-inc.com/marketing/`.
- Click `GITHUB`; default browser opens `https://github.com/yangjike-ai/nusto`.

- [ ] **Step 3: Commit**

```bash
git add Sources/Settings/UI/AboutPane.swift
git commit -m "$(cat <<'EOF'
feat(settings/about): chip row for website + GitHub; remove HEARTBEAT card

Adds a small AboutHeaderChip helper used twice — globe SF Symbol for the
website, github-mark template asset for the source link. HEARTBEAT card is
removed (its only user-relevant signal moves into UPDATE in the next commit).
UPDATE card temporarily retains legacy rendering.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 9: Rewrite the UPDATE card around `UpdateDisplayState`

**Files:**
- Modify: `Sources/Settings/UI/AboutPane.swift`

- [ ] **Step 1: Replace `legacyUpdateCard` (and `legacyUpdateStatus`) with the state-driven implementation**

In `AboutPane.swift`, swap the call inside `body` from `legacyUpdateCard` to `updateCard`, then replace the two private legacy view-builders with the new ones below. The full new section to append (and the two old view-builders to delete) follows.

Add (replacing `legacyUpdateCard` + `legacyUpdateStatus`):

```swift
private static let relativeFormatter: RelativeDateTimeFormatter = {
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .short
    return f
}()

private var updateCard: some View {
    SettingsRowCard(label: "Update") {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            updateCardContent(now: context.date)
        }
    }
}

@ViewBuilder
private func updateCardContent(now: Date) -> some View {
    let display = UpdateDisplayState.from(
        updateState: appModel.update.state,
        isChecking: appModel.heartbeat.isChecking,
        lastCheckedAt: appModel.heartbeat.lastCheckedAt,
        heartbeatError: appModel.heartbeat.latestError
    )

    VStack(alignment: .leading, spacing: 8) {
        statusRow(for: display)
        subtitle(for: display, now: now)
        if case .readyToInstall(let ready) = display,
           let notes = ready.notes?.trimmingCharacters(in: .whitespacesAndNewlines),
           !notes.isEmpty {
            releaseNotesBlock(notes)
        }
        actionButton(for: display)
    }
}

@ViewBuilder
private func statusRow(for display: UpdateDisplayState) -> some View {
    HStack(spacing: 8) {
        statusIcon(for: display)
        Text(statusText(for: display))
            .font(Typography.body)
            .foregroundColor(statusForeground(for: display))
    }
}

@ViewBuilder
private func statusIcon(for display: UpdateDisplayState) -> some View {
    switch display {
    case .upToDate:
        Image(systemName: "checkmark.circle")
            .resizable()
            .scaledToFit()
            .frame(width: 14, height: 14)
            .foregroundColor(Palette.cyan)
            .accessibilityHidden(true)
    case .readyToInstall:
        Circle()
            .fill(Palette.cyan)
            .frame(width: 7, height: 7)
            .accessibilityHidden(true)
    case .failed:
        Circle()
            .fill(Palette.alertRed)
            .frame(width: 7, height: 7)
            .accessibilityHidden(true)
    case .neverChecked, .checking, .downloading, .verifying, .installing:
        EmptyView()
    }
}

private func statusText(for display: UpdateDisplayState) -> String {
    switch display {
    case .neverChecked:                   return "Update status pending"
    case .checking:                       return "Checking for updates…"
    case .upToDate:                       return "You're on the latest version"
    case .downloading(let v):             return "Downloading v\(v)"
    case .verifying(let v):               return "Verifying v\(v)"
    case .readyToInstall(let r):          return "Update ready · Nusto v\(r.targetVersion)"
    case .installing(let v):              return "Installing v\(v)"
    case .failed(let m):                  return m
    }
}

private func statusForeground(for display: UpdateDisplayState) -> Color {
    switch display {
    case .failed: return Palette.warning
    default:      return Palette.foreground
    }
}

@ViewBuilder
private func subtitle(for display: UpdateDisplayState, now: Date) -> some View {
    let lastChecked = appModel.heartbeat.lastCheckedAt

    switch display {
    case .neverChecked:
        Text("Not checked yet")
            .font(Typography.tag)
            .foregroundColor(Palette.subtleText)
            .tracking(LetterSpacing.tag)
    case .readyToInstall(let r):
        let delta = "v\(r.currentVersion) → v\(r.targetVersion)"
        let suffix: String = {
            guard let lastChecked else { return "" }
            return "  ·  \(relativeText(date: lastChecked, now: now))"
        }()
        Text(delta + suffix)
            .font(Typography.tag)
            .foregroundColor(Palette.subtleText)
            .tracking(LetterSpacing.tag)
    default:
        if let lastChecked {
            Text(relativeText(date: lastChecked, now: now))
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .tracking(LetterSpacing.tag)
        }
    }
}

private func relativeText(date: Date, now: Date) -> String {
    "Last checked · " + Self.relativeFormatter.localizedString(for: date, relativeTo: now)
}

@ViewBuilder
private func releaseNotesBlock(_ notes: String) -> some View {
    HStack(alignment: .top, spacing: 0) {
        Rectangle()
            .fill(Palette.cyan)
            .frame(width: 2)
        ScrollView(.vertical, showsIndicators: true) {
            Text(notes)
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
        }
        .frame(maxHeight: 100)
        .background(Color.black.opacity(0.25))
    }
    .clipShape(RoundedRectangle(cornerRadius: 4))
}

@ViewBuilder
private func actionButton(for display: UpdateDisplayState) -> some View {
    switch display {
    case .readyToInstall:
        Button("Install and Relaunch") {
            appModel.update.installReadyUpdate()
        }
        .buttonStyle(.borderedProminent)
        .tint(Palette.cyan)
    case .checking:
        Button(action: {}) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Checking…")
            }
        }
        .disabled(true)
    case .downloading, .verifying, .installing:
        Button("Check for updates") {}.disabled(true)
    case .neverChecked, .upToDate, .failed:
        Button("Check for updates") {
            appModel.heartbeat.triggerNow(minimumVisibleDuration: 0.6)
        }
    }
}
```

Then **delete** the now-unreferenced `legacyUpdateCard` and `legacyUpdateStatus` view-builders from Task 8.

Also change the call in `body` from:

```swift
legacyUpdateCard   // replaced in Task 9
```

to:

```swift
updateCard
```

- [ ] **Step 2: Build**

```bash
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' 2>&1 | tail -10
```
Expected: build succeeds.

- [ ] **Step 3: Manual smoke test — happy paths**

Launch the app (`Cmd+R`). Open Settings → About. With network on (no update available):

- Initial state should be either `Update status pending` / `Not checked yet` (cold open before first heartbeat) or `You're on the latest version` (after first heartbeat).
- Click **Check for updates**. Confirm:
  - Button immediately morphs to `Checking…` with a small spinner; the rest of the card disables.
  - After ≥ 600 ms, status becomes `You're on the latest version` with the cyan ✓.
  - Subtitle reads `Last checked · just now`, with `Tracking: 0.5` letterspacing.
- Wait 90 seconds. Confirm subtitle ticks to `1 min ago` (TimelineView refresh).

- [ ] **Step 4: Manual smoke test — disconnected**

Toggle Wi-Fi off (or pull the network cable). Click **Check for updates**. Confirm:
- `Checking…` for ~600 ms.
- Then a red dot + the heartbeat error string. Subtitle either preserves the previous "Last checked · X ago" or omits it on a cold-and-failed start.

Toggle Wi-Fi back on.

- [ ] **Step 5: Manual smoke test — update available**

Use a development heartbeat fixture (point `settings.json` at a staging endpoint that returns `update.available` for a fake version, or temporarily add a `nextResponse` override in `HeartbeatClient` while iterating). Confirm:
- `Checking…` → `Downloading v...` → `Verifying v...` → `Update ready · Nusto v...`.
- The ready-to-install card shows: cyan dot + heading; subtitle `vCurrent → vTarget · Last checked · X ago`; release notes scroll block (paste a 50-line note in the fixture to confirm `maxHeight: 100` clipping + scroll bar); single primary `Install and Relaunch` cyan button.
- Hover the install button — no tooltip, just a standard prominent button.
- (Do not actually click `Install and Relaunch` unless you want the app to relaunch on the staged version.)

Revert the staging-endpoint pointer when done.

- [ ] **Step 6: Commit**

```bash
git add Sources/Settings/UI/AboutPane.swift
git commit -m "$(cat <<'EOF'
feat(settings/about): UpdateDisplayState-driven UPDATE card with inline install

Replaces the static UPDATE rendering with a TimelineView-wrapped switch over
UpdateDisplayState. Adds the cyan ✓ on upToDate, scrollable release notes
when readyToInstall, "Last checked · X ago" subtitle that auto-refreshes every
30s, and a 600ms-floor "Checking…" loading state on the button. Install path
delegates to controller.installReadyUpdate() — same as the title-bar popover.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 10: Smoke-test docs — add the About-pane checklist

**Files:**
- Modify: `docs/smoke-test.md`

- [ ] **Step 1: Append the new section**

Open `docs/smoke-test.md`. Append (preserving the existing content):

```markdown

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
```

- [ ] **Step 2: Commit**

```bash
git add docs/smoke-test.md
git commit -m "$(cat <<'EOF'
docs(smoke-test): About pane refactor checklist + regression checks

Adds 11 verification steps covering every UpdateDisplayState case, chip
clicks, keyboard navigation, VoiceOver, plus 4 regression checks confirming
the title-bar popover, scheduler, multi-window, and persistence behaviour
remain unchanged.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 11: Final verification — full build + test + manual smoke

- [ ] **Step 1: Clean build**

```bash
xcodebuild clean build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' 2>&1 | tail -10
```
Expected: build succeeds with no warnings beyond the usual.

- [ ] **Step 2: Run the full test suite**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' 2>&1 | tail -40
```
Expected: all tests PASS, including the new `HeartbeatControllerTests` (6 added) and `UpdateDisplayStateTests` (10 added).

- [ ] **Step 3: Walk the manual smoke checklist**

Launch the built app from Xcode (`Cmd+R`). Step through every item in `docs/smoke-test.md` under "About pane refactor" and "Regression checks (About pane)". Each numbered step gets a check or a note.

- [ ] **Step 4: If everything green, no further commits needed**

The branch is ready for review / merge.

---

## Notes for the implementer

- **Scope discipline.** The spec explicitly excludes redesigning the title-bar `UpdateStatusButton` and changing `UpdateState`. Resist the urge to refactor adjacent code while you're in `AboutPane.swift` — pre-existing patterns (e.g. the existing relative-time approach in other panes, if any) are out of scope.
- **GitHub mark licensing.** Use the official mark from <https://github.com/logos>. Do not stylise it. If you can't get the PDF on the machine you're working on, an inline SwiftUI `Path` rendering of the silhouette is an acceptable substitute — keep the API of `AboutHeaderChip.IconKind.asset(_:)` though, so the asset path can be wired in later.
- **Floor enforcement is per-call.** Every `triggerNow(minimumVisibleDuration:)` invocation snapshots its own deadline into `minimumCheckUntil`. Re-entrancy is gated by `isChecking`, so a stale deadline can never be applied.
- **`apply(settings:)` does not go through `triggerNow`.** It schedules its own immediate heartbeat directly. This is intentional — settings-change-triggered checks don't need user-visible feedback. The `endChecking()` call in the response callbacks still runs and flips `isChecking` if it happens to be true; this is harmless because `endChecking` is idempotent (reading `clock.now()` against `.distantPast` returns immediately).
- **Frequent commits, one task = one commit.** The plan's commit boundaries make bisection fast if a regression appears.
- **Off-screen unit testing.** All unit tests (`HeartbeatControllerTests`, `UpdateDisplayStateTests`) run in the test bundle without a visible window. Visual verification is the smoke test's job.
- **Don't add `triggerNow` callers.** Only `AboutPane.swift` should invoke `triggerNow(minimumVisibleDuration:)`. The internal `apply(settings:)` path stays as it is — adding the floor there would create a phantom "Checking…" state when the user opens the About pane during a settings reload.
