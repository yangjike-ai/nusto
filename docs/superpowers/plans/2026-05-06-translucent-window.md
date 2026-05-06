# Translucent Window Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the fake transparency stack with a real one (Ghostty parity) and unify the effect across the entire window — terminal cells, sidebar, gutters, chrome — so dragging the existing Window Opacity / Background Blur sliders actually shows desktop pixels through a real frosted-glass blur. Eliminates the gray hairline border as a side effect.

**Architecture:** The window itself becomes genuinely transparent (`isOpaque = false`, near-clear `backgroundColor`). Desktop blur is set at the window level via the private `CGSSetWindowBackgroundBlurRadius` API (the same call Ghostty / Terminal.app / iTerm2 use). Content-side "opacity" is a single SwiftUI `Color.black.opacity(1 - windowOpacity)` tint behind the content tree. All call sites read from one source of truth: `BackgroundController`.

**Tech Stack:** Swift 5.10, AppKit (`NSWindow`, `NSView`), SwiftUI, Combine, XCTest. Private CoreGraphics `CGSSetWindowBackgroundBlurRadius` linked via `@_silgen_name`.

---

## File map

**New:**
- `Sources/Window/WindowBackgroundBlur.swift` — private CGS API wrapper
- `Tests/AppTests/WindowBackgroundBlurTests.swift`
- `Tests/AppTests/BackgroundControllerTests.swift`

**Modified:**
- `Sources/Settings/SettingsModel.swift` — drop `sidebarInheritsBackground`, blur 0…80, defaults 0.75/24
- `Sources/Window/BackgroundController.swift` — drop sidebar derivatives
- `Sources/Window/BackgroundView.swift` — rewrite as SwiftUI tint
- `Sources/Window/MainWindowController.swift` — `isOpaque=false`, CGS subscription, drop `blurRadius:` arg
- `Sources/Terminal/GhosttyTerminalView.swift` — add `applyWindowOpacity(_:)`
- `Sources/Terminal/TerminalPane.swift` — `@EnvironmentObject bgController`
- `Sources/App/ContentView.swift` — pane container background follows opacity
- `Sources/Sidebar/SidebarShell.swift` — drop nested `BackgroundView`, fixed tints
- `Sources/Settings/UI/AppearancePane.swift` — remove `inheritsCard`, blur slider 0…80
- `Tests/SettingsTests/SettingsModelTests.swift` — update for new defaults / clamp
- `docs/smoke-test.md` — visual smoke test additions

---

## Task 1: Update SettingsModel — drop `sidebarInheritsBackground`, expand blur range, new defaults

**Files:**
- Modify: `Sources/Settings/SettingsModel.swift:148-209`
- Modify: `Tests/SettingsTests/SettingsModelTests.swift:21-53`

- [ ] **Step 1: Update existing tests to expected new values (RED)**

In `Tests/SettingsTests/SettingsModelTests.swift`, replace `testDefaultSettings_hasReasonableValues` and `testBackgroundBlur_clampsTo0_40`:

```swift
func testDefaultSettings_hasReasonableValues() {
    let s = SettingsModel.defaults
    XCTAssertEqual(s.appearance.windowOpacity, 0.75, accuracy: 0.001)
    XCTAssertEqual(s.appearance.backgroundBlur, 24)
    XCTAssertFalse(s.appearance.reduceMotion)
}

func testBackgroundBlur_clampsTo0_80() {
    var s = SettingsModel.defaults
    s.appearance.backgroundBlur = 100
    XCTAssertEqual(s.appearance.backgroundBlur, 80)
    s.appearance.backgroundBlur = -5
    XCTAssertEqual(s.appearance.backgroundBlur, 0)
}
```

Also add a new test verifying older settings JSON with `sidebarInheritsBackground` still decodes (the field is now ignored):

