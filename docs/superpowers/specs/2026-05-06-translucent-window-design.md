# Translucent Window — Ghostty-Parity Frosted Glass + Gray Border Fix

Date: 2026-05-06
Status: Draft

## Problem

The current "background opacity + blur" controls in Appearance settings produce visibly weak results, and on some Macs (reported on a Mac Pro M5) a thin gray 1px border is visible around all four edges of the window. Both symptoms share a single root cause.

**Symptom 1 — Gray border.** The window is constructed opaque (`MainWindowController.swift:51`) with a solid `NSColor(red: 10/255, green: 10/255, blue: 15/255, alpha: 1.0)` (`#0a0a0f`) fallback fill. Whenever the on-top `NSVisualEffectView` doesn't reach the very edge of the content rect (titlebar gap, layout inset, hosting view rounding), that opaque fill bleeds through and reads as a gray hairline. On darker desktops the seam is hidden; on lighter desktops it stands out.

**Symptom 2 — Weak transparency / weak blur.** `BackgroundView.swift` does three things that fight each other:

1. Sets `view.alphaValue = opacity` on the `NSVisualEffectView` — this fades the blur material itself, weakening the very effect the user is trying to dial in.
2. Tints `layer.backgroundColor` with `NSColor.black.withAlphaComponent(1.0 - opacity)` — sits **on top of** the visual effect view, further hiding it.
3. Stacks a `CIGaussianBlur` on `layer.backgroundFilters` — `backgroundFilters` blurs what's behind the layer in the same hierarchy. With an opaque window, there is nothing behind to blur, so this is mostly a no-op.

The root cause is that `window.isOpaque = true`. No desktop pixel can ever reach the user; everything they see as "transparent" is just a tinted overlay on a solid `#0a0a0f` window backing.

`GhosttyTerminalView.swift:78` further hardcodes `layer?.backgroundColor = NSColor.black.cgColor`, and `ContentView.swift:203` paints the workspace pane container with opaque `Palette.background`. So even if the window itself were transparent, the content would still be opaque.

`SidebarShell.swift:140-148` adds a second `NSVisualEffectView` only conditionally and forces ~0.96 opacity in floating mode, producing the inconsistency the user noticed when showing the app to others.

## Goals

1. Replace the fake transparency stack with a real one — modeled on Ghostty's own implementation (`ghostty/macos/Sources/Features/Terminal/Window Styles/TerminalWindow.swift:484-499` and `ghostty/src/apprt/embedded.zig:2117-2145`).
2. Make the existing **Window opacity** and **Background blur** sliders actually do what they advertise. Slider movement → visible change in real-time, including desktop pixels showing through with a real Gaussian blur.
3. Unify the effect across all surfaces: terminal cells, sidebar, pane container gutters, window chrome — every non-text pixel participates in the same translucent layer.
4. Eliminate the gray hairline border as a free side effect of (1).

## Non-goals

- Not adding per-surface opacity controls. One global pair of sliders only.
- Not preserving the `sidebarInheritsBackground` setting. Sidebar always shares the window background; the toggle is removed.
- Not redesigning the Appearance settings UI. Slider cards stay, just with the obsolete row removed and the blur range widened.
- Not adding App Store fallback paths. Nusto ships Developer ID outside the App Store; the same private CGS API that Ghostty / Terminal.app / iTerm2 use is acceptable.
- Not touching the Memory Atlas / drawer / palette overlays. They get the new transparent window for free.
- Not addressing native `NSWindow.toggleFullScreen`-style fullscreen. Nusto uses `PseudoFullscreenController`, which doesn't trigger the system widget bleed-through Ghostty has to defend against.

## Architecture

Transparency and blur move from "view-layer effects" to "window-level attributes":

- The `NSWindow` is genuinely transparent (`isOpaque = false`, near-clear `backgroundColor`).
- Desktop blur is set at the window level via the private CGS API `CGSSetWindowBackgroundBlurRadius`, the same call Ghostty uses.
- Content tinting (the user-facing "opacity" slider) is a single SwiftUI `Color.black.opacity(1 - windowOpacity)` rectangle drawn behind the content tree, **not** an `NSVisualEffectView` and **not** a `CIFilter`.
- All call sites read from a single source of truth: `BackgroundController`.

