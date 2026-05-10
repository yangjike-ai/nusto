# UI Pass — Plan 3: Pane Close UX

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Six discoverable close paths, the close pill (β-style overlay), the onboarding hint, full-fat undo close (PTY preserved 5 seconds), bulk close, streaming confirm, and the empty-workspace state — without adding any permanent visible chrome to pane bodies.

**Architecture:** A new SwiftUI component `PaneCloseAffordance` is the universal close pill, anchored at `bottom: 5pt; left: 10pt` of any pane. It overlays chip / OwnerSwatch / nothing depending on pane kind. A SwiftUI `.contextMenu` wrapper on the pane chrome (footer / non-terminal areas) gives right-click a menu even when the terminal is in mouse-reporting mode. Undo lives in `AppModel.PaneUndoBuffer` — closed panes are detached from the visible tree but their `PaneTerminalRegistry` entry and PTY survive 5 seconds; a Combine timer finalizes them. Undo restores by re-inserting at the captured tree position and re-attaching the live surface.

**Tech Stack:** Swift 5.10 + SwiftUI/AppKit, Combine, existing `PaneTerminalRegistry`, `PaneTreeView`, `PaneFooterBar`, `BrowserFooterBar`, `PaletteHostController`, `PaneAIRegistry.isStreaming`.

**Spec:** `docs/superpowers/specs/2026-05-11-pane-ux-and-platform-pass-design.md` (§A.2 - §A.9)

**Depends on:** Plan 1 (string catalog), Plan 2 (notification names + menu bar).

---

## Verification commands

| Purpose | Command |
| --- | --- |
| Build | `xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 \| tail -10` |
| Test | `xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' test 2>&1 \| tail -40` |
| Single test | `xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/<TestClass> test 2>&1 \| tail -30` |
| Regen xcodeproj | `cd /Users/quying/work/gitlab/nusto && xcodegen generate` |

---

## Task 1: Right-click bug fix — chrome context menu wrapper

**Files:**
- Modify: `Sources/Pane/Pane.swift` (the SwiftUI wrapper, NOT `GhosttyTerminalView`)

The terminal text region's `menu(for:)` correctly suppresses the Cocoa menu when the CLI captures mouse. Add a SwiftUI `.contextMenu` to the pane chrome (footer / borders / non-terminal area) so right-click on chrome always works.

- [ ] **Step 1: Add catalog entries for menu items**

Add to `Resources/Localizable.xcstrings`:

```json
"pane.menu.copy" : { ... "Copy" / "复制" ... },
"pane.menu.paste" : { ... "Paste" / "粘贴" ... },
"pane.menu.splitRight" : { ... "Split Right" / "向右拆分" ... },
"pane.menu.splitDown" : { ... "Split Down" / "向下拆分" ... },
"pane.menu.rename" : { ... "Rename Pane…" / "重命名面板…" ... },
"pane.menu.close" : { ... "Close Pane" / "关闭面板" ... },
"pane.menu.closeOthers" : { ... "Close Other Panes" / "关闭其他面板" ... },
"pane.menu.closeAll" : { ... "Close All Panes" / "关闭所有面板" ... }
```

(Same JSON shape as Plan 1 Task 4 entries — copy that pattern; only key + values differ.)

- [ ] **Step 2: Locate `Pane.swift` and find the body**

Read `Sources/Pane/Pane.swift`. Identify where the terminal/browser/shell switch happens. The `.contextMenu` modifier should attach at the outermost level of the pane chrome — wherever the pane already shows its footer/border layer.

- [ ] **Step 3: Add the chrome context menu**

Wrap the pane content (or apply at the topmost view) with:

```swift
.contextMenu {
    Button(String(localized: "pane.menu.copy")) {
        // forward to existing copy behavior
        PaneTerminalRegistry.shared.view(for: pane.id)?.copy(nil)
    }
    Button(String(localized: "pane.menu.paste")) {
        PaneTerminalRegistry.shared.view(for: pane.id)?.paste(nil)
    }
    Divider()
    Button(String(localized: "pane.menu.splitRight")) {
        NotificationCenter.default.post(name: .nustoSplitRight, object: nil)
    }
    Button(String(localized: "pane.menu.splitDown")) {
        NotificationCenter.default.post(name: .nustoSplitDown, object: nil)
    }
    Button(String(localized: "pane.menu.rename")) {
        NotificationCenter.default.post(name: .nustoRenamePane,
                                         object: nil, userInfo: ["paneId": pane.id])
    }
    Divider()
    Button(role: .destructive, action: {
        appModel.closePaneCascading(paneId: pane.id)
    }) {
        Text(String(localized: "pane.menu.close"))
    }
    Button(role: .destructive, action: {
        // Posts so AppModel handles the focus + workspace lookup
        NotificationCenter.default.post(name: .nustoCloseOtherPanes, object: nil)
    }) {
        Text(String(localized: "pane.menu.closeOthers"))
    }
    Button(role: .destructive, action: {
        NotificationCenter.default.post(name: .nustoCloseAllPanesInWorkspace, object: nil)
    }) {
        Text(String(localized: "pane.menu.closeAll"))
    }
}
```

If `.nustoRenamePane` doesn't exist yet, add it next to the others in `PaneNotifications.swift`. If a rename feature isn't wired, that menu item is fine to include but its handler is a follow-up — for this plan we just route the notification.

The SwiftUI `.contextMenu` only fires for right-clicks on the SwiftUI-managed area (pane footer, borders, etc.). The terminal NSView intercepts its own right-clicks via NSResponder; that path stays as-is. Result: right-click works **somewhere** on every pane regardless of mouse-reporting state.

- [ ] **Step 4: Build & manual verify**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 | tail -10
```

Manual:
- Right-click on the **pane footer** (where chip / Model · effort / CTX / browser-bind live) → menu appears with Copy/Paste/Splits/Rename/Close items.
- Right-click on **terminal text** while claude is running (mouse-capture active) → terminal still owns the click; SwiftUI menu doesn't appear (intentional; user can right-click on chrome instead).
- Click each "Close" item → closes the pane.

- [ ] **Step 5: Commit**

```bash
git add Sources/Pane/Pane.swift Sources/Pane/PaneNotifications.swift Resources/Localizable.xcstrings
git commit -m "$(cat <<'EOF'
pane: chrome context menu (right-click bug workaround)

