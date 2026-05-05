# State Transition Animations Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make 13 abrupt state transitions across the app animate consistently, and rebuild Atlas Full Mode as an inset modal with discoverable close affordances.

**Architecture:** Introduce two shared tokens in `Aesthetic/` (a new `.nustoInline` Animation for tiny swaps, plus a `.nustoModal` Animation/AnyTransition pair for centered modals) and a generic `ModalScrim` wrapper. Refactor the four modal sites in `ContentView` to use it. Wrap Atlas in a new `AtlasFullModeContainer` that owns scrim/inset/click-outside-to-close. Wrap each P1 inline state with `.transition(...)` + `.animation(...value:)` using existing `.nustoBar` or the new `.nustoInline` token. Reduce-Motion is honored via a single helper that gates animations to `nil` when enabled.

**Tech Stack:** SwiftUI (macOS), Swift 6, XCTest. No new dependencies.

**Reference spec:** `docs/superpowers/specs/2026-05-05-state-transition-animations-design.md`

---

## File Map

**New files:**
- `Sources/Aesthetic/ModalTransition.swift` — `Animation.nustoInline`, `Animation.nustoModal`, `AnyTransition.nustoModal`, `nustoAnimation(_:reduceMotion:)`
- `Sources/Aesthetic/ModalScrim.swift` — `ModalScrim<Content>` view
- `Sources/Atlas/UI/AtlasFullModeContainer.swift` — `AtlasFullModeContainer` view (scrim + inset wrapper)
- `Tests/AestheticTests/AnimationTokenTests.swift`

**Modified files:**
- `Sources/Shortcuts/ShortcutHandler.swift` — rename `Notification.Name.nustoToggleAtlasFullMode` → `nustoOpenAtlasFullMode`; update post site at line 71
- `Sources/Sidebar/SidebarShell.swift` — update post site at line 163; thread `reduceMotion` to children
- `Sources/PaletteHost/PaletteHost.swift` — update post site at line 135; wrap result-area router; read `reduceMotion` from `appModel`
- `Sources/App/ContentView.swift` — replace 3 modal blocks with `ModalScrim`; mount Atlas via `AtlasFullModeContainer`; rename subscriber to `nustoOpenAtlasFullMode`; switch toggle → open semantics
- `Sources/Atlas/UI/AtlasFullMode.swift` — drop `Palette.background` body fill; replace Group with ZStack for empty↔populated crossfade; accept `reduceMotion`
- `Sources/Atlas/UI/AtlasToolbar.swift` — replace right-side text EXIT button with left-side ✕ icon button; right-side `⌘⇧M · ESC` hint
- `Sources/Atlas/UI/AtlasGraphView.swift` — wrap "Computing layout…" with transition + animation; accept `reduceMotion`
- `Sources/Sidebar/WorkspaceTabRow.swift` — accept `reduceMotion`; wrap rename swap and active capsule
- `Sources/Sidebar/AISubtitleRow.swift` — accept `reduceMotion`; wrap affordance line and status glyph
- `Sources/Pane/PaneSearchOverlay.swift` — accept `reduceMotion`; wrap status slot
- `Sources/Pane/ContextPopover/ContextPopoverContent.swift` — accept `reduceMotion`; wrap empty↔list with ZStack crossfade
- `Sources/Pane/ContextPopover/CategoryList.swift` — accept `reduceMotion`; wrap toggle with `withAnimation(.nustoBar)` + `.transition(.nustoBar)` for child rows
- `Sources/Pane/ContextPopover/EvictSuggestPanel.swift` — accept `reduceMotion`; wrap candidate state
- `docs/smoke-test.md` — append "Animation regression" section

**Plumbing notes:**
- `ContextPopoverContent` is invoked from `PaneFooterBar`; that call site (and any `.popover` wrapping it) needs to pass `reduceMotion`.
- `PaneSearchOverlay` is rendered from `PaneTreeView` which already takes `reduceMotion: Bool`.
- `WorkspaceTabRow` and `AISubtitleRow` are rendered from `SidebarShell`; `SidebarShell` reads `reduceMotion` from `@EnvironmentObject AppModel`.

---

## Task 1: Animation Tokens + Reduce-Motion Helper

**Files:**
- Create: `Sources/Aesthetic/ModalTransition.swift`
- Create: `Tests/AestheticTests/AnimationTokenTests.swift`

- [ ] **Step 1: Write the failing test**

Create `Tests/AestheticTests/AnimationTokenTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
import SwiftUI
@testable import Aesthetic

final class AnimationTokenTests: XCTestCase {
    func testReduceMotionGateReturnsNilWhenEnabled() {
        XCTAssertNil(nustoAnimation(.nustoInline, reduceMotion: true))
        XCTAssertNil(nustoAnimation(.nustoModal, reduceMotion: true))
        XCTAssertNil(nustoAnimation(.nustoBar, reduceMotion: true))
    }

    func testReduceMotionGatePassesThroughWhenDisabled() {
        XCTAssertNotNil(nustoAnimation(.nustoInline, reduceMotion: false))
        XCTAssertNotNil(nustoAnimation(.nustoModal, reduceMotion: false))
        XCTAssertNotNil(nustoAnimation(.nustoBar, reduceMotion: false))
    }

    func testNustoInlineExists() {
        // Compile-time check — references must resolve.
        let _: Animation = .nustoInline
    }

    func testNustoModalAnimationExists() {
        let _: Animation = .nustoModal
    }

    func testNustoModalTransitionExists() {
        let _: AnyTransition = .nustoModal
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter AnimationTokenTests`
Expected: build error — `nustoAnimation`, `Animation.nustoInline`, `Animation.nustoModal`, `AnyTransition.nustoModal` not defined.

- [ ] **Step 3: Write the token file**

Create `Sources/Aesthetic/ModalTransition.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

extension Animation {
    /// 0.16s easeInOut. For tiny inline swaps (status pills, capsules,
    /// rename fields, single-line content). Faster than `.nustoBar` so
    /// micro-changes don't feel laggy.
    public static let nustoInline: Animation = .easeInOut(duration: 0.16)

    /// 0.22s cubic-bezier(.32, .72, 0, 1). Same curve as `.nustoBar`
    /// with a different semantic name — used at modal scrim sites so
    /// call sites read clearly.
    public static let nustoModal: Animation =
        .timingCurve(0.32, 0.72, 0, 1, duration: 0.22)
}

extension AnyTransition {
    /// Scale 1.05 → 1.0 + opacity. For centered modal panels.
    /// `AnyTransition` isn't Sendable in Swift 6 but the value here is
    /// an immutable singleton built at process start and read on the
    /// main actor — same pattern as `.nustoBar`.
    nonisolated(unsafe) public static let nustoModal: AnyTransition =
        .scale(scale: 1.05).combined(with: .opacity)
}

/// Returns the given animation, or nil when Reduce-Motion is on.
/// SwiftUI treats `.animation(nil, value: …)` as instantaneous.
@inlinable
public func nustoAnimation(_ animation: Animation, reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : animation
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter AnimationTokenTests`
Expected: 5 tests pass.

- [ ] **Step 5: Verify the full build is still clean**

Run: `swift build`
Expected: build succeeds, no warnings introduced.

- [ ] **Step 6: Commit**

```bash
git add Sources/Aesthetic/ModalTransition.swift Tests/AestheticTests/AnimationTokenTests.swift
git commit -m "$(cat <<'EOF'
feat(aesthetic): add modal/inline animation tokens + reduce-motion helper

Introduces .nustoInline (0.16s easeInOut for tiny swaps) and .nustoModal
(0.22s cubic for centered panels) plus AnyTransition.nustoModal (scale +
opacity). Adds a nustoAnimation(_:reduceMotion:) gate that returns nil
when accessibility setting is on.
EOF
)"
```

---

## Task 2: ModalScrim Wrapper

**Files:**
- Create: `Sources/Aesthetic/ModalScrim.swift`