```
SettingsModel.Appearance (windowOpacity, backgroundBlur)
        ↓
BackgroundController  (@Published windowOpacity, blurRadius)
        ↓ (Combine sink + SwiftUI @ObservedObject)
   ┌────┴─────┬─────────────────┬──────────────────┐
   ↓          ↓                 ↓                  ↓
window blur  window-level    terminal surface   sidebar floating
(CGS)        tint rect       layer alpha        tint rect
                                                 (固定 ~25% black)
```

## Components

### New file

**`Sources/Window/WindowBackgroundBlur.swift`** — wraps the two private CoreGraphics symbols.

```swift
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

enum WindowBackgroundBlur {
    static func apply(to window: NSWindow, radius: Int) {
        guard window.windowNumber > 0 else { return }
        let conn = CGSDefaultConnectionForThread()
        let r = Int32(max(0, min(80, radius)))
        let result = CGSSetWindowBackgroundBlurRadius(conn, window.windowNumber, r)
        if result != 0 {
            // Best-effort: the slider still controls the tint; only the desktop blur is missing.
            NSLog("nusto: CGSSetWindowBackgroundBlurRadius returned \(result)")
        }
    }
}
```

Public surface: `apply(to:radius:)` only. No "clear" — calling with `radius: 0` is the off state.

### Modified files

**`Sources/Window/MainWindowController.swift`** — main switch.

- Lines ~51–52: replace
  ```swift
  window.isOpaque = true
  window.backgroundColor = NSColor(red: 10/255, green: 10/255, blue: 15/255, alpha: 1.0)
  ```
  with
  ```swift
  window.isOpaque = false
  window.backgroundColor = NSColor.white.withAlphaComponent(0.001)
  ```
  The `0.001` value (not `.clear`) replicates Terminal.app / Ghostty's hairline so window shadows render correctly.
- Add a stored `cancellable` that subscribes to `bgController.$blurRadius` and calls `WindowBackgroundBlur.apply(to: window, radius:)`.
- Apply once in `init` after `window` is constructed, and once in `windowDidBecomeKey` (cold-start safety: CGS is a no-op until the window has a `windowNumber > 0`).
- Add `func windowDidBecomeKey(_:)` to `NSWindowDelegate` conformance.

**`Sources/Window/BackgroundView.swift`** — gut and rewrite.

Delete the entire `NSViewRepresentable<NSVisualEffectView>`. Replace with a SwiftUI struct that draws a single tint:

```swift
import SwiftUI

struct BackgroundView: View {
    let opacity: Double  // user's "windowOpacity" — 1 = fully solid, 0 = fully clear

    var body: some View {
        Color.black.opacity(1.0 - opacity)
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}
```

The `blurRadius` parameter goes away (handled at window level now). Callers must drop the `blurRadius:` argument.

**`Sources/Terminal/GhosttyTerminalView.swift:78`** — let the surface participate.

Change the hardcoded `NSColor.black.cgColor` to follow `BackgroundController.windowOpacity`:

```swift
// (constructor / makeNSView)
layer?.backgroundColor = NSColor.black.withAlphaComponent(1.0 - bgController.windowOpacity).cgColor
```

The view needs access to `BackgroundController`. Two options:

1. Inject through the existing `Pane` constructor chain (cleanest, matches existing pattern).
2. Read from `AppModel.shared` if such a singleton exists; otherwise inject.

Pick (1). Update `PaneTreeView` → `TerminalPane` → `GhosttyTerminalView` to thread the `BackgroundController` reference, and subscribe to `$windowOpacity` to refresh `layer.backgroundColor` on changes.

**`Sources/App/ContentView.swift:203`** — workspace pane container.

```swift
.background(Palette.background)
```

becomes

```swift
.background(Palette.background.opacity(1.0 - bgController.windowOpacity))
```