SwiftUI .contextMenu on the pane wrapper means right-click on the
footer/border surfaces a Copy/Paste/Splits/Rename/Close menu even
when claude/codex/vim is in mouse-reporting mode and the terminal
NSView returns nil from menu(for:).

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 2: Sidebar pane row right-click menu

**Files:**
- Modify: `Sources/Sidebar/PaneSubItemRow.swift`

`PaneSubItemRow` doesn't have a `.contextMenu` today. Add one with Focus / Reveal cwd / Rename / Close.

- [ ] **Step 1: Add catalog entries**

```json
"sidebar.paneRow.focus" : { ... "Focus pane" / "聚焦面板" ... },
"sidebar.paneRow.revealCwd" : { ... "Reveal cwd in Finder" / "在 Finder 中显示" ... },
"sidebar.paneRow.rename" : { ... "Rename…" / "重命名…" ... },
"sidebar.paneRow.close" : { ... "Close Pane" / "关闭面板" ... }
```

- [ ] **Step 2: Add `.contextMenu` to PaneSubItemRow**

Read `Sources/Sidebar/PaneSubItemRow.swift`. The view body has an `HStack` containing icon + name + status. Apply `.contextMenu` to that HStack:

```swift
.contextMenu {
    Button(String(localized: "sidebar.paneRow.focus")) {
        onFocus()  // existing closure
    }
    if let cwd = cwd {
        Button(String(localized: "sidebar.paneRow.revealCwd")) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cwd)])
        }
    }
    Button(String(localized: "sidebar.paneRow.rename")) {
        NotificationCenter.default.post(name: .nustoRenamePane,
                                         object: nil, userInfo: ["paneId": pane.id])
    }
    Divider()
    Button(role: .destructive) {
        // Sidebar can close any pane in any workspace, not just focused.
        // Use the controller's closePane(paneId:) directly.
        AppModel.shared.closePaneCascading(paneId: pane.id)
    } label: {
        Text(String(localized: "sidebar.paneRow.close"))
    }
}
```

`AppModel.shared` may not be the right access — check. The row probably already has access via `@EnvironmentObject` or a passed-in controller. Use whatever pattern the surrounding code uses (the cwd reveal is a good model — it likely uses `@EnvironmentObject var appModel`).

- [ ] **Step 3: Build & manual verify**

