# Ghostty Feature Integration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Wire the 12 in-scope ghostty features from the design spec into nusto, replacing the stub `GhosttyApp.handle(action:target:)` and unifying the existing claude-hook attention pipeline with new sources (Codex busy edges, OSC 9 notifications).

**Architecture:** Build the action dispatcher first (Phase 1), refactor the attention state machine to absorb new sources (Phase 2), then layer per-feature UI on top (Phases 3–12). Each feature ships independently after the dispatcher exists. Visual rules (transition curve, baseline grid, color semantics) are defined in shared SwiftUI helpers so future bars get them for free.

**Tech Stack:** Swift 6 (strict concurrency), AppKit + SwiftUI hybrid, GhosttyKit.xcframework (libghostty C API), XCTest, Xcode 15+, macOS 13+.

**Spec:** `docs/superpowers/specs/2026-05-05-ghostty-feature-integration-design.md`

**Test command pattern:**
```
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -destination 'platform=macOS' \
  -only-testing:'nustoTests/<TestClass>/<testMethod>'
```

**Build (compile only):**
```
xcodebuild build -project nusto.xcodeproj -scheme nusto \
  -destination 'platform=macOS'
```

---

## File map

**New files**
- `Sources/Terminal/GhosttyActionEvent.swift` — Swift-native enum mirroring the subset of `ghostty_action_s` we care about
- `Sources/Terminal/GhosttyActionDispatcher.swift` — pure function: action+target → side effect
- `Sources/Pane/PaneExitState.swift` — value type for `SHOW_CHILD_EXITED` payload
- `Sources/Pane/PaneExitedBar.swift` — SwiftUI overlay
- `Sources/Pane/PaneProgressState.swift` — value type for `PROGRESS_REPORT` payload
- `Sources/Pane/PaneProgressLine.swift` — 1.5px overlay
- `Sources/Pane/PaneSearchState.swift` — observable state for search overlay
- `Sources/Pane/PaneSearchOverlay.swift` — SwiftUI overlay
- `Sources/Pane/PaneCopyModeOverlay.swift` — SwiftUI border + corner label
- `Sources/Pane/PaneScrollbarOverlay.swift` — fade scrollbar
- `Sources/Aesthetic/BarTransition.swift` — shared `.move(.top) + opacity` modifier
- `Sources/Terminal/PaneTextDragSource.swift` — NSDraggingSource for drag-out
- `Sources/Terminal/SecureInputCoordinator.swift` — refcounted EnableSecureEventInput wrapper
- `Tests/TerminalTests/GhosttyActionDispatcherTests.swift`
- `Tests/SidebarTests/PaneAIRegistryAttentionTests.swift`
- `Tests/SidebarTests/TaskCompletionNotifierTests.swift`
- `Tests/AppTests/AppModelAttentionTests.swift`
- `Tests/ContextTests/CodexRolloutScannerBusyTests.swift`
- `Tests/TerminalTests/SecureInputCoordinatorTests.swift`
- `Tests/PaneTests/PaneExitStateTests.swift`
- `Tests/PaneTests/PaneProgressStateTests.swift`

**Modified files**
- `Sources/Terminal/GhosttyApp.swift` — populate `handle(action:target:)`
- `Sources/Terminal/GhosttyTerminalView.swift` — IME anchor, click count, drag source
- `Sources/Sidebar/PaneAIRegistry.swift` — no behavior change but add observer hooks for testing
- `Sources/Sidebar/TaskCompletionNotifier.swift` — `post` gains optional title/body overrides
- `Sources/App/AppModel.swift` — refactor `handlePaneTaskFinished`, add `handleDesktopNotification`, hook nudge
- `Sources/Context/Streaming/CodexRolloutScanner.swift` — emit busy edges
- `Sources/Pane/Pane.swift` — add `exitedState`, `progressState`, `copyModeActive`, `searchState`
- `Sources/Pane/PaneTreeView.swift` — host the new overlays
- `Sources/Shortcuts/ShortcutHandler.swift` — register `⌘F`, `⌘⇧J`
- `Sources/Window/MainWindowController.swift` — secure input release on window close

---

## Phase 1 — Foundation (Tasks 1–3)

### Task 1: Define `GhosttyActionEvent` Swift-native enum

**Files:**
- Create: `Sources/Terminal/GhosttyActionEvent.swift`
- Test: `Tests/TerminalTests/GhosttyActionDispatcherTests.swift`

- [ ] **Step 1: Create the new test file with one failing test for translation**

```swift
// Tests/TerminalTests/GhosttyActionDispatcherTests.swift
import XCTest
@testable import Nusto
import GhosttyKit

@MainActor
final class GhosttyActionDispatcherTests: XCTestCase {
    func testTranslate_unknownActionReturnsNil() {
        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_RENDER  // we don't translate render
        let target = ghostty_target_s()

        let event = GhosttyActionEvent.from(
            action: action,
            target: target,
            paneIdForSurface: { _ in nil }
        )
        XCTAssertNil(event)
    }
}
```

- [ ] **Step 2: Run the test — expect compile failure (`GhosttyActionEvent` undefined)**

```
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -destination 'platform=macOS' \
  -only-testing:'nustoTests/GhosttyActionDispatcherTests'
```
Expected: build error referencing `GhosttyActionEvent`.

- [ ] **Step 3: Create the file with the minimum enum**

```swift
// Sources/Terminal/GhosttyActionEvent.swift
import Foundation
import GhosttyKit

/// Swift-native, testable mirror of the `ghostty_action_s` cases nusto cares
/// about. Each case carries the resolved `paneId` (looked up from
/// `ghostty_target_s.surface`) so downstream code never sees raw C pointers.
enum GhosttyActionEvent {
    case desktopNotification(paneId: UUID, title: String, body: String)
    case openURL(paneId: UUID, url: URL)
    case mouseShape(paneId: UUID, shape: ghostty_action_mouse_shape_e)
    case showChildExited(paneId: UUID, exitCode: UInt32, runtimeMs: UInt64)
    case progressReport(paneId: UUID, state: ghostty_action_progress_report_state_e, progress: Int8)
    case secureInput(paneId: UUID, enabled: Bool)
    /// `name` is the activated key table's identifier (e.g. "copy_mode" or
    /// "default") when tag is ACTIVATE. Empty string means deactivated /
    /// returned to the default table.
    case keyTable(paneId: UUID, name: String)
    case startSearch(paneId: UUID)
    case endSearch(paneId: UUID)
    case searchTotal(paneId: UUID, total: Int)
    case searchSelected(paneId: UUID, selected: Int)

    /// Translate a libghostty action into the Swift event, resolving the
    /// surface pointer via the supplied closure. Returns `nil` for actions
    /// nusto doesn't subscribe to.
    static func from(
        action: ghostty_action_s,
        target: ghostty_target_s,
        paneIdForSurface: (UnsafeMutableRawPointer) -> UUID?
    ) -> GhosttyActionEvent? {
        // Stub: only resolved cases below; otherwise nil.
        return nil
    }
}
```

- [ ] **Step 4: Run test — expect PASS**

```
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -destination 'platform=macOS' \
  -only-testing:'nustoTests/GhosttyActionDispatcherTests/testTranslate_unknownActionReturnsNil'
```

- [ ] **Step 5: Add tests for each translated case (one assertion per case)**

Append to `GhosttyActionDispatcherTests.swift`:

```swift
func testTranslate_desktopNotification() {
    let paneId = UUID()
    let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!

    var notif = ghostty_action_desktop_notification_s()
    "hello".withCString { kPtr in
        "world".withCString { vPtr in
            notif.title = kPtr
            notif.body = vPtr

            var action = ghostty_action_s()
            action.tag = GHOSTTY_ACTION_DESKTOP_NOTIFICATION
            action.action.desktop_notification = notif

            var target = ghostty_target_s()
            target.tag = GHOSTTY_TARGET_SURFACE
            target.target.surface = surfacePtr

            let event = GhosttyActionEvent.from(
                action: action,
                target: target,
                paneIdForSurface: { ptr in
                    XCTAssertEqual(ptr, surfacePtr)
                    return paneId
                }
            )
            switch event {
            case .desktopNotification(let id, let title, let body):
                XCTAssertEqual(id, paneId)
                XCTAssertEqual(title, "hello")
                XCTAssertEqual(body, "world")
            default:
                XCTFail("expected desktopNotification, got \(String(describing: event))")
            }
        }
    }
}

func testTranslate_openURL_textKindOnly() {
    let paneId = UUID()
    let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!

    "https://example.com".withCString { urlPtr in
        var open = ghostty_action_open_url_s()
        open.kind = GHOSTTY_ACTION_OPEN_URL_KIND_TEXT
        open.url = urlPtr
        open.len = UInt(strlen(urlPtr))

        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_OPEN_URL
        action.action.open_url = open

        var target = ghostty_target_s()
        target.tag = GHOSTTY_TARGET_SURFACE
        target.target.surface = surfacePtr

        let event = GhosttyActionEvent.from(
            action: action,
            target: target,
            paneIdForSurface: { _ in paneId }
        )
        switch event {
        case .openURL(let id, let url):
            XCTAssertEqual(id, paneId)
            XCTAssertEqual(url, URL(string: "https://example.com"))
        default:
            XCTFail("expected openURL, got \(String(describing: event))")
        }
    }
}

func testTranslate_openURL_htmlKindReturnsNil() {
    let surfacePtr = UnsafeMutableRawPointer(bitPattern: 0xCAFE)!
    "<b>x</b>".withCString { p in
        var open = ghostty_action_open_url_s()
        open.kind = GHOSTTY_ACTION_OPEN_URL_KIND_HTML
        open.url = p
        open.len = UInt(strlen(p))
        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_OPEN_URL
        action.action.open_url = open
        var target = ghostty_target_s()
        target.tag = GHOSTTY_TARGET_SURFACE
        target.target.surface = surfacePtr

        XCTAssertNil(GhosttyActionEvent.from(
            action: action, target: target,
            paneIdForSurface: { _ in UUID() }))
    }
}

func testTranslate_paneLookupMissReturnsNil() {
    var action = ghostty_action_s()
    action.tag = GHOSTTY_ACTION_DESKTOP_NOTIFICATION
    var target = ghostty_target_s()
    target.tag = GHOSTTY_TARGET_SURFACE
    target.target.surface = UnsafeMutableRawPointer(bitPattern: 0xDEAD)
    XCTAssertNil(GhosttyActionEvent.from(
        action: action, target: target,
        paneIdForSurface: { _ in nil }))
}
```

Add equivalent tests for: `mouseShape`, `showChildExited`, `progressReport`, `secureInput`, `keyTable` (with name extraction), `startSearch`, `endSearch`, `searchTotal`, `searchSelected`. Each follows the same shape.

- [ ] **Step 6: Run new tests — expect FAIL**

```
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -destination 'platform=macOS' \
  -only-testing:'nustoTests/GhosttyActionDispatcherTests'
```
Expected: failures because `from(...)` returns nil for everything.

- [ ] **Step 7: Implement the translator**

Replace the stub `from(...)` body in `GhosttyActionEvent.swift`:

```swift
static func from(
    action: ghostty_action_s,
    target: ghostty_target_s,
    paneIdForSurface: (UnsafeMutableRawPointer) -> UUID?
) -> GhosttyActionEvent? {
    guard target.tag == GHOSTTY_TARGET_SURFACE,
          let surface = target.target.surface,
          let paneId = paneIdForSurface(surface) else {
        return nil
    }

    switch action.tag {
    case GHOSTTY_ACTION_DESKTOP_NOTIFICATION:
        let n = action.action.desktop_notification
        let title = n.title.flatMap { String(cString: $0) } ?? ""
        let body  = n.body.flatMap  { String(cString: $0) } ?? ""
        return .desktopNotification(paneId: paneId, title: title, body: body)

    case GHOSTTY_ACTION_OPEN_URL:
        let o = action.action.open_url
        guard o.kind == GHOSTTY_ACTION_OPEN_URL_KIND_TEXT,
              let cstr = o.url else { return nil }
        let raw = String(data: Data(bytes: cstr, count: Int(o.len)),
                         encoding: .utf8) ?? ""
        guard let url = URL(string: raw) else { return nil }
        return .openURL(paneId: paneId, url: url)

    case GHOSTTY_ACTION_MOUSE_SHAPE:
        return .mouseShape(paneId: paneId, shape: action.action.mouse_shape)

    case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
        let c = action.action.child_exited
        // NOTE: upstream ghostty.h has a typo on the field name —
        // it's `timetime_ms`, not `runtime_ms`. Don't fix it locally;
        // libghostty layout depends on the typo'd name.
        return .showChildExited(paneId: paneId,
                                exitCode: c.exit_code,
                                runtimeMs: c.timetime_ms)

    case GHOSTTY_ACTION_PROGRESS_REPORT:
        let p = action.action.progress_report
        return .progressReport(paneId: paneId, state: p.state, progress: p.progress)

    case GHOSTTY_ACTION_SECURE_INPUT:
        // The C enum has ON / OFF / TOGGLE. TOGGLE shouldn't appear at
        // this layer (libghostty resolves it to ON/OFF before notifying);
        // treat any non-OFF value as "enabled".
        let v = action.action.secure_input
        return .secureInput(paneId: paneId, enabled: v != GHOSTTY_SECURE_INPUT_OFF)

    case GHOSTTY_ACTION_KEY_TABLE:
        let k = action.action.key_table
        switch k.tag {
        case GHOSTTY_KEY_TABLE_ACTIVATE:
            // Name is a borrowed pointer; copy out into a Swift String.
            let activate = k.value.activate
            let name: String
            if let cstr = activate.name, activate.len > 0 {
                name = String(data: Data(bytes: cstr, count: Int(activate.len)),
                              encoding: .utf8) ?? ""
            } else {
                name = ""
            }
            return .keyTable(paneId: paneId, name: name)
        default:
            // DEACTIVATE / DEACTIVATE_ALL → empty name = back to default.
            return .keyTable(paneId: paneId, name: "")
        }

    case GHOSTTY_ACTION_START_SEARCH:
        return .startSearch(paneId: paneId)

    case GHOSTTY_ACTION_END_SEARCH:
        return .endSearch(paneId: paneId)

    case GHOSTTY_ACTION_SEARCH_TOTAL:
        return .searchTotal(paneId: paneId, total: action.action.search_total.total)

    case GHOSTTY_ACTION_SEARCH_SELECTED:
        return .searchSelected(paneId: paneId, selected: action.action.search_selected.selected)

    default:
        return nil
    }
}
```

- [ ] **Step 8: Run all dispatcher tests — expect PASS**

```
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -destination 'platform=macOS' \
  -only-testing:'nustoTests/GhosttyActionDispatcherTests'
```

- [ ] **Step 9: Commit**

```
git add Sources/Terminal/GhosttyActionEvent.swift \
        Tests/TerminalTests/GhosttyActionDispatcherTests.swift
git commit -m "feat(terminal): add GhosttyActionEvent translator"
```

---

### Task 2: Add `paneId(for:)` lookup on `TerminalSurfaceRegistry`

**Files:**
- Modify: `Sources/Terminal/TerminalSurfaceRegistry.swift`
- Modify: `Sources/Pane/PaneTerminalRegistry.swift`
- Test: `Tests/TerminalTests/PaneTerminalRegistryTests.swift` (new)

The dispatcher needs a function from raw surface pointer → `UUID` (pane id). Today: `TerminalSurfaceRegistry` keys by `ghostty_surface_t` and points back to `TerminalSurface`; `PaneTerminalRegistry` keys by `paneId` and points to `TerminalPane`. Bridge them with one new method.

- [ ] **Step 1: Write the failing test**

```swift
// Tests/TerminalTests/PaneTerminalRegistryTests.swift
import XCTest
@testable import Nusto

@MainActor
final class PaneTerminalRegistryTests: XCTestCase {
    func testPaneIdForSurface_returnsNilWhenUnknown() {
        let bogus = UnsafeMutableRawPointer(bitPattern: 0xBADD)!
        XCTAssertNil(PaneTerminalRegistry.shared.paneId(forSurface: bogus))
    }
}
```

- [ ] **Step 2: Run — expect compile error referencing `paneId(forSurface:)`**

```
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -destination 'platform=macOS' \
  -only-testing:'nustoTests/PaneTerminalRegistryTests'
```

- [ ] **Step 3: Add the method**

In `Sources/Pane/PaneTerminalRegistry.swift`:

```swift
/// Resolves a libghostty surface pointer to the owning pane id.
/// Returns nil if the surface isn't registered (already torn down,
/// or never registered for this surface). Used by the action dispatcher
/// to route surface-targeted actions back to nusto's pane model.
func paneId(forSurface raw: UnsafeMutableRawPointer) -> UUID? {
    guard let surface = TerminalSurfaceRegistry.shared.surface(for: raw) else {
        return nil
    }
    return paneIdByTerminalSurface[ObjectIdentifier(surface)]
}
```

In `Sources/Terminal/TerminalSurfaceRegistry.swift` (add method if absent):

```swift
/// Looks up a TerminalSurface by its raw libghostty handle. nil if not
/// registered. The wrapper is held weakly internally; callers must not
/// retain across an `unregister` boundary.
func surface(for raw: UnsafeMutableRawPointer) -> TerminalSurface? {
    surfacesByHandle[raw]
}
```

If `paneIdByTerminalSurface` doesn't exist on `PaneTerminalRegistry` yet, add storage that updates whenever a `TerminalPane` registers. Confirm the existing register path in `PaneTerminalRegistry.register(...)` and add a sibling map keyed by `ObjectIdentifier(terminalSurface)`. Reference the existing register call site for the exact pattern.

- [ ] **Step 4: Run — expect PASS**

```
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -destination 'platform=macOS' \
  -only-testing:'nustoTests/PaneTerminalRegistryTests/testPaneIdForSurface_returnsNilWhenUnknown'
```

- [ ] **Step 5: Commit**

```
git add Sources/Terminal/TerminalSurfaceRegistry.swift \
        Sources/Pane/PaneTerminalRegistry.swift \
        Tests/TerminalTests/PaneTerminalRegistryTests.swift
git commit -m "feat(terminal): paneId lookup by raw surface pointer"
```

---

### Task 3: Wire dispatcher into `GhosttyApp.handle(action:target:)`

**Files:**
- Modify: `Sources/Terminal/GhosttyApp.swift`

This is the smallest possible patch that lets all subsequent tasks plug into a single dispatch site.

- [ ] **Step 1: Replace the stubbed `handle(...)` body**

Replace the `case GHOSTTY_ACTION_RENDER: break / default: break` block with:

```swift
private static func handle(action: ghostty_action_s, target: ghostty_target_s) {
    if action.tag == GHOSTTY_ACTION_RENDER { return }

    let event = GhosttyActionEvent.from(
        action: action,
        target: target,
        paneIdForSurface: { ptr in
            // We're already on the main thread (action_cb dispatches via
            // wakeup_cb → DispatchQueue.main); paneId lookup is @MainActor.
            MainActor.assumeIsolated {
                PaneTerminalRegistry.shared.paneId(forSurface: ptr)
            }
        }
    )
    guard let event else { return }

    // Action callbacks fire from inside ghostty_app_tick. AppKit calls
    // (NSWorkspace, NSCursor, EnableSecureEventInput) are safe inline;
    // calls that re-enter ghostty (binding_action, set_focus, etc.) are
    // deferred a runloop turn — see spec risk note on re-entrancy.
    Task { @MainActor in
        await GhosttyActionDispatcher.shared.dispatch(event)
    }
}
```