- [ ] **Step 1: Write ModalScrim**

Create `Sources/Aesthetic/ModalScrim.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// Generic wrapper for centered modal panels with a dim scrim.
///
/// Renders nothing when `isPresented` is false. When true, layers a 0.4
/// alpha black scrim under the content; both fade together driven by
/// `.nustoModal` (or instantaneous when `reduceMotion` is on).
///
/// `onScrimTap` is invoked when the user clicks the scrim. The closure
/// is responsible for setting `isPresented = false` plus any related
/// cleanup (e.g. `paletteHost.reset()`). Pass `nil` to disable
/// click-outside-to-dismiss.
public struct ModalScrim<Content: View>: View {
    @Binding public var isPresented: Bool
    public let reduceMotion: Bool
    public let onScrimTap: (() -> Void)?
    @ViewBuilder public let content: () -> Content

    public init(
        isPresented: Binding<Bool>,
        reduceMotion: Bool,
        onScrimTap: (() -> Void)?,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self._isPresented = isPresented
        self.reduceMotion = reduceMotion
        self.onScrimTap = onScrimTap
        self.content = content
    }

    public var body: some View {
        ZStack {
            if isPresented {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .onTapGesture { onScrimTap?() }
                    .transition(.opacity)
                    .zIndex(0)
                content()
                    .transition(.nustoModal)
                    .zIndex(1)
            }
        }
        .animation(
            nustoAnimation(.nustoModal, reduceMotion: reduceMotion),
            value: isPresented
        )
    }
}
```

- [ ] **Step 2: Verify build**

Run: `swift build`
Expected: build succeeds.

- [ ] **Step 3: Commit**

```bash
git add Sources/Aesthetic/ModalScrim.swift
git commit -m "$(cat <<'EOF'
feat(aesthetic): add ModalScrim wrapper for centered modal panels

Generic dim-scrim + scale/opacity animation host. Caller supplies an
onScrimTap closure that owns dismissal (so callers needing extra
cleanup like paletteHost.reset() can hook in cleanly).
EOF
)"
```

---

## Task 3: Rename Atlas Notification (`Toggle` → `Open`)

**Files:**
- Modify: `Sources/Shortcuts/ShortcutHandler.swift:21,71`
- Modify: `Sources/Sidebar/SidebarShell.swift:163`
- Modify: `Sources/PaletteHost/PaletteHost.swift:135`
- Modify: `Sources/App/ContentView.swift:89-90`

> **Note:** The `ShortcutAction.toggleAtlasFullMode` enum case stays as-is —
> renaming it would break user-saved shortcut JSON (`ShortcutPersistence.swift`
> serializes the case name as a string). Only the `Notification.Name` is renamed.

- [ ] **Step 1: Rename the Notification.Name declaration**

Edit `Sources/Shortcuts/ShortcutHandler.swift:21`:

Old:
```swift
    static let nustoToggleAtlasFullMode = Notification.Name("nustoToggleAtlasFullMode")
```

New:
```swift
    static let nustoOpenAtlasFullMode = Notification.Name("nustoOpenAtlasFullMode")
```

Edit `Sources/Shortcuts/ShortcutHandler.swift:71`:

Old:
```swift
            NotificationCenter.default.post(name: .nustoToggleAtlasFullMode, object: nil)
```

New:
```swift
            NotificationCenter.default.post(name: .nustoOpenAtlasFullMode, object: nil)
```

- [ ] **Step 2: Update SidebarShell post site**

Edit `Sources/Sidebar/SidebarShell.swift:163`:

Old:
```swift
            NotificationCenter.default.post(name: .nustoToggleAtlasFullMode, object: nil)
```

New:
```swift
            NotificationCenter.default.post(name: .nustoOpenAtlasFullMode, object: nil)
```

- [ ] **Step 3: Update PaletteHost post site**

Edit `Sources/PaletteHost/PaletteHost.swift:135`:

Old:
```swift
                        NotificationCenter.default.post(name: .nustoToggleAtlasFullMode, object: nil)
```

New:
```swift
                        NotificationCenter.default.post(name: .nustoOpenAtlasFullMode, object: nil)
```

- [ ] **Step 4: Update ContentView subscriber + change toggle → open semantics**

Edit `Sources/App/ContentView.swift:89-91`:

Old:
```swift
        .onReceive(NotificationCenter.default.publisher(for: .nustoToggleAtlasFullMode)) { _ in
            showAtlas.toggle()
        }
```

New:
```swift
        .onReceive(NotificationCenter.default.publisher(for: .nustoOpenAtlasFullMode)) { _ in
            if !showAtlas { showAtlas = true }
        }
```

- [ ] **Step 5: Verify no stale references remain**

Run: `grep -rn "nustoToggleAtlasFullMode" /Users/quying/work/worktree_path/nusto/Sources /Users/quying/work/worktree_path/nusto/Tests`
Expected: no output (zero matches).

- [ ] **Step 6: Build and run existing tests**

Run: `swift build && swift test`
Expected: build succeeds, all tests pass.

- [ ] **Step 7: Commit**

```bash
git add Sources/Shortcuts/ShortcutHandler.swift Sources/Sidebar/SidebarShell.swift Sources/PaletteHost/PaletteHost.swift Sources/App/ContentView.swift
git commit -m "$(cat <<'EOF'
refactor(atlas): rename atlas notification to open-only semantics

Renames Notification.Name.nustoToggleAtlasFullMode → nustoOpenAtlasFullMode.
ContentView subscriber switches from toggle() to a no-op-if-already-open
guard. ⌘⇧M and the sidebar button now strictly open Atlas; closing is
handled exclusively by ✕ / scrim tap / Esc (next tasks).

The ShortcutAction enum case name is left as toggleAtlasFullMode so
existing user-saved shortcut JSON keeps working.
EOF
)"
```

---

## Task 4: AtlasFullModeContainer + ContentView Atlas Mount

**Files:**
- Create: `Sources/Atlas/UI/AtlasFullModeContainer.swift`
- Modify: `Sources/App/ContentView.swift:35-103`
- Modify: `Sources/Atlas/UI/AtlasFullMode.swift` (add `reduceMotion` param)

- [ ] **Step 1: Create AtlasFullModeContainer**

Create `Sources/Atlas/UI/AtlasFullModeContainer.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// Hosts AtlasFullMode as an inset modal:
/// - 28pt margin from window edges on all sides
/// - 0.55-alpha black scrim that dismisses on tap
/// - 12pt rounded corner with cyan-tinted border
/// - scale + opacity entry/exit driven by .nustoModal
struct AtlasFullModeContainer: View {
    @ObservedObject var store: MemoryStore
    let reduceMotion: Bool
    let onClose: () -> Void

    private static let inset: CGFloat = 28
    private static let cornerRadius: CGFloat = 12

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture { onClose() }
                .transition(.opacity)
                .zIndex(0)

            AtlasFullMode(
                store: store,
                reduceMotion: reduceMotion,
                onClose: onClose
            )
            .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                    .strokeBorder(Palette.cyan.opacity(0.18), lineWidth: 1)
            )
            .padding(EdgeInsets(
                top: Self.inset,
                leading: Self.inset,
                bottom: Self.inset,
                trailing: Self.inset
            ))
            .transition(.nustoModal)
            .zIndex(1)
        }
    }
}
```

- [ ] **Step 2: Add `reduceMotion` parameter to AtlasFullMode**

Edit `Sources/Atlas/UI/AtlasFullMode.swift:19-24`:

Old:
```swift
struct AtlasFullMode: View {
    @ObservedObject var store: MemoryStore
    @StateObject private var filters = AtlasFilterState()
    @State private var selectedNodeId: UUID?
    @State private var searchDebounce: Task<Void, Never>?
    let onClose: () -> Void
```

New:
```swift
struct AtlasFullMode: View {
    @ObservedObject var store: MemoryStore
    let reduceMotion: Bool
    @StateObject private var filters = AtlasFilterState()
    @State private var selectedNodeId: UUID?
    @State private var searchDebounce: Task<Void, Never>?
    let onClose: () -> Void
```