```swift
func testSettings_decodesOlderFileWithSidebarInheritsBackground() throws {
    let json = """
    {
      "appearance" : {
        "backgroundBlur" : 20,
        "reduceMotion" : false,
        "sidebarInheritsBackground" : true,
        "windowOpacity" : 0.78
      },
      "atlas" : {
        "customPathExtensions" : ["md", "markdown"],
        "customPaths" : [],
        "enabledSources" : {},
        "rememberedWorkspaceCwds" : []
      },
      "remote" : {
        "enabled" : false,
        "show" : false,
        "serverBaseURL" : "http://localhost:3000",
        "deviceLabel" : "Test Mac",
        "macDeviceId" : null,
        "macAccessToken" : null
      },
      "quota" : {
        "showInTitlebar" : true
      }
    }
    """.data(using: .utf8)!

    let decoded = try JSONDecoder().decode(SettingsModel.self, from: json)
    XCTAssertEqual(decoded.appearance.windowOpacity, 0.78, accuracy: 0.001)
    XCTAssertEqual(decoded.appearance.backgroundBlur, 20)
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run:
```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/SettingsModelTests/testDefaultSettings_hasReasonableValues \
  -only-testing:nustoTests/SettingsModelTests/testBackgroundBlur_clampsTo0_80 \
  -only-testing:nustoTests/SettingsModelTests/testSettings_decodesOlderFileWithSidebarInheritsBackground \
  -destination 'platform=macOS'
```
Expected: FAIL — `testDefaultSettings_hasReasonableValues` fails on opacity/blur values, `testBackgroundBlur_clampsTo0_80` fails on the upper clamp, the new decode test still passes (since current code reads `sidebarInheritsBackground` as required). Two failures.

- [ ] **Step 3: Modify `SettingsModel.swift` Appearance struct**

Replace lines 148–209 of `Sources/Settings/SettingsModel.swift`:

```swift
struct Appearance: Codable, Equatable {
    private var _windowOpacity: Double
    private var _backgroundBlur: Int
    var reduceMotion: Bool

    var windowOpacity: Double {
        get { _windowOpacity }
        set { _windowOpacity = max(0, min(1, newValue)) }
    }

    var backgroundBlur: Int {
        get { _backgroundBlur }
        set { _backgroundBlur = max(0, min(80, newValue)) }
    }

    static let defaults = Appearance(
        _windowOpacity: 0.75,
        _backgroundBlur: 24,
        reduceMotion: false
    )

    init(
        _windowOpacity: Double = 0.75,
        _backgroundBlur: Int = 24,
        reduceMotion: Bool = false
    ) {
        self._windowOpacity = max(0, min(1, _windowOpacity))
        self._backgroundBlur = max(0, min(80, _backgroundBlur))
        self.reduceMotion = reduceMotion
    }