- [ ] **Step 2: Build (no test yet — the dispatcher target doesn't exist)**

```
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'
```
Expected: build error `cannot find 'GhosttyActionDispatcher'`. Move on; Task 4 creates it.

---

### Task 4: Create `GhosttyActionDispatcher` skeleton

**Files:**
- Create: `Sources/Terminal/GhosttyActionDispatcher.swift`

Sink protocol so each downstream feature can register without `GhosttyActionDispatcher` itself growing god-class. Each subsequent task adds a new sink.

- [ ] **Step 1: Create file**

```swift
// Sources/Terminal/GhosttyActionDispatcher.swift
import Foundation

/// Routes translated `GhosttyActionEvent` values to feature-specific sinks.
/// One singleton per process; sinks register at app startup (`AppModel.init`).
@MainActor
final class GhosttyActionDispatcher {
    static let shared = GhosttyActionDispatcher()
    private init() {}

    var notificationSink: ((UUID, String, String) -> Void)?
    var openURLSink: ((URL) -> Void)?
    var mouseShapeSink: ((UUID, ghostty_action_mouse_shape_e) -> Void)?
    var childExitedSink: ((UUID, UInt32, UInt64) -> Void)?
    var progressSink: ((UUID, ghostty_action_progress_report_state_e, Int8) -> Void)?
    var secureInputSink: ((UUID, Bool) -> Void)?
    var keyTableSink: ((UUID, String) -> Void)?
    var startSearchSink: ((UUID) -> Void)?
    var endSearchSink: ((UUID) -> Void)?
    var searchTotalSink: ((UUID, Int) -> Void)?
    var searchSelectedSink: ((UUID, Int) -> Void)?

    func dispatch(_ event: GhosttyActionEvent) async {
        switch event {
        case .desktopNotification(let id, let title, let body):
            notificationSink?(id, title, body)
        case .openURL(_, let url):
            openURLSink?(url)
        case .mouseShape(let id, let shape):
            mouseShapeSink?(id, shape)
        case .showChildExited(let id, let code, let ms):
            childExitedSink?(id, code, ms)
        case .progressReport(let id, let state, let progress):
            progressSink?(id, state, progress)
        case .secureInput(let id, let enabled):
            secureInputSink?(id, enabled)
        case .keyTable(let id, let name):
            keyTableSink?(id, name)
        case .startSearch(let id):
            startSearchSink?(id)
        case .endSearch(let id):
            endSearchSink?(id)
        case .searchTotal(let id, let total):
            searchTotalSink?(id, total)
        case .searchSelected(let id, let selected):
            searchSelectedSink?(id, selected)
        }
    }
}
```

Need to import `GhosttyKit` for the C enum types — add `import GhosttyKit` at the top.

- [ ] **Step 2: Build to confirm Phase 1 compiles end-to-end**

```
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'
```
Expected: PASS.

- [ ] **Step 3: Commit**

```
git add Sources/Terminal/GhosttyActionDispatcher.swift Sources/Terminal/GhosttyApp.swift
git commit -m "feat(terminal): wire ghostty action dispatcher"
```

---

## Phase 2 — Attention state machine refactor (Tasks 5–10)

### Task 5: `TaskCompletionNotifier.post(...)` gains optional title/body overrides

**Files:**
- Modify: `Sources/Sidebar/TaskCompletionNotifier.swift`
- Test: `Tests/SidebarTests/TaskCompletionNotifierTests.swift` (new)

- [ ] **Step 1: Write the failing test**

```swift
// Tests/SidebarTests/TaskCompletionNotifierTests.swift
import XCTest
import UserNotifications
@testable import Nusto

@MainActor
final class TaskCompletionNotifierTests: XCTestCase {
    func testPost_legacyClaudeKindUsesDisplayName() {
        let notifier = TaskCompletionNotifier()
        let req = notifier.makeRequest(paneId: UUID(),
                                       kind: .claude,
                                       cwd: "/Users/q/work/nusto",
                                       titleOverride: nil,
                                       bodyOverride: nil)
        XCTAssertEqual(req.content.title, "Claude — task finished")
        XCTAssertEqual(req.content.body, "~/work/nusto")
    }

    func testPost_overridesReplaceTitleAndBody() {
        let notifier = TaskCompletionNotifier()
        let req = notifier.makeRequest(paneId: UUID(),
                                       kind: .claude,
                                       cwd: nil,
                                       titleOverride: "build done",
                                       bodyOverride: "27 files compiled")
        XCTAssertEqual(req.content.title, "build done")
        XCTAssertEqual(req.content.body, "27 files compiled")
    }
}
```

- [ ] **Step 2: Run — expect compile error referencing `makeRequest(...)`**

```
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -destination 'platform=macOS' \
  -only-testing:'nustoTests/TaskCompletionNotifierTests'
```

- [ ] **Step 3: Refactor `post(...)` to delegate to a pure `makeRequest(...)`**

Edit `Sources/Sidebar/TaskCompletionNotifier.swift`:

```swift
/// Build the UNNotificationRequest for this finish event. Pure (no I/O,
/// no system calls) so it's testable. `titleOverride` / `bodyOverride`
/// let the OSC 9 path supply program-supplied text instead of the
/// default "Kind — task finished" + cwd shape.
func makeRequest(paneId: UUID,
                 kind: AIKind,
                 cwd: String?,
                 titleOverride: String?,
                 bodyOverride: String?) -> UNNotificationRequest {
    let content = UNMutableNotificationContent()
    content.title = titleOverride ?? "\(kind.displayName) — task finished"
    if let bodyOverride {
        content.body = bodyOverride
    } else if let cwd, !cwd.isEmpty {
        content.body = displayPath(for: cwd)
    }
    content.userInfo = ["paneId": paneId.uuidString]
    content.sound = .default
    return UNNotificationRequest(
        identifier: paneId.uuidString,
        content: content,
        trigger: nil
    )
}

func post(paneId: UUID,
          kind: AIKind,
          cwd: String?,
          titleOverride: String? = nil,
          bodyOverride: String? = nil) {
    let req = makeRequest(paneId: paneId, kind: kind, cwd: cwd,
                          titleOverride: titleOverride,
                          bodyOverride: bodyOverride)
    UNUserNotificationCenter.current().add(req) { _ in }
}
```

- [ ] **Step 4: Run tests — expect PASS**

```
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -destination 'platform=macOS' \
  -only-testing:'nustoTests/TaskCompletionNotifierTests'
```

- [ ] **Step 5: Commit**

```
git add Sources/Sidebar/TaskCompletionNotifier.swift \
        Tests/SidebarTests/TaskCompletionNotifierTests.swift
git commit -m "refactor(sidebar): TaskCompletionNotifier accepts title/body overrides"
```

---

### Task 6: New attention state machine in `AppModel`

**Files:**
- Modify: `Sources/App/AppModel.swift`
- Test: `Tests/AppTests/AppModelAttentionTests.swift` (new)

The state machine becomes: red dot fires when not focused (regardless of frontmost), notification fires *additionally* when backgrounded. To test it, extract the routing into a pure function that takes `isAppActive`, `isFocused`, `paneId` and returns an `AttentionDecision` with the side effects.

- [ ] **Step 1: Write the failing test**

```swift
// Tests/AppTests/AppModelAttentionTests.swift
import XCTest
@testable import Nusto

@MainActor
final class AppModelAttentionTests: XCTestCase {
    func testDecision_appActiveAndPaneFocused_doesNothing() {
        let d = AttentionDecision.compute(
            isAppActive: true,
            paneIsFocused: true)
        XCTAssertFalse(d.setRedDot)
        XCTAssertFalse(d.postNotification)
    }

    func testDecision_appActiveAndPaneUnfocused_redDotOnly() {
        let d = AttentionDecision.compute(
            isAppActive: true,
            paneIsFocused: false)
        XCTAssertTrue(d.setRedDot)
        XCTAssertFalse(d.postNotification)
    }

    func testDecision_appBackgrounded_redDotAndNotification() {
        let d = AttentionDecision.compute(
            isAppActive: false,
            paneIsFocused: false)
        XCTAssertTrue(d.setRedDot)
        XCTAssertTrue(d.postNotification)
    }

    /// App backgrounded but the pane that just went idle was the
    /// last-focused pane. We still want signals — the user isn't here.
    func testDecision_appBackgroundedEvenIfWasFocused_redDotAndNotification() {
        let d = AttentionDecision.compute(
            isAppActive: false,
            paneIsFocused: true)
        XCTAssertTrue(d.setRedDot)
        XCTAssertTrue(d.postNotification)
    }
}
```

- [ ] **Step 2: Run — expect compile error referencing `AttentionDecision`**

```
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -destination 'platform=macOS' \
  -only-testing:'nustoTests/AppModelAttentionTests'
```

- [ ] **Step 3: Add the pure decision struct + handler refactor**

In `Sources/App/AppModel.swift`, add near the top of the file:

```swift
/// Pure attention-routing decision. Computed from `(isAppActive,
/// paneIsFocused)` so the routing logic is testable without standing up
/// a real AppModel / AppKit session.
struct AttentionDecision {
    let setRedDot: Bool
    let postNotification: Bool

    static func compute(isAppActive: Bool, paneIsFocused: Bool) -> AttentionDecision {
        // App active + the pane already has focus → user is looking, no signal.
        if isAppActive && paneIsFocused {
            return AttentionDecision(setRedDot: false, postNotification: false)
        }
        // Otherwise: red dot always; notification only when backgrounded.
        return AttentionDecision(
            setRedDot: true,
            postNotification: !isAppActive
        )
    }
}
```

Then replace `handlePaneTaskFinished`:

```swift
private func handlePaneTaskFinished(paneId: UUID) {
    let registry = PaneAIRegistry.shared
    let decision = AttentionDecision.compute(
        isAppActive: NSApp.isActive,
        paneIsFocused: registry.isFocused(paneId)
    )
    if decision.setRedDot {
        registry.setAttention(paneId)
    }
    if decision.postNotification {
        guard let kind = registry.aiKindByPaneId[paneId] else { return }
        let cwd = registry.aiCwdByPaneId[paneId]
        taskNotifier.post(paneId: paneId, kind: kind, cwd: cwd)
    }
}
```

- [ ] **Step 4: Run — expect PASS**

```
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -destination 'platform=macOS' \
  -only-testing:'nustoTests/AppModelAttentionTests'
```

- [ ] **Step 5: Commit**

```
git add Sources/App/AppModel.swift Tests/AppTests/AppModelAttentionTests.swift
git commit -m "refactor(app): unified attention decision (red dot always when unfocused)"
```

---

### Task 7: `AppModel.handleDesktopNotification(...)` for OSC 9

**Files:**
- Modify: `Sources/App/AppModel.swift`

- [ ] **Step 1: Add new method below `handlePaneTaskFinished`**

```swift
/// OSC 9 entry point. ghostty's action callback funnels here via the
/// dispatcher's `notificationSink`. Same gating as `handlePaneTaskFinished`,
/// but title/body come from the OSC payload (program-supplied) instead of
/// the AI-kind/cwd convention.
func handleDesktopNotification(paneId: UUID, title: String, body: String) {
    let registry = PaneAIRegistry.shared
    let decision = AttentionDecision.compute(
        isAppActive: NSApp.isActive,
        paneIsFocused: registry.isFocused(paneId)
    )
    if decision.setRedDot {
        registry.setAttention(paneId)
    }
    if decision.postNotification {
        // No AI kind required — OSC 9 supplies its own text. AIKind is
        // still passed for the userInfo dictionary's sake; fall back to
        // .none if the pane isn't recognized.
        let kind = registry.aiKindByPaneId[paneId] ?? .unknown
        taskNotifier.post(
            paneId: paneId,
            kind: kind,
            cwd: nil,
            titleOverride: title.isEmpty ? nil : title,
            bodyOverride: body.isEmpty ? nil : body
        )
    }
}
```

If `AIKind.unknown` doesn't exist, use the existing fallback case (likely `.shell` or check `Sources/Terminal/AIKind.swift` for the enum members).

- [ ] **Step 2: Wire the dispatcher sink in `AppModel.init`**

After the existing `taskNotifier.setup()` block, add:

```swift
GhosttyActionDispatcher.shared.notificationSink = { [weak self] paneId, title, body in
    self?.handleDesktopNotification(paneId: paneId, title: title, body: body)
}
```

- [ ] **Step 3: Build to confirm**

```
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'
```
Expected: PASS.

- [ ] **Step 4: Commit**

```
git add Sources/App/AppModel.swift
git commit -m "feat(app): OSC 9 desktop notifications via ghostty action dispatch"
```

---

### Task 8: Codex busy/idle detection in `CodexRolloutScanner`

**Files:**
- Modify: `Sources/Context/Streaming/CodexRolloutScanner.swift`
- Modify: `Sources/Context/Streaming/CodexRolloutParser.swift` (verify event shapes)
- Test: `Tests/ContextTests/CodexRolloutScannerBusyTests.swift` (new)

**Edge definition:**
- Busy=true when a `turn_context` event is observed (a new user turn just started)
- Busy=false when an `assistant.message` (or final tool-end) for that turn is observed

- [ ] **Step 1: Read the existing parser to confirm event shape**

```
cat Sources/Context/Streaming/CodexRolloutParser.swift | head -80
```

Note the `case .turnContext(...)` and any `case .assistantMessage(...)` / `case .responseComplete` variants. The plan assumes the parser already emits a "turn boundary" or "assistant message" event; if not, extend `CodexRolloutEvent` with `.turnEnded(turnId)` and emit it from the parser when the appropriate JSON line is seen. Adjust subsequent tests accordingly.

- [ ] **Step 2: Write the failing test**

```swift
// Tests/ContextTests/CodexRolloutScannerBusyTests.swift
import XCTest
@testable import Nusto

@MainActor
final class CodexRolloutScannerBusyTests: XCTestCase {
    func testBusyEdge_turnContextSetsBusyTrue() {
        let registry = PaneAIRegistry.shared
        let paneId = UUID()
        registry.applyBusy([paneId: false])
        // Pretend pane is registered as a codex AI pane.
        registry.updateAll(kinds: [paneId: .codex], cwds: [paneId: "/tmp"])

        let scanner = CodexRolloutScanner(
            storeProvider: { _ in ContextInventoryStore() }
        )
        scanner._test_simulate(event: .turnContext(cwd: "/tmp", model: "gpt-5",
                                                  effort: "high"),
                               for: paneId)
        XCTAssertTrue(registry.isBusy(paneId))
    }

    func testBusyEdge_assistantMessageSetsBusyFalse() {
        let registry = PaneAIRegistry.shared
        let paneId = UUID()
        registry.updateAll(kinds: [paneId: .codex], cwds: [paneId: "/tmp"])
        registry.setBusy(true, for: paneId)

        let scanner = CodexRolloutScanner(
            storeProvider: { _ in ContextInventoryStore() }
        )
        scanner._test_simulate(event: .assistantMessage(text: "done"),
                               for: paneId)
        XCTAssertFalse(registry.isBusy(paneId))
    }
}
```

- [ ] **Step 3: Run — expect compile error referencing `_test_simulate`**

```
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -destination 'platform=macOS' \
  -only-testing:'nustoTests/CodexRolloutScannerBusyTests'
```

- [ ] **Step 4: Add the test seam + busy emission**

In `Sources/Context/Streaming/CodexRolloutScanner.swift`, locate the per-event handler (the place that already pattern-matches `case .turnContext(...)`). Add a switch arm:

```swift
case .turnContext(let cwd, let model, let effort):
    // ... existing handling ...
    PaneAIRegistry.shared.setBusy(true, for: paneId)

case .assistantMessage:
    PaneAIRegistry.shared.setBusy(false, for: paneId)
```

If the parser does not currently emit `.assistantMessage`, add the case to `CodexRolloutEvent` and emit it from `CodexRolloutParser.parse(line:)` when the JSON line matches the assistant message shape (`{"type":"message","role":"assistant",...}`).

Add the test seam at the bottom of `CodexRolloutScanner`:

```swift
#if DEBUG
/// Test-only: deliver a synthesized parser event as if it had been
/// streamed from a rollout file. Bypasses FSEvents.
func _test_simulate(event: CodexRolloutEvent, for paneId: UUID) {
    handle(event: event, for: paneId)
}
#endif
```

(Substitute `handle(event:for:)` for the actual private method name in the file.)

- [ ] **Step 5: Run tests — expect PASS**

```
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -destination 'platform=macOS' \
  -only-testing:'nustoTests/CodexRolloutScannerBusyTests'
```

- [ ] **Step 6: Commit**

```
git add Sources/Context/Streaming/CodexRolloutScanner.swift \
        Sources/Context/Streaming/CodexRolloutParser.swift \
        Tests/ContextTests/CodexRolloutScannerBusyTests.swift
git commit -m "feat(context): codex busy/idle edges from rollout stream"
```

---

### Task 9: Hook-not-installed nudge in `AppModel`

**Files:**
- Modify: `Sources/App/AppModel.swift`
- Reference: `Sources/Quota/Install/ClaudeHookInstaller.swift` (existing)

The first-launch installer prompts once. Users who declined or who installed claude after first launch never see the prompt again. Add a one-shot Settings banner (state lives in `SettingsModel` so it can be dismissed permanently).

- [ ] **Step 1: Add a settings flag**

Edit `Sources/Settings/SettingsModel.swift` (or whichever struct holds persisted UI state):

```swift
/// True once the user has either installed the claude hook or dismissed
/// the in-Settings nudge. Distinct from the first-launch installer so a
/// declined-then-later-needed user gets a second chance.
var claudeHookNudgeDismissed: Bool = false
```

Persist alongside other settings flags (the existing `settingsStore.save(...)` will pick it up).

- [ ] **Step 2: Decide on a UI surface — Settings banner**

In `Sources/Settings/UI/QuotaPaneView.swift` (or whichever pane contains the existing `ClaudeHookInstaller` integration; confirm by `grep -n ClaudeHookInstaller Sources/Settings`):

```swift
@ViewBuilder private var hookNudgeBanner: some View {
    if shouldShowHookNudge {
        BannerView(
            title: "Claude task notifications need a small hook",
            body: "Install nusto-claude-hook so we can surface red dots and " +
                  "desktop notifications when claude finishes.",
            primary: ("Install", { Task { await installer.install() } }),
            secondary: ("Dismiss", { settings.claudeHookNudgeDismissed = true })
        )
    }
}

private var shouldShowHookNudge: Bool {
    !settings.claudeHookNudgeDismissed
        && ClaudeHookInstaller.detectsClaude()      // ~/.claude/ exists
        && !ClaudeHookInstaller.hookEntryInstalled  // settings.json missing it
}
```

If `BannerView` doesn't exist yet, use the existing alert/notice pattern from another Settings pane (e.g., grep for `Banner` or `notice` to follow the established style).

- [ ] **Step 3: Manual smoke**

Run nusto. Verify:
1. With claude installed and hook missing → banner appears in the Quota / Notifications settings pane
2. Click "Install" → installer runs, banner disappears
3. Click "Dismiss" → banner disappears, persists across relaunch
4. With claude not installed → banner does not appear

- [ ] **Step 4: Commit**

```
git add Sources/App/AppModel.swift Sources/Settings/SettingsModel.swift \
        Sources/Settings/UI/QuotaPaneView.swift
git commit -m "feat(settings): nudge to install claude hook when it's missing"
```

---

### Task 10: Phase 2 integration smoke

**No file changes** — verifies the full Phase 1+2 path end-to-end before moving on.

- [ ] **Step 1: Run all unit tests**

```
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -destination 'platform=macOS' \
  -only-testing:'nustoTests/GhosttyActionDispatcherTests' \
  -only-testing:'nustoTests/PaneTerminalRegistryTests' \
  -only-testing:'nustoTests/TaskCompletionNotifierTests' \
  -only-testing:'nustoTests/AppModelAttentionTests' \
  -only-testing:'nustoTests/CodexRolloutScannerBusyTests'
```
Expected: all PASS.

- [ ] **Step 2: Manual smoke — claude task finish**

1. Launch nusto. Open a claude pane in workspace A.
2. Send "what's 1+1?". Expected: sidebar AI subtitle row shows spinner.
3. After claude responds, expected: spinner disappears (idle). If pane is focused → no red dot. If pane is unfocused → red dot.
4. ⌘Tab away. Send another prompt to claude. After response, expected: red dot AND macOS notification.
5. Click the notification. Expected: nusto activates and focuses the claude pane.

- [ ] **Step 3: Manual smoke — codex task finish**

Repeat with a codex pane. The sidebar should now show busy/idle states the same way claude does (was missing pre-refactor).

- [ ] **Step 4: Manual smoke — OSC 9 from a plain shell**

In a plain `zsh` pane:
```
echo -e "\033]9;build complete\007"
```
Expected: while nusto is backgrounded, a notification with title "build complete" appears.

---

## Phase 3 — Clickable URLs + mouse shape (Tasks 11–12)

### Task 11: Wire `OPEN_URL` and `MOUSE_SHAPE` sinks

**Files:**
- Modify: `Sources/App/AppModel.swift` (sink registration)
- Modify: `Sources/Terminal/GhosttyTerminalView.swift` (apply cursor shape per pane)

- [ ] **Step 1: In `AppModel.init`, register sinks**

```swift
GhosttyActionDispatcher.shared.openURLSink = { url in
    NSWorkspace.shared.open(url)
}
GhosttyActionDispatcher.shared.mouseShapeSink = { paneId, shape in
    // ghostty already gates pointing-hand to ⌘+hover; we just honor whatever
    // shape it requests. Look up the pane's view to pin the cursor change to
    // that view's tracking area (avoid global cursor flicker).
    PaneTerminalRegistry.shared.view(for: paneId)?.applyMouseShape(shape)
}
```

`PaneTerminalRegistry.view(for:)` already exists (used by `TerminalPane.makeNSView` for the re-mount path) — reuse it.

- [ ] **Step 2: Add `applyMouseShape` on `GhosttyTerminalView`**

```swift
func applyMouseShape(_ shape: ghostty_action_mouse_shape_e) {
    let cursor: NSCursor = {
        switch shape {
        case GHOSTTY_MOUSE_SHAPE_TEXT: return .iBeam
        case GHOSTTY_MOUSE_SHAPE_POINTER: return .pointingHand
        case GHOSTTY_MOUSE_SHAPE_CROSSHAIR: return .crosshair
        case GHOSTTY_MOUSE_SHAPE_NS_RESIZE: return .resizeUpDown
        case GHOSTTY_MOUSE_SHAPE_EW_RESIZE: return .resizeLeftRight
        default: return .arrow
        }
    }()
    cursor.set()
}
```

(Verify exact `GHOSTTY_MOUSE_SHAPE_*` constant names against the header `grep -n MOUSE_SHAPE_ ghostty/include/ghostty.h` and adjust.)

- [ ] **Step 3: Manual smoke**

In a claude pane, ask claude to print a markdown link. Verify:
1. Hover the URL without ⌘ → cursor stays as text I-beam
2. Hold ⌘ and hover the URL → cursor switches to pointing hand
3. Click the URL → opens in default browser via `NSWorkspace`

- [ ] **Step 4: Commit**

```
git add Sources/App/AppModel.swift Sources/Terminal/GhosttyTerminalView.swift
git commit -m "feat(terminal): clickable URLs + pane-scoped mouse shape"
```

---

## Phase 4 — Child-exited bar (Tasks 12–15)

### Task 12: `PaneExitState` value type

**Files:**
- Create: `Sources/Pane/PaneExitState.swift`
- Test: `Tests/PaneTests/PaneExitStateTests.swift` (new)

- [ ] **Step 1: Write failing test**

```swift
// Tests/PaneTests/PaneExitStateTests.swift
import XCTest
@testable import Nusto

final class PaneExitStateTests: XCTestCase {
    func testFormat_zeroExit_neutralCopy() {
        let s = PaneExitState(exitCode: 0, runtimeMs: 2_400, finishedAt: Date())
        XCTAssertFalse(s.isFailure)
        XCTAssertEqual(s.codeText, "code 0")
    }

    func testFormat_signal2_interruptedCopy() {
        let s = PaneExitState(exitCode: 130, runtimeMs: 0, finishedAt: Date())
        XCTAssertTrue(s.isFailure)
        XCTAssertEqual(s.codeText, "code 130 · interrupted")
    }

    func testFormat_genericNonzero() {
        let s = PaneExitState(exitCode: 1, runtimeMs: 0, finishedAt: Date())
        XCTAssertTrue(s.isFailure)
        XCTAssertEqual(s.codeText, "code 1")
    }
}
```

- [ ] **Step 2: Implement**

```swift
// Sources/Pane/PaneExitState.swift
import Foundation

/// The frozen-pane-after-process-exited overlay's data. Pure, no AppKit
/// dependency, so it's testable from XCTest.
struct PaneExitState: Equatable {
    let exitCode: Int32
    let runtimeMs: UInt64
    let finishedAt: Date

    var isFailure: Bool { exitCode != 0 }

    /// Compact label rendered in the bar — `code 0` for normal exit, plus
    /// `· interrupted` when the exit code matches a SIGINT-style signal
    /// (130 = 128+SIGINT).
    var codeText: String {
        if exitCode == 130 { return "code 130 · interrupted" }
        if exitCode == 137 { return "code 137 · killed" }
        if exitCode == 143 { return "code 143 · terminated" }
        return "code \(exitCode)"
    }
}
```

- [ ] **Step 3: Run — expect PASS**

```
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -destination 'platform=macOS' \
  -only-testing:'nustoTests/PaneExitStateTests'
```

- [ ] **Step 4: Commit**

```
git add Sources/Pane/PaneExitState.swift Tests/PaneTests/PaneExitStateTests.swift
git commit -m "feat(pane): PaneExitState value type"
```

---

### Task 13: Add `Pane.exitedState` and dispatcher sink

**Files:**
- Modify: `Sources/Pane/Pane.swift`
- Modify: `Sources/App/AppModel.swift`

- [ ] **Step 1: Add the field**

In `Sources/Pane/Pane.swift`:

```swift
@Published var exitedState: PaneExitState?
```

- [ ] **Step 2: Wire the dispatcher in `AppModel.init`**

```swift
GhosttyActionDispatcher.shared.childExitedSink = { [weak self] paneId, code, ms in
    guard let self else { return }
    let workspace = self.workspaces.findWorkspace(containing: paneId)
    guard let pane = workspace?.pane(with: paneId) else { return }
    pane.exitedState = PaneExitState(
        exitCode: code,
        runtimeMs: ms,
        finishedAt: Date()
    )
}
```

If `findWorkspace(containing:)` and `pane(with:)` aren't already on the workspaces controller, mirror the lookup pattern in `activateAndFocus(paneId:)` which already finds the workspace by paneId.

- [ ] **Step 3: Build**

```
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'
```
Expected: PASS.

- [ ] **Step 4: Commit**

```
git add Sources/Pane/Pane.swift Sources/App/AppModel.swift
git commit -m "feat(pane): exitedState plumbed from ghostty SHOW_CHILD_EXITED"
```

---

### Task 14: Shared `BarTransition` modifier

**Files:**
- Create: `Sources/Aesthetic/BarTransition.swift`

Used by every horizontal bar from now on. Single source of truth for the spec's `cubic-bezier(0.32, 0.72, 0, 1)` / 220ms / 180ms / ±4px rule.

- [ ] **Step 1: Create the file**

```swift
// Sources/Aesthetic/BarTransition.swift
import SwiftUI

/// Apple-style bar appear/disappear transition used by every overlay bar
/// in nusto (search bar, child-exited bar, progress line, copy mode label).
/// Combined height + opacity + ±4px Y offset with a smooth easing curve.
extension AnyTransition {
    static let nustoBar: AnyTransition = .asymmetric(
        insertion: .move(edge: .top)
            .combined(with: .opacity),
        removal: .move(edge: .top)
            .combined(with: .opacity)
    )
}

/// Animation curve to pair with `.transition(.nustoBar)`. Apply to the
/// state-change site (e.g. `.animation(.nustoBar, value: showSearchBar)`).
extension Animation {
    static let nustoBar: Animation = .timingCurve(0.32, 0.72, 0, 1, duration: 0.22)
}
```

- [ ] **Step 2: Build**

```
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'
```
Expected: PASS.

- [ ] **Step 3: Commit**

```
git add Sources/Aesthetic/BarTransition.swift
git commit -m "feat(aesthetic): shared bar transition curve"
```

---

### Task 15: `PaneExitedBar` SwiftUI view

**Files:**
- Create: `Sources/Pane/PaneExitedBar.swift`
- Modify: `Sources/Pane/PaneTreeView.swift` (host the overlay)

- [ ] **Step 1: Create the view**

```swift
// Sources/Pane/PaneExitedBar.swift
import SwiftUI

struct PaneExitedBar: View {
    let state: PaneExitState
    let onRestart: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            // Left: status dot · label · code
            statusDot
                .frame(width: 5, height: 5)
            Text("PROCESS EXITED")
                .font(.system(size: 11, design: .monospaced))
                .tracking(1.0)
                .foregroundStyle(state.isFailure ? failedLabel : neutralLabel)
            Text(state.codeText)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(state.isFailure ? failedLabel : Color.secondary)

            Spacer()

            // Right: Restart · Close
            Button("RESTART", action: onRestart)
                .buttonStyle(.plain)
                .font(.system(size: 11, design: .monospaced))
                .tracking(0.6)
                .foregroundStyle(Color(red: 0.13, green: 0.83, blue: 0.93)) // cyan
            Button("CLOSE", action: onClose)
                .buttonStyle(.plain)
                .font(.system(size: 11, design: .monospaced))
                .tracking(0.6)
                .foregroundStyle(Color.secondary)
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(barBackground)
        .overlay(alignment: .bottom) {
            Divider().opacity(0.3)
        }
    }

    private var statusDot: some View {
        Circle().fill(state.isFailure ? Color(red: 0.94, green: 0.27, blue: 0.27)
                                      : Color.secondary)
    }

    private var failedLabel: Color { Color(red: 0.99, green: 0.65, blue: 0.65) }
    private var neutralLabel: Color { Color.secondary.opacity(0.85) }

    private var barBackground: some View {
        LinearGradient(
            colors: state.isFailure
                ? [Color(red: 0.11, green: 0.05, blue: 0.07),
                   Color(red: 0.04, green: 0.07, blue: 0.13)]
                : [Color(red: 0.06, green: 0.09, blue: 0.16),
                   Color(red: 0.04, green: 0.07, blue: 0.13)],
            startPoint: .top, endPoint: .bottom
        )
    }
}
```

- [ ] **Step 2: Host the overlay in `PaneTreeView`**

Find where `GhosttyTerminalView` is hosted (an `NSViewRepresentable` inside a `VStack` or `ZStack`). Add a top overlay:

```swift
ZStack(alignment: .top) {
    GhosttyTerminalRepresentable(pane: pane)
        .opacity(pane.exitedState != nil ? 0.55 : 1.0)
    if let state = pane.exitedState {
        PaneExitedBar(
            state: state,
            onRestart: { appModel.restart(pane: pane) },
            onClose:   { appModel.closePane(pane.id) }
        )
        .transition(.nustoBar)
    }
}
.animation(.nustoBar, value: pane.exitedState != nil)
```

- [ ] **Step 3: Add `AppModel.restart(pane:)`**

```swift
func restart(pane: Pane) {
    pane.exitedState = nil
    // Surface tear-down + respawn happens automatically when the
    // representable rebinds — we drop and recreate the TerminalSurface.
    PaneTerminalRegistry.shared.respawn(pane: pane)
}
```

In `PaneTerminalRegistry`, add `respawn(pane:)` that mirrors the existing pane-spawn path: tear down the current `TerminalSurface`, then create a new one with `pane.process.executable` / `args` / `cwd`.

- [ ] **Step 4: Manual smoke**

1. Open a pane running `bash -c "echo hi; exit 0"`. After exit, expect the bar to appear (grey palette, "code 0").
2. Click `RESTART`. Expect a new shell session in the same pane id.
3. Open a pane running `bash -c "exit 1"`. Expect the bar's red palette and "code 1".
4. Press ⌃C in a long-running pane. Expect "code 130 · interrupted".

- [ ] **Step 5: Commit**

```
git add Sources/Pane/PaneExitedBar.swift Sources/Pane/PaneTreeView.swift \
        Sources/App/AppModel.swift Sources/Pane/PaneTerminalRegistry.swift
git commit -m "feat(pane): child-exited bar with restart/close"
```

---

## Phase 5 — Cmd+F search overlay (Tasks 16–20)

### Task 16: `PaneSearchState`

**Files:**
- Create: `Sources/Pane/PaneSearchState.swift`

- [ ] **Step 1: Create the file**

```swift
// Sources/Pane/PaneSearchState.swift
import Foundation
import Combine

/// Observable state backing the search overlay. One instance per pane
/// (created lazily on the first `⌘F`). The dispatcher pushes ghostty's
/// SEARCH_TOTAL / SEARCH_SELECTED into this object; the overlay reads it.
@MainActor
final class PaneSearchState: ObservableObject {
    @Published var visible: Bool = false
    @Published var query: String = ""
    @Published var caseSensitive: Bool = false
    @Published var regex: Bool = false

    /// nil while a query is in flight; .none after we know "no match";
    /// .some(total: x, current: y) once results are in.
    @Published var resultStatus: SearchResultStatus = .idle

    /// `true` while the loading spinner should be displayed (≥100ms after
    /// query was submitted with no result back yet). Driven by a timer
    /// outside this struct.
    @Published var loading: Bool = false
}

enum SearchResultStatus: Equatable {
    case idle               // no query
    case noMatch            // query in, zero matches
    case results(total: Int, current: Int)  // 1-indexed
}
```

- [ ] **Step 2: Build, commit**

```
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'
git add Sources/Pane/PaneSearchState.swift
git commit -m "feat(pane): PaneSearchState for search overlay"
```

---

### Task 17: `PaneSearchOverlay` SwiftUI view

**Files:**
- Create: `Sources/Pane/PaneSearchOverlay.swift`

- [ ] **Step 1: Create the view**

```swift
// Sources/Pane/PaneSearchOverlay.swift
import SwiftUI

struct PaneSearchOverlay: View {
    @ObservedObject var state: PaneSearchState
    let onClose: () -> Void
    let onNext: () -> Void
    let onPrev: () -> Void
    let onQueryChanged: (String) -> Void
    let onToggleCase: () -> Void
    let onToggleRegex: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(Color.secondary)
            TextField("Search", text: $state.query)
                .textFieldStyle(.plain)
                .font(.system(size: 11, design: .monospaced))
                .onChange(of: state.query) { _, new in onQueryChanged(new) }
                .onSubmit(onNext)
            statusSlot
                .frame(width: 56, alignment: .trailing)
            Divider().frame(height: 14)
            Button("Aa") { onToggleCase() }
                .buttonStyle(ToggleChipStyle(active: state.caseSensitive))
            Button(".*") { onToggleRegex() }
                .buttonStyle(ToggleChipStyle(active: state.regex))
            Divider().frame(height: 14)
            Button(action: onPrev) {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.plain)
            Button(action: onNext) {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.plain)
            Button(action: onClose) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.secondary)
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(Color.black.opacity(0.6))
        .overlay(alignment: .bottom) { Divider().opacity(0.3) }
    }

    @ViewBuilder private var statusSlot: some View {
        if state.loading {
            ProgressView()
                .controlSize(.mini)
        } else {
            switch state.resultStatus {
            case .idle:
                Text("").font(.system(size: 11, design: .monospaced))
            case .noMatch:
                Text("No match")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color(red: 0.99, green: 0.65, blue: 0.65))
            case .results(let total, let current):
                Text("\(current) / \(total)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.secondary)
            }
        }
    }
}