(Property added between `store` and the StateObject. The init synthesised by SwiftUI keeps positional ordering — callers must pass `reduceMotion` second.)

- [ ] **Step 3: Update ContentView Atlas branch**

Edit `Sources/App/ContentView.swift:38-42`:

Old:
```swift
            if showAtlas {
                AtlasFullMode(store: appModel.memoryStore, onClose: { showAtlas = false })
                    .transition(.scale(scale: 1.05).combined(with: .opacity))
                    .zIndex(10)
            }
```

New:
```swift
            if showAtlas {
                AtlasFullModeContainer(
                    store: appModel.memoryStore,
                    reduceMotion: appModel.settings.appearance.reduceMotion,
                    onClose: { showAtlas = false }
                )
                .zIndex(10)
            }
```

- [ ] **Step 4: Add `.animation(...value: showAtlas)` modifier to ZStack**

Edit `Sources/App/ContentView.swift:35-88`:

Find the outer `ZStack { ... }` body. After its closing brace, immediately before `.onReceive(NotificationCenter.default.publisher(for: .nustoOpenAtlasFullMode))`, add:

```swift
        .animation(
            nustoAnimation(.nustoModal, reduceMotion: appModel.settings.appearance.reduceMotion),
            value: showAtlas
        )
```

(This is the modifier that finally makes the existing transition fire — without it, `.transition()` declarations are decorative.)

- [ ] **Step 5: Build and run**

Run: `swift build`
Expected: build succeeds.

Run: `swift test`
Expected: all tests pass.

- [ ] **Step 6: Manual smoke**

Launch the app. Press `⌘⇧M`.
Expected: Atlas now scales-and-fades in (0.22s), with a dim scrim around a 28pt-inset card. Click the scrim — Atlas scales-and-fades out.
(Close button is still the old text-EXIT; redesign comes in Task 5.)

- [ ] **Step 7: Commit**

```bash
git add Sources/Atlas/UI/AtlasFullModeContainer.swift Sources/Atlas/UI/AtlasFullMode.swift Sources/App/ContentView.swift
git commit -m "$(cat <<'EOF'
feat(atlas): inset modal container with scrim + animated entry/exit

AtlasFullModeContainer wraps AtlasFullMode in a 28pt-inset card with a
0.55-alpha black scrim. Scrim taps invoke onClose. ContentView mounts
the container and gains an .animation(value: showAtlas) modifier — the
key fix that finally lets the .transition declarations fire.
EOF
)"
```

---

## Task 5: AtlasToolbar Close Button Redesign

**Files:**
- Modify: `Sources/Atlas/UI/AtlasToolbar.swift:30-90`

- [ ] **Step 1: Replace toolbar body**

Edit `Sources/Atlas/UI/AtlasToolbar.swift:30-90`. Replace the existing `var body` through the end of `.background(...)` (the last `Button("") { searchFocused = true }` block) with:

Old (lines 30-90):
```swift
    var body: some View {
        HStack(spacing: 14) {
            Text("◢◤ MEMORY ATLAS")
                .font(Typography.sectionLabel)
                .foregroundColor(Palette.purpleClaude)
                .tracking(LetterSpacing.bigLabel)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundColor(Palette.subtleText)
                TextField("Search memories  (⌘F)", text: $filters.searchText)
                    .textFieldStyle(.plain)
                    .font(Typography.body)
                    .focused($searchFocused)
                searchHint
                if !filters.searchText.isEmpty {
                    Button {
                        filters.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(Palette.subtleText)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.white.opacity(0.04))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(searchFocused
                                ? Palette.cyan.opacity(0.6)
                                : Color.clear, lineWidth: 1)
                    )
            )
            .frame(maxWidth: 360)

            Spacer()

            Button("⌘⇧M EXIT") { onClose() }
                .buttonStyle(.borderless)
                .foregroundColor(Palette.subtleText)
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(Color.black.opacity(0.3))
        .overlay(
            Rectangle().fill(Palette.cyan.opacity(0.3)).frame(height: 1),
            alignment: .bottom
        )
        .background(
            // ⌘F focuses the search field. Hidden button binds the keyboard
            // shortcut without consuming layout space.
            Button("") { searchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
        )
```

New:
```swift
    var body: some View {
        HStack(spacing: 14) {
            CloseButton(action: onClose)

            Text("◢◤ MEMORY ATLAS")
                .font(Typography.sectionLabel)
                .foregroundColor(Palette.purpleClaude)
                .tracking(LetterSpacing.bigLabel)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundColor(Palette.subtleText)
                TextField("Search memories  (⌘F)", text: $filters.searchText)
                    .textFieldStyle(.plain)
                    .font(Typography.body)
                    .focused($searchFocused)
                searchHint
                if !filters.searchText.isEmpty {
                    Button {
                        filters.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(Palette.subtleText)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.white.opacity(0.04))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(searchFocused
                                ? Palette.cyan.opacity(0.6)
                                : Color.clear, lineWidth: 1)
                    )
            )
            .frame(maxWidth: 360)

            Spacer()

            Text("⌘⇧M · ESC")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .tracking(LetterSpacing.tag)
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(Color.black.opacity(0.3))
        .overlay(
            Rectangle().fill(Palette.cyan.opacity(0.3)).frame(height: 1),
            alignment: .bottom
        )
        .background(
            // ⌘F focuses the search field. Hidden button binds the keyboard
            // shortcut without consuming layout space.
            Button("") { searchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
        )
```

- [ ] **Step 2: Add private CloseButton view at end of file**

Add to `Sources/Atlas/UI/AtlasToolbar.swift` (after the closing brace of `AtlasToolbar`):

```swift
/// 28×28 ✕ button used to close Atlas Full Mode. Idle state is muted
/// white; hover lights up red so the user knows it's destructive (i.e.
/// will dismiss the panel).
private struct CloseButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(isHovered
                    ? Color.red.opacity(0.9)
                    : Palette.subtleText)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered
                            ? Color.red.opacity(0.18)
                            : Color.white.opacity(0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isHovered
                            ? Color.red.opacity(0.5)
                            : Color.clear,
                            lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Close (⌘⇧M or Esc)")
    }
}
```

- [ ] **Step 3: Build**

Run: `swift build`
Expected: build succeeds.

- [ ] **Step 4: Manual smoke**

Launch the app, open Atlas with ⌘⇧M.
Expected: top-left corner now has a 28×28 ✕ button. Hover → red highlight. Click → Atlas closes (with scale+fade). Right side shows dim "⌘⇧M · ESC" hint text.

- [ ] **Step 5: Commit**

```bash
git add Sources/Atlas/UI/AtlasToolbar.swift
git commit -m "$(cat <<'EOF'
feat(atlas): replace text exit button with discoverable close icon

Top-left of toolbar now has a 28×28 ✕ button with a red hover state.
Right side shows a dim ⌘⇧M · ESC hint (informational, not a button).
The previous "⌘⇧M EXIT" text button — easy to miss, no icon, no hover
affordance — is gone.
EOF
)"
```

---

## Task 6: Refactor Three P0 Modals to ModalScrim

**Files:**
- Modify: `Sources/App/ContentView.swift:43-87` (memory picker + palette + save selection blocks)

- [ ] **Step 1: Replace MemoryPicker block**

Edit `Sources/App/ContentView.swift:43-57`:

Old:
```swift
            if showMemoryPicker {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .onTapGesture { showMemoryPicker = false }
                    .zIndex(20)
                MemoryPickerSheet(
                    store: appModel.memoryStore,
                    onPick: { node in
                        showMemoryPicker = false
                        MemoryInjector.insert(node)
                    },
                    onCancel: { showMemoryPicker = false }
                )
                .zIndex(21)
            }
```