Manual:
- Right-click on a pane row in sidebar → menu appears.
- Click Close → that pane closes (even if it's in a non-active workspace).
- Click Focus → that pane becomes active.

- [ ] **Step 4: Commit**

```bash
git add Sources/Sidebar/PaneSubItemRow.swift Resources/Localizable.xcstrings
git commit -m "$(cat <<'EOF'
sidebar: context menu on pane rows

Right-click any pane row to focus / reveal cwd / rename / close. Lets
users manage panes without switching to them first.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 3: PaneCloseAffordance component (the close pill)

**Files:**
- Create: `Sources/Pane/PaneCloseAffordance.swift`

The visual primitive used by all three pane types. Hover-only, 22×14pt, salmon/alertRed.

- [ ] **Step 1: Add catalog entry**

```json
"pane.close.tooltip" : { ... "Close pane (⌘W)" / "关闭面板 (⌘W)" ... }
```

- [ ] **Step 2: Create the component**

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// Hover-only close pill anchored at bottom-left of any pane.
/// Visual is fixed at 22×14pt to match `PaneFooterBar.chip` so AI panes
/// see a pixel-perfect overlay when hover'd. Other variants tune background
/// opacity for readability against light webpages (browser variant).
///
/// Caller is responsible for parenting at the right z-order — this view
/// uses `.transition(.opacity.combined(with: .offset))` and expects the
/// host to drive `isVisible` via pane-hover state.
struct PaneCloseAffordance: View {
    let isVisible: Bool
    let variant: Variant
    let onClose: () -> Void

    enum Variant {
        case standard      // dark surfaces — chip overlay etc.
        case browser       // for Browser pane — opaque dark backdrop
                           // for readability on light webpages.
    }

    @State private var hovering = false

    var body: some View {
        Button(action: onClose) {
            ZStack {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(backgroundFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder(borderColor, lineWidth: 0.5)
                    )
                Text("×")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(glyphColor)
                    .offset(y: -0.5)  // optical centering for the × glyph
            }
            .frame(width: 22, height: 14)
        }
        .buttonStyle(.plain)
        .help(String(localized: "pane.close.tooltip"))
        .onHover { hovering = $0 }
        .opacity(isVisible ? 1 : 0)
        .offset(y: isVisible ? 0 : 4)
        .allowsHitTesting(isVisible)
        .animation(.spring(response: 0.22, dampingFraction: 0.85), value: isVisible)
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    private var backgroundFill: Color {
        switch variant {
        case .standard:
            return hovering
                ? Color(red: 247/255, green: 118/255, blue: 142/255).opacity(0.32)
                : Color(red: 247/255, green: 118/255, blue: 142/255).opacity(0.16)
        case .browser:
            return hovering
                ? Color(red: 247/255, green: 118/255, blue: 142/255).opacity(0.40)
                : Color.black.opacity(0.50)
        }
    }
    private var borderColor: Color {
        let alpha = hovering ? 0.45 : 0.24
        return Color(red: 247/255, green: 118/255, blue: 142/255).opacity(alpha)
    }
    private var glyphColor: Color {
        switch variant {
        case .standard:
            return Palette.alertRed
        case .browser:
            return hovering ? .white : Palette.alertRed
        }
    }
}
```

The values match §A.5 in the spec: 22×14, 3pt corner, alertRed at 16%/32%, border at 24%/45%, no scale, no shadow. Spring (response 0.22, damping 0.85) approximates the spec's `cubic-bezier(0.16, 1, 0.3, 1)` — `.animation(.spring(...))` is SwiftUI's closest match.

- [ ] **Step 3: Regenerate xcodeproj + build**

```bash
cd /Users/quying/work/gitlab/nusto && xcodegen generate
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 | tail -8
```

Expected: `** BUILD SUCCEEDED **`. Component isn't used yet; just compile-clean.

- [ ] **Step 4: Commit**

```bash
git add Sources/Pane/PaneCloseAffordance.swift Resources/Localizable.xcstrings nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
pane: PaneCloseAffordance component (close pill)

22×14pt hover-only pill, salmon alertRed, matches chip dimensions for
pixel-perfect overlay on AI panes. Variant: standard / browser (latter
uses opaque dark backdrop for readability on light webpages).

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 4: Wire close pill into AI pane (overlay chip on hover)

**Files:**
- Modify: `Sources/Pane/Pane.swift` (or wherever the AI pane composes `PaneFooterBar`)

For AI panes, the pill goes on top of the chip — same coordinates, same dimensions, z-index above. `Pane` already tracks hover for the focus dim; reuse that or add new state.

- [ ] **Step 1: Find the AI pane composition spot**

```bash
grep -n "PaneFooterBar(paneId:" Sources/Pane/*.swift
```

The footer is added inside the pane wrapper view. Locate where `PaneFooterBar(paneId: ...)` is composed.

- [ ] **Step 2: Add hover state and overlay the pill**

Wrap the pane chrome region (or apply on the leaf view that hosts the footer) with:

```swift
@State private var paneHovered = false

// inside the body:
ZStack(alignment: .bottomLeading) {
    paneContent  // existing terminal + footer composition

    if pane.kind == .terminal && hasAIFooter {
        PaneCloseAffordance(
            isVisible: paneHovered,
            variant: .standard,
            onClose: { appModel.closePaneCascading(paneId: pane.id) }
        )
        .padding(.leading, 10)   // matches chip's 10pt left padding inside footer
        .padding(.bottom, 5)     // bottom: 5pt anchor
    }
}
.onHover { paneHovered = $0 }
```

`hasAIFooter` is true when `PaneAIRegistry.shared.aiKindByPaneId[paneId] != nil` (same condition that makes `PaneFooterBar.body` non-empty). Read the registry from the surrounding view's `@ObservedObject` and compute.

- [ ] **Step 3: Build & manual verify**

Manual:
- Hover an AI pane (claude / codex) → after ~50ms, pill slides up at the chip slot, overlapping the chip visually.
- Move away → pill slides down + fades out.
- Hover the pill → pill bg deepens to 32% alertRed, border to 45%, × glyph fully red. No scale.
- Click pill → pane closes.
- Hover a non-AI pane → no pill (handled in next task).

- [ ] **Step 4: Commit**

```bash
git add Sources/Pane/Pane.swift
git commit -m "$(cat <<'EOF'
pane: close pill on AI panes

Hover-revealed PaneCloseAffordance overlays the AI chip at the same
22×14pt slot. Standard variant uses salmon alertRed.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 5: Wire close pill into Browser pane

**Files:**
- Modify: `Sources/Browser/BrowserPane.swift` (or `Sources/Pane/Pane.swift` if Browser composition happens there)

Browser pane uses the `.browser` variant (opaque dark bg) at the same anchor (overlays the OwnerSwatch slot).

- [ ] **Step 1: Find browser pane composition and add the pill**

In the browser case branch:

```swift
ZStack(alignment: .bottomLeading) {
    browserContent  // existing WKWebView + footer

    PaneCloseAffordance(
        isVisible: paneHovered,
        variant: .browser,
        onClose: { appModel.closePaneCascading(paneId: pane.id) }
    )
    .padding(.leading, 10)   // overlaps OwnerSwatch (12pt) + nav-button start
    .padding(.bottom, 5)
}
.onHover { paneHovered = $0 }
```

- [ ] **Step 2: Build & manual verify**

Manual:
- Open a browser pane (split with browser, navigate to anthropic.com).
- Hover → pill slides up. Background dark + salmon border (visible against the white webpage chrome).
- Click pill → pane closes.
- Browser owner swatch is occluded during hover — by design; user's intent at hover time is "close", not "see owner".

- [ ] **Step 3: Commit**

```bash
git add Sources/Browser/BrowserPane.swift  # adjust path if different
git commit -m "$(cat <<'EOF'
pane: close pill on browser panes

Browser variant uses opaque dark backdrop so the pill stays readable
over light webpage content. Overlays OwnerSwatch + start of nav row
during hover.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 6: Shell mini-footer + close pill on plain shell pane

**Files:**
- Create: `Sources/Pane/ShellMiniFooter.swift`
- Modify: `Sources/Pane/Pane.swift` (or shell pane composition)

Plain shell panes have no footer today. Add a hover-only 22pt strip that materializes when the pane is hovered, with the close pill inside.

- [ ] **Step 1: Create `ShellMiniFooter.swift`**

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// AGPL-3.0-or-later.

import SwiftUI

/// Hover-only thin strip at the bottom of a plain shell pane. Empty bar by
/// design — its only job is to provide a backdrop hint of "there is chrome
/// here" so the close pill that floats on top doesn't look orphaned.
/// Static layout is unchanged when not hovered.
struct ShellMiniFooter: View {
    let isVisible: Bool

    var body: some View {
        Rectangle()
            .fill(Color.black.opacity(0.40))
            .overlay(
                Rectangle()
                    .fill(Color.white.opacity(0.06))
                    .frame(height: 1),
                alignment: .top
            )
            .frame(height: 22)
            .opacity(isVisible ? 1 : 0)
            .allowsHitTesting(false)
            .animation(.spring(response: 0.22, dampingFraction: 0.85), value: isVisible)
    }
}
```

- [ ] **Step 2: Add to plain-shell pane composition**

In the shell case branch of `Pane.swift` (the one without `PaneFooterBar`):

```swift
ZStack(alignment: .bottomLeading) {
    shellContent  // existing GhosttyTerminalView for plain shell

    VStack(spacing: 0) {
        Spacer()
        ShellMiniFooter(isVisible: paneHovered)
    }

    PaneCloseAffordance(
        isVisible: paneHovered,
        variant: .standard,
        onClose: { appModel.closePaneCascading(paneId: pane.id) }
    )
    .padding(.leading, 10)
    .padding(.bottom, 4)  // 4pt for the 22pt strip (vs 5pt in 24pt footers)
}
.onHover { paneHovered = $0 }
```

The mini-footer's pointer-events disabled means scrolling and clicks pass through to terminal. Only the close pill is interactive.

- [ ] **Step 3: Regenerate, build, manual verify**

```bash
cd /Users/quying/work/gitlab/nusto && xcodegen generate
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 | tail -8
```

Manual:
- Open a plain shell pane (no AI detected, no browser).
- Default state: terminal fills entire pane, no footer visible.
- Hover → 22pt strip fades in at the bottom + pill slides up. Both in sync.
- Move away → both fade out.
- Click pill → pane closes.

- [ ] **Step 4: Commit**

```bash
git add Sources/Pane/ShellMiniFooter.swift Sources/Pane/Pane.swift nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
pane: shell mini-footer + close pill on plain shell

Hover-only 22pt strip at bottom of plain-shell panes provides a
backdrop hint for the close pill. Fades in and out in sync with
the pill. Static layout unchanged when not hovered.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 7: First-time onboarding hint

**Files:**
- Create: `Sources/Pane/PaneCloseHint.swift`
- Modify: `Sources/App/AppModel.swift` (track "second pane spawned")

Show hint once per app install, when user first reaches 2+ panes total. Persist a flag in `UserDefaults`.

- [ ] **Step 1: Add catalog entry**

```json
"pane.close.hint" : { "localizations" : {
  "en" : { "stringUnit" : { "state" : "translated", "value" : "Right-click pane to manage it (close, split, rename…)  ·  ⌘W to close" } },
  "zh-Hans" : { "stringUnit" : { "state" : "translated", "value" : "右键 pane 进行管理（关闭 / 拆分 / 重命名…）  ·  ⌘W 关闭" } } } }
```

- [ ] **Step 2: Create `PaneCloseHint.swift`**

```swift
import SwiftUI

struct PaneCloseHint: View {
    let isVisible: Bool

    var body: some View {
        Text(String(localized: "pane.close.hint"))
            .font(Typography.tag)
            .foregroundColor(Palette.foreground)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(red: 28/255, green: 30/255, blue: 34/255).opacity(0.92))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Palette.cyan.opacity(0.25), lineWidth: 0.5)
                    )
            )
            .opacity(isVisible ? 1 : 0)
            .animation(.easeInOut(duration: isVisible ? 0.2 : 0.4), value: isVisible)
            .allowsHitTesting(false)
    }
}
```

- [ ] **Step 3: Track spawn count and trigger hint**

In `AppModel`:

```swift
@Published var paneCloseHintVisible: Bool = false

private let hintShownKey = "nusto.hint.paneClose.shown"

private var paneCloseHintShown: Bool {
    get { UserDefaults.standard.bool(forKey: hintShownKey) }
    set { UserDefaults.standard.set(newValue, forKey: hintShownKey) }
}

/// Call this whenever a pane is spawned (existing spawn paths).
func notePaneSpawned() {
    let totalPanes = workspaces.workspaces
        .map { $0.paneTree.allPaneIds.count }
        .reduce(0, +)
    guard totalPanes >= 2, !paneCloseHintShown else { return }

    paneCloseHintShown = true
    paneCloseHintVisible = true

    Task { @MainActor in
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        paneCloseHintVisible = false
    }
}
```

Find every existing spawn path (search for `workspaces.spawnTerminalPane`, `spawnBrowserPane`, etc.) and add `notePaneSpawned()` after each successful spawn. Tag this in commit message so reviewers can verify all spawn paths are wired.

- [ ] **Step 4: Render hint at the focused pane's bottom**

In `ContentView.swift` (where the active pane is composed), add at the appropriate level:

```swift
.overlay(alignment: .bottom) {
    PaneCloseHint(isVisible: appModel.paneCloseHintVisible)
        .padding(.bottom, 36)  // float above the pane footer
}
```

- [ ] **Step 5: Manual verify**

```bash
defaults delete <bundle-id> nusto.hint.paneClose.shown 2>/dev/null
```

Then:
- Launch nusto. Spawn first pane. No hint.
- Spawn a second pane (split, or new tab). Hint fades in for 3s, then fades out.
- Quit & relaunch → hint does NOT show again (UserDefaults persisted).

- [ ] **Step 6: Commit**

```bash
git add Sources/Pane/PaneCloseHint.swift Sources/App/AppModel.swift Sources/App/ContentView.swift Resources/Localizable.xcstrings nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
pane: one-time onboarding hint

When user first reaches 2+ total panes, float a 3s toast above the
pane footer telling them right-click manages the pane and ⌘W closes
it. UserDefaults flag prevents re-showing after first display.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 8: Undo storage — quarantine model

**Files:**
- Create: `Sources/App/PaneUndoBuffer.swift`
- Modify: `Sources/App/AppModel.swift`

The "full-fat" undo: when a pane closes, capture its tree position and keep its terminal surface alive for 5 seconds. If undo fires within that window, restore. Otherwise, finalize teardown.

- [ ] **Step 1: Create `PaneUndoBuffer.swift`**

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// AGPL-3.0-or-later.

import Foundation
import Combine

/// Captured state needed to restore a closed pane to its previous
/// position in the workspace tree.
struct PaneUndoSnapshot {
    let paneId: UUID
    let workspaceId: UUID
    let parentNodeId: UUID?           // nil if pane was the root
    let splitOrientation: SplitOrientation?
    let splitRatio: CGFloat?
    let indexInChildren: Int          // 0 if direct root child
    let pane: Pane                    // value-typed snapshot of the pane
    let capturedAt: Date
}

enum SplitOrientation {
    case horizontal
    case vertical
}

/// Holds at most one quarantined pane. Single-slot — a second close
/// finalizes the previous one and replaces it. Bulk operations use
/// `PaneUndoBuffer.captureBatch(...)` for one-undo-restores-all.
@MainActor
final class PaneUndoBuffer: ObservableObject {
    @Published private(set) var current: Slot?

    enum Slot {
        case single(PaneUndoSnapshot)
        case batch([PaneUndoSnapshot])
    }

    /// Time after which the slot's PTYs are killed and the slot is cleared.
    static let quarantineDuration: TimeInterval = 5

    private var finalizeTask: Task<Void, Never>?
    private var onFinalize: ((Slot) -> Void)?

    /// `finalize` is the closure that actually kills PTYs / removes from
    /// PaneTerminalRegistry. Called when 5s elapses or when a new
    /// capture replaces the slot.
    init(onFinalize: @escaping (Slot) -> Void) {
        self.onFinalize = onFinalize
    }

    func captureSingle(_ snapshot: PaneUndoSnapshot) {
        finalizePrevious()
        current = .single(snapshot)
        scheduleFinalize()
    }

    func captureBatch(_ snapshots: [PaneUndoSnapshot]) {
        guard !snapshots.isEmpty else { return }
        finalizePrevious()
        current = .batch(snapshots)
        scheduleFinalize()
    }

    /// Pop the slot for restoration. Caller is responsible for actually
    /// re-inserting into the tree and re-attaching surfaces.
    func popForRestore() -> Slot? {
        let slot = current
        finalizeTask?.cancel()
        finalizeTask = nil
        current = nil
        return slot
    }

    private func finalizePrevious() {
        if let slot = current { onFinalize?(slot) }
        finalizeTask?.cancel()
        current = nil
    }

    private func scheduleFinalize() {
        finalizeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.quarantineDuration * 1_000_000_000))
            guard !Task.isCancelled, let self = self, let slot = self.current else { return }
            self.onFinalize?(slot)
            self.current = nil
            self.finalizeTask = nil
        }
    }
}
```

The `Pane` type is the existing model type; `SplitOrientation` may exist already in the pane tree code — if so, use that and remove the duplicate enum definition.

- [ ] **Step 2: Add unit tests**

Create `Tests/App/PaneUndoBufferTests.swift`:

```swift
import XCTest
@testable import nusto

final class PaneUndoBufferTests: XCTestCase {

    func test_captureSingle_thenPopForRestore_yieldsSnapshot() async {
        let buffer = await PaneUndoBuffer(onFinalize: { _ in })
        let snap = makeSnapshot()
        await buffer.captureSingle(snap)
        let popped = await buffer.popForRestore()
        guard case .single(let restored) = popped else {
            XCTFail("expected .single")
            return
        }
        XCTAssertEqual(restored.paneId, snap.paneId)
    }

    func test_secondCapture_finalizesFirst() async {
        var finalized: [PaneUndoBuffer.Slot] = []
        let buffer = await PaneUndoBuffer(onFinalize: { finalized.append($0) })
        let snap1 = makeSnapshot()
        let snap2 = makeSnapshot()
        await buffer.captureSingle(snap1)
        await buffer.captureSingle(snap2)
        XCTAssertEqual(finalized.count, 1, "first snapshot should have been finalized")
    }

    private func makeSnapshot() -> PaneUndoSnapshot {
        PaneUndoSnapshot(
            paneId: UUID(),
            workspaceId: UUID(),
            parentNodeId: nil,
            splitOrientation: nil,
            splitRatio: nil,
            indexInChildren: 0,
            pane: Pane.testFixture(),  // add a fixture helper to the model
            capturedAt: Date()
        )
    }
}
```

If `Pane.testFixture()` doesn't exist, add a minimal one to the test target only:

```swift
// Tests/App/PaneTestFixtures.swift
@testable import nusto
extension Pane {
    static func testFixture() -> Pane {
        Pane(/* fill with required init args */)
    }
}
```

- [ ] **Step 3: Run tests**

```bash
cd /Users/quying/work/gitlab/nusto && xcodegen generate
xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' \
  -only-testing:nustoTests/PaneUndoBufferTests test 2>&1 | tail -20