private struct ToggleChipStyle: ButtonStyle {
    let active: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 10, design: .monospaced))
            .frame(width: 22, height: 22)
            .background(active ? Color(red: 0.07, green: 0.16, blue: 0.26) : .clear)
            .foregroundStyle(active ? Color(red: 0.4, green: 0.91, blue: 0.98)
                                    : Color.secondary)
            .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}
```

- [ ] **Step 2: Build, commit**

```
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'
git add Sources/Pane/PaneSearchOverlay.swift
git commit -m "feat(pane): search overlay UI"
```

---

### Task 18: `⌘F` shortcut + `binding_action("find")`

**Files:**
- Modify: `Sources/Shortcuts/ShortcutHandler.swift`
- Modify: `Sources/Terminal/TerminalSurface.swift`
- Modify: `Sources/Pane/PaneTreeView.swift`

- [ ] **Step 1: Expose `binding_action` on `TerminalSurface`**

```swift
@discardableResult
func sendBindingAction(_ name: String) -> Bool {
    guard let h = handle else { return false }
    return name.withCString { cstr in
        ghostty_surface_binding_action(h, cstr, UInt(strlen(cstr)))
    }
}
```

- [ ] **Step 2: Verify the binding name**

Open `ghostty/macos/Sources/Ghostty/Ghostty.Input.swift` and search for "find". Confirm the action name (likely `"find"` or `"find_open"`). Use whichever the upstream MenuShortcutManager uses for ⌘F.

```
grep -n find ghostty/macos/Sources/Ghostty/Ghostty.Input.swift
```

- [ ] **Step 3: Register `⌘F` in `ShortcutHandler`**

```swift
case .find:
    guard let pane = focusedPane(in: appModel) else { return false }
    pane.searchState.visible = true
    PaneTerminalRegistry.shared.view(for: pane.id)?.surface?.sendBindingAction("find")
    return true