New:
```swift
            ModalScrim(
                isPresented: $showMemoryPicker,
                reduceMotion: appModel.settings.appearance.reduceMotion,
                onScrimTap: { showMemoryPicker = false }
            ) {
                MemoryPickerSheet(
                    store: appModel.memoryStore,
                    onPick: { node in
                        showMemoryPicker = false
                        MemoryInjector.insert(node)
                    },
                    onCancel: { showMemoryPicker = false }
                )
            }
            .zIndex(20)
```

- [ ] **Step 2: Replace Palette block**

Edit `Sources/App/ContentView.swift:58-70` (post the previous edit, line numbers shift):

Old:
```swift
            if showPalette {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .onTapGesture { dismissPalette() }
                    .zIndex(30)
                PaletteHostView(host: appModel.paletteHost)
                    .padding(.top, 80)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .zIndex(31)
                    .onChange(of: appModel.paletteHost.isVisible) { vis in
                        if !vis { showPalette = false }
                    }
            }
```

New:
```swift
            ModalScrim(
                isPresented: $showPalette,
                reduceMotion: appModel.settings.appearance.reduceMotion,
                onScrimTap: { dismissPalette() }
            ) {
                PaletteHostView(host: appModel.paletteHost)
                    .padding(.top, 80)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            .zIndex(30)
            .onChange(of: appModel.paletteHost.isVisible) { vis in
                if !vis { showPalette = false }
            }
```

- [ ] **Step 3: Replace SaveSelection block**

Edit `Sources/App/ContentView.swift:71-87`:

Old:
```swift
            if let initial = saveSelectionText {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .onTapGesture { saveSelectionText = nil }
                    .zIndex(40)
                SaveSelectionAsMemoryModal(
                    initialText: initial,
                    projects: Array(Set(appModel.memoryStore.nodes.compactMap { $0.projectCwd })).sorted(),
                    onSave: { req in
                        _ = try? SaveSelectionAsMemory.writeMemory(req)
                        saveSelectionText = nil
                        Task { await appModel.memoryStore.refresh() }
                    },
                    onCancel: { saveSelectionText = nil }
                )
                .zIndex(41)
            }
```

New:
```swift
            ModalScrim(
                isPresented: Binding(
                    get: { saveSelectionText != nil },
                    set: { if !$0 { saveSelectionText = nil } }
                ),
                reduceMotion: appModel.settings.appearance.reduceMotion,
                onScrimTap: { saveSelectionText = nil }
            ) {
                if let initial = saveSelectionText {
                    SaveSelectionAsMemoryModal(
                        initialText: initial,
                        projects: Array(Set(appModel.memoryStore.nodes.compactMap { $0.projectCwd })).sorted(),
                        onSave: { req in
                            _ = try? SaveSelectionAsMemory.writeMemory(req)
                            saveSelectionText = nil
                            Task { await appModel.memoryStore.refresh() }
                        },
                        onCancel: { saveSelectionText = nil }
                    )
                }
            }
            .zIndex(40)
```

- [ ] **Step 4: Verify dismissPalette no longer sets showPalette directly**

Edit `Sources/App/ContentView.swift:110-113`:

Old:
```swift
    private func dismissPalette() {
        appModel.paletteHost.reset()
        showPalette = false
    }
```

New:
```swift
    private func dismissPalette() {
        // Setting isVisible = false on the host fires .onChange and drives
        // showPalette to false, keeping the host as a single source of truth.
        appModel.paletteHost.reset()
    }
```

- [ ] **Step 5: Build and test**

Run: `swift build && swift test`
Expected: build succeeds, all tests pass.

- [ ] **Step 6: Manual smoke**

Launch the app:
- Trigger memory picker (e.g., the keyboard shortcut bound to `nustoOpenMemoryPicker`) → expect scale+fade entry, scrim tap dismisses with scale+fade exit.
- ⌘P opens command palette → same.
- Trigger save-selection-as-memory → same.

- [ ] **Step 7: Commit**

```bash
git add Sources/App/ContentView.swift
git commit -m "$(cat <<'EOF'
refactor(app): port three modal sites to ModalScrim wrapper

MemoryPickerSheet, PaletteHostView, and SaveSelectionAsMemoryModal now
share a single dim-scrim + scale/opacity entry. Each site supplies its
own onScrimTap handler so palette dismissal still calls
paletteHost.reset() rather than stomping showPalette directly.
EOF
)"
```

---

## Task 7: Atlas Inline Transitions (Empty↔Populated, Computing Layout)

**Files:**
- Modify: `Sources/Atlas/UI/AtlasFullMode.swift:26-47`
- Modify: `Sources/Atlas/UI/AtlasGraphView.swift:107-110` (and its init)

- [ ] **Step 1: Convert AtlasFullMode body Group → ZStack with crossfade**

Edit `Sources/Atlas/UI/AtlasFullMode.swift:26-47`:

Old:
```swift
    var body: some View {
        Group {
            if store.nodes.isEmpty {
                emptyContent
            } else {
                populatedContent
            }
        }
        .background(Palette.background)
        .onExitCommand { onClose() }
```

New:
```swift
    var body: some View {
        ZStack {
            if store.nodes.isEmpty {
                emptyContent
                    .transition(.opacity)
            } else {
                populatedContent
                    .transition(.opacity)
            }
        }
        .background(Palette.background)
        .animation(
            nustoAnimation(.nustoBar, reduceMotion: reduceMotion),
            value: store.nodes.isEmpty
        )
        .onExitCommand { onClose() }
```