```

Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 4: Wire into AppModel — capture on close**

Edit `AppModel.swift`. Modify `closePaneCascading(paneId:)` to capture before closing. Add a property:

```swift
lazy var paneUndoBuffer: PaneUndoBuffer = PaneUndoBuffer { [weak self] slot in
    guard let self = self else { return }
    self.finalizePaneUndoSlot(slot)
}
```

Modify `closePaneCascading`:

```swift
@discardableResult
func closePaneCascading(paneId: UUID, viaUndo: Bool = false) -> Bool {
    // ... existing pre-checks ...

    if !viaUndo {
        if let snapshot = capturePaneSnapshot(paneId: paneId) {
            paneUndoBuffer.captureSingle(snapshot)
        }
    }

    // ... existing cascade-close logic for browser bond ...

    // Detach but DO NOT kill PTY yet — the buffer holds it for 5s.
    detachPaneForUndo(paneId: paneId)
    return true
}
```

- [ ] **Step 5: Implement `capturePaneSnapshot` and `detachPaneForUndo`**

```swift
private func capturePaneSnapshot(paneId: UUID) -> PaneUndoSnapshot? {
    guard let ws = workspaces.workspaces.first(where: {
        $0.paneTree.allPaneIds.contains(paneId)
    }) else { return nil }

    // Walk tree to find parent + index. Add the helper to PaneTree if not present.
    guard let position = ws.paneTree.position(of: paneId) else { return nil }

    return PaneUndoSnapshot(
        paneId: paneId,
        workspaceId: ws.id,
        parentNodeId: position.parentId,
        splitOrientation: position.orientation,
        splitRatio: position.ratio,
        indexInChildren: position.index,
        pane: position.pane,
        capturedAt: Date()
    )
}