```

Add a corresponding `Shortcut.find` enum case + key `"f"` with `[.command]` modifiers.

If `Pane.searchState` doesn't exist yet, add it as `lazy var searchState = PaneSearchState()`.

- [ ] **Step 4: Host the overlay in `PaneTreeView`**

```swift
.overlay(alignment: .top) {
    if pane.searchState.visible {
        PaneSearchOverlay(
            state: pane.searchState,
            onClose: { closeSearch(in: pane) },
            onNext:  { PaneTerminalRegistry.shared.view(for: pane.id)?.surface?.sendBindingAction("find_next") },
            onPrev:  { PaneTerminalRegistry.shared.view(for: pane.id)?.surface?.sendBindingAction("find_prev") },
            onQueryChanged: { q in submitQuery(q, in: pane) },
            onToggleCase:  { pane.searchState.caseSensitive.toggle() },
            onToggleRegex: { pane.searchState.regex.toggle() }
        )
        .transition(.nustoBar)
    }
}
.animation(.nustoBar, value: pane.searchState.visible)
```

`submitQuery(_:in:)` debounces 80ms and sets `loading = true` via a 100ms-armed timer (the spinner-debounce). `closeSearch(in:)` sends a "find_close"/clear binding and converts the current match to selection.

- [ ] **Step 5: Manual smoke**

1. ⌘F opens the bar with a fade+slide animation
2. Type "config" — bar shows results count
3. Long regex over a big scrollback shows the spinner
4. Esc closes; if a match was current, it stays as selection (⌘C copies it)
5. Verify keyboard-only: ↩ next, ⇧↩ prev, ⌘G next, ⇧⌘G prev

- [ ] **Step 6: Commit**

```
git add Sources/Shortcuts/ShortcutHandler.swift Sources/Terminal/TerminalSurface.swift \
        Sources/Pane/PaneTreeView.swift Sources/Pane/Pane.swift