(Note: `.background(Palette.background)` stays — the inset wrapper now provides the rounded mask, but the inner background needs to still paint or you'll see through to the scrim.)

- [ ] **Step 2: Add `reduceMotion` parameter to AtlasGraphView**

Look at the `AtlasGraphView` declaration (around line 30). Find:

```swift
struct AtlasGraphView: View {
    @ObservedObject var store: MemoryStore
    @Binding var selectedNodeId: UUID?
    let visibleNodeIds: Set<UUID>
    // ... etc
```

Add `let reduceMotion: Bool` property (place after the existing `let visibleNodeIds:` line).

Then update the call site in `AtlasFullMode.swift` `populatedContent`:

Old (around line 83-87):
```swift
                AtlasGraphView(
                    store: store,
                    selectedNodeId: $selectedNodeId,
                    visibleNodeIds: visibleIds
                )
```

New:
```swift
                AtlasGraphView(
                    store: store,
                    selectedNodeId: $selectedNodeId,
                    visibleNodeIds: visibleIds,
                    reduceMotion: reduceMotion
                )
```

- [ ] **Step 3: Wrap "Computing layout…" with transition + animation**

Edit `Sources/Atlas/UI/AtlasGraphView.swift:107-110`:

Old:
```swift
                if !store.nodes.isEmpty && layout.isEmpty {
                    Text("Computing layout…")
                        .foregroundColor(Palette.subtleText)
                }
```

New:
```swift
                if !store.nodes.isEmpty && layout.isEmpty {
                    Text("Computing layout…")
                        .foregroundColor(Palette.subtleText)
                        .transition(.opacity)
                }
```

Then find the existing `.animation(.easeInOut(duration: 0.18), value: focusId)` chain (around line 134). Add immediately after the existing `.animation` modifiers:

```swift
            .animation(
                nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
                value: layout.isEmpty
            )
```

- [ ] **Step 4: Build**

Run: `swift build`
Expected: build succeeds.

- [ ] **Step 5: Manual smoke**

Launch the app with no memories yet, then trigger demo-seed (or add one) — empty state should crossfade to graph, not pop. With nothing yet computed, "Computing layout…" should also fade in/out.

- [ ] **Step 6: Commit**

```bash
git add Sources/Atlas/UI/AtlasFullMode.swift Sources/Atlas/UI/AtlasGraphView.swift
git commit -m "$(cat <<'EOF'
feat(atlas): crossfade empty↔populated and Computing-layout text

AtlasFullMode body becomes a ZStack so SwiftUI can run an opacity
transition between the empty-state and populated-graph branches.
AtlasGraphView wraps its 'Computing layout…' label in the same
.transition(.opacity) + .nustoInline animation pair.
EOF
)"
```

---

## Task 8: Sidebar Inline Transitions (WorkspaceTabRow + AISubtitleRow)

**Files:**
- Modify: `Sources/Sidebar/WorkspaceTabRow.swift`
- Modify: `Sources/Sidebar/AISubtitleRow.swift`
- Modify: `Sources/Sidebar/SidebarShell.swift` (plumb reduceMotion to children)

- [ ] **Step 1: Add `reduceMotion` param to WorkspaceTabRow**

Edit `Sources/Sidebar/WorkspaceTabRow.swift:19-58`. Add a `let reduceMotion: Bool` field after `let onFocusPane: (UUID) -> Void` (line 28), and add the corresponding init parameter and assignment.

Updated declaration (lines 19-58):
```swift
struct WorkspaceTabRow: View {
    let workspace: Workspace
    let isActive: Bool
    let isIdle: Bool
    let reduceMotion: Bool
    let onSelect: () -> Void
    let onRename: (String) -> Void
    let onInjectDemoAIPanes: () -> Void
    /// Called when an AI subtitle row is plain-clicked. Receives the pane id;
    /// the caller is responsible for activating the workspace + focusing the pane.
    let onFocusPane: (UUID) -> Void

    /// Live AI session map per pane. Re-renders the subtitle list when the
    /// poller detects claude / codex starts or stops.
    @ObservedObject private var aiRegistry: PaneAIRegistry = .shared

    @StateObject private var renameVM: WorkspaceTabRenameVM
    @State private var lastTapAt: Date?

    /// Click cadence required to enter rename: a second click on an already-selected
    /// row within this many seconds switches the row to edit mode.
    private static let editGapWindow: TimeInterval = 0.45

    init(
        workspace: Workspace,
        isActive: Bool,
        isIdle: Bool,
        reduceMotion: Bool,
        onSelect: @escaping () -> Void,
        onRename: @escaping (String) -> Void,
        onInjectDemoAIPanes: @escaping () -> Void = {},
        onFocusPane: @escaping (UUID) -> Void = { _ in }
    ) {
        self.workspace = workspace
        self.isActive = isActive
        self.isIdle = isIdle
        self.reduceMotion = reduceMotion
        self.onSelect = onSelect
        self.onRename = onRename
        self.onInjectDemoAIPanes = onInjectDemoAIPanes
        self.onFocusPane = onFocusPane
        _renameVM = StateObject(wrappedValue: WorkspaceTabRenameVM(initialName: workspace.name))
    }
```

- [ ] **Step 2: Wrap rename swap and active-capsule overlay**

Edit `Sources/Sidebar/WorkspaceTabRow.swift:79-119` (`tabRow`):

Old:
```swift
    private var tabRow: some View {
        HStack(spacing: 8) {
            if renameVM.isEditing {
                TabRenameField(vm: renameVM, onCommit: { name in
                    onRename(name)
                })
            } else {
                Text(workspace.name)
                    .font(Typography.tabTitle)
                    .foregroundColor(titleColor)
                    .tracking(LetterSpacing.body)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(minHeight: 34)
        .background(rowBackground)
        .overlay(alignment: .leading) {
            if isActive {
                Capsule(style: .continuous)
                    .fill(Palette.cyan)
                    .frame(width: 3)
                    .padding(.vertical, 8)
                    .padding(.leading, 0)
            }
        }
```

New:
```swift
    private var tabRow: some View {
        HStack(spacing: 8) {
            ZStack {
                if renameVM.isEditing {
                    TabRenameField(vm: renameVM, onCommit: { name in
                        onRename(name)
                    })
                    .transition(.opacity)
                } else {
                    Text(workspace.name)
                        .font(Typography.tabTitle)
                        .foregroundColor(titleColor)
                        .tracking(LetterSpacing.body)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .transition(.opacity)
                }
            }
            .animation(
                nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
                value: renameVM.isEditing
            )
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(minHeight: 34)
        .background(rowBackground)
        .overlay(alignment: .leading) {
            ZStack(alignment: .leading) {
                if isActive {
                    Capsule(style: .continuous)
                        .fill(Palette.cyan)
                        .frame(width: 3)
                        .padding(.vertical, 8)
                        .padding(.leading, 0)
                        .transition(.opacity)
                }
            }
            .animation(
                nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
                value: isActive
            )
        }
```

- [ ] **Step 3: Add `reduceMotion` param to AISubtitleRow**

Edit `Sources/Sidebar/AISubtitleRow.swift:13-21`:

Old:
```swift
struct AISubtitleRow: View {
    let kind: AIKind
    let cwd: String?
    let isBusy: Bool
    let hasAttention: Bool
    /// Plain-click handler. Switches to the owning workspace and focuses
    /// the pane this subtitle represents.
    var onFocus: () -> Void = {}
```

New:
```swift
struct AISubtitleRow: View {
    let kind: AIKind
    let cwd: String?
    let isBusy: Bool
    let hasAttention: Bool
    let reduceMotion: Bool
    /// Plain-click handler. Switches to the owning workspace and focuses
    /// the pane this subtitle represents.
    var onFocus: () -> Void = {}
```

- [ ] **Step 4: Wrap status glyph + affordance line**

Edit `Sources/Sidebar/AISubtitleRow.swift:25-62` (the `body`):

Replace the `.overlay(alignment: .leading)` block (lines 41-48):

Old:
```swift
        .overlay(alignment: .leading) {
            if isHovered && commandHeld {
                Rectangle()
                    .fill(Palette.cyan)
                    .frame(width: 2)
                    .padding(.leading, 0)
            }
        }
```

New:
```swift
        .overlay(alignment: .leading) {
            ZStack(alignment: .leading) {
                if isHovered && commandHeld {
                    Rectangle()
                        .fill(Palette.cyan)
                        .frame(width: 2)
                        .padding(.leading, 0)
                        .transition(.opacity)
                }
            }
            .animation(
                nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
                value: isHovered && commandHeld
            )
        }
```

Then edit the `statusGlyph` ViewBuilder (lines 68-81):

Old:
```swift
    @ViewBuilder
    private var statusGlyph: some View {
        if isBusy {
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.mini)
                .scaleEffect(0.6)
                .frame(width: 12, height: 12)
        } else if hasAttention {
            Circle()
                .fill(Color(red: 1.0, green: 0.32, blue: 0.32))
                .frame(width: 6, height: 6)
        }
    }
```

New (wrap in ZStack so opacity transitions render between branches):
```swift
    @ViewBuilder
    private var statusGlyph: some View {
        ZStack {
            if isBusy {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.mini)
                    .scaleEffect(0.6)
                    .frame(width: 12, height: 12)
                    .transition(.opacity)
            } else if hasAttention {
                Circle()
                    .fill(Color(red: 1.0, green: 0.32, blue: 0.32))
                    .frame(width: 6, height: 6)
                    .transition(.opacity)
            }
        }
        .animation(
            nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
            value: GlyphState(isBusy: isBusy, hasAttention: hasAttention)
        )
    }
```

Add this private equatable struct at the end of the file (after the `MonitorView` private final class, but before its closing brace — i.e., still inside `private struct ModifierKeyMonitor`'s file scope but as a separate type — actually outside both, just before the file's last `}` brace, at top file level next to the `extension View`):

Actually, place the struct at the bottom of the file, **outside** all other structs (file-level):

```swift
/// Tri-state key for status glyph animation: SwiftUI's `value:` parameter
/// for `.animation(_:value:)` requires an Equatable; bools alone can't
/// distinguish the (busy, attention) combination.
private struct GlyphState: Equatable {
    let isBusy: Bool
    let hasAttention: Bool
}
```

- [ ] **Step 5: Update WorkspaceTabRow's AISubtitleRow call**

Edit `Sources/Sidebar/WorkspaceTabRow.swift:67-75`:

Old:
```swift
            ForEach(workspace.aiSessions(using: aiRegistry)) { session in
                AISubtitleRow(
                    kind: session.kind,
                    cwd: session.cwd,
                    isBusy: aiRegistry.isBusy(session.pane.id),
                    hasAttention: aiRegistry.hasAttention(session.pane.id),
                    onFocus: { onFocusPane(session.pane.id) }
                )
            }
```

New:
```swift
            ForEach(workspace.aiSessions(using: aiRegistry)) { session in
                AISubtitleRow(
                    kind: session.kind,
                    cwd: session.cwd,
                    isBusy: aiRegistry.isBusy(session.pane.id),
                    hasAttention: aiRegistry.hasAttention(session.pane.id),
                    reduceMotion: reduceMotion,
                    onFocus: { onFocusPane(session.pane.id) }
                )
            }
```

- [ ] **Step 6: Plumb reduceMotion from SidebarShell to WorkspaceTabRow**

In `Sources/Sidebar/SidebarShell.swift`, find the call site that constructs `WorkspaceTabRow(...)` and add `reduceMotion: bgController.reduceMotion` (or whatever existing settings handle is plumbed — check the file). Use this command to find:

Run: `grep -n "WorkspaceTabRow(" /Users/quying/work/worktree_path/nusto/Sources/Sidebar/SidebarShell.swift`

If `SidebarShell` already has `@EnvironmentObject var appModel: AppModel`, read directly:
```swift
WorkspaceTabRow(
    ...,
    reduceMotion: appModel.settings.appearance.reduceMotion,
    ...
)
```

If `SidebarShell` doesn't have appModel access, add an `@EnvironmentObject var appModel: AppModel` property at the top of the struct (it's already injected at the app root) and use it in the call.