private func detachPaneForUndo(paneId: UUID) {
    // Remove the pane from the visible tree but keep PaneTerminalRegistry
    // entry alive — that's where the surface + PTY live.
    workspaces.removePaneFromTree(paneId: paneId)
    // PaneTerminalRegistry.shared retains the surface; do NOT call its
    // removal yet.
}

private func finalizePaneUndoSlot(_ slot: PaneUndoBuffer.Slot) {
    let snapshots: [PaneUndoSnapshot]
    switch slot {
    case .single(let s): snapshots = [s]
    case .batch(let arr): snapshots = arr
    }
    for snap in snapshots {
        // 5 seconds elapsed without undo — actually kill the PTY.
        PaneTerminalRegistry.shared.removeAndKill(paneId: snap.paneId)
    }
}
```

`workspaces.removePaneFromTree(paneId:)` and `PaneTerminalRegistry.removeAndKill(paneId:)` likely don't exist with these exact names. Map to whatever the existing destroy path uses, but **split it**: the tree-remove half and the PTY-kill half. The current `closePane` does both atomically. Refactor it into:

- `WorkspaceController.removePaneFromTree(paneId:)` — tree mutation only.
- `PaneTerminalRegistry.removeAndKill(paneId:)` — surface + PTY teardown only.

Then `closePane(paneId:)` (the un-cascading variant) becomes:

```swift
func closePane(paneId: UUID) -> UUID? {
    workspaces.removePaneFromTree(paneId: paneId)
    PaneTerminalRegistry.shared.removeAndKill(paneId: paneId)
    return /* existing return */
}
```

The undo path uses just `removePaneFromTree` + delayed `removeAndKill`.

- [ ] **Step 6: Commit**

```bash
git add Sources/App/PaneUndoBuffer.swift Sources/App/AppModel.swift Tests/App/PaneUndoBufferTests.swift Tests/App/PaneTestFixtures.swift Sources/Pane/PaneTree.swift Sources/Pane/PaneTerminalRegistry.swift Sources/Workspace/WorkspaceController.swift nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
pane: undo close — quarantine buffer