git commit -m "feat(pane): ⌘F search overlay wired through ghostty binding action"
```

---

### Task 19: Subscribe to ghostty SEARCH_* actions

**Files:**
- Modify: `Sources/App/AppModel.swift`

- [ ] **Step 1: Register sinks in `AppModel.init`**

```swift
GhosttyActionDispatcher.shared.startSearchSink = { [weak self] paneId in
    self?.findPane(paneId)?.searchState.visible = true
}
GhosttyActionDispatcher.shared.endSearchSink = { [weak self] paneId in
    self?.findPane(paneId)?.searchState.visible = false
}
GhosttyActionDispatcher.shared.searchTotalSink = { [weak self] paneId, total in
    guard let s = self?.findPane(paneId)?.searchState else { return }
    if total == 0 {
        s.resultStatus = .noMatch
    } else {
        // current may not be known yet; default to 1; SEARCH_SELECTED will fix.
        if case .results(_, let cur) = s.resultStatus {
            s.resultStatus = .results(total: total, current: cur)
        } else {
            s.resultStatus = .results(total: total, current: 1)
        }
    }
    s.loading = false
}
GhosttyActionDispatcher.shared.searchSelectedSink = { [weak self] paneId, idx in
    guard let s = self?.findPane(paneId)?.searchState else { return }
    if case .results(let total, _) = s.resultStatus {
        s.resultStatus = .results(total: total, current: idx + 1) // 0→1-indexed
    }
}
```

`findPane(_:)` is a small helper that walks `workspaces` to return the `Pane` by id (mirror the existing `activateAndFocus(paneId:)` lookup).

- [ ] **Step 2: Commit**

```
git add Sources/App/AppModel.swift
git commit -m "feat(app): wire ghostty search progress events to PaneSearchState"
```

---

### Task 20: Esc closes search; current match becomes selection

**Files:**
- Modify: `Sources/Pane/PaneTreeView.swift` (closeSearch helper)

- [ ] **Step 1: Implement closeSearch**

```swift
private func closeSearch(in pane: Pane) {
    let state = pane.searchState
    state.visible = false
    if case .results = state.resultStatus {
        // Convert current match to selection; ghostty already has it as
        // search-current, we just tell it "stop searching, keep selection".
        PaneTerminalRegistry.shared.view(for: pane.id)?.surface?.sendBindingAction("find_close")
    } else {
        PaneTerminalRegistry.shared.view(for: pane.id)?.surface?.sendBindingAction("find_close")
    }
    state.resultStatus = .idle
    state.query = ""
    state.loading = false
}
```

If "find_close" isn't the right binding name, check `Ghostty.Input.swift` again; alternatives include `"find_dismiss"` or `"find_clear"`. The ghostty side keeps the surface selection alive across the action (this is the documented behaviour); our overlay just needs to dismiss without clearing.

- [ ] **Step 2: Manual smoke**

Type a query, navigate to a match with ↩, then Esc. ⌘C should copy that match to clipboard (it stayed selected on the surface).

- [ ] **Step 3: Commit**

```
git add Sources/Pane/PaneTreeView.swift
git commit -m "feat(pane): esc on search converts current match to selection"
```

---

## Phase 6 — Keyboard copy mode (Tasks 21–23)

### Task 21: `KEY_TABLE` dispatch + `Pane.copyModeActive`

**Files:**
- Modify: `Sources/Pane/Pane.swift`
- Modify: `Sources/App/AppModel.swift`

- [ ] **Step 1: Add field**

```swift
@Published var copyModeActive: Bool = false
```

- [ ] **Step 2: Wire sink**

```swift
GhosttyActionDispatcher.shared.keyTableSink = { [weak self] paneId, name in
    guard let pane = self?.findPane(paneId) else { return }
    // Empty name = default key table (normal terminal input). Anything
    // matching "copy" prefix = copy mode is active.
    pane.copyModeActive = name.lowercased().contains("copy")
}
```

- [ ] **Step 3: Commit**

```
git add Sources/Pane/Pane.swift Sources/App/AppModel.swift
git commit -m "feat(pane): track copy-mode active state from KEY_TABLE"
```

---

### Task 22: Border tint + COPY label overlay

**Files:**
- Create: `Sources/Pane/PaneCopyModeOverlay.swift`
- Modify: `Sources/Pane/PaneTreeView.swift`

- [ ] **Step 1: Create overlay**

```swift
// Sources/Pane/PaneCopyModeOverlay.swift
import SwiftUI

struct PaneCopyModeOverlay: View {
    var body: some View {
        ZStack(alignment: .topTrailing) {
            // 1px outer ring, amber, 25% alpha
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color(red: 0.96, green: 0.62, blue: 0.04).opacity(0.25),
                        lineWidth: 1)
            HStack(spacing: 4) {
                Image(systemName: "rectangle.dashed").font(.system(size: 10))
                Text("COPY")
            }
            .font(.system(size: 10, design: .monospaced).weight(.semibold))
            .tracking(1.8)
            .foregroundStyle(Color(red: 0.96, green: 0.62, blue: 0.04))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color(red: 0.96, green: 0.62, blue: 0.04).opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .padding(.top, 6)
            .padding(.trailing, 8)
        }
        .allowsHitTesting(false) // pass clicks through to the surface
    }
}
```

- [ ] **Step 2: Host in `PaneTreeView`**

```swift
.overlay {
    if pane.copyModeActive {
        PaneCopyModeOverlay()
            .transition(.opacity)
    }
}
.animation(.nustoBar, value: pane.copyModeActive)
```

- [ ] **Step 3: Build, manual smoke later (after Task 23 wires the shortcut)**

```
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'
git add Sources/Pane/PaneCopyModeOverlay.swift Sources/Pane/PaneTreeView.swift
git commit -m "feat(pane): copy mode visual overlay"
```

---

### Task 23: `⌘⇧J` shortcut for copy mode toggle

**Files:**
- Modify: `Sources/Shortcuts/ShortcutHandler.swift`

- [ ] **Step 1: Register**

```swift
case .toggleCopyMode:
    guard let pane = focusedPane(in: appModel) else { return false }
    PaneTerminalRegistry.shared.view(for: pane.id)?.surface?.sendBindingAction("toggle_copy_mode")
    return true
```

(Verify "toggle_copy_mode" against `Ghostty.Input.swift`.)

- [ ] **Step 2: Manual smoke**

1. ⌘⇧J → pane border turns amber, "COPY" label appears top-right
2. Press `j` → cursor moves down inside copy mode
3. Press `v` → starts selection; press more keys to extend; `y` → copies; `q`/Esc → exits
4. After exit, border returns to cyan/normal, label disappears with the shared transition

- [ ] **Step 3: Commit**

```
git add Sources/Shortcuts/ShortcutHandler.swift
git commit -m "feat(shortcuts): ⌘⇧J toggles copy mode via binding action"
```

---

## Phase 7 — Progress line (Tasks 24–26)

### Task 24: `PaneProgressState`

**Files:**
- Create: `Sources/Pane/PaneProgressState.swift`
- Test: `Tests/PaneTests/PaneProgressStateTests.swift` (new)

- [ ] **Step 1: Write failing test**

```swift
import XCTest
@testable import Nusto

final class PaneProgressStateTests: XCTestCase {
    func testApply_setProgressUpdatesFraction() {
        var s = PaneProgressState.idle
        s.apply(state: .setProgress, percent: 45)
        XCTAssertEqual(s.fraction, 0.45, accuracy: 0.001)
        XCTAssertEqual(s.kind, .running)
    }

    func testApply_removed_returnsToIdle() {
        var s = PaneProgressState(kind: .running, fraction: 0.4)
        s.apply(state: .removed, percent: 0)
        XCTAssertEqual(s.kind, .idle)
    }

    func testApply_errored_setsErrorKind() {
        var s = PaneProgressState.idle
        s.apply(state: .errored, percent: 30)
        XCTAssertEqual(s.kind, .error)
    }

    func testApply_indeterminate() {
        var s = PaneProgressState.idle
        s.apply(state: .indeterminate, percent: 0)
        XCTAssertEqual(s.kind, .indeterminate)
    }
}
```

- [ ] **Step 2: Implement**

```swift
// Sources/Pane/PaneProgressState.swift
import Foundation

struct PaneProgressState: Equatable {
    enum Kind: Equatable { case idle, running, indeterminate, error }
    var kind: Kind
    var fraction: Double  // 0...1, 0 when idle/indeterminate

    static let idle = PaneProgressState(kind: .idle, fraction: 0)

    enum Input: Equatable {
        case setProgress, removed, errored, indeterminate
    }

    mutating func apply(state: Input, percent: UInt8) {
        switch state {
        case .setProgress:
            kind = .running
            fraction = Double(min(percent, 100)) / 100.0
        case .removed:
            kind = .idle
            fraction = 0
        case .errored:
            kind = .error
            fraction = Double(min(percent, 100)) / 100.0
        case .indeterminate:
            kind = .indeterminate
            fraction = 0
        }
    }
}
```

- [ ] **Step 3: Run, commit**

```
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -destination 'platform=macOS' \
  -only-testing:'nustoTests/PaneProgressStateTests'
git add Sources/Pane/PaneProgressState.swift Tests/PaneTests/PaneProgressStateTests.swift
git commit -m "feat(pane): PaneProgressState"
```

---

### Task 25: `PaneProgressLine` SwiftUI view

**Files:**
- Create: `Sources/Pane/PaneProgressLine.swift`
- Modify: `Sources/Pane/PaneTreeView.swift`

- [ ] **Step 1: Create the view**

```swift
// Sources/Pane/PaneProgressLine.swift
import SwiftUI