- [ ] **Step 7: Build**

Run: `swift build`
Expected: build succeeds. If it fails on AISubtitleRow's `GlyphState`, ensure the type is at file scope (not nested), and ensure `Equatable` conformance is automatic (it is, since both members are Bool).

- [ ] **Step 8: Manual smoke**

Launch the app:
- Double-click an active workspace tab → text fades to rename field, not pop.
- Switch active workspace → cyan capsule fades on/off, not pops.
- Hold ⌘ over an AI subtitle → cyan affordance line fades in.
- Trigger an AI session start → spinner fades into the status slot.

- [ ] **Step 9: Commit**

```bash
git add Sources/Sidebar/WorkspaceTabRow.swift Sources/Sidebar/AISubtitleRow.swift Sources/Sidebar/SidebarShell.swift
git commit -m "$(cat <<'EOF'
feat(sidebar): crossfade tab rename, active capsule, and AI status glyph

WorkspaceTabRow gains a reduceMotion parameter and wraps both the
name↔rename swap and the active-tab capsule overlay in opacity
transitions. AISubtitleRow does the same for the ⌘-hover affordance
line and the spinner/red-dot status glyph. SidebarShell threads
appModel.settings.appearance.reduceMotion into the row.
EOF
)"
```

---

## Task 9: Pane Search Overlay Status Slot

**Files:**
- Modify: `Sources/Pane/PaneSearchOverlay.swift`

**Plumbing note:** `PaneSearchOverlay` is currently rendered from `PaneTreeView` (which already has a `reduceMotion: Bool`). Threading is straightforward.

- [ ] **Step 1: Find the call site**

Run: `grep -n "PaneSearchOverlay(" /Users/quying/work/worktree_path/nusto/Sources/Pane/`
Note the file/line for editing in Step 4.

- [ ] **Step 2: Add `reduceMotion` to PaneSearchOverlay**

Edit `Sources/Pane/PaneSearchOverlay.swift:23-30`:

Old:
```swift
struct PaneSearchOverlay: View {
    @ObservedObject var state: PaneSearchState
    let onQueryChanged: (String) -> Void
    let onNext: () -> Void
    let onPrev: () -> Void
    let onClose: () -> Void
    let onToggleCase: () -> Void
    let onToggleRegex: () -> Void
```

New:
```swift
struct PaneSearchOverlay: View {
    @ObservedObject var state: PaneSearchState
    let reduceMotion: Bool
    let onQueryChanged: (String) -> Void
    let onNext: () -> Void
    let onPrev: () -> Void
    let onClose: () -> Void
    let onToggleCase: () -> Void
    let onToggleRegex: () -> Void
```

- [ ] **Step 3: Wrap statusSlot branches with ZStack + transitions**

Edit `Sources/Pane/PaneSearchOverlay.swift:87-106`:

Old:
```swift
    @ViewBuilder private var statusSlot: some View {
        if state.loading {
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.7)
        } else {
            switch state.resultStatus {
            case .idle:
                EmptyView()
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
```

New:
```swift
    @ViewBuilder private var statusSlot: some View {
        ZStack {
            if state.loading {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.7)
                    .transition(.opacity)
            } else {
                switch state.resultStatus {
                case .idle:
                    EmptyView()
                case .noMatch:
                    Text("No match")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color(red: 0.99, green: 0.65, blue: 0.65))
                        .transition(.opacity)
                case .results(let total, let current):
                    Text("\(current) / \(total)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.secondary)
                        .transition(.opacity)
                }
            }
        }
        .animation(
            nustoAnimation(.nustoBar, reduceMotion: reduceMotion),
            value: SearchStatusKey(state: state)
        )
    }
```

Add at end of file (file-scope, before the closing of the file):

```swift
/// Equatable key spanning loading + resultStatus so the status slot
/// animates on either the loading↔result swap or one of the result
/// sub-states changing.
private struct SearchStatusKey: Equatable {
    let loading: Bool
    let kind: Int
    let count: Int

    init(state: PaneSearchState) {
        self.loading = state.loading
        switch state.resultStatus {
        case .idle:
            kind = 0; count = 0
        case .noMatch:
            kind = 1; count = 0
        case .results(let total, let current):
            kind = 2; count = total &* 100_000 &+ current
        }
    }
}
```

- [ ] **Step 4: Update the call site**

Edit the `PaneSearchOverlay(...)` call (file/line found in Step 1) — add `reduceMotion: reduceMotion,` (or whatever the local name is in `PaneTreeView`) right after `state:`. PaneTreeView already takes `reduceMotion: Bool` so it's a one-line addition.

- [ ] **Step 5: Build**

Run: `swift build`
Expected: build succeeds.

- [ ] **Step 6: Manual smoke**

Launch the app, focus a pane, press the find shortcut. Type a query that matches → counter `1 / 5` fades in. Type a non-matching query → "No match" crossfades. Type fast → spinner fades in/out without popping.

- [ ] **Step 7: Commit**

```bash
git add Sources/Pane/PaneSearchOverlay.swift Sources/Pane/PaneTreeView.swift
git commit -m "$(cat <<'EOF'
feat(pane): crossfade search-status slot between loading/match/no-match

PaneSearchOverlay's right-side status slot is wrapped in a ZStack with
.transition(.opacity) on each branch and an animation keyed on a
composite SearchStatusKey so any state transition triggers the fade.
EOF
)"
```

---

## Task 10: Context Popover Inline (3 files + plumbing)

**Files:**
- Modify: `Sources/Pane/ContextPopover/ContextPopoverContent.swift`
- Modify: `Sources/Pane/ContextPopover/CategoryList.swift`
- Modify: `Sources/Pane/ContextPopover/EvictSuggestPanel.swift`
- Modify: caller of `ContextPopoverContent` (find with grep — likely in `Pane/PaneFooterBar.swift`)

- [ ] **Step 1: Find caller of ContextPopoverContent**

Run: `grep -rn "ContextPopoverContent(" /Users/quying/work/worktree_path/nusto/Sources/`
Note the call site (likely in `PaneFooterBar.swift`) for Step 5.

- [ ] **Step 2: Add reduceMotion to ContextPopoverContent + wrap empty↔list**