Splits the close path into removePaneFromTree (tree mutation, fast)
and removeAndKill (PTY teardown, slow). Closes capture a snapshot
and schedule the kill for 5 seconds later via PaneUndoBuffer. A new
close in the window finalizes the previous slot.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 9: Undo restore — re-insert into tree

**Files:**
- Modify: `Sources/App/AppModel.swift`
- Modify: `Sources/Workspace/WorkspaceController.swift` (or pane tree manipulator)

Restore a quarantined snapshot back to its captured position.

- [ ] **Step 1: Add `restorePaneAtPosition` to WorkspaceController**

```swift
func restorePane(_ snapshot: PaneUndoSnapshot) {
    guard let wsIdx = workspaces.firstIndex(where: { $0.id == snapshot.workspaceId }) else {
        return  // workspace was destroyed; can't restore
    }
    var ws = workspaces[wsIdx]
    ws.paneTree.insertAt(
        parentId: snapshot.parentNodeId,
        orientation: snapshot.splitOrientation,
        ratio: snapshot.splitRatio,
        index: snapshot.indexInChildren,
        pane: snapshot.pane
    )
    workspaces[wsIdx] = ws
    // Surface is still in PaneTerminalRegistry — no need to re-spawn.
}
```

The `paneTree.insertAt(...)` method probably doesn't exist with this signature. If the existing tree mutation API only supports "split current" and "remove leaf", you'll need to add the inverse-of-remove operation. The captured `parentNodeId / orientation / ratio / index` is enough: walk to the parent, splice the leaf back into its children at `index`. Add the helper inline in PaneTree.

- [ ] **Step 2: Add `undoLastPaneClose` in AppModel**

```swift
func undoLastPaneClose() {
    guard let slot = paneUndoBuffer.popForRestore() else { return }
    switch slot {
    case .single(let snap):
        workspaces.restorePane(snap)
    case .batch(let snaps):
        // Restore in reverse to preserve indices
        for snap in snaps.reversed() {
            workspaces.restorePane(snap)
        }
    }
}
```

- [ ] **Step 3: Wire ⌘Z**

Find the existing shortcut handler. `ShortcutHandler.swift` already has cases for `closePane`. Add an action `undoLastPaneClose` and wire it. Also add an entry in the menu bar's Edit menu (Plan 2):

```swift
let undo = NSMenuItem(
    title: String(localized: "menu.edit.undoClose"),
    action: #selector(NustoMenuActions.undoLastPaneClose(_:)),
    keyEquivalent: "z"
)
undo.keyEquivalentModifierMask = [.command]
menu.addItem(undo)
```

The catalog entry:

```json
"menu.edit.undoClose" : { ... "Undo Close Pane" / "撤销关闭面板" ... }
```

Add `undoLastPaneClose` to `NustoMenuActions`:

```swift
@objc func undoLastPaneClose(_ sender: Any?) {
    NotificationCenter.default.post(name: .nustoUndoClosePane, object: nil)
}
```

Add `.nustoUndoClosePane` to the names file. AppModel observes:

```swift
NotificationCenter.default.addObserver(
    forName: .nustoUndoClosePane, object: nil, queue: .main
) { [weak self] _ in
    self?.undoLastPaneClose()
}
```

- [ ] **Step 4: Build & manual verify**

Manual:
- Open 3 panes (split twice).
- Close middle pane via ⌘W.
- Within 5s, press ⌘Z. Pane reappears at its old position. Cursor is still at where it was; running CLI is still alive.
- Close another pane, wait >5s, press ⌘Z — nothing happens (slot finalized).

- [ ] **Step 5: Commit**

```bash
git add Sources/App/AppModel.swift Sources/Workspace/WorkspaceController.swift Sources/Pane/PaneTree.swift Sources/App/MainMenuBuilder.swift Sources/App/NustoMenuActions.swift Sources/Pane/PaneNotifications.swift Resources/Localizable.xcstrings
git commit -m "$(cat <<'EOF'
pane: undo close — restore from quarantine

⌘Z within 5s of closing a pane restores it to its captured tree
position. Surface is still alive in PaneTerminalRegistry so the
running CLI continues uninterrupted.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 10: Undo close toast UI

**Files:**
- Create: `Sources/Pane/UndoCloseToast.swift`
- Modify: `Sources/App/ContentView.swift`

Show the 5s countdown toast at the bottom of the focused window when a pane closes.

- [ ] **Step 1: Add catalog entries**

```json
"undoClose.label" : { ... "Pane closed" / "面板已关闭" ... },
"undoClose.action" : { ... "Undo" / "撤销" ... },
"undoClose.batch" : { ... "%d panes closed" / "%d 个面板已关闭" ... }
```

The `%d` substitutes via `String(localized:defaultValue:)` or string format.

- [ ] **Step 2: Create the toast view**

```swift
import SwiftUI

struct UndoCloseToast: View {
    let count: Int                     // 1 for single, n for batch
    let secondsRemaining: Int
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Palette.alertRed)
                .frame(width: 5, height: 5)
                .shadow(color: Palette.alertRed.opacity(0.6), radius: 3)
            Text(label)
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
            Text("·").foregroundColor(Palette.subtleText)
            Button(String(localized: "undoClose.action"), action: onUndo)
                .buttonStyle(.plain)
                .foregroundColor(Palette.cyan)
            Text("⌘Z")
                .font(.system(size: 9.5, design: .monospaced))
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 3)
                    .fill(Color.white.opacity(0.06)))
                .foregroundColor(Palette.foreground.opacity(0.7))
            Text("\(secondsRemaining)s")
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(Palette.subtleText)
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color(red: 28/255, green: 30/255, blue: 34/255).opacity(0.95))
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
        )
        .shadow(color: Color.black.opacity(0.40), radius: 8, x: 0, y: 4)
    }

    private var label: String {
        count == 1
            ? String(localized: "undoClose.label")
            : String(format: String(localized: "undoClose.batch"), count)
    }
}
```

- [ ] **Step 3: Drive countdown from AppModel**

Add to AppModel:

```swift
@Published var undoCloseToastVisible = false
@Published var undoCloseSecondsRemaining = 5
@Published var undoCloseCount = 1
private var undoToastTimer: Timer?