    enum CodingKeys: String, CodingKey {
        case windowOpacity, backgroundBlur, reduceMotion
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let opacity = try c.decode(Double.self, forKey: .windowOpacity)
        let blur = try c.decode(Int.self, forKey: .backgroundBlur)
        let reduceMo = try c.decode(Bool.self, forKey: .reduceMotion)
        self.init(
            _windowOpacity: opacity,
            _backgroundBlur: blur,
            reduceMotion: reduceMo
        )
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(windowOpacity, forKey: .windowOpacity)
        try c.encode(backgroundBlur, forKey: .backgroundBlur)
        try c.encode(reduceMotion, forKey: .reduceMotion)
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run:
```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/SettingsModelTests \
  -destination 'platform=macOS'
```
Expected: all `SettingsModelTests` PASS. Other tests will fail to compile because they reference `sidebarInheritsBackground` — that's intentional and will be fixed in subsequent tasks.

- [ ] **Step 5: Commit**

```bash
git add Sources/Settings/SettingsModel.swift Tests/SettingsTests/SettingsModelTests.swift
git commit -m "settings: drop sidebarInheritsBackground, blur 0..80, default opacity 0.75 / blur 24"
```

---

## Task 2: Simplify BackgroundController — remove sidebar derivatives

**Files:**
- Create: `Tests/AppTests/BackgroundControllerTests.swift`
- Modify: `Sources/Window/BackgroundController.swift`

- [ ] **Step 1: Write failing tests for the simplified controller (RED)**

Create `Tests/AppTests/BackgroundControllerTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
// Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import XCTest
@testable import Nusto

final class BackgroundControllerTests: XCTestCase {
    @MainActor
    func testInit_pullsFromSettings() {
        var settings = SettingsModel.defaults
        settings.appearance.windowOpacity = 0.42
        settings.appearance.backgroundBlur = 33
        let bg = BackgroundController(settings: settings)
        XCTAssertEqual(bg.windowOpacity, 0.42, accuracy: 0.001)
        XCTAssertEqual(bg.blurRadius, 33)
    }

    @MainActor
    func testApplySettings_updatesPublishedValues() {
        let bg = BackgroundController(settings: .defaults)
        var newAppearance = SettingsModel.defaults.appearance
        newAppearance.windowOpacity = 0.10
        newAppearance.backgroundBlur = 55
        bg.applySettings(newAppearance)
        XCTAssertEqual(bg.windowOpacity, 0.10, accuracy: 0.001)
        XCTAssertEqual(bg.blurRadius, 55)
    }
}
```

- [ ] **Step 2: Run tests to verify failure (compile error or wrong values)**

Run:
```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/BackgroundControllerTests \
  -destination 'platform=macOS'
```
Expected: passes already on default branch (init pulls from settings, applySettings works), but the goal of the test file is also to lock in the simplified surface. Then proceed to remove the sidebar APIs.

- [ ] **Step 3: Replace `BackgroundController.swift` body**

Replace `Sources/Window/BackgroundController.swift:21-40` with:

```swift
@MainActor
final class BackgroundController: ObservableObject {
    @Published var windowOpacity: Double
    @Published var blurRadius: Int

    init(settings: SettingsModel) {
        self.windowOpacity = settings.appearance.windowOpacity
        self.blurRadius = settings.appearance.backgroundBlur
    }

    func applySettings(_ a: SettingsModel.Appearance) {
        windowOpacity = a.windowOpacity
        blurRadius = a.backgroundBlur
    }
}
```

(Drops `sidebarInherits`, `sidebarOpacity`, `sidebarBlur`, and the unused `cancellables` set.)

- [ ] **Step 4: Verify tests pass**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/BackgroundControllerTests \
  -destination 'platform=macOS'
```
Expected: PASS. The build for the rest of the app will still fail temporarily (call sites in `BackgroundView`, `SidebarShell`, `AppearancePane` reference the removed APIs) — those are fixed in following tasks.

- [ ] **Step 5: Commit**

```bash
git add Tests/AppTests/BackgroundControllerTests.swift Sources/Window/BackgroundController.swift
git commit -m "window: simplify BackgroundController to {windowOpacity, blurRadius}"
```

---

## Task 3: Add `WindowBackgroundBlur` — private CGS API wrapper

**Files:**
- Create: `Sources/Window/WindowBackgroundBlur.swift`
- Create: `Tests/AppTests/WindowBackgroundBlurTests.swift`

- [ ] **Step 1: Write failing test (RED)**

Create `Tests/AppTests/WindowBackgroundBlurTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
// Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import XCTest
import AppKit
@testable import Nusto

final class WindowBackgroundBlurTests: XCTestCase {
    @MainActor
    func testApply_offScreenWindow_doesNotCrash() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: true   // defer so windowNumber stays <= 0
        )
        // No assertion — calling apply on an off-screen window must be a safe no-op.
        WindowBackgroundBlur.apply(to: window, radius: 30)
    }