Edit `Sources/Pane/ContextPopover/ContextPopoverContent.swift:14-47`:

Old:
```swift
struct ContextPopoverContent: View {
    @ObservedObject var store: ContextInventoryStore
    let kind: AIKind

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().background(Color.white.opacity(0.06))

            if store.allItems.isEmpty {
                emptyState
            } else {
                CategoryList(store: store)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)

                if kind == .claudeCode {
                    Divider().background(Color.white.opacity(0.06))
                    EvictSuggestPanel(store: store, onApplyHint: { })
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                }
            }
        }
```

New:
```swift
struct ContextPopoverContent: View {
    @ObservedObject var store: ContextInventoryStore
    let kind: AIKind
    let reduceMotion: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().background(Color.white.opacity(0.06))

            ZStack {
                if store.allItems.isEmpty {
                    emptyState
                        .transition(.opacity)
                } else {
                    VStack(spacing: 0) {
                        CategoryList(store: store, reduceMotion: reduceMotion)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)

                        if kind == .claudeCode {
                            Divider().background(Color.white.opacity(0.06))
                            EvictSuggestPanel(
                                store: store,
                                reduceMotion: reduceMotion,
                                onApplyHint: { }
                            )
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                        }
                    }
                    .transition(.opacity)
                }
            }
            .animation(
                nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
                value: store.allItems.isEmpty
            )
        }
```

- [ ] **Step 3: Add reduceMotion + animate expand/collapse in CategoryList**

Edit `Sources/Pane/ContextPopover/CategoryList.swift:19-66`:

Old:
```swift
struct CategoryList: View {
    @ObservedObject var store: ContextInventoryStore
    @State private var expanded: Set<ContextCategory> = []

    var body: some View {
        ScrollView {
            VStack(spacing: 3) {
                ForEach(ContextCategory.allCases, id: \.self) { cat in
                    let total = store.tokens(in: cat)
                    if total > 0 {
                        categoryHeader(cat, total: total)
                        if expanded.contains(cat) {
                            ForEach(store.items(in: cat)) { item in
                                InventoryRow(item: item, isCached: cachedFraction(for: cat) > 0.5)
                                    .padding(.leading, 12)
                            }
                        }
                    }
                }
            }
        }
    }

    private func categoryHeader(_ cat: ContextCategory, total: Int) -> some View {
        Button {
            if expanded.contains(cat) { expanded.remove(cat) } else { expanded.insert(cat) }
        } label: {
            ...
        }
        .buttonStyle(.plain)
    }
```

New (only the affected slices shown; preserve the unchanged inner button label HStack):

```swift
struct CategoryList: View {
    @ObservedObject var store: ContextInventoryStore
    let reduceMotion: Bool
    @State private var expanded: Set<ContextCategory> = []

    var body: some View {
        ScrollView {
            VStack(spacing: 3) {
                ForEach(ContextCategory.allCases, id: \.self) { cat in
                    let total = store.tokens(in: cat)
                    if total > 0 {
                        categoryHeader(cat, total: total)
                        if expanded.contains(cat) {
                            ForEach(store.items(in: cat)) { item in
                                InventoryRow(item: item, isCached: cachedFraction(for: cat) > 0.5)
                                    .padding(.leading, 12)
                                    .transition(.nustoBar)
                            }
                        }
                    }
                }
            }
            .animation(
                nustoAnimation(.nustoBar, reduceMotion: reduceMotion),
                value: expanded
            )
        }
    }

    private func categoryHeader(_ cat: ContextCategory, total: Int) -> some View {
        Button {
            withAnimation(nustoAnimation(.nustoBar, reduceMotion: reduceMotion)) {
                if expanded.contains(cat) { expanded.remove(cat) } else { expanded.insert(cat) }
            }
        } label: {
            HStack {
                Text(expanded.contains(cat) ? "▾" : "▸")
                    .foregroundColor(Palette.subtleText)
                Text(cat.label.uppercased())
                    .font(Typography.tag)
                    .foregroundColor(cat.color)
                    .tracking(LetterSpacing.tag)
                Text("· \(store.items(in: cat).count) items")
                    .font(Typography.body)
                    .foregroundColor(Palette.subtleText)
                Spacer()
                Text("\(total / 1000)k")
                    .font(Typography.body)
                    .foregroundColor(Palette.foreground)
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Color.white.opacity(0.02))
        }
        .buttonStyle(.plain)
    }
```

(Note: `withAnimation(nil) { ... }` is valid SwiftUI and is the right thing for reduce-motion — the `.toggle` still runs but no animation drives the resulting view diff.)

- [ ] **Step 4: Add reduceMotion + animate candidate in EvictSuggestPanel**

Edit `Sources/Pane/ContextPopover/EvictSuggestPanel.swift:19-61`:

Old:
```swift
struct EvictSuggestPanel: View {
    @ObservedObject var store: ContextInventoryStore
    let onApplyHint: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("▸ EVICT SUGGEST")
                .font(Typography.sectionLabel)
                .foregroundColor(Palette.success)
                .tracking(LetterSpacing.sectionLabel)

            if let candidate = topEvictCandidate {
                ...
            } else {
                Text("No items to evict")
                    .font(Typography.body)
                    .foregroundColor(Palette.subtleText)
            }
        }
        ...
    }
```

New:
```swift
struct EvictSuggestPanel: View {
    @ObservedObject var store: ContextInventoryStore
    let reduceMotion: Bool
    let onApplyHint: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("▸ EVICT SUGGEST")
                .font(Typography.sectionLabel)
                .foregroundColor(Palette.success)
                .tracking(LetterSpacing.sectionLabel)

            ZStack(alignment: .topLeading) {
                if let candidate = topEvictCandidate {
                    candidateView(candidate)
                        .transition(.nustoBar)
                } else {
                    Text("No items to evict")
                        .font(Typography.body)
                        .foregroundColor(Palette.subtleText)
                        .transition(.opacity)
                }
            }
            .animation(
                nustoAnimation(.nustoBar, reduceMotion: reduceMotion),
                value: topEvictCandidate?.id
            )
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(Palette.success.opacity(0.2), lineWidth: 1)
        )
    }

    private func candidateView(_ candidate: ContextItem) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(candidate.displayName)
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
                .lineLimit(2)

            Text("untouched \(store.currentTurn - candidate.lastTouchedAtTurn) turns")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)

            Text("−\(candidate.tokenCount / 1000)k")
                .font(Typography.body)
                .foregroundColor(Palette.success)
                .padding(.top, 4)

            Button("APPLY ⏎") { onApplyHint() }
                .buttonStyle(.borderedProminent)
                .tint(Palette.cyan)
                .padding(.top, 4)
        }
    }

    private var topEvictCandidate: ContextItem? {
        let candidates = store.allItems.filter { $0.category == .files }
        return candidates.max { lhs, rhs in
            // Score = tokens × cold-ness
            let lhsCold = (store.currentTurn - lhs.lastTouchedAtTurn) + 1
            let rhsCold = (store.currentTurn - rhs.lastTouchedAtTurn) + 1
            return (lhs.tokenCount * lhsCold) < (rhs.tokenCount * rhsCold)
        }
    }
}
```

- [ ] **Step 5: Update caller of ContextPopoverContent to pass reduceMotion**

Open the call site identified in Step 1 and add `reduceMotion: <whatever-is-available>` to the `ContextPopoverContent(...)` invocation. If the caller doesn't have reduceMotion, plumb it the same way: read `appModel.settings.appearance.reduceMotion` at the highest level that owns appModel and pass down.

For most cases, `PaneTreeView` already takes `reduceMotion: Bool` and `PaneFooterBar` is a child of it — so add a `reduceMotion` param to `PaneFooterBar` too and pass through.

- [ ] **Step 6: Build**

Run: `swift build`
Expected: build succeeds.

- [ ] **Step 7: Manual smoke**