private func showUndoCloseToast(count: Int) {
    undoCloseToastVisible = true
    undoCloseCount = count
    undoCloseSecondsRemaining = 5
    undoToastTimer?.invalidate()
    undoToastTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
        guard let self = self else { return }
        self.undoCloseSecondsRemaining -= 1
        if self.undoCloseSecondsRemaining <= 0 {
            self.undoCloseToastVisible = false
            t.invalidate()
        }
    }
}
```

Call `showUndoCloseToast(count: 1)` after every successful single close, and `showUndoCloseToast(count: snapshots.count)` after a bulk close (Task 11).

- [ ] **Step 4: Render toast in ContentView**

```swift
.overlay(alignment: .bottom) {
    if appModel.undoCloseToastVisible {
        UndoCloseToast(
            count: appModel.undoCloseCount,
            secondsRemaining: appModel.undoCloseSecondsRemaining,
            onUndo: { appModel.undoLastPaneClose() }
        )
        .padding(.bottom, 24)
        .transition(.opacity.combined(with: .offset(y: 8)))
    }
}
.animation(.easeInOut(duration: 0.2), value: appModel.undoCloseToastVisible)
```

- [ ] **Step 5: Manual verify**

- Close a pane. Toast appears at bottom with "Pane closed · Undo ⌘Z 5s".
- Countdown decrements every second.
- Click Undo or press ⌘Z within window → pane restored, toast vanishes.
- Wait full 5s without action → toast fades out, pane finalized.

- [ ] **Step 6: Commit**

```bash
git add Sources/Pane/UndoCloseToast.swift Sources/App/AppModel.swift Sources/App/ContentView.swift Resources/Localizable.xcstrings nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
pane: undo close toast with 5s countdown

Bottom-of-window banner with Undo button + ⌘Z hint + decrementing
counter. Drives off AppModel's undo state.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 11: Bulk close (Other / All) + batch undo

**Files:**
- Modify: `Sources/App/AppModel.swift`

The notification observers from Plan 2 already exist. Replace the per-pane loop with a single `captureBatch` so undo restores everything at once.

- [ ] **Step 1: Update Close Other / Close All handlers**

In AppModel, replace the body of the existing observer for `.nustoCloseOtherPanes`:

```swift
NotificationCenter.default.addObserver(
    forName: .nustoCloseOtherPanes, object: nil, queue: .main
) { [weak self] _ in
    guard let self = self,
          let ws = self.workspaces.activeWorkspace,
          let focused = ws.paneTree.focusedPaneId else { return }

    let others = ws.paneTree.allPaneIds.filter { $0 != focused }
    let snapshots = others.compactMap { self.capturePaneSnapshot(paneId: $0) }
    self.paneUndoBuffer.captureBatch(snapshots)
    for id in others {
        self.detachPaneForUndo(paneId: id)
    }
    self.showUndoCloseToast(count: snapshots.count)
}
```

Same shape for `.nustoCloseAllPanesInWorkspace`:

```swift
NotificationCenter.default.addObserver(
    forName: .nustoCloseAllPanesInWorkspace, object: nil, queue: .main
) { [weak self] _ in
    guard let self = self,
          let ws = self.workspaces.activeWorkspace else { return }
    let all = ws.paneTree.allPaneIds
    let snapshots = all.compactMap { self.capturePaneSnapshot(paneId: $0) }
    self.paneUndoBuffer.captureBatch(snapshots)
    for id in all {
        self.detachPaneForUndo(paneId: id)
    }
    self.showUndoCloseToast(count: snapshots.count)
}
```

- [ ] **Step 2: Manual verify**

- Open 4 panes. Trigger File → Close Other Panes (or ⌘⌥W).
- All except the focused one detach, toast shows "3 panes closed · Undo ⌘Z 5s".
- Press ⌘Z → all 3 restored.

- [ ] **Step 3: Commit**

```bash
git add Sources/App/AppModel.swift
git commit -m "$(cat <<'EOF'
pane: bulk close (Other / All) with batch undo

Single Undo restores all closed panes at once. Same 5s window applies
to the batch as a whole.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 12: Streaming confirm

**Files:**
- Modify: `Sources/App/AppModel.swift`

Before any close, if `PaneAIRegistry.shared.isStreaming(paneId)` is true, show an inline confirm. Idle panes close immediately.

- [ ] **Step 1: Add catalog entries**

```json
"pane.close.confirm.title" : { ... "Close pane while Claude is responding?" / "Claude 正在回复，确认关闭面板？" ... },
"pane.close.confirm.body" : { ... "Closing now will cancel the response and lose the in-progress output." / "现在关闭会取消回复并丢失进行中的输出。" ... },
"pane.close.confirm.cancel" : { ... "Cancel" / "取消" ... },
"pane.close.confirm.proceed" : { ... "Close anyway" / "仍然关闭" ... }
```

- [ ] **Step 2: Verify `isStreaming` API exists**

```bash
grep -n "isStreaming\|streaming" Sources/Sidebar/PaneAIRegistry.swift | head -10
```

If `isStreaming(paneId:)` doesn't exist, add it. Read `PaneAIRegistry` and find the existing fields. There should already be a streaming-state per pane (used by sidebar busy indicator). Expose:

```swift
func isStreaming(_ paneId: UUID) -> Bool {
    busyByPaneId[paneId] == true  // or whatever the existing flag is
}
```

- [ ] **Step 3: Wrap close calls**

Replace `closePaneCascading(paneId:)`'s body:

```swift
@discardableResult
func closePaneCascading(paneId: UUID) -> Bool {
    if PaneAIRegistry.shared.isStreaming(paneId) {
        let alert = NSAlert()
        alert.messageText = String(localized: "pane.close.confirm.title")
        alert.informativeText = String(localized: "pane.close.confirm.body")
        alert.addButton(withTitle: String(localized: "pane.close.confirm.proceed"))
        alert.addButton(withTitle: String(localized: "pane.close.confirm.cancel"))
        if alert.runModal() != .alertFirstButtonReturn {
            return false
        }
    }
    return performClose(paneId: paneId)
}
```

`performClose` is the existing close logic minus the confirm — extract into a new private method.

For bulk close, do **not** wrap each pane in its own confirm — that's annoying. Instead, count streaming panes in the batch and surface one summary alert:

```swift
let streamingCount = others.filter { PaneAIRegistry.shared.isStreaming($0) }.count
if streamingCount > 0 {
    // single batch confirm: "N AI sessions are mid-stream. Close N panes anyway?"
    // ... similar NSAlert ...
}
```

Add catalog entries for the batch confirm strings.

- [ ] **Step 4: Manual verify**

- Send a long prompt to claude. While it's streaming, press ⌘W.
- Confirm dialog appears. "Close anyway" closes; "Cancel" leaves it open.
- After streaming finishes, ⌘W closes immediately (no confirm).

- [ ] **Step 5: Commit**

```bash
git add Sources/App/AppModel.swift Sources/Sidebar/PaneAIRegistry.swift Resources/Localizable.xcstrings
git commit -m "$(cat <<'EOF'
pane: confirm close while AI is streaming