    @MainActor
    func testApply_onScreenWindow_returns() {
        // We cannot assert the actual blur was applied (private API has no
        // public read-back). We only assert the call returns and does not
        // crash for an on-screen window.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.orderFront(nil)
        defer { window.close() }
        WindowBackgroundBlur.apply(to: window, radius: 20)
        WindowBackgroundBlur.apply(to: window, radius: 0)   // turning off
        WindowBackgroundBlur.apply(to: window, radius: 999) // clamps to 80 internally
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run:
```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/WindowBackgroundBlurTests \
  -destination 'platform=macOS'
```
Expected: FAIL — compile error "Cannot find 'WindowBackgroundBlur' in scope".

- [ ] **Step 3: Implement `WindowBackgroundBlur.swift`**

Create `Sources/Window/WindowBackgroundBlur.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
// Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import AppKit

private typealias CGSConnectionID = Int32

@_silgen_name("CGSDefaultConnectionForThread")
private func CGSDefaultConnectionForThread() -> CGSConnectionID

@_silgen_name("CGSSetWindowBackgroundBlurRadius")
private func CGSSetWindowBackgroundBlurRadius(
    _ con: CGSConnectionID,
    _ wnum: Int,
    _ radius: Int32
) -> Int32

/// Wrapper around the private CoreGraphics window-server call that every
/// macOS terminal (Terminal.app, iTerm2, Ghostty) uses to request real
/// frosted-glass blur of the desktop pixels behind a window. Public AppKit
/// has no equivalent; `NSVisualEffectView` is layer-local and cannot blur
/// what is behind the window.
///
/// Failure mode is benign: if the symbol or call ever stops working, the
/// content tint still renders correctly — only the blur disappears.
enum WindowBackgroundBlur {
    /// Applies the desktop-blur radius to `window`. Safe to call when the
    /// window is not yet on screen (`windowNumber <= 0`); the call is
    /// short-circuited and the caller is expected to re-apply once the
    /// window becomes key.
    static func apply(to window: NSWindow, radius: Int) {
        guard window.windowNumber > 0 else { return }
        let conn = CGSDefaultConnectionForThread()
        let clamped = Int32(max(0, min(80, radius)))
        let result = CGSSetWindowBackgroundBlurRadius(conn, window.windowNumber, clamped)
        if result != 0 {
            NSLog("nusto: CGSSetWindowBackgroundBlurRadius returned \(result)")
        }
    }
}
```

- [ ] **Step 4: Run test to verify pass**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/WindowBackgroundBlurTests \
  -destination 'platform=macOS'
```
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/Window/WindowBackgroundBlur.swift Tests/AppTests/WindowBackgroundBlurTests.swift
git commit -m "window: add WindowBackgroundBlur (private CGS desktop-blur wrapper)"
```

---

## Task 4: Rewrite `BackgroundView` as SwiftUI tint

**Files:**
- Modify: `Sources/Window/BackgroundView.swift`

This view has no dedicated unit test — it's a visual SwiftUI primitive verified by the smoke test. The change is small and direct.

- [ ] **Step 1: Replace the file body**

Replace the entire contents of `Sources/Window/BackgroundView.swift` (after the license header) with:

```swift
import SwiftUI

/// Single tint rectangle that sits behind all window content. Combined
/// with the genuinely-transparent NSWindow, this gives the user-controlled
/// "opacity" — high opacity = nearly opaque black overlay, low opacity =
/// desktop pixels show through. Blur is set at the window level (see
/// `WindowBackgroundBlur`), not here.
struct BackgroundView: View {
    /// User's "Window opacity" setting. 1 = fully opaque tint, 0 = fully
    /// transparent (only the desktop is visible).
    let opacity: Double

    var body: some View {
        Color.black
            .opacity(1.0 - opacity)
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}
```

- [ ] **Step 2: Verify the file compiles in isolation**

Run:
```bash
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' 2>&1 | grep -E "BackgroundView|error:" | head -20
```
Expected: no errors mentioning `BackgroundView`. `MainWindowController.swift` and `SidebarShell.swift` will still error because they pass `blurRadius:` — fixed in the next tasks.

- [ ] **Step 3: Commit**

```bash
git add Sources/Window/BackgroundView.swift
git commit -m "window: rewrite BackgroundView as SwiftUI tint (no NSVisualEffect, no CIFilter)"
```

---

## Task 5: Wire `MainWindowController` — `isOpaque=false`, CGS subscription, `windowDidBecomeKey`

**Files:**
- Modify: `Sources/Window/MainWindowController.swift:32-74,100-125`

- [ ] **Step 1: Replace the window construction block (lines 40–66)**

In `Sources/Window/MainWindowController.swift`, replace:

```swift
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        // Opaque window with the nusto base color as fallback. Without this,
        // the title bar area shows through to the desktop / windows behind
        // (because titlebarAppearsTransparent + fullSizeContentView remove
        // AppKit's standard chrome and the only thing covering it is the
        // BackgroundView NSVisualEffectView at user-controlled alpha < 1).
        window.isOpaque = true
        window.backgroundColor = NSColor(red: 10/255, green: 10/255, blue: 15/255, alpha: 1.0)
```

with:

```swift
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        // Genuinely transparent window. The .white * 0.001 backgroundColor
        // (not .clear) replicates Terminal.app and Ghostty's hairline so
        // window shadows render correctly. Real frosted-glass blur of the
        // desktop is applied via WindowBackgroundBlur (private CGS API).
        window.isOpaque = false
        window.backgroundColor = NSColor.white.withAlphaComponent(0.001)
```

- [ ] **Step 2: Add a `Combine` import and a stored cancellable for the blur subscription**

At the top of the file, just after `import SwiftUI`, ensure `import Combine` is present (it already is at line 18 — verify).

Then, add a stored property to the class. Insert after the `titlebarDoubleClickMonitor` declaration (around line 32):

```swift
    private var blurCancellable: AnyCancellable?
```

- [ ] **Step 3: Apply blur once at init, and subscribe to live updates**

In the `init(...)` method, after `super.init(window: window)` and `window.delegate = self` (around line 71), add:

```swift
        // Apply once immediately (no-op if window not yet on screen).
        WindowBackgroundBlur.apply(to: window, radius: bgController.blurRadius)
        // Re-apply whenever the user changes the slider. Match the
        // titlebarModelCancellable pattern below: hop to main inside the
        // sink rather than relying on Published's emit thread.
        blurCancellable = bgController.$blurRadius
            .removeDuplicates()
            .sink { [weak window] radius in
                DispatchQueue.main.async {
                    guard let window else { return }
                    WindowBackgroundBlur.apply(to: window, radius: radius)
                }
            }
```

- [ ] **Step 4: Re-apply blur when window becomes key (cold-start safety)**

Add this `NSWindowDelegate` callback. Insert after the existing `windowShouldZoom(_:toFrame:)` method (around line 86):

```swift
    /// CGS apply at init time is a no-op until the window has a real
    /// windowNumber. Re-apply once the window is actually on screen.
    nonisolated func windowDidBecomeKey(_ notification: Notification) {
        Task { @MainActor in
            guard let window = self.window else { return }
            WindowBackgroundBlur.apply(to: window, radius: self.bgController.blurRadius)
        }
    }
```

- [ ] **Step 5: Drop the `blurRadius:` parameter from the `BackgroundView` call site**

In the `WindowRootView.body` (around line 109–124), change:

```swift
            BackgroundView(opacity: bgController.windowOpacity,
                           blurRadius: bgController.blurRadius)
```

to:

```swift
            BackgroundView(opacity: bgController.windowOpacity)
```

- [ ] **Step 6: Build and run existing window tests**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/MainWindowControllerTests \
  -destination 'platform=macOS'
```
Expected: PASS. The two existing titlebar-accessory tests should be unaffected.

- [ ] **Step 7: Commit**

```bash
git add Sources/Window/MainWindowController.swift
git commit -m "window: make NSWindow truly transparent + subscribe to blur slider"
```

---

## Task 6: GhosttyTerminalView — `applyWindowOpacity(_:)`

**Files:**
- Modify: `Sources/Terminal/GhosttyTerminalView.swift:72-80`

- [ ] **Step 1: Add the `applyWindowOpacity` method**

In `Sources/Terminal/GhosttyTerminalView.swift`, add a new method after the `init()` (around line 80, before the `@available(*, unavailable) required init?(coder:)`):

```swift
    /// Updates the layer's background tint to follow the user's window
    /// opacity setting. Called by `TerminalPane.updateNSView` whenever
    /// `BackgroundController.windowOpacity` changes. The init-time default
    /// is fully opaque black, which renders identically to the previous
    /// behavior on first paint.
    func applyWindowOpacity(_ opacity: Double) {
        let alpha = max(0.0, min(1.0, 1.0 - opacity))
        layer?.backgroundColor = NSColor.black.withAlphaComponent(CGFloat(alpha)).cgColor
    }
```

(The hardcoded `layer?.backgroundColor = NSColor.black.cgColor` in `init` stays as the default until `applyWindowOpacity(_:)` is called by the SwiftUI parent. Do **not** delete the init-time line — it prevents a one-frame flash on cold start before SwiftUI's first `updateNSView`.)

- [ ] **Step 2: Verify the file compiles**

```bash
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' 2>&1 | grep -E "GhosttyTerminalView|error:" | head -10
```
Expected: no errors related to this file.

- [ ] **Step 3: Commit**

```bash
git add Sources/Terminal/GhosttyTerminalView.swift
git commit -m "terminal: add applyWindowOpacity for opacity-following layer tint"
```

---

## Task 7: TerminalPane — observe `BackgroundController` and forward to surface

**Files:**
- Modify: `Sources/Terminal/TerminalPane.swift:20-69`

- [ ] **Step 1: Add `@EnvironmentObject` and call `applyWindowOpacity` in updateNSView**

Replace the body of the `TerminalPane` struct in `Sources/Terminal/TerminalPane.swift` with:

```swift
struct TerminalPane: NSViewRepresentable {
    @EnvironmentObject var bgController: BackgroundController
    let pane: Pane
    let process: TerminalProcess
    /// Called when the user clicks inside this terminal so the parent
    /// can sync `focusedPaneId` with the actual keyboard responder.
    /// Without it, clicking a different pane forwards keys to that
    /// ghostty surface but the focus dim stays on the previously
    /// focused pane.
    var onClick: () -> Void = {}
    var onTerminalReady: (UUID, GhosttyTerminalView) -> Void = { _, _ in }

    func makeNSView(context: Context) -> GhosttyTerminalView {
        // Re-mount path: tree restructures (split, close-sibling, workspace
        // switch) all tear down and recreate this NSViewRepresentable.
        // Returning the cached view keeps the PTY alive across those.
        if let existing = PaneTerminalRegistry.shared.view(for: pane.id) {
            existing.onMouseDown = { onClick() }
            existing.applyWindowOpacity(bgController.windowOpacity)
            existing.refreshLayoutAfterRemount()
            onTerminalReady(pane.id, existing)
            return existing
        }
        let view = GhosttyTerminalView()
        view.start(
            executable: process.executable,
            args: process.args,
            cwd: process.cwd,
            env: process.env
        )
        view.onMouseDown = { onClick() }
        view.applyWindowOpacity(bgController.windowOpacity)
        PaneTerminalRegistry.shared.register(view, for: pane.id)
        onTerminalReady(pane.id, view)
        return view
    }

    func updateNSView(_ nsView: GhosttyTerminalView, context: Context) {
        // Re-bind the closure each render so the up-to-date capture
        // (with the latest pane id) is used.
        nsView.onMouseDown = { onClick() }
        nsView.applyWindowOpacity(bgController.windowOpacity)
        onTerminalReady(pane.id, nsView)
        nsView.refreshLayoutAfterRemount()
    }

    static func dismantleNSView(_ nsView: GhosttyTerminalView, coordinator: ()) {
        // No-op on purpose. SwiftUI calls this on every tree restructure,
        // even when the user just split / closed a sibling — disposing
        // here would kill the PTY of whatever's running in this pane.
        // The registry holds a strong reference; explicit dispose happens
        // via WorkspaceController when the pane is actually closed.
    }
}
```

- [ ] **Step 2: Build to confirm no environment-object scoping problems**

Run:
```bash
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' 2>&1 | grep -E "TerminalPane|error:" | head -10
```
Expected: no errors related to `TerminalPane`. The build may still error elsewhere (`SidebarShell`, `AppearancePane`), to be fixed.

- [ ] **Step 3: Commit**

```bash
git add Sources/Terminal/TerminalPane.swift
git commit -m "terminal: TerminalPane observes BackgroundController to drive surface opacity"
```

---

## Task 8: ContentView — workspace pane container background follows opacity

**Files:**
- Modify: `Sources/App/ContentView.swift:200-209`

- [ ] **Step 1: Update the `paneTreeContainer` background**

In `Sources/App/ContentView.swift`, find:

```swift
        .background(Palette.background)
        .clipShape(RoundedRectangle(cornerRadius: Self.surfaceCorner, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Self.surfaceCorner, style: .continuous)
                .strokeBorder(Color.white.opacity(0.04), lineWidth: 0.5)
        )
```

Change the first line:

```swift
        .background(Palette.background.opacity(1.0 - bgController.windowOpacity))
```

(The clipShape and stroke overlay are unchanged.)

- [ ] **Step 2: Build**

```bash
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' 2>&1 | grep -E "ContentView|error:" | head -10
```
Expected: no errors related to ContentView.

- [ ] **Step 3: Commit**

```bash
git add Sources/App/ContentView.swift
git commit -m "content: workspace pane container background follows windowOpacity"
```

---

## Task 9: SidebarShell — drop nested visual effect, fixed tints (pinned 0, floating 0.25)

**Files:**
- Modify: `Sources/Sidebar/SidebarShell.swift:39-148`

- [ ] **Step 1: Replace `backgroundOpacity` and `sidebarBackground`**

In `Sources/Sidebar/SidebarShell.swift`, find the computed `backgroundOpacity` (lines ~43-48):

```swift
    private var backgroundOpacity: Double {
        // Overlay mode wants near-opaque so workspace content underneath
        // doesn't bleed through; pinned (inline) mode keeps the original
        // translucent reading per spec.
        isOverlay ? 0.96 : (bgController.sidebarOpacity * 0.65)
    }
```

Delete this entire computed property — it is no longer used.

Then find `sidebarBackground` (lines ~140-148):

```swift
    @ViewBuilder
    private var sidebarBackground: some View {
        ZStack {
            Color(red: 8/255, green: 8/255, blue: 12/255)
                .opacity(backgroundOpacity)
            if !isOverlay, bgController.sidebarBlur > 0 {
                BackgroundView(opacity: bgController.sidebarOpacity, blurRadius: bgController.sidebarBlur)
            }
        }
    }
```

Replace with:

```swift
    @ViewBuilder
    private var sidebarBackground: some View {
        // Pinned: no tint — sidebar shares the window's transparent
        // backdrop directly. Floating: a subtle dark tint so sidebar text
        // stays readable when overlaid on top of the workspace area.
        if isOverlay {
            Color.black.opacity(0.25)
        } else {
            Color.clear
        }
    }
```

- [ ] **Step 2: Confirm `bgController` is no longer read in this file**

Check that `bgController` is unused in `SidebarShell.swift`. The `@EnvironmentObject var bgController` declaration around line 22 may still be needed if any other view in the file references it; otherwise, remove it.

Run:
```bash
grep -n "bgController" Sources/Sidebar/SidebarShell.swift
```
If only the declaration shows up, remove the line:
```swift
    @EnvironmentObject var bgController: BackgroundController
```

- [ ] **Step 3: Build and run sidebar tests**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/SidebarTests \
  -destination 'platform=macOS'
```
Expected: PASS. (Existing tests are about `SidebarController` pin/hover state, not the visual layer, so they should be unaffected.)

- [ ] **Step 4: Commit**

```bash
git add Sources/Sidebar/SidebarShell.swift
git commit -m "sidebar: pinned shares window backdrop, floating gets fixed 25% black tint"
```

---

## Task 10: AppearancePane — remove `inheritsCard`, blur slider 0…80

**Files:**
- Modify: `Sources/Settings/UI/AppearancePane.swift:23-115`

- [ ] **Step 1: Remove the `inheritsCard` reference from `body`**

In `Sources/Settings/UI/AppearancePane.swift`, find:

```swift
    var body: some View {
        SettingsPaneShell(title: "Appearance") {
            SettingsSection(label: "Background") {
                opacityCard
                blurCard
                inheritsCard
            }
            ...
```

Remove the `inheritsCard` line:

```swift
    var body: some View {
        SettingsPaneShell(title: "Appearance") {
            SettingsSection(label: "Background") {
                opacityCard
                blurCard
            }
            ...
```

- [ ] **Step 2: Delete the entire `inheritsCard` view**

Remove lines ~95-115 (the full `private var inheritsCard: some View { ... }` definition).

- [ ] **Step 3: Update the blur slider range from 0…40 to 0…80**

In the `blurCard` view (around lines 67-93), find:

```swift
                    Slider(
                        value: Binding(
                            get: { Double(appModel.settings.appearance.backgroundBlur) },
                            set: {
                                appModel.settings.appearance.backgroundBlur = Int($0)
                                bgController.blurRadius = Int($0)
                                try? appModel.persist()
                            }),
                        in: 0...40, step: 1
                    )
```

Change `in: 0...40` to `in: 0...80`:

```swift
                        in: 0...80, step: 1
```

- [ ] **Step 4: Build**

```bash
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' 2>&1 | grep -E "AppearancePane|error:" | head -10
```
Expected: no errors related to AppearancePane.

- [ ] **Step 5: Run the full test suite to confirm nothing else regressed**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'
```
Expected: all tests PASS.

- [ ] **Step 6: Commit**

```bash
git add Sources/Settings/UI/AppearancePane.swift
git commit -m "settings: remove sidebar-inherits row, expand blur slider to 0..80"
```

---

## Task 11: Add visual smoke test steps to `docs/smoke-test.md`

**Files:**
- Modify: `docs/smoke-test.md`

- [ ] **Step 1: Append a new section to the end of `docs/smoke-test.md`**

Open `docs/smoke-test.md`. Read its current structure (`Read` tool first to match heading style and indentation). Append a new section after existing content:

```markdown
## Translucent window (Window opacity + Background blur)

Run the steps below on a Mac with a brightly colored or photographic
desktop wallpaper.

1. Launch nusto. Open Appearance settings.
2. Drag **Window opacity** to ~0.5 and **Background blur** to ~30.
   - Wallpaper colors should be visible through the entire window:
     terminal text area, sidebar, gutters, titlebar.
   - Wallpaper should look genuinely blurred (frosted glass), not
     just dimmed.
3. Inspect the four edges of the window. There should be **no** gray
   hairline border on any edge.
4. Toggle the sidebar pin (`Cmd+B`):
   - **Pinned:** sidebar shares the window backdrop with no separate
     tint.
   - **Floating** (mouse over left edge after unpinning): sidebar
     overlays the workspace area with a subtly darker tint, sidebar
     text remains readable on top of terminal content.
5. Open a second window (`Cmd+Shift+N`). Drag opacity slider in
   Settings — both windows update together (settings are global). No
   flicker; neither window should retain old values.
6. Quit and relaunch — opacity and blur values persist across launches.
7. Pre-existing settings file with `sidebarInheritsBackground` field
   loads cleanly (the field is silently ignored).

## Regression checks (translucent window)

- Memory Atlas (`Cmd+Shift+M`): overlay still renders correctly on top
  of the transparent backdrop.
- Modal scrim (palette `Cmd+K`, memory picker `Cmd+Shift+I`): scrim's
  own dim still reads correctly.
- Quota bar in titlebar: titlebar accessory continues to layout.
- PseudoFullscreen (titlebar double-click or green button): toggle
  works and transparency is preserved.
```

- [ ] **Step 2: Commit**

```bash
git add docs/smoke-test.md
git commit -m "docs: add translucent window smoke test + regression checks"
```

---

## Task 12: Final verification — full build + test + manual smoke

- [ ] **Step 1: Clean build**

```bash
xcodebuild clean build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'
```
Expected: build succeeds with no warnings beyond the usual.

- [ ] **Step 2: Run full test suite**

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' 2>&1 | tail -40
```
Expected: all tests PASS, including the new `BackgroundControllerTests`, `WindowBackgroundBlurTests`, updated `SettingsModelTests`.

- [ ] **Step 3: Run the manual smoke test**

Launch the built app from Xcode (`Cmd+R`). Walk through every step in `docs/smoke-test.md` under "Translucent window" and "Regression checks (translucent window)". Confirm the four edges show no gray border on the original Mac Pro M5 reproduction setup.

- [ ] **Step 4: If everything green, no further commits needed**

The implementation is complete. The branch is ready for review / merge.

---

## Notes for the implementer

- **Skip the `Combine` removal:** `MainWindowController.swift` already imports `Combine` (line 18). Don't touch the import line.
- **Don't touch `Sources/App/AppModel.swift`:** the `BackgroundController` is constructed where it's needed; AppModel doesn't need updating.
- **Settings UI doesn't get a blur preset picker:** the existing slider is the right control. We just widen its range and remove one obsolete row.
- **No migrations required:** Swift's `Codable` with explicit `CodingKeys` ignores unknown JSON keys by default. Old `settings.json` files containing `sidebarInheritsBackground` decode cleanly.
- **Frequent commits, one task = one commit:** the plan's commit boundaries are not optional — they make bisection fast if a regression appears.
- **Off-screen unit testing:** all unit tests above are designed to run in the test bundle without a visible window. Visual verification is the smoke test's job.