Launch the app, attach an active Claude session to a pane, open the CTX popover from the footer:
- Empty state visible while the first turn loads → fades to category list.
- Click a category header → child rows slide-in from top + fade.
- After a turn that produces eviction candidates → candidate fades in.

- [ ] **Step 8: Commit**

```bash
git add Sources/Pane/ContextPopover/ContextPopoverContent.swift Sources/Pane/ContextPopover/CategoryList.swift Sources/Pane/ContextPopover/EvictSuggestPanel.swift Sources/Pane/PaneFooterBar.swift Sources/Pane/PaneTreeView.swift
git commit -m "$(cat <<'EOF'
feat(context): animate empty↔list, category expand, evict candidate

ContextPopoverContent crossfades between empty state and the
populated list. CategoryList expand/collapse uses .nustoBar (slide+fade
from top) wrapped in withAnimation. EvictSuggestPanel candidate fades
in via .nustoBar. reduceMotion is plumbed through PaneTreeView →
PaneFooterBar → these views.
EOF
)"
```

---

## Task 11: PaletteHost Result Router

**Files:**
- Modify: `Sources/PaletteHost/PaletteHost.swift:125-167` (`resultsArea`)

- [ ] **Step 1: Wrap resultsArea switch with ZStack crossfade**

Edit `Sources/PaletteHost/PaletteHost.swift:125-167`:

Old:
```swift
    @ViewBuilder
    private var resultsArea: some View {
        switch host.prefix {
        case .memory:
            ...
        case .context:
            ...
        case .pane:
            paneResults

        case .all:
            Text("Type a prefix: memory: / context: / pane:")
                .padding()
                .foregroundColor(Palette.subtleText)
        }
    }
```

New (preserve the inner case bodies; only wrap and tag transitions):

```swift
    @ViewBuilder
    private var resultsArea: some View {
        ZStack {
            switch host.prefix {
            case .memory:
                memoryResults
                    .transition(.opacity)
            case .context:
                Text("context: routing — see Plan 4 ContextRouter")
                    .padding()
                    .transition(.opacity)
            case .pane:
                paneResults
                    .transition(.opacity)
            case .all:
                Text("Type a prefix: memory: / context: / pane:")
                    .padding()
                    .foregroundColor(Palette.subtleText)
                    .transition(.opacity)
            }
        }
        .animation(
            nustoAnimation(.nustoInline, reduceMotion: appModel.settings.appearance.reduceMotion),
            value: host.prefix
        )
    }

    private var memoryResults: some View {
        let hits = MemoryPaletteRouter.search(query: host.query, in: appModel.memoryStore)
        return ScrollView {
            ForEach(hits) { hit in
                Button {
                    host.reset()
                    inputText = ""
                    NotificationCenter.default.post(name: .nustoOpenAtlasFullMode, object: nil)
                } label: {
                    HStack {
                        LetterformTag(hit.node.source.label.uppercased(),
                                       color: hit.node.source.color, style: .chip)
                        Text(hit.node.displayName)
                            .foregroundColor(Palette.foreground)
                        Spacer()
                        Text("\(hit.node.hitCount) hits")
                            .foregroundColor(Palette.subtleText)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxHeight: 360)
    }
```

(The inline `case .memory` body was extracted into `memoryResults` so `ZStack` switch branches can each be a single expression. The `case .context` body — which previously had a multi-line comment and pre-Plan-5 placeholder — collapses to its single Text expression. The notification post site uses the new `.nustoOpenAtlasFullMode` from Task 3.)

- [ ] **Step 2: Build**

Run: `swift build`
Expected: build succeeds.

- [ ] **Step 3: Manual smoke**

Launch the app, ⌘P, type `memory:`, then change the query — results crossfade. Type `pane:` — pane list crossfades in.

- [ ] **Step 4: Commit**

```bash
git add Sources/PaletteHost/PaletteHost.swift
git commit -m "$(cat <<'EOF'
feat(palette): crossfade between result categories on prefix change

Wraps the resultsArea switch in a ZStack so SwiftUI can run an opacity
transition when host.prefix changes. memory: result code is split into
a `memoryResults` view to keep each switch branch a single expression.
EOF
)"
```

---

## Task 12: Final Verification + Smoke Test Doc

**Files:**
- Modify: `docs/smoke-test.md` (append section)

- [ ] **Step 1: Run full test suite**

Run: `swift test`
Expected: all tests pass (existing + new AnimationTokenTests).

- [ ] **Step 2: Run a clean build**

Run: `swift build -c release`
Expected: build succeeds, no warnings introduced by this branch.

- [ ] **Step 3: Confirm no stale references to the renamed notification**

Run: `grep -rn "nustoToggleAtlasFullMode" /Users/quying/work/worktree_path/nusto/`
Expected: zero matches in `Sources/` and `Tests/`. (Hits in `docs/superpowers/specs/...` referencing the old name in the design discussion are fine.)

- [ ] **Step 4: Append the animation regression checklist to smoke-test.md**

Edit `docs/smoke-test.md`. Append at the end:

```markdown
## Animation regression (added 2026-05-05)

Open the app with system Reduce-Motion **OFF**.

**Modals** — expect 0.22s scale+fade in/out:
- [ ] ⌘⇧M opens Atlas with scale-and-fade entry; scrim dims around a 28pt-inset card
- [ ] Top-left ✕ closes Atlas with scale-and-fade exit
- [ ] Click on the dim scrim outside Atlas closes it
- [ ] Esc inside Atlas closes it
- [ ] Hover the ✕: red highlight + red border appears
- [ ] Right side of Atlas toolbar shows "⌘⇧M · ESC" hint text (informational)
- [ ] ⌘P opens command palette with scale-and-fade
- [ ] Memory Picker (insert-memory shortcut) scales-and-fades in and out
- [ ] Save-Selection-As-Memory modal scales-and-fades in and out

**Inline** — expect crossfade or slide, never an instant pop:
- [ ] Double-click an active workspace tab → name fades to rename field
- [ ] Switch active workspace → cyan capsule fades, doesn't pop
- [ ] AI session start in pane → spinner fades into AI subtitle status slot
- [ ] Hold ⌘ over an AI subtitle row → cyan affordance line fades in
- [ ] Pane search overlay status: type to match → counter crossfades
- [ ] Pane search overlay status: type unmatched → "No match" crossfades
- [ ] Context popover with empty session → empty state fades to category list when context arrives
- [ ] Context popover category header click → child rows slide-in from top + fade
- [ ] Context popover (Claude only): eviction candidate fades in once available
- [ ] Atlas with no nodes → fades to populated graph when memories load
- [ ] AtlasGraphView "Computing layout…" appears/disappears via fade
- [ ] Palette result types: switch query prefix (memory: → pane: → memory:) → results crossfade

**Reduce-Motion ON** (System Settings → Accessibility → Display → Reduce motion):
- [ ] Re-test all of the above — every transition becomes instantaneous
- [ ] Nothing is stuck or missing; all three Atlas escape routes still work
- [ ] All three modals still open and close on their respective triggers
```

- [ ] **Step 5: Manual smoke run**

Run the app and walk through every checkbox above (with Reduce-Motion off, then on). Mark each item completed. Note any regressions.

- [ ] **Step 6: Commit**

```bash
git add docs/smoke-test.md
git commit -m "$(cat <<'EOF'
docs(smoke-test): add animation regression checklist

Captures the 13 in-scope state transitions and the three-route Atlas
escape behavior, plus a Reduce-Motion verification block. Used for
manual regression after future changes touch these surfaces.
EOF
)"
```

---

## Verification Summary

When the plan is fully executed:

- 4 commits added to the codebase that establish foundation (tokens + scrim wrapper)
- 8 commits add per-surface animations
- 1 final commit adds the smoke-test checklist
- All existing automated tests still pass
- `swift test --filter AnimationTokenTests` adds 5 new passing tests
- Manual smoke run completes with no regressions noted
- `grep nustoToggleAtlasFullMode` returns zero hits under `Sources/` or `Tests/`