Keep the `.background(...)` (don't remove it). It paints the brief moment between pane allocation and ghostty surface mount; without it that gap reads as a flash of the wallpaper.

**`Sources/Sidebar/SidebarShell.swift:43-48,140-148`** — drop the second visual-effect layer.

- Delete the `if !isOverlay, bgController.sidebarBlur > 0 { BackgroundView(...) }` block. There is no nested visual effect anymore — the window-level transparency reaches into the sidebar area for free.
- Replace `backgroundOpacity` and `sidebarBackground`:
  - `pinned` mode (`isOverlay == false`): no tint at all. `Color.clear` (or omit `.background` entirely).
  - `floating` mode (`isOverlay == true`): `Color.black.opacity(0.25)`. This is the small visual weight that keeps the sidebar text readable when it's overlaid on top of the workspace area.
- Remove the `bgController.sidebarOpacity * 0.65` math entirely. Tint values are now constants, not derived from the global opacity slider.

**`Sources/Window/BackgroundController.swift`** — simplify.

Remove `sidebarInherits`, `sidebarOpacity`, `sidebarBlur`. The class collapses to:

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

**`Sources/Settings/SettingsModel.swift:148-209`** — Appearance struct.

- Delete `sidebarInheritsBackground` field, its `init` parameter, default value, and `CodingKeys` entry.
- Bump `_backgroundBlur` clamp upper bound: `max(0, min(40, ...))` → `max(0, min(80, ...))`.
- Bump default `_windowOpacity` 0.78 → 0.75.
- Bump default `_backgroundBlur` 20 → 24.
- Update the `static let defaults` to the new values.
- Update both `init(from:)` and `init(_windowOpacity:_backgroundBlur:...)` to match the new shape.

Migration: older `settings.json` files that contain `sidebarInheritsBackground` can be safely re-decoded — Swift's default decoder ignores unknown keys (the field type's `CodingKeys` no longer enumerates it).

**`Sources/Settings/UI/AppearancePane.swift:96-115`** — Appearance settings UI.

- Delete the entire `inheritsCard` view and its reference in `body`.
- In `blurCard`, change the slider range from `0...40` to `0...80` and the trailing label remains `"\(...) px"`.
- The two existing description strings (`"0% = fully transparent · 100% = solid"`, `"Gaussian blur applied to the desktop behind"`) are now accurate for the first time and stay as written.

## Data flow (concrete)

1. User drags **Window opacity** slider in Appearance pane.
2. `AppearancePane`'s binding writes to `appModel.settings.appearance.windowOpacity`, mirrors to `bgController.windowOpacity`, and persists settings to disk.
3. `bgController.windowOpacity` is `@Published` →
   - `BackgroundView` (SwiftUI) re-renders the tint rect.
   - `GhosttyTerminalView` Combine sink updates `layer.backgroundColor` alpha.
   - `ContentView.workspaceArea` `.background()` re-evaluates.
4. User drags **Background blur** slider.
5. `bgController.blurRadius` is `@Published` →
   - `MainWindowController` Combine sink calls `WindowBackgroundBlur.apply(to: window, radius:)`.

Floating sidebar tint is a constant; it does not update on slider movement.

## Edge cases

| Scenario | Handling |
|---|---|
| Multi-window (Cmd+Shift+N) | Each `MainWindowController` runs its own subscription. Each window calls `CGSSetWindowBackgroundBlurRadius` with its own `windowNumber`. |
| Window not yet on screen | `windowNumber <= 0` short-circuit in `WindowBackgroundBlur.apply`. The `windowDidBecomeKey` callback re-applies once the window is real. |
| Slider drag = high frequency `@Published` | Acceptable. CGS round trip is sub-millisecond. Add `.removeDuplicates()` on the publisher to drop no-op emissions. |
| `blurRadius = 0` | Apply with radius `0`; the system removes the blur. No special branch. |
| Reduce Transparency accessibility setting | macOS suppresses CGS blur globally. App content tint still works. No code needed. |
| Light / dark appearance switch | Tint is `Color.black`. In light mode it still reads as a darkening — acceptable. The app is dark-only by design (Tokyo Night). |
| `PseudoFullscreenController` toggling | No change — still transparent. |
| Memory Atlas full-overlay, modal scrim, palette | These render above `ContentView`; they sit on top of the now-transparent base and continue to work. Their own backgrounds (modal scrim is `Color.black.opacity(...)` already) are unaffected. |
| Future Native fullscreen (deferred) | If/when `NSWindow.toggleFullScreen` is added, follow Ghostty's pattern: in `windowDidEnterFullScreen` set `isOpaque = true` and skip CGS apply; reverse in `windowDidExitFullScreen`. Out of scope for this spec. |

## Risks