struct PaneProgressLine: View {
    let state: PaneProgressState

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Color.clear
                if state.kind != .idle {
                    Capsule()
                        .fill(fillColor)
                        .frame(width: geo.size.width * widthFraction(for: geo))
                        .shadow(color: shadowColor, radius: 2, x: 0, y: 0)
                }
            }
        }
        .frame(height: 1.5)
        .animation(.nustoBar, value: state.fraction)
    }

    private func widthFraction(for geo: GeometryProxy) -> CGFloat {
        switch state.kind {
        case .idle: return 0
        case .running, .error: return state.fraction
        case .indeterminate: return 0.3 // animated separately if/when needed
        }
    }
    private var fillColor: Color {
        state.kind == .error ? Color(red: 0.94, green: 0.27, blue: 0.27)
                             : Color(red: 0.13, green: 0.83, blue: 0.93)
    }
    private var shadowColor: Color { fillColor.opacity(0.5) }
}
```

- [ ] **Step 2: Host above the footer**

```swift
VStack(spacing: 0) {
    GhosttyTerminalRepresentable(pane: pane)
    PaneProgressLine(state: pane.progressState)
    PaneFooterBar(pane: pane)
}
```

Add `@Published var progressState: PaneProgressState = .idle` to `Pane`.

- [ ] **Step 3: Wire dispatcher sink**

In `AppModel.init`:

```swift
GhosttyActionDispatcher.shared.progressSink = { [weak self] paneId, state, progress in
    guard let pane = self?.findPane(paneId) else { return }
    let input: PaneProgressState.Input = {
        switch state {
        case GHOSTTY_PROGRESS_STATE_SET:           return .setProgress
        case GHOSTTY_PROGRESS_STATE_REMOVE:        return .removed
        case GHOSTTY_PROGRESS_STATE_ERROR:         return .errored
        case GHOSTTY_PROGRESS_STATE_INDETERMINATE: return .indeterminate
        case GHOSTTY_PROGRESS_STATE_PAUSE:         return .removed // treat pause as no-progress
        default: return .removed
        }
    }()
    // ghostty's `progress` is int8_t (-1 = no progress reported); clamp.
    let percent = UInt8(max(0, min(100, Int(progress))))
    pane.progressState.apply(state: input, percent: percent)

    // 100% → fade to idle 800ms later
    if input == .setProgress && percent >= 100 {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            pane.progressState = .idle
        }
    }
}
```

(Verify exact `GHOSTTY_ACTION_PROGRESS_REPORT_STATE_*` constant names.)

- [ ] **Step 4: Manual smoke**

In a zsh pane:
```bash
for i in {0..100..10}; do printf "\033]9;4;1;%d\007" $i; sleep 0.2; done
```
Expected: cyan progress line growing left to right, fading 800ms after 100%.

- [ ] **Step 5: Commit**

```
git add Sources/Pane/PaneProgressLine.swift Sources/Pane/PaneTreeView.swift \
        Sources/Pane/Pane.swift Sources/App/AppModel.swift
git commit -m "feat(pane): OSC 9;4 progress line above footer"
```

---

## Phase 8 — Secure input (Tasks 26–27)

### Task 26: `SecureInputCoordinator` with refcount

**Files:**
- Create: `Sources/Terminal/SecureInputCoordinator.swift`
- Test: `Tests/TerminalTests/SecureInputCoordinatorTests.swift` (new)

The coordinator wraps `EnableSecureEventInput()` / `DisableSecureEventInput()` so multiple panes can share secure input without one releasing it under another. Tested by injecting a fake API.

- [ ] **Step 1: Write failing test**

```swift
// Tests/TerminalTests/SecureInputCoordinatorTests.swift
import XCTest
@testable import Nusto

final class SecureInputCoordinatorTests: XCTestCase {
    func testFirstAcquireEnables() {
        var enableCount = 0
        var disableCount = 0
        let c = SecureInputCoordinator(
            enable: { enableCount += 1 },
            disable: { disableCount += 1 }
        )
        c.acquire(paneId: UUID())
        XCTAssertEqual(enableCount, 1)
        XCTAssertEqual(disableCount, 0)
    }

    func testSecondAcquireDoesNotReEnable() {
        var enableCount = 0
        let c = SecureInputCoordinator(enable: { enableCount += 1 }, disable: {})
        c.acquire(paneId: UUID())
        c.acquire(paneId: UUID())
        XCTAssertEqual(enableCount, 1)
    }

    func testReleaseLastDisables() {
        var disableCount = 0
        let c = SecureInputCoordinator(enable: {}, disable: { disableCount += 1 })
        let a = UUID(); let b = UUID()
        c.acquire(paneId: a); c.acquire(paneId: b)
        c.release(paneId: a)
        XCTAssertEqual(disableCount, 0)
        c.release(paneId: b)
        XCTAssertEqual(disableCount, 1)
    }

    func testReleaseUnknownPaneIsNoop() {
        var disableCount = 0
        let c = SecureInputCoordinator(enable: {}, disable: { disableCount += 1 })
        c.release(paneId: UUID())
        XCTAssertEqual(disableCount, 0)
    }
}
```

- [ ] **Step 2: Implement**

```swift
// Sources/Terminal/SecureInputCoordinator.swift
import Foundation
import Carbon.HIToolbox

/// Refcounted EnableSecureEventInput wrapper. Multiple panes may request
/// secure input concurrently; we only call Enable on the first acquire and
/// Disable when the last pane releases. Test injection points let unit
/// tests verify counting without touching the real Carbon API.
final class SecureInputCoordinator {
    static let shared = SecureInputCoordinator()
    private var holders: Set<UUID> = []
    private let enable: () -> Void
    private let disable: () -> Void

    init(enable: @escaping () -> Void = { EnableSecureEventInput() },
         disable: @escaping () -> Void = { DisableSecureEventInput() }) {
        self.enable = enable
        self.disable = disable
    }

    func acquire(paneId: UUID) {
        let wasEmpty = holders.isEmpty
        holders.insert(paneId)
        if wasEmpty { enable() }
    }

    func release(paneId: UUID) {
        guard holders.contains(paneId) else { return }
        holders.remove(paneId)
        if holders.isEmpty { disable() }
    }

    /// Force-release all holders. Called on app teardown so secure input
    /// can never leak past nusto's lifetime.
    func releaseAll() {
        if !holders.isEmpty { disable() }
        holders.removeAll()
    }
}
```

- [ ] **Step 3: Run tests — expect PASS**

```
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -destination 'platform=macOS' \
  -only-testing:'nustoTests/SecureInputCoordinatorTests'
```

- [ ] **Step 4: Commit**

```
git add Sources/Terminal/SecureInputCoordinator.swift \
        Tests/TerminalTests/SecureInputCoordinatorTests.swift
git commit -m "feat(terminal): refcounted secure input coordinator"
```

---

### Task 27: Wire `SECURE_INPUT` dispatch + pane teardown release

**Files:**
- Modify: `Sources/App/AppModel.swift`
- Modify: `Sources/Pane/PaneTerminalRegistry.swift`

- [ ] **Step 1: Wire sink in `AppModel.init`**

```swift
GhosttyActionDispatcher.shared.secureInputSink = { paneId, enabled in
    if enabled {
        SecureInputCoordinator.shared.acquire(paneId: paneId)
    } else {
        SecureInputCoordinator.shared.release(paneId: paneId)
    }
}
```

- [ ] **Step 2: Release on pane teardown**

In `PaneTerminalRegistry.unregister(paneId:)` (or wherever a pane's lifecycle ends), append:

```swift
SecureInputCoordinator.shared.release(paneId: paneId)
```

In `AppDelegate.applicationWillTerminate(_:)`:

```swift
SecureInputCoordinator.shared.releaseAll()
```

- [ ] **Step 3: Manual smoke**

1. `sudo -k` to invalidate sudo cache
2. `sudo ls` — at the password prompt, expect macOS menu bar lock icon to appear
3. Type password + ⏎ — lock disappears
4. Open two panes, run `sudo ls` in both at the same time. Lock should appear when the first prompts and stay until both prompts are answered (or timed out)
5. Close one pane mid-prompt — lock should remain (other pane still holds)

- [ ] **Step 4: Commit**

```
git add Sources/App/AppModel.swift Sources/Pane/PaneTerminalRegistry.swift \
        Sources/App/AppDelegate.swift
git commit -m "feat(terminal): SECURE_INPUT enables system lock per refcount"
```

---

## Phase 9 — Keyboard scrolling + scrollbar (Tasks 28–29)

### Task 28: Verify keyboard scroll pass-through

**Files:** none (manual)

The spec said: nusto doesn't intercept scroll keys; ghostty handles them through the user's `~/.config/ghostty/config`. Confirm the existing `keyDown` path in `GhosttyTerminalView` doesn't filter scroll-related keycodes before they reach `surface.sendKey`.

- [ ] **Step 1: Add a keybind to the test config**

Append to `~/.config/ghostty/config`:
```
keybind = shift+page_up=scroll_page_up
keybind = shift+page_down=scroll_page_down
keybind = shift+home=scroll_to_top
keybind = shift+end=scroll_to_bottom
```

- [ ] **Step 2: Smoke**

1. Open a pane, run `seq 1 1000`
2. ⇧PageUp / ⇧PageDown — viewport scrolls one page each direction
3. ⇧Home / ⇧End — viewport scrolls to top / bottom

If pass-through doesn't work, the path is `keyDown` → `interpretKeyEvents` → `passthroughText` → `surface.sendKey`. Verify the function key suppression in `passthroughText(_:)` doesn't strip ⇧Home/⇧End: those are keycodes, not characters, so the existing logic should already pass them through.

- [ ] **Step 3: No commit needed** (verification only)

---

### Task 29: `PaneScrollbarOverlay` fade scrollbar

**Files:**
- Create: `Sources/Pane/PaneScrollbarOverlay.swift`
- Modify: `Sources/Terminal/TerminalSurface.swift` (viewport state shadow)
- Modify: `Sources/Pane/PaneTreeView.swift`

The C header lacks a viewport accessor. We shadow it in `TerminalSurface` from `mouse_scroll` deltas and `set_size` reflows. Approximate but sufficient for fade behaviour.

- [ ] **Step 1: Add viewport shadow to `TerminalSurface`**

```swift
@MainActor @Published private(set) var viewportFraction: Double = 1.0  // 0=top, 1=bottom
@MainActor @Published private(set) var viewportVisibleRatio: Double = 1.0  // 0..1, slider height
@MainActor @Published private(set) var scrolledRecently: Bool = false

private var lastScrollAt: Date?

private func noteScrollEvent() {
    lastScrollAt = Date()
    scrolledRecently = true
    Task { @MainActor in
        try? await Task.sleep(for: .seconds(1.2))
        if let t = lastScrollAt, Date().timeIntervalSince(t) >= 1.2 {
            scrolledRecently = false
        }
    }
}
```

In `sendMouseScroll(...)`, call `noteScrollEvent()`. Add a tiny accessor that recomputes `viewportFraction` from the cumulative delta vs total scrollback (the surface keeps it; if not exposed, leave fraction at 0.5 for v1 — the slider still fades correctly, just with imperfect position).

- [ ] **Step 2: Create overlay**

```swift
// Sources/Pane/PaneScrollbarOverlay.swift
import SwiftUI