Single inline NSAlert when isStreaming(pane) is true. Idle panes close
immediately without prompt. Bulk close gets a batch summary alert.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 13: Last-pane empty state

**Files:**
- Modify: `Sources/App/ContentView.swift` or whichever view renders the workspace area
- Create: `Sources/Workspace/EmptyWorkspaceView.swift`

When the active workspace has no panes (last one closed), render an empty state with a "+ New Pane" CTA.

- [ ] **Step 1: Add catalog entries**

```json
"workspace.empty.title" : { ... "This workspace is empty" / "此工作区为空" ... },
"workspace.empty.subtitle" : { ... "Last pane closed" / "最后一个面板已关闭" ... },
"workspace.empty.cta" : { ... "+ New Pane" / "+ 新建面板" ... },
"workspace.empty.cta.shortcut" : { ... "⌘T" / "⌘T" ... }
```

- [ ] **Step 2: Create the empty state view**

```swift
import SwiftUI

struct EmptyWorkspaceView: View {
    let onNewPane: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Text("⌧")
                .font(.system(size: 28))
                .foregroundColor(Palette.dimText)
            Text(String(localized: "workspace.empty.title"))
                .font(Typography.body)
                .foregroundColor(Palette.foreground)
            Text(String(localized: "workspace.empty.subtitle"))
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
            Button(action: onNewPane) {
                HStack(spacing: 6) {
                    Text(String(localized: "workspace.empty.cta"))
                    Text(String(localized: "workspace.empty.cta.shortcut"))
                        .foregroundColor(Palette.subtleText)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Palette.cyan.opacity(0.10))
                        .overlay(RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(Palette.cyan.opacity(0.30), lineWidth: 0.5))
                )
                .foregroundColor(Palette.cyan)
                .font(Typography.tag)
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
```

- [ ] **Step 3: Render when workspace has no panes**

In ContentView's workspace render switch:

```swift
if let ws = appModel.workspaces.activeWorkspace, !ws.paneTree.allPaneIds.isEmpty {
    PaneTreeView(...)
} else {
    EmptyWorkspaceView(onNewPane: {
        NotificationCenter.default.post(name: .nustoNewPane, object: nil)
    })
}
```

- [ ] **Step 4: Manual verify**

- Open one pane. Close it via ⌘W.
- Empty workspace state appears with CTA.
- Click CTA or press ⌘T → new pane spawns, normal view returns.

- [ ] **Step 5: Commit**

```bash
git add Sources/Workspace/EmptyWorkspaceView.swift Sources/App/ContentView.swift Resources/Localizable.xcstrings nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
workspace: empty state with new-pane CTA

Centered card after closing the last pane in a workspace, instead of
auto-closing the workspace or auto-spawning a replacement pane.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 14: Palette `pane:` close action

**Files:**
- Modify: `Sources/PaletteHost/` files that render the `pane:` route

Register a `Close pane: <name>` action per pane in current workspace + a "Close all panes in this workspace except focused" entry.

- [ ] **Step 1: Add catalog entries**

```json
"palette.pane.close" : { ... "Close pane" / "关闭面板" ... },
"palette.pane.closeOthers" : { ... "Close all panes in this workspace except focused" / "关闭此工作区其他面板" ... }
```

- [ ] **Step 2: Find the palette pane route handler**

```bash
grep -rn "case .pane\|prefix.*pane\|\"pane:\"" Sources/PaletteHost/ | head -10
```

- [ ] **Step 3: Add close actions to the result list**

Wherever `pane:` route results are computed, append:

```swift
// For each pane in current workspace, generate a Close action
for paneSummary in PaneSummary.snapshot(from: appModel.workspaces) where paneSummary.workspaceId == appModel.workspaces.activeId {
    results.append(PaletteResult(
        title: "\(String(localized: "palette.pane.close")): \(paneSummary.paneTitle)",
        subtitle: "⌘W",
        icon: "×",
        kind: .danger,
        action: { appModel.closePaneCascading(paneId: paneSummary.id) }
    ))
}

// Bulk
results.append(PaletteResult(
    title: String(localized: "palette.pane.closeOthers"),
    subtitle: "⌘⌥W",
    icon: "×",
    kind: .danger,
    action: { NotificationCenter.default.post(name: .nustoCloseOtherPanes, object: nil) }
))
```

`PaletteResult` is the existing result type — adapt to its actual shape (read `Sources/PaletteHost/`'s result struct).

- [ ] **Step 4: Manual verify**

- Open palette (⌘K or whatever the binding is).
- Type "close" — should match Close Pane: <names> + Close all in workspace.
- Click one → that pane closes (with undo toast).

- [ ] **Step 5: Commit**

```bash
git add Sources/PaletteHost/ Resources/Localizable.xcstrings
git commit -m "$(cat <<'EOF'
palette: add pane: close actions

One Close action per pane in current workspace + Close all others.
Searchable via the existing pane: route or by typing "close".

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Self-review checklist for plan 3

- Right-click bug fix (chrome wrapper) → Task 1 ✓
- Sidebar pane row right-click → Task 2 ✓
- Close pill component + 3 pane types wired → Tasks 3-6 ✓
- Onboarding hint → Task 7 ✓
- Undo close storage + restore + UI → Tasks 8-10 ✓
- Bulk close + batch undo → Task 11 ✓
- Streaming confirm → Task 12 ✓
- Empty workspace state → Task 13 ✓
- Palette close actions → Task 14 ✓

After this plan, every close path described in §A of the spec works. The
only `// FIXME: i18n` remaining strings are those Plans 4-6 will introduce.