**Private API stability.** `CGSSetWindowBackgroundBlurRadius` is undocumented but has been used by Terminal.app, iTerm2, and Ghostty since macOS 10.7+. It has not changed signature in 14+ years. The `_silgen_name` linkage means the binary will fail to load if Apple removes the symbol, which is itself an early-warning signal. Failure mode is "no blur" (logged), never a crash.

**Visual regression on different desktops.** Removing the opaque `#0a0a0f` backing means the window's appearance now depends on the user's wallpaper and the pixels under it. This is the intended design, but reviewers should test against:
- Solid color desktop (verify there's no gray border, just the wallpaper color through tint)
- Photographic desktop (verify blur is visible)
- Multi-monitor with different wallpapers (verify each window inherits its own backdrop)

**`backgroundColor = .white.withAlphaComponent(0.001)`.** This non-obvious value is intentional. Ghostty's source comment: "We don't use `.clear` because this creates a look that matches Terminal.app much more closely." Using `.clear` causes window shadows to render incorrectly. The 0.001 alpha is enough to keep the shadow path active without being visible.

## Testing

### Unit tests

- `Tests/AppTests/BackgroundControllerTests.swift` (new)
  - Initial values match `SettingsModel.defaults.appearance`.
  - `applySettings(_:)` updates both `@Published` properties.
  - Removed APIs (`sidebarInherits`, `sidebarOpacity`, `sidebarBlur`) no longer compile (compile-time check, no runtime test needed).

- `Tests/AppTests/WindowBackgroundBlurTests.swift` (new)
  - Calling `apply(to:radius:)` with an off-screen `NSWindow` (`windowNumber == -1`) returns without crashing.
  - Calling with radius outside `0...80` is internally clamped.
  - Note: end-to-end CGS verification requires a real on-screen window and is part of the smoke test, not unit tests.

- `Tests/SettingsTests/SettingsModelTests.swift` (modify if exists, otherwise add)
  - `Appearance.backgroundBlur = 100` clamps to 80 (was previously clamped to 40).
  - `Appearance` no longer encodes a `sidebarInheritsBackground` key in JSON output.
  - Decoding a JSON file that contains `sidebarInheritsBackground` succeeds (key ignored).
  - Default `windowOpacity == 0.75`, default `backgroundBlur == 24`.

### Visual smoke test (additions to `docs/smoke-test.md`)

1. Set the desktop wallpaper to a brightly colored photograph.
2. Launch nusto.
3. Open Appearance settings. Drag **Window opacity** to ~0.5 and **Background blur** to ~30. Confirm:
   - Wallpaper colors are visible through the entire window (terminal area, sidebar, gutters).
   - Wallpaper looks blurred (frosted glass), not just dimmed.
4. Inspect the four edges of the window. There should be **no** gray hairline border on any edge.
5. Toggle the sidebar pin (`Cmd+B`).
   - Pinned: sidebar shares window backdrop, no separate tint.
   - Floating (mouse over left edge): sidebar overlays workspace area with a slightly darker tint, sidebar text remains readable.
6. Open a second window (`Cmd+Shift+N`). Drag opacity slider in Settings — both windows update together (settings are global). Verify both windows visually transition in lockstep, no flicker, no one window staying with old values.
7. Quit and relaunch — settings persist.
8. Old user with existing `~/Library/Application Support/Nusto/settings.json` containing `sidebarInheritsBackground: true` — file loads cleanly, app shows new defaults if pre-existing values were within range.

### Regression checks

- Memory Atlas (`Cmd+Shift+M`): overlay still renders correctly on top of transparent backdrop.
- Modal scrim (palette `Cmd+K`, memory picker `Cmd+Shift+I`): scrim's own dim still reads correctly.
- Quota bar in titlebar: titlebar accessory view continues to layout (titlebar still uses `fullSizeContentView` + `titlebarAppearsTransparent`).
- PseudoFullscreen: toggle works, transparency preserved.

## Open questions

None. All decisions resolved during brainstorming:

- API choice → CGS private (Ghostty parity)
- Effect scope → A+B+C+D (terminal, sidebar, gutters, chrome — full coverage)
- Floating sidebar → 25% black tint
- Pinned sidebar → 0 tint, fully shared with window
- Default `windowOpacity` → 0.75
- Default `backgroundBlur` → 24
- `sidebarInheritsBackground` setting → removed