struct PaneScrollbarOverlay: View {
    @ObservedObject var surface: TerminalSurface

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                Spacer().frame(height: geo.size.height * surface.viewportFraction)
                Capsule()
                    .fill(Color(red: 0.13, green: 0.83, blue: 0.93).opacity(0.30))
                    .frame(width: 4, height: max(20, geo.size.height * surface.viewportVisibleRatio))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .opacity(surface.scrolledRecently ? 1 : 0)
            .animation(.nustoBar, value: surface.scrolledRecently)
        }
        .allowsHitTesting(false)
        .frame(width: 8)
    }
}
```

- [ ] **Step 3: Host in PaneTreeView**

```swift
.overlay(alignment: .trailing) {
    if let surface = PaneTerminalRegistry.shared.view(for: pane.id)?.surface {
        PaneScrollbarOverlay(surface: surface)
    }
}
```

If `TerminalSurface` isn't `ObservableObject` today, mark it: `final class TerminalSurface: ObservableObject`. Add `import Combine`.

- [ ] **Step 4: Manual smoke**

1. Open a pane, run `seq 1 5000`
2. Scroll up with the trackpad. Expect a thin cyan slider on the right edge to fade in
3. Stop scrolling. ~1.2s later, slider fades out
4. ⇧PageUp / ⇧PageDown — same fade behavior

- [ ] **Step 5: Commit**

```
git add Sources/Pane/PaneScrollbarOverlay.swift \
        Sources/Terminal/TerminalSurface.swift \
        Sources/Pane/PaneTreeView.swift
git commit -m "feat(pane): macOS-style fade scrollbar overlay"
```

---

## Phase 10 — IME anchor (Task 30)

### Task 30: Replace `firstRect` placeholder with real cursor position

**Files:**
- Modify: `Sources/Terminal/GhosttyTerminalView.swift`

- [ ] **Step 1: Replace the existing `firstRect(forCharacterRange:actualRange:)`**

```swift
func firstRect(forCharacterRange range: NSRange,
               actualRange: NSRangePointer?) -> NSRect {
    guard let window, let surface = surface, let h = surface.handle else {
        return .zero
    }
    var x: Double = 0, y: Double = 0, w: Double = 0, hgt: Double = 0
    ghostty_surface_ime_point(h, &x, &y, &w, &hgt)
    // ghostty returns view-coordinate, top-left origin (matches isFlipped).
    // Translate the bottom edge of the cell rect (so the candidate window
    // anchors *under* the cursor, not over it).
    let inView = NSRect(x: CGFloat(x),
                        y: CGFloat(y + hgt),
                        width: CGFloat(w),
                        height: 0)
    let inWindow = convert(inView, to: nil)
    return window.convertToScreen(inWindow)
}
```

- [ ] **Step 2: Manual smoke**

1. Switch to a Chinese / Japanese IME (System Settings → Keyboard → Input Sources)
2. Open a claude pane. Click into the prompt
3. Type `nihao` (or your IME equivalent). Expect candidate window to appear immediately under the typed character, not at the bottom-left corner
4. Move the cursor with arrow keys; type again; candidate window follows

- [ ] **Step 3: Commit**

```
git add Sources/Terminal/GhosttyTerminalView.swift
git commit -m "fix(terminal): IME candidate window follows real cursor position"
```

---

## Phase 11 — Click-count selection (Task 31)

### Task 31: Double-click word, triple-click line

**Files:**
- Modify: `Sources/Terminal/GhosttyTerminalView.swift`

- [ ] **Step 1: Update `mouseDown(with:)`**

Locate the existing `mouseDown` handler and add the click-count branch *before* the existing `forwardMouseButton(...)` call:

```swift
override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    onMouseDown?()

    // Double / triple click → ghostty's word/line selection. Single click
    // continues through to the existing button-forward path so the cursor
    // moves and any drag-select starts cleanly.
    switch event.clickCount {
    case 2:
        surface?.sendBindingAction("select_word")
        return
    case 3:
        surface?.sendBindingAction("select_line")
        return
    default:
        break
    }

    forwardMouseButton(event: event,
                       state: GHOSTTY_MOUSE_PRESS,
                       button: GHOSTTY_MOUSE_LEFT)
}
```

(Verify "select_word" / "select_line" against `Ghostty.Input.swift`; alternatives include `"select_word_at_cursor"` etc.)

- [ ] **Step 2: Manual smoke**

1. Run `cat Sources/Terminal/GhosttyTerminalView.swift` in a pane
2. Double-click on `forwardMouseButton` → it gets selected
3. Triple-click on a line → entire line gets selected

- [ ] **Step 3: Commit**

```
git add Sources/Terminal/GhosttyTerminalView.swift
git commit -m "feat(terminal): double-click word / triple-click line selection"
```

---

## Phase 12 — Selection drag-out (Tasks 32–33)

### Task 32: `PaneTextDragSource` (NSDraggingSource)

**Files:**
- Create: `Sources/Terminal/PaneTextDragSource.swift`

- [ ] **Step 1: Create the source class**

```swift
// Sources/Terminal/PaneTextDragSource.swift
import AppKit

/// Owns the drag session that begins when the user mouses-down on a
/// non-empty terminal selection and drags. Carries the selection as
/// plain text and as a Finder-droppable .txt file promise.
final class PaneTextDragSource: NSObject, NSDraggingSource,
                                @preconcurrency NSFilePromiseProviderDelegate {
    let selectionText: String

    init(selectionText: String) {
        self.selectionText = selectionText
    }

    func draggingSession(_ session: NSDraggingSession,
                        sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider,
                             fileNameForType fileType: String) -> String {
        "nusto-selection-\(Int(Date().timeIntervalSince1970)).txt"
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider,
                             writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        do {
            try selectionText.data(using: .utf8)?.write(to: url)
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }

    /// Build the dragging item carrying both representations.
    func makeDraggingItem(at origin: NSPoint) -> NSDraggingItem {
        let pb = NSPasteboardItem()
        pb.setString(selectionText, forType: .string)
        let item = NSDraggingItem(pasteboardWriter: pb)
        // Position a small drag image at the click point.
        item.setDraggingFrame(NSRect(origin: origin, size: NSSize(width: 0, height: 0)),
                              contents: NSImage())
        return item
    }
}
```

- [ ] **Step 2: Build, commit**

```
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'
git add Sources/Terminal/PaneTextDragSource.swift
git commit -m "feat(terminal): PaneTextDragSource for selection drag-out"
```

---

### Task 33: Begin drag in `mouseDragged`

**Files:**
- Modify: `Sources/Terminal/GhosttyTerminalView.swift`

- [ ] **Step 1: Add drag-start detection**

```swift
private var dragMouseDownPoint: NSPoint?
private var dragSession: PaneTextDragSource?

override func mouseDown(with event: NSEvent) {
    // ... existing handling ...
    dragMouseDownPoint = convert(event.locationInWindow, from: nil)
}

override func mouseDragged(with event: NSEvent) {
    let here = convert(event.locationInWindow, from: nil)
    if dragSession == nil,
       let down = dragMouseDownPoint,
       (hypot(here.x - down.x, here.y - down.y) > 4),
       let sel = surface?.readSelection(),
       !sel.isEmpty {
        let session = PaneTextDragSource(selectionText: sel)
        dragSession = session
        let item = session.makeDraggingItem(at: down)
        beginDraggingSession(with: [item], event: event, source: session)
        return
    }
    // Fall through to ghostty's existing drag-select for non-drag-out path.
    forwardMousePos(event: event)
}

override func mouseUp(with event: NSEvent) {
    forwardMouseButton(event: event,
                       state: GHOSTTY_MOUSE_RELEASE,
                       button: GHOSTTY_MOUSE_LEFT)
    dragMouseDownPoint = nil
    dragSession = nil
}
```

- [ ] **Step 2: Avoid drag→drop self-paste**

In `performDragOperation(_:)`, early-return if `sender.draggingSource as? PaneTextDragSource != nil`:

```swift
override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    if sender.draggingSource is PaneTextDragSource {
        return false  // dragging our own selection out and back in: ignore
    }
    // ... existing impl ...
}
```

- [ ] **Step 3: Manual smoke**

1. In a claude pane, select a line of text by drag
2. Press and hold over the selection, then drag out of the pane
3. Drop on Finder → expect a `nusto-selection-*.txt` file
4. Drop on Slack/Discord/Mail → expect the text to be inserted
5. Try dragging selection from one pane to another in the same window — selection should NOT auto-paste back into the source pane

- [ ] **Step 4: Commit**

```
git add Sources/Terminal/GhosttyTerminalView.swift
git commit -m "feat(terminal): selection drag-out with text + file promise"
```

---

## Phase 13 — End-to-end verification (Task 34)

### Task 34: Full smoke run

**Files:** none

- [ ] **Step 1: Run the full test suite**

```
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'
```
Expected: all tests pass, including pre-existing ones (no regressions).

- [ ] **Step 2: Walk every in-scope feature once in a real session**

Use `docs/smoke-test.md` as the starting point and add the following checks:

1. Claude pane busy → loading; idle + focused → clean; idle + unfocused → red dot; backgrounded + idle → red dot + notification (Phase 2)
2. Codex pane same as above (Phase 2 / Codex busy)
3. `echo -e "\033]9;done\007"` from a plain shell while backgrounded → notification (Phase 2)
4. Click any URL with ⌘ → opens in browser; ⌘+hover → cursor changes (Phase 3)
5. Run `bash -c "exit 0"` then `bash -c "exit 1"` then ⌃C a long-running command → grey/red exited bars; RESTART respawns (Phase 4)
6. ⌘F search: type, navigate, esc with selection preserved (Phase 5)
7. ⌘⇧J → amber border + COPY label; h/j/k/l/v/y inside copy mode (Phase 6)
8. OSC 9;4 progress loop produces a fading line (Phase 7)
9. `sudo ls` shows the macOS lock; releases on enter; concurrent panes refcount correctly (Phase 8)
10. ⇧PageUp / ⇧PageDown scroll keyboard; trackpad scroll fades scrollbar (Phase 9)
11. Chinese IME candidate window appears under the cursor (Phase 10)
12. Double-click selects word, triple-click selects line (Phase 11)
13. Drag a selection to Finder / Slack — works; drag back into source pane — does not auto-paste (Phase 12)

- [ ] **Step 3: Update `docs/smoke-test.md`** with any new manual cases worth recording for future regressions

- [ ] **Step 4: Final commit**

```
git add docs/smoke-test.md
git commit -m "docs: extend smoke test with ghostty integration coverage"
```

---

## Self-review checklist (post-plan)

- [ ] Every spec section has at least one task
- [ ] No "TBD" / "TODO" / "implement later"
- [ ] Code blocks present in every implementation step
- [ ] Test commands include exact `-only-testing` filters
- [ ] File paths are absolute relative to repo root
- [ ] Type names consistent across phases (`PaneSearchState`, `GhosttyActionEvent`, etc.)
- [ ] Each commit boundary leaves the build green

## Open implementation questions (carry from spec)

1. **`ghostty_surface_binding_action` constant names** — verify `"find"`, `"find_next"`, `"find_prev"`, `"find_close"`, `"toggle_copy_mode"`, `"select_word"`, `"select_line"` against `ghostty/macos/Sources/Ghostty/Ghostty.Input.swift`. Adjust the action strings in Tasks 18, 19, 20, 23, 31.
2. **Mouse shape enum names** — verify `GHOSTTY_MOUSE_SHAPE_TEXT` etc. via `grep -n MOUSE_SHAPE_ ghostty/include/ghostty.h`.
3. **Progress state enum names** — same for `GHOSTTY_ACTION_PROGRESS_REPORT_STATE_*`.
4. **Codex turn-end signal** — confirm assistant message JSON shape; if absent, parser needs `.turnEnded(turnId)` event.
5. **Viewport position accessor** — slider position in Phase 9 is approximate; if exact tracking matters, extend libghostty C header in a separate change.
