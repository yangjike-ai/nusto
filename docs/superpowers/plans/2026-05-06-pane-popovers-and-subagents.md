# Pane Popovers & Subagents Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship four pane-level UI features sharing a frosted-glass popover treatment: Ghostty-parity right-click menu, CC subagents footer badge, redesigned context popover with shimmer loading, and CC-only model/effort switcher.

**Architecture:** A new shared `FrostedPopover` SwiftUI wrapper around `NSVisualEffectView` (HUD material) backs three of the four popovers. The fourth (right-click menu) uses an `NSMenu`. Data flows from existing `ClaudeTranscriptScanner` through `ClaudeStreamParser` (extended with `Task` tool support) into per-pane stores attached to `PaneAIRegistry`. Footer popovers anchor at the existing `PaneFooterBar` segments.

**Tech Stack:** Swift 6, SwiftUI, AppKit, XCTest, GhosttyKit.xcframework. Module name `Nusto` (per `Package.swift`). Tests live in `Tests/<Module>Tests/`.

**Spec:** `docs/superpowers/specs/2026-05-06-pane-popovers-and-subagents-design.md`

---

## File Structure

### Created

| Path | Responsibility |
| --- | --- |
| `Sources/Aesthetic/FrostedPopover.swift` | Reusable HUD-material popover container + `VisualEffect` NSViewRepresentable |
| `Sources/Aesthetic/ToggleIcon.swift` | Canvas-drawn spread/compress icon (Feature 3 toggle) |
| `Sources/Pane/ContextPopover/ExpandAllToggle.swift` | Single-button toggle wired to a `Bool` binding |
| `Sources/Context/Subagent/SubagentRun.swift` | `SubagentRun`, `SubagentDispatch`, `SubagentResult`, status enum |
| `Sources/Context/Subagent/SubagentRunStore.swift` | `@MainActor` store, per-pane, owns runs[] + hasEverHadRuns |
| `Sources/Pane/Subagent/SubagentBadge.swift` | Footer chip (⚙ + count) |
| `Sources/Pane/Subagent/SubagentPopoverContent.swift` | Scrollable list of subagent rows |
| `Sources/Pane/Subagent/SubagentRow.swift` | Single row layout (icon, type, [model], desc, dur) |
| `Sources/Pane/ModelSwitcher/ModelOptions.swift` | Static lists from CC docs + `effortSupport(for:)` helper |
| `Sources/Pane/ModelSwitcher/ModelPopoverContent.swift` | Model picker rows + "More aliases" disclosure |
| `Sources/Pane/ModelSwitcher/EffortPopoverContent.swift` | Effort picker rows + dynamic disabled state |
| `Tests/AestheticTests/FrostedPopoverTests.swift` | Compile-only test that the public API exists |
| `Tests/ContextTests/SubagentRunStoreTests.swift` | Store ingestion / sort / reset tests |
| `Tests/ContextTests/ClaudeStreamParserSubagentTests.swift` | Parser produces .subagentDispatch / .subagentResult |
| `Tests/PaneTests/ModelOptionsTests.swift` | `effortSupport(for:)` classification tests |

### Modified

| Path | Change |
| --- | --- |
| `Sources/Pane/PaneTree.swift` | Add `splitLeft(of:with:)`, `splitUp(of:with:)` |
| `Sources/Workspace/WorkspaceController.swift` | Wire `splitLeft`/`splitUp` actions |
| `Sources/Terminal/TerminalSurface.swift` | Add `mouseReportingActive: Bool` |
| `Sources/Terminal/GhosttyTerminalView.swift` | Replace `menu(for:)` body, add reset action, mouse-mode gate |
| `Sources/Context/Streaming/StreamEvent.swift` | Add `.subagentDispatch`, `.subagentResult` cases |
| `Sources/Context/Streaming/StreamObserver.swift` | Add default no-op observer hooks |
| `Sources/Context/Streaming/ClaudeStreamParser.swift` | Recognize Task tool_use + matching tool_result |
| `Sources/Context/State/ContextInventoryStore.swift` | Add `lastUsageEventAt` + `isLoading` |
| `Sources/Sidebar/PaneAIRegistry.swift` | Add `subagentStores: [UUID: SubagentRunStore]` |
| `Sources/Pane/PaneFooterBar.swift` | Loading skeleton state, ≥80% orange threshold tweak, model/effort buttons, subagent badge slot |
| `Sources/Pane/ContextPopover/ContextPopoverContent.swift` | Header redesign, remove ◢◤ + ESC pill, add toggle |
| `Sources/Pane/ContextPopover/CategoryList.swift` | Bind `allExpanded` from parent |
| `Tests/PaneTests/PaneTreeTests.swift` | Tests for splitLeft / splitUp |
| `Tests/ContextTests/ContextInventoryStoreTests.swift` | Tests for `isLoading` |

---

## Phase 1 — Shared frosted-popover infrastructure

### Task 1: VisualEffect NSViewRepresentable

**Files:**
- Create: `Sources/Aesthetic/FrostedPopover.swift`
- Test: `Tests/AestheticTests/FrostedPopoverTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
// Tests/AestheticTests/FrostedPopoverTests.swift
import XCTest
import SwiftUI
@testable import Nusto

final class FrostedPopoverTests: XCTestCase {
    func testFrostedPopover_compilesWithBasicContent() {
        // Type-checking test: just ensure the public API exists & wraps content.
        let _ = FrostedPopover { Text("hi") }
        XCTAssertTrue(true)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter FrostedPopoverTests`
Expected: FAIL with "cannot find 'FrostedPopover' in scope"

- [ ] **Step 3: Write minimal implementation**

```swift
// Sources/Aesthetic/FrostedPopover.swift
import SwiftUI
import AppKit

/// Frosted popover container shared by the subagent, redesigned context,
/// and model/effort popovers. Uses NSVisualEffectView's `.hudWindow`
/// material with a 1pt translucent border and soft drop shadow.
struct FrostedPopover<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        content()
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(VisualEffect(material: .hudWindow, blending: .behindWindow))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .shadow(color: .black.opacity(0.55), radius: 30, x: 0, y: 22)
    }
}

struct VisualEffect: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blending: NSVisualEffectView.BlendingMode
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blending
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
        v.blendingMode = blending
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter FrostedPopoverTests`
Expected: PASS, also `swift build` is clean.

- [ ] **Step 5: Commit**

```bash
git add Sources/Aesthetic/FrostedPopover.swift Tests/AestheticTests/FrostedPopoverTests.swift
git commit -m "feat(aesthetic): add FrostedPopover container + VisualEffect"
```

---

### Task 2: ToggleIcon (Canvas-drawn spread/compress glyph)

**Files:**
- Create: `Sources/Aesthetic/ToggleIcon.swift`

This is pure UI; no unit test (visual verification via the smoke step in Task 4).

- [ ] **Step 1: Write the file**

```swift
// Sources/Aesthetic/ToggleIcon.swift
import SwiftUI

/// Icon used by ExpandAllToggle. Two horizontal lines + a center arrow.
/// `expanded == false` (default) shows ↓ between two lines (state means
/// "click to expand all"). `expanded == true` shows ↑.
struct ToggleIcon: View {
    let expanded: Bool

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let stroke = StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round)
            let color = GraphicsContext.Shading.color(.white.opacity(0.78))

            // top horizontal line
            var top = Path()
            top.move(to: CGPoint(x: w * 0.08, y: h * 0.25))
            top.addLine(to: CGPoint(x: w * 0.92, y: h * 0.25))
            ctx.stroke(top, with: color, style: stroke)

            // bottom horizontal line
            var bot = Path()
            bot.move(to: CGPoint(x: w * 0.08, y: h * 0.75))
            bot.addLine(to: CGPoint(x: w * 0.92, y: h * 0.75))
            ctx.stroke(bot, with: color, style: stroke)

            // center arrow (down or up)
            var arrow = Path()
            if expanded {
                // ↑ collapse
                arrow.move(to: CGPoint(x: w * 0.50, y: h * 0.62))
                arrow.addLine(to: CGPoint(x: w * 0.50, y: h * 0.38))
                arrow.move(to: CGPoint(x: w * 0.38, y: h * 0.50))
                arrow.addLine(to: CGPoint(x: w * 0.50, y: h * 0.38))
                arrow.addLine(to: CGPoint(x: w * 0.62, y: h * 0.50))
            } else {
                // ↓ expand
                arrow.move(to: CGPoint(x: w * 0.50, y: h * 0.38))
                arrow.addLine(to: CGPoint(x: w * 0.50, y: h * 0.62))
                arrow.move(to: CGPoint(x: w * 0.38, y: h * 0.50))
                arrow.addLine(to: CGPoint(x: w * 0.50, y: h * 0.62))
                arrow.addLine(to: CGPoint(x: w * 0.62, y: h * 0.50))
            }
            ctx.stroke(arrow, with: color, style: stroke)
        }
    }
}
```

- [ ] **Step 2: Build to verify it compiles**

Run: `swift build`
Expected: clean build, no warnings.

- [ ] **Step 3: Commit**

```bash
git add Sources/Aesthetic/ToggleIcon.swift
git commit -m "feat(aesthetic): add ToggleIcon for expand-all/collapse-all glyph"
```

---

### Task 3: ExpandAllToggle button

**Files:**
- Create: `Sources/Pane/ContextPopover/ExpandAllToggle.swift`

- [ ] **Step 1: Write the file**

```swift
// Sources/Pane/ContextPopover/ExpandAllToggle.swift
import SwiftUI

/// Single-button toggle. `allExpanded` is the parent's binding; flipping
/// it cascades to every category section in the context popover.
struct ExpandAllToggle: View {
    @Binding var allExpanded: Bool
    @State private var hovering = false

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.10)) { allExpanded.toggle() }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovering
                          ? Color(red: 199/255, green: 155/255, blue: 255/255).opacity(0.18)
                          : Color.white.opacity(0.04))
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(hovering
                                  ? Color(red: 199/255, green: 155/255, blue: 255/255).opacity(0.30)
                                  : Color.white.opacity(0.08),
                                  lineWidth: 1)
                ToggleIcon(expanded: allExpanded)
                    .frame(width: 12, height: 12)
            }
            .frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(allExpanded ? "Collapse all" : "Expand all")
    }
}
```

- [ ] **Step 2: Build to verify it compiles**

Run: `swift build`
Expected: clean build.

- [ ] **Step 3: Commit**

```bash
git add Sources/Pane/ContextPopover/ExpandAllToggle.swift
git commit -m "feat(context-popover): add ExpandAllToggle button"
```

---

## Phase 2 — Right-click menu (Feature 1)

### Task 4: PaneTree.splitLeft / splitUp

**Files:**
- Modify: `Sources/Pane/PaneTree.swift`
- Modify: `Tests/PaneTests/PaneTreeTests.swift`

- [ ] **Step 1: Write the failing tests**

Append to `Tests/PaneTests/PaneTreeTests.swift`:

```swift
    func testSplitLeft_putsNewPaneOnLeading() {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        guard case .leaf(let first) = tree.root else { XCTFail(); return }
        let second = Pane(kind: .terminal)
        tree.splitLeft(of: first.id, with: second)

        guard case .split(let dir, _, let l, let r) = tree.root else {
            XCTFail("expected split root"); return
        }
        XCTAssertEqual(dir, .vertical)
        guard case .leaf(let lp) = l, case .leaf(let rp) = r else {
            XCTFail("expected two leaves"); return
        }
        XCTAssertEqual(lp.id, second.id, "new pane should be on the leading side")
        XCTAssertEqual(rp.id, first.id)
        XCTAssertEqual(tree.focusedPaneId, second.id)
    }

    func testSplitUp_putsNewPaneOnLeading_horizontal() {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        guard case .leaf(let first) = tree.root else { XCTFail(); return }
        let second = Pane(kind: .terminal)
        tree.splitUp(of: first.id, with: second)

        guard case .split(let dir, _, let l, let r) = tree.root else {
            XCTFail("expected split root"); return
        }
        XCTAssertEqual(dir, .horizontal)
        guard case .leaf(let lp) = l, case .leaf(let rp) = r else {
            XCTFail("expected two leaves"); return
        }
        XCTAssertEqual(lp.id, second.id, "new pane should be on the leading side")
        XCTAssertEqual(rp.id, first.id)
    }
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter PaneTreeTests`
Expected: FAIL with "value of type 'PaneTree' has no member 'splitLeft'".

- [ ] **Step 3: Implement splitLeft / splitUp**

In `Sources/Pane/PaneTree.swift`, after the existing `splitDown` (around line 56), insert:

```swift
    mutating func splitLeft(of paneId: UUID, with newPane: Pane) {
        root = Self.splitting(
            node: root, paneId: paneId,
            direction: .vertical, newPane: newPane, putNewOn: .left
        )
        focusedPaneId = newPane.id
    }

    mutating func splitUp(of paneId: UUID, with newPane: Pane) {
        root = Self.splitting(
            node: root, paneId: paneId,
            direction: .horizontal, newPane: newPane, putNewOn: .left
        )
        focusedPaneId = newPane.id
    }
```

(`splitting(...)` already supports `putNewOn: .left` per the `Side` enum at line 74.)

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter PaneTreeTests`
Expected: PASS for all 8 tests.

- [ ] **Step 5: Commit**

```bash
git add Sources/Pane/PaneTree.swift Tests/PaneTests/PaneTreeTests.swift
git commit -m "feat(pane-tree): add splitLeft and splitUp"
```

---

### Task 5: WorkspaceController split-left/up actions

**Files:**
- Modify: `Sources/Workspace/WorkspaceController.swift`

- [ ] **Step 1: Read existing splitRight/splitDown wiring**

Run: `grep -n "splitRight\|splitDown" Sources/Workspace/WorkspaceController.swift`
Expected: two functions around line 96-102 calling `tree.splitRight(of:with:)` and `tree.splitDown(of:with:)`.

- [ ] **Step 2: Add splitLeft / splitUp using the same pattern**

In `Sources/Workspace/WorkspaceController.swift`, immediately after the `splitDown` action func, add (mirroring its body exactly, swapping the call):

```swift
    func splitLeft(of paneId: UUID) {
        let new = Pane(kind: .terminal)
        tree.splitLeft(of: paneId, with: new)
        save()  // or whatever the existing splitRight already calls
    }

    func splitUp(of paneId: UUID) {
        let new = Pane(kind: .terminal)
        tree.splitUp(of: paneId, with: new)
        save()
    }
```

(Engineer note: copy the exact body of `splitRight`/`splitDown` — replace the tree call only. `save()` stands in for whatever post-mutation hook the existing functions use.)

- [ ] **Step 3: Build**

Run: `swift build`
Expected: clean.

- [ ] **Step 4: Commit**

```bash
git add Sources/Workspace/WorkspaceController.swift
git commit -m "feat(workspace): add splitLeft/splitUp actions"
```

---

### Task 6: TerminalSurface.mouseReportingActive

**Files:**
- Modify: `Sources/Terminal/TerminalSurface.swift`

- [ ] **Step 1: Find the surface handle binding**

Run: `grep -n "ghostty_surface" Sources/Terminal/TerminalSurface.swift`
Expected: existing FFI calls. Look for any with "mouse" in the symbol; if none, the binding has to be added via the public C API or reading a state struct.

- [ ] **Step 2: Add property**

Append to `TerminalSurface` (the class/struct in `TerminalSurface.swift`):

```swift
    /// True while the running TUI has enabled any mouse-reporting mode
    /// (e.g. \x1b[?1006h). Used by the right-click menu to defer to the
    /// app instead of popping a context menu.
    var mouseReportingActive: Bool {
        guard let h = handle else { return false }
        // GhosttyKit FFI: returns non-zero when any mouse mode is on.
        // Symbol name verified against `GhosttyKit.xcframework` headers.
        // If GhosttyKit doesn't expose this, fall back to `false` so the
        // menu always shows (documented fallback in the spec §4.3).
        return ghostty_surface_mouse_event_reporting(h) != 0
    }
```

If the symbol `ghostty_surface_mouse_event_reporting` is not present in the headers (run `nm GhosttyKit.xcframework/.../GhosttyKit | grep mouse`), fall back to:

```swift
    var mouseReportingActive: Bool { false }
```

…and add a `// TODO(spec-§4.3): wire when GhosttyKit exposes mouse-mode state` comment.

- [ ] **Step 3: Build**

Run: `swift build`
Expected: clean (whichever branch was taken).

- [ ] **Step 4: Commit**

```bash
git add Sources/Terminal/TerminalSurface.swift
git commit -m "feat(terminal-surface): expose mouseReportingActive"
```

---

### Task 7: Rebuild GhosttyTerminalView right-click menu

**Files:**
- Modify: `Sources/Terminal/GhosttyTerminalView.swift`

- [ ] **Step 1: Replace the menu(for:) body and add the new actions**

In `Sources/Terminal/GhosttyTerminalView.swift` lines 482-498, replace `menu(for:)` and the old `saveSelectionAsMemoryAction` selectors with:

```swift
    // MARK: - Right-click / two-finger context menu

    override func menu(for event: NSEvent) -> NSMenu? {
        // Respect TUI mouse-reporting: when the running app claims the
        // right-click, suppress the menu unless the user holds Control
        // (matches Ghostty's behavior; placeholder modifier per spec §4.3).
        let mouseReporting = surface?.mouseReportingActive ?? false
        let modifierOverride = event.modifierFlags.contains(.control)
        if mouseReporting && !modifierOverride {
            return nil
        }
        return buildPaneContextMenu()
    }

    private func buildPaneContextMenu() -> NSMenu {
        let menu = NSMenu()

        let copy = NSMenuItem(title: "Copy", action: #selector(copySelection(_:)), keyEquivalent: "c")
        copy.keyEquivalentModifierMask = [.command]
        copy.target = self
        copy.isEnabled = (surface?.readSelection().map { !$0.isEmpty }) ?? false
        menu.addItem(copy)

        let paste = NSMenuItem(title: "Paste", action: #selector(paste(_:)), keyEquivalent: "v")
        paste.keyEquivalentModifierMask = [.command]
        paste.target = self
        menu.addItem(paste)

        menu.addItem(.separator())

        let splitR = NSMenuItem(title: "Split Right", action: #selector(splitRightAction(_:)), keyEquivalent: "d")
        splitR.keyEquivalentModifierMask = [.command]
        splitR.target = self
        menu.addItem(splitR)

        let splitL = NSMenuItem(title: "Split Left", action: #selector(splitLeftAction(_:)), keyEquivalent: "d")
        splitL.keyEquivalentModifierMask = [.command, .option]
        splitL.target = self
        menu.addItem(splitL)

        let splitD = NSMenuItem(title: "Split Down", action: #selector(splitDownAction(_:)), keyEquivalent: "d")
        splitD.keyEquivalentModifierMask = [.command, .shift]
        splitD.target = self
        menu.addItem(splitD)

        let splitU = NSMenuItem(title: "Split Up", action: #selector(splitUpAction(_:)), keyEquivalent: "d")
        splitU.keyEquivalentModifierMask = [.command, .shift, .option]
        splitU.target = self
        menu.addItem(splitU)

        menu.addItem(.separator())

        let reset = NSMenuItem(title: "Reset Terminal", action: #selector(resetTerminalAction(_:)), keyEquivalent: "")
        reset.target = self
        menu.addItem(reset)

        return menu
    }

    @objc private func copySelection(_ sender: Any?) {
        guard let sel = surface?.readSelection(), !sel.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(sel, forType: .string)
    }

    @objc private func splitRightAction(_ sender: Any?) {
        NotificationCenter.default.post(
            name: .nustoSplitPane,
            object: nil,
            userInfo: ["paneId": paneId, "direction": "right"]
        )
    }
    @objc private func splitLeftAction(_ sender: Any?) {
        NotificationCenter.default.post(
            name: .nustoSplitPane, object: nil,
            userInfo: ["paneId": paneId, "direction": "left"])
    }
    @objc private func splitDownAction(_ sender: Any?) {
        NotificationCenter.default.post(
            name: .nustoSplitPane, object: nil,
            userInfo: ["paneId": paneId, "direction": "down"])
    }
    @objc private func splitUpAction(_ sender: Any?) {
        NotificationCenter.default.post(
            name: .nustoSplitPane, object: nil,
            userInfo: ["paneId": paneId, "direction": "up"])
    }

    @objc private func resetTerminalAction(_ sender: Any?) {
        // RIS — soft reset of terminal state (clears screen, attributes,
        // tabstops). Does not restart the PTY or shell session.
        surface?.sendText("\u{001B}c")
    }

    // saveSelectionAsMemoryAction stays in this file (notification handler
    // remains wired) but is no longer attached to any NSMenuItem.
```

- [ ] **Step 2: Add the notification name + receiver**

Find `Notification.Name.nustoSaveSelectionAsMemory` in the codebase:

Run: `grep -rn "nustoSaveSelectionAsMemory" Sources/`

In the same extension file (or `Sources/Pane/PaneNotifications.swift` if it exists; otherwise create it), add:

```swift
extension Notification.Name {
    static let nustoSplitPane = Notification.Name("nustoSplitPane")
}
```

In `WorkspaceController` (or wherever pane mutations are owned), subscribe in `init` or wire-up:

```swift
NotificationCenter.default.addObserver(
    forName: .nustoSplitPane, object: nil, queue: .main
) { [weak self] note in
    guard let self,
          let paneId = note.userInfo?["paneId"] as? UUID,
          let dir = note.userInfo?["direction"] as? String else { return }
    switch dir {
    case "right": self.splitRight(of: paneId)
    case "left":  self.splitLeft(of: paneId)
    case "down":  self.splitDown(of: paneId)
    case "up":    self.splitUp(of: paneId)
    default: break
    }
}
```

(If `WorkspaceController` doesn't already use NotificationCenter, prefer wiring through whatever existing app-level command bus is used by `splitRight` today; `grep -n splitRight Sources/` will reveal the path. The notification approach is the fallback.)

- [ ] **Step 3: Build**

Run: `swift build`
Expected: clean. The `paneId` referenced in `splitRightAction` etc. should already exist on `GhosttyTerminalView` as a stored property — verify with `grep -n "let paneId\|var paneId" Sources/Terminal/GhosttyTerminalView.swift`. If not, add `let paneId: UUID` and pass it through `init`.

- [ ] **Step 4: Manual smoke**

Build & run nusto. Right-click in a CC pane:
- With selection: `Copy` enabled, `Paste` enabled, splits enabled, `Reset Terminal` visible. No "Save as memory…".
- Without selection: `Copy` greyed (auto-disabled by `isEnabled = false`), rest enabled.
- `:set mouse=a` inside `vim`, then right-click: no menu (event passes to vim). Hold Control + right-click: menu shows.
- Click `Reset Terminal`: screen clears, prompt redraws. Shell session intact (run `echo $$` before/after — same PID).
- Click `Split Right` / `Left` / `Down` / `Up`: pane splits in the right direction, focus moves to the new pane.

- [ ] **Step 5: Commit**

```bash
git add Sources/Terminal/GhosttyTerminalView.swift Sources/Workspace/WorkspaceController.swift Sources/Pane/PaneNotifications.swift
git commit -m "feat(pane-menu): rebuild right-click menu for Ghostty parity (7 items, TUI-aware, RIS reset)"
```

---

## Phase 3 — Context popover redesign (Feature 3)

### Task 8: ContextInventoryStore.lastUsageEventAt + isLoading

**Files:**
- Modify: `Sources/Context/State/ContextInventoryStore.swift`
- Modify: `Tests/ContextTests/ContextInventoryStoreTests.swift`

- [ ] **Step 1: Write the failing tests**

Append to `Tests/ContextTests/ContextInventoryStoreTests.swift`:

```swift
    func testIsLoading_trueBeforeAnyUsageEvent() async {
        let store = await ContextInventoryStore()
        let loading = await store.isLoading
        XCTAssertTrue(loading)
    }

    func testIsLoading_falseImmediatelyAfterUsageEvent() async {
        let store = await ContextInventoryStore()
        let usage = StreamEvent.usage(.init(
            inputTokens: 100, outputTokens: 50,
            cacheCreationInputTokens: 0, cacheReadInputTokens: 0
        ))
        await store.ingest(usage)
        let loading = await store.isLoading
        XCTAssertFalse(loading)
    }

    func testIsLoading_trueAfterStaleUsageEvent() async throws {
        let store = await ContextInventoryStore()
        let usage = StreamEvent.usage(.init(
            inputTokens: 100, outputTokens: 50,
            cacheCreationInputTokens: 0, cacheReadInputTokens: 0
        ))
        await store.ingest(usage)
        // Backdate lastUsageEventAt to 6s ago.
        await store._test_setLastUsageEventAt(Date().addingTimeInterval(-6))
        let loading = await store.isLoading
        XCTAssertTrue(loading)
    }
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter ContextInventoryStoreTests/testIsLoading`
Expected: FAIL with "value of type 'ContextInventoryStore' has no member 'isLoading'".

- [ ] **Step 3: Add the property + ingest hook**

In `Sources/Context/State/ContextInventoryStore.swift`:

a) Add the published timestamp near the top of the class:

```swift
    @Published private(set) var lastUsageEventAt: Date? = nil
```

b) In `ingest(_ event: StreamEvent)`, the `case .usage(let u):` branch, add at the END (after the existing `totalTokens = …` / `cachedTokens = …` block):

```swift
            lastUsageEventAt = Date()
```

c) Add the computed flag and a test hook anywhere in the class:

```swift
    /// True when the store has either never received a `usage` event
    /// or the most recent one is older than 5 seconds. Drives the
    /// shimmer skeleton in the footer CTX bar and context popover.
    var isLoading: Bool {
        guard let last = lastUsageEventAt else { return true }
        return Date().timeIntervalSince(last) > 5.0
    }

    #if DEBUG
    func _test_setLastUsageEventAt(_ d: Date) { lastUsageEventAt = d }
    #endif
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter ContextInventoryStoreTests`
Expected: PASS for all tests in the file (existing + new 3).

- [ ] **Step 5: Commit**

```bash
git add Sources/Context/State/ContextInventoryStore.swift Tests/ContextTests/ContextInventoryStoreTests.swift
git commit -m "feat(context-store): expose isLoading + lastUsageEventAt"
```

---

### Task 9: Footer CTX skeleton state + ≥80% threshold

**Files:**
- Modify: `Sources/Pane/PaneFooterBar.swift`

- [ ] **Step 1: Replace the contextSegment to support the loading state and shift the orange threshold**

In `Sources/Pane/PaneFooterBar.swift`, around line 250-289 (the `contextSegment` `@ViewBuilder`), replace the body with:

```swift
    @ViewBuilder
    private var contextSegment: some View {
        let pct = store.fillPercent
        let loading = store.isLoading
        let color = contextColor(for: pct)

        HStack(spacing: 6) {
            Text("CTX")
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundColor(Color(red: 106/255, green: 109/255, blue: 114/255))
                .tracking(1.0)

            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(Color.white.opacity(0.06))
                    .frame(width: 84, height: 6)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                if loading {
                    ShimmerBar()
                        .frame(width: 84, height: 6)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                } else {
                    Rectangle()
                        .fill(color)
                        .frame(width: 84 * CGFloat(pct) / 100, height: 6)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                }
            }

            Text(loading ? "—%" : "\(pct)%")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(loading ? .secondary : color)
                .frame(minWidth: 28, alignment: .trailing)

            if loading {
                PulsingDot()
                    .frame(width: 5, height: 5)
            } else {
                Text(isCtxPopoverOpen ? "▴" : "▾")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(Palette.cyan)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(ctxButtonFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(ctxButtonStroke, lineWidth: 1)
                )
        )
        .contentShape(Rectangle())
        .onHover { ctxHovered = $0 }
        .onTapGesture { isCtxPopoverOpen.toggle() }
        .popover(
            isPresented: $isCtxPopoverOpen,
            attachmentAnchor: .rect(.bounds),
            arrowEdge: .top
        ) {
            ContextPopoverContent(
                store: store,
                kind: kind,
                reduceMotion: appModel.settings.appearance.reduceMotion
            )
            .frame(width: 340)
        }
    }

    /// Threshold-banded color. Spec §5.4 lowers the orange threshold to ≥80%.
    private func contextColor(for percent: Int) -> Color {
        switch percent {
        case ..<30:  return Color(red: 108/255, green: 208/255, blue: 232/255)
        case ..<65:  return Color(red: 158/255, green: 227/255, blue: 125/255)
        case ..<80:  return Color(red: 255/255, green: 209/255, blue: 102/255)
        case ..<95:  return Color(red: 255/255, green: 161/255, blue:  74/255)
        default:     return Color(red: 255/255, green:  81/255, blue:  81/255)
        }
    }
```

- [ ] **Step 2: Add ShimmerBar and PulsingDot helper views**

At the bottom of `Sources/Pane/PaneFooterBar.swift`, before the final `}`:

```swift
private struct ShimmerBar: View {
    @State private var phase: CGFloat = -1
    var body: some View {
        GeometryReader { geo in
            LinearGradient(
                gradient: Gradient(colors: [
                    Color.white.opacity(0.04),
                    Color.white.opacity(0.18),
                    Color.white.opacity(0.04)
                ]),
                startPoint: UnitPoint(x: phase, y: 0.5),
                endPoint:   UnitPoint(x: phase + 1.0, y: 0.5)
            )
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear {
                withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) {
                    phase = 2.0
                }
            }
        }
    }
}

private struct PulsingDot: View {
    @State private var on = false
    var body: some View {
        Circle()
            .fill(Color(red: 199/255, green: 155/255, blue: 255/255))
            .opacity(on ? 1.0 : 0.45)
            .scaleEffect(on ? 1.0 : 0.6)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                    on = true
                }
            }
    }
}
```

- [ ] **Step 3: Build**

Run: `swift build`
Expected: clean.

- [ ] **Step 4: Manual smoke**

Cold-launch a CC pane. The CTX bar should show the shimmer + `—%` + purple pulse for the first ≤5s before the first `usage` event. Then snaps to real values. Pull network mid-session (or kill CC briefly) — wait ≥5s — bar returns to skeleton.

Force `pct = 82` somehow (or wait for natural growth) — bar color should be the orange band, not yellow.

- [ ] **Step 5: Commit**

```bash
git add Sources/Pane/PaneFooterBar.swift
git commit -m "feat(footer-ctx): shimmer loading state + ≥80% orange threshold"
```

---

### Task 10: ContextPopover header redesign + remove ESC pill + remove ◢◤

**Files:**
- Modify: `Sources/Pane/ContextPopover/ContextPopoverContent.swift`

- [ ] **Step 1: Read the existing header**

Run: `sed -n '85,115p' Sources/Pane/ContextPopover/ContextPopoverContent.swift`
Expected: a header with `Text("◢◤ CONTEXT · …")` and an "ESC" pill.

- [ ] **Step 2: Replace the header view block**

Replace the current header HStack (the one containing `"◢◤ CONTEXT · "` and the ESC pill) with:

```swift
        // Header: large total tokens, percent, max, expand/collapse-all toggle.
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if store.isLoading {
                shimmerRect(width: 60, height: 22)
                shimmerRect(width: 30, height: 12)
            } else {
                Text(formatTokens(store.totalTokens))
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("\(store.fillPercent)%")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("/ \(formatTokens(store.contextWindowMax))")
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
            ExpandAllToggle(allExpanded: $allExpanded)
                .disabled(store.isLoading)
                .opacity(store.isLoading ? 0.4 : 1.0)
        }
        .padding(.bottom, 8)
```

Add the supporting helpers at file scope (or in a private extension on the popover view):

```swift
    @State private var allExpanded: Bool = false

    private func formatTokens(_ n: Int) -> String {
        if n < 1_000 { return "\(n)" }
        if n < 1_000_000 {
            let k = Double(n) / 1_000.0
            return String(format: "%.1fk", k)
        }
        let m = Double(n) / 1_000_000.0
        return String(format: "%.2fM", m)
    }

    @ViewBuilder
    private func shimmerRect(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(Color.white.opacity(0.10))
            .frame(width: width, height: height)
            .overlay(
                LinearGradient(
                    colors: [Color.white.opacity(0.04),
                             Color.white.opacity(0.18),
                             Color.white.opacity(0.04)],
                    startPoint: .leading, endPoint: .trailing)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
            )
    }
```

- [ ] **Step 3: Verify ESC pill and ◢◤ are gone**

Run:

```bash
grep -n "◢◤\|ESC" Sources/Pane/ContextPopover/ContextPopoverContent.swift
```

Expected: zero hits. (If a hit remains, delete it.)

- [ ] **Step 4: Build**

Run: `swift build`
Expected: clean.

- [ ] **Step 5: Manual smoke**

Open the context popover on a fresh pane: header is `124.3k 62%  / 200k  [⇕]`. Loading state shows two shimmer rectangles in place of `124.3k` and `62%`. Toggle button is greyed/disabled while loading.

- [ ] **Step 6: Commit**

```bash
git add Sources/Pane/ContextPopover/ContextPopoverContent.swift
git commit -m "feat(context-popover): redesign header — remove ◢◤ + ESC pill, add expand-all toggle"
```

---

### Task 11: Wire ExpandAllToggle to category sections

**Files:**
- Modify: `Sources/Pane/ContextPopover/ContextPopoverContent.swift`
- Modify: `Sources/Pane/ContextPopover/CategoryList.swift`

- [ ] **Step 1: Pass `allExpanded` binding to CategoryList**

In `ContextPopoverContent.swift`, where `CategoryList(...)` is constructed, change to:

```swift
CategoryList(store: store, allExpanded: $allExpanded)
```

- [ ] **Step 2: Add the binding to CategoryList**

In `Sources/Pane/ContextPopover/CategoryList.swift`, near the top of the struct:

```swift
@Binding var allExpanded: Bool
```

For each `DisclosureGroup` inside CategoryList, wire its `isExpanded` to a per-category `@State` that mirrors `allExpanded` whenever it changes:

```swift
@State private var systemExpanded = false
@State private var memoryExpanded = false
@State private var filesExpanded = false
@State private var turnsExpanded = false
@State private var toolResultsExpanded = false
@State private var codexInputFreshExpanded = false
@State private var codexInputCachedExpanded = false

// In body, observe allExpanded:
.onChange(of: allExpanded) { _, new in
    systemExpanded = new
    memoryExpanded = new
    filesExpanded = new
    turnsExpanded = new
    toolResultsExpanded = new
    codexInputFreshExpanded = new
    codexInputCachedExpanded = new
}
```

(If CategoryList currently iterates `ForEach` over categories without per-category state, refactor to explicit `DisclosureGroup` per category — read the existing impl first; the state names above are placeholders matching the 7 known categories.)

- [ ] **Step 3: Build**

Run: `swift build`
Expected: clean.

- [ ] **Step 4: Manual smoke**

Open popover. All sections collapsed by default. Click toggle: every section opens with a 100ms ease-in-out animation. Click again: all collapse.

- [ ] **Step 5: Commit**

```bash
git add Sources/Pane/ContextPopover/ContextPopoverContent.swift Sources/Pane/ContextPopover/CategoryList.swift
git commit -m "feat(context-popover): wire ExpandAllToggle to all category sections"
```

---

## Phase 4 — Subagents (Feature 2)

### Task 12: SubagentRun + Dispatch + Result types

**Files:**
- Create: `Sources/Context/Subagent/SubagentRun.swift`

- [ ] **Step 1: Write the file**

```swift
// Sources/Context/Subagent/SubagentRun.swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

/// A single subagent run dispatched by a CC `Task` tool_use, with its
/// matching tool_result if any. Identified by the parent transcript's
/// tool_use id (stable across the run's lifecycle).
struct SubagentRun: Identifiable, Equatable {
    let id: String
    let type: String          // input.subagent_type, e.g. "general-purpose"
    let modelLabel: String    // pretty-formatted; may be parent's if input.model absent
    let description: String   // input.description, single line, ≤120 chars
    let startedAt: Date
    var finishedAt: Date?
    var isError: Bool = false

    enum Status: Equatable { case running, done, failed }

    var status: Status {
        guard finishedAt != nil else { return .running }
        return isError ? .failed : .done
    }

    func durationSeconds(now: Date = Date()) -> Int {
        let end = finishedAt ?? now
        return max(0, Int(end.timeIntervalSince(startedAt)))
    }
}

/// Parser-emitted dispatch event for a `Task` tool_use.
struct SubagentDispatch: Equatable {
    let id: String
    let subagentType: String
    let modelOverride: String?      // input.model, nil if absent
    let description: String
    let prompt: String
    let timestamp: Date
}

/// Parser-emitted result event for a `tool_result` whose tool_use_id
/// matches a previously-seen Task dispatch.
struct SubagentResult: Equatable {
    let id: String
    let isError: Bool
    let timestamp: Date
}
```

- [ ] **Step 2: Build**

Run: `swift build`
Expected: clean.

- [ ] **Step 3: Commit**

```bash
git add Sources/Context/Subagent/SubagentRun.swift
git commit -m "feat(subagent): add SubagentRun, SubagentDispatch, SubagentResult types"
```

---

### Task 13: StreamEvent extension + observer hooks

**Files:**
- Modify: `Sources/Context/Streaming/StreamEvent.swift`
- Modify: `Sources/Context/Streaming/StreamObserver.swift`

- [ ] **Step 1: Add the cases**

In `Sources/Context/Streaming/StreamEvent.swift`, change the enum to:

```swift
enum StreamEvent: Equatable {
    case system(SystemEvent)
    case userMessage(UserMessage)
    case assistantText(AssistantText)
    case toolUse(ToolUse)
    case toolResult(ToolResult)
    case usage(Usage)
    case subagentDispatch(SubagentDispatch)
    case subagentResult(SubagentResult)
    case error(String)
    case unknown(type: String)
    // (existing nested struct definitions unchanged)
}
```

- [ ] **Step 2: Update observer**

In `Sources/Context/Streaming/StreamObserver.swift`, find the protocol or class that fanout events. Add default no-op methods:

```swift
    func onSubagentDispatch(_ d: SubagentDispatch) {}
    func onSubagentResult(_ r: SubagentResult) {}
```

If `StreamObserver` is a concrete dispatcher (not a protocol), wire them through inside its event switch:

```swift
case .subagentDispatch(let d): onSubagentDispatch(d)
case .subagentResult(let r): onSubagentResult(r)
```

(Read the file first to choose the right path.)

- [ ] **Step 3: Build**

Run: `swift build`
Expected: clean. The existing `ContextInventoryStore.ingest` will get a non-exhaustive-switch warning — fix by adding `.subagentDispatch, .subagentResult: break` to that switch (these don't affect token state).

- [ ] **Step 4: Commit**

```bash
git add Sources/Context/Streaming/StreamEvent.swift Sources/Context/Streaming/StreamObserver.swift Sources/Context/State/ContextInventoryStore.swift
git commit -m "feat(stream-event): add subagentDispatch + subagentResult cases"
```

---

### Task 14: ClaudeStreamParser recognizes Task tool_use + matching tool_result

**Files:**
- Modify: `Sources/Context/Streaming/ClaudeStreamParser.swift`
- Create: `Tests/ContextTests/ClaudeStreamParserSubagentTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
// Tests/ContextTests/ClaudeStreamParserSubagentTests.swift
import XCTest
@testable import Nusto

final class ClaudeStreamParserSubagentTests: XCTestCase {

    func testParsesTaskToolUse_asSubagentDispatch() {
        let line = #"""
        {"type":"tool_use","name":"Task","id":"toolu_abc","arguments":{"subagent_type":"general-purpose","description":"Final whole-branch code review","prompt":"Audit ...","model":"opus"},"timestamp":1714000000}
        """#
        guard case .subagentDispatch(let d) = ClaudeStreamParser.parseLine(line)! else {
            XCTFail("expected .subagentDispatch"); return
        }
        XCTAssertEqual(d.id, "toolu_abc")
        XCTAssertEqual(d.subagentType, "general-purpose")
        XCTAssertEqual(d.description, "Final whole-branch code review")
        XCTAssertEqual(d.modelOverride, "opus")
    }

    func testParsesTaskToolUseWithoutModel_modelOverrideNil() {
        let line = #"""
        {"type":"tool_use","name":"Task","id":"toolu_xyz","arguments":{"subagent_type":"general-purpose","description":"hello","prompt":"do stuff"},"timestamp":1714000000}
        """#
        guard case .subagentDispatch(let d) = ClaudeStreamParser.parseLine(line)! else {
            XCTFail("expected .subagentDispatch"); return
        }
        XCTAssertNil(d.modelOverride)
    }

    func testParsesToolResultForKnownDispatch_asSubagentResult() {
        // Parser is stateless; SubagentRunStore correlates id -> result.
        // This test asserts the parser still emits a plain .toolResult,
        // because the matching is done downstream in the store.
        let line = #"""
        {"type":"tool_result","tool_use_id":"toolu_abc","content":"...","is_error":false,"timestamp":1714000060}
        """#
        guard case .toolResult(let r) = ClaudeStreamParser.parseLine(line)! else {
            XCTFail("expected .toolResult"); return
        }
        XCTAssertEqual(r.toolUseId, "toolu_abc")
    }

    func testIgnoresNonTaskToolUse() {
        let line = #"""
        {"type":"tool_use","name":"Bash","id":"toolu_b1","arguments":{"command":"ls"},"timestamp":0}
        """#
        guard case .toolUse(let t) = ClaudeStreamParser.parseLine(line)! else {
            XCTFail("expected .toolUse for non-Task"); return
        }
        XCTAssertEqual(t.name, "Bash")
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter ClaudeStreamParserSubagentTests`
Expected: FAIL — case `.subagentDispatch` not produced.

- [ ] **Step 3: Extend the parser**

Replace the `case "tool_use":` branch in `Sources/Context/Streaming/ClaudeStreamParser.swift` (line 44-52) with:

```swift
        case "tool_use":
            let name = obj["name"] as? String ?? ""
            let id = obj["id"] as? String ?? ""
            let argsAny = obj["arguments"] as? [String: Any] ?? [:]

            if name == "Task" {
                let subagentType = argsAny["subagent_type"] as? String ?? ""
                let descriptionRaw = argsAny["description"] as? String ?? ""
                let description = String(descriptionRaw.split(separator: "\n").first ?? "")
                                   .prefix(120).description
                let prompt = argsAny["prompt"] as? String ?? ""
                let modelOverride = argsAny["model"] as? String
                let ts = (obj["timestamp"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? Date()
                return .subagentDispatch(.init(
                    id: id,
                    subagentType: subagentType,
                    modelOverride: modelOverride.flatMap { $0.isEmpty ? nil : $0 },
                    description: description,
                    prompt: prompt,
                    timestamp: ts
                ))
            }

            var args: [String: String] = [:]
            for (k, v) in argsAny {
                args[k] = "\(v)"
            }
            return .toolUse(.init(name: name, arguments: args, id: id))
```

(The downstream store will produce `.subagentResult` separately when it sees a `tool_result` whose id matches a stored dispatch — see Task 15.)

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter ClaudeStreamParserSubagentTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/Context/Streaming/ClaudeStreamParser.swift Tests/ContextTests/ClaudeStreamParserSubagentTests.swift
git commit -m "feat(stream-parser): emit .subagentDispatch for Task tool_use blocks"
```

---

### Task 15: SubagentRunStore

**Files:**
- Create: `Sources/Context/Subagent/SubagentRunStore.swift`
- Create: `Tests/ContextTests/SubagentRunStoreTests.swift`

- [ ] **Step 1: Write the failing tests**

```swift
// Tests/ContextTests/SubagentRunStoreTests.swift
import XCTest
@testable import Nusto

@MainActor
final class SubagentRunStoreTests: XCTestCase {

    func testIngestDispatch_addsRunningRow() {
        let store = SubagentRunStore()
        store.ingestDispatch(.init(
            id: "t1", subagentType: "general-purpose",
            modelOverride: nil, description: "do x", prompt: "...",
            timestamp: Date()
        ), parentModelLabel: "Opus 4.7")

        XCTAssertEqual(store.runs.count, 1)
        XCTAssertEqual(store.runs[0].status, .running)
        XCTAssertEqual(store.runs[0].modelLabel, "Opus 4.7")
        XCTAssertTrue(store.hasEverHadRuns)
    }

    func testIngestResult_marksRunDone() {
        let store = SubagentRunStore()
        let now = Date()
        store.ingestDispatch(.init(
            id: "t1", subagentType: "general-purpose",
            modelOverride: "opus", description: "do x", prompt: "...",
            timestamp: now
        ), parentModelLabel: "Sonnet 4.6")
        store.ingestResult(.init(id: "t1", isError: false, timestamp: now.addingTimeInterval(59)))

        XCTAssertEqual(store.runs[0].status, .done)
        XCTAssertEqual(store.runs[0].modelLabel, "opus")  // override wins
        XCTAssertEqual(store.runs[0].durationSeconds(), 59)
    }

    func testIngestResult_isErrorTrue_marksFailed() {
        let store = SubagentRunStore()
        store.ingestDispatch(.init(
            id: "t1", subagentType: "x", modelOverride: nil,
            description: "y", prompt: "", timestamp: Date()
        ), parentModelLabel: nil)
        store.ingestResult(.init(id: "t1", isError: true, timestamp: Date()))

        XCTAssertEqual(store.runs[0].status, .failed)
    }

    func testIngestResult_unknownId_isIgnored() {
        let store = SubagentRunStore()
        store.ingestResult(.init(id: "ghost", isError: false, timestamp: Date()))
        XCTAssertEqual(store.runs.count, 0)
    }

    func testReset_clearsAll() {
        let store = SubagentRunStore()
        store.ingestDispatch(.init(
            id: "t1", subagentType: "x", modelOverride: nil,
            description: "y", prompt: "", timestamp: Date()
        ), parentModelLabel: nil)
        store.reset()
        XCTAssertEqual(store.runs.count, 0)
        XCTAssertFalse(store.hasEverHadRuns)
    }

    func testSortOrder_runningFirst_thenNewestCompleted() {
        let store = SubagentRunStore()
        let t0 = Date()
        // Dispatch oldest first (running).
        store.ingestDispatch(.init(id: "running1", subagentType: "x", modelOverride: nil,
            description: "r1", prompt: "", timestamp: t0), parentModelLabel: nil)

        // Then a completed one started later, finished after.
        store.ingestDispatch(.init(id: "done1", subagentType: "x", modelOverride: nil,
            description: "d1", prompt: "", timestamp: t0.addingTimeInterval(10)), parentModelLabel: nil)
        store.ingestResult(.init(id: "done1", isError: false, timestamp: t0.addingTimeInterval(20)))

        // Then another completed one — newest finish time.
        store.ingestDispatch(.init(id: "done2", subagentType: "x", modelOverride: nil,
            description: "d2", prompt: "", timestamp: t0.addingTimeInterval(30)), parentModelLabel: nil)
        store.ingestResult(.init(id: "done2", isError: false, timestamp: t0.addingTimeInterval(40)))

        XCTAssertEqual(store.runs.map(\.id), ["running1", "done2", "done1"])
    }

    func testModelLabelFallback_nilParent_andNoOverride_isDash() {
        let store = SubagentRunStore()
        store.ingestDispatch(.init(
            id: "t1", subagentType: "x", modelOverride: nil,
            description: "y", prompt: "", timestamp: Date()
        ), parentModelLabel: nil)
        XCTAssertEqual(store.runs[0].modelLabel, "—")
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter SubagentRunStoreTests`
Expected: FAIL — type doesn't exist.

- [ ] **Step 3: Write the store**

```swift
// Sources/Context/Subagent/SubagentRunStore.swift
import Foundation
import Combine

@MainActor
final class SubagentRunStore: ObservableObject {
    @Published private(set) var runs: [SubagentRun] = []
    @Published private(set) var hasEverHadRuns: Bool = false

    var runningCount: Int { runs.filter { $0.status == .running }.count }
    var totalCount: Int { runs.count }

    func ingestDispatch(_ d: SubagentDispatch, parentModelLabel: String?) {
        // Resolution: input.model wins; else parent; else "—".
        let label: String
        if let m = d.modelOverride, !m.isEmpty { label = m }
        else if let p = parentModelLabel, !p.isEmpty { label = p }
        else { label = "—" }

        let run = SubagentRun(
            id: d.id,
            type: d.subagentType,
            modelLabel: label,
            description: d.description,
            startedAt: d.timestamp,
            finishedAt: nil,
            isError: false
        )
        // Replace if same id already exists (parser idempotency).
        if let idx = runs.firstIndex(where: { $0.id == run.id }) {
            runs[idx] = run
        } else {
            runs.insert(run, at: 0)
        }
        hasEverHadRuns = true
        sort()
    }

    func ingestResult(_ r: SubagentResult) {
        guard let idx = runs.firstIndex(where: { $0.id == r.id }) else { return }
        runs[idx].finishedAt = r.timestamp
        runs[idx].isError = r.isError
        sort()
    }

    func reset() {
        runs = []
        hasEverHadRuns = false
    }

    private func sort() {
        runs.sort { a, b in
            // running first
            if a.status == .running && b.status != .running { return true }
            if a.status != .running && b.status == .running { return false }
            // among running: newest startedAt first
            if a.status == .running && b.status == .running {
                return a.startedAt > b.startedAt
            }
            // among completed: newest finishedAt first
            return (a.finishedAt ?? a.startedAt) > (b.finishedAt ?? b.startedAt)
        }
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter SubagentRunStoreTests`
Expected: PASS for all 7 tests.

- [ ] **Step 5: Commit**

```bash
git add Sources/Context/Subagent/SubagentRunStore.swift Tests/ContextTests/SubagentRunStoreTests.swift
git commit -m "feat(subagent): add SubagentRunStore with sort + reset + fallback model label"
```

---

### Task 16: Wire SubagentRunStore into PaneAIRegistry + scanner

**Files:**
- Modify: `Sources/Sidebar/PaneAIRegistry.swift`
- Modify: `Sources/Context/Streaming/ClaudeTranscriptScanner.swift`

- [ ] **Step 1: Add the per-pane store dictionary**

In `Sources/Sidebar/PaneAIRegistry.swift` near the other `@Published var …ByPaneId`:

```swift
    @Published private(set) var subagentStores: [UUID: SubagentRunStore] = [:]

    @MainActor
    func subagentStore(for paneId: UUID) -> SubagentRunStore {
        if let s = subagentStores[paneId] { return s }
        let s = SubagentRunStore()
        subagentStores[paneId] = s
        return s
    }

    @MainActor
    func resetSubagentStore(for paneId: UUID) {
        subagentStores[paneId]?.reset()
    }
```

- [ ] **Step 2: Forward parser events from the scanner**

In `Sources/Context/Streaming/ClaudeTranscriptScanner.swift` find the per-event dispatch loop. Locate where it forwards `usage` events to `ContextInventoryStore`. Just before/after that path, add forwarding for the two new cases:

```swift
case .subagentDispatch(let d):
    Task { @MainActor in
        let store = PaneAIRegistry.shared.subagentStore(for: paneId)
        let parent = PaneAIRegistry.shared.aiModelByPaneId[paneId]
            .map(PaneFooterBar.prettyModelExposed)
        store.ingestDispatch(d, parentModelLabel: parent)
    }

case .subagentResult(let r):
    Task { @MainActor in
        let store = PaneAIRegistry.shared.subagentStore(for: paneId)
        store.ingestResult(r)
    }
```

(Engineer note: `PaneFooterBar.prettyModelExposed` is a thin re-export of the existing private `prettyModel` static. Add it: `static func prettyModelExposed(_ s: String) -> String { prettyModel(s) }` in `PaneFooterBar`. Or move `prettyModel` to a free helper in `Sources/Aesthetic/Palette.swift`-adjacent location and reuse.)

- [ ] **Step 3: Reset store on transcript path change**

In `ClaudeTranscriptScanner` where the JSONL path switch is detected (existing logic for `ContextInventoryStore` reset), add:

```swift
Task { @MainActor in PaneAIRegistry.shared.resetSubagentStore(for: paneId) }
```

next to the existing context-store reset call.

- [ ] **Step 4: Build**

Run: `swift build`
Expected: clean.

- [ ] **Step 5: Commit**

```bash
git add Sources/Sidebar/PaneAIRegistry.swift Sources/Context/Streaming/ClaudeTranscriptScanner.swift Sources/Pane/PaneFooterBar.swift
git commit -m "feat(subagent): wire SubagentRunStore into PaneAIRegistry + scanner"
```

---

### Task 17: SubagentRow view

**Files:**
- Create: `Sources/Pane/Subagent/SubagentRow.swift`

- [ ] **Step 1: Write the file**

```swift
// Sources/Pane/Subagent/SubagentRow.swift
import SwiftUI

struct SubagentRow: View {
    let run: SubagentRun
    let now: Date    // injected so a TimelineView parent can drive 1s repaints

    var body: some View {
        HStack(spacing: 7) {
            statusIcon
                .frame(width: 12, alignment: .center)
            Text(run.type)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundColor(Color(red: 199/255, green: 155/255, blue: 255/255))
            Text("[\(run.modelLabel)]")
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundColor(.secondary)
            Text(run.description)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundColor(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(run.description)
            Spacer(minLength: 6)
            Text(formatDuration(run.durationSeconds(now: now)))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundColor(.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
        .opacity(run.status == .failed ? 0.6 : 1.0)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch run.status {
        case .done:
            Text("✓").foregroundColor(Color(red: 109/255, green: 217/255, blue: 122/255))
                .font(.system(size: 11, weight: .bold))
        case .failed:
            Text("×").foregroundColor(Color(red: 255/255, green:  92/255, blue:  79/255))
                .font(.system(size: 12, weight: .bold))
        case .running:
            PulsingPurpleArrow()
        }
    }

    private func formatDuration(_ secs: Int) -> String {
        if secs < 60 { return "\(secs)s" }
        let m = secs / 60
        let s = secs % 60
        return "\(m)m \(s)s"
    }
}

private struct PulsingPurpleArrow: View {
    @State private var on = true
    var body: some View {
        Text("⟳")
            .font(.system(size: 11, weight: .bold))
            .foregroundColor(Color(red: 102/255, green: 146/255, blue: 255/255))
            .opacity(on ? 1.0 : 0.4)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                    on.toggle()
                }
            }
    }
}
```

- [ ] **Step 2: Build**

Run: `swift build`
Expected: clean.

- [ ] **Step 3: Commit**

```bash
git add Sources/Pane/Subagent/SubagentRow.swift
git commit -m "feat(subagent-ui): add SubagentRow view"
```

---

### Task 18: SubagentPopoverContent + SubagentBadge

**Files:**
- Create: `Sources/Pane/Subagent/SubagentPopoverContent.swift`
- Create: `Sources/Pane/Subagent/SubagentBadge.swift`

- [ ] **Step 1: Write SubagentPopoverContent**

```swift
// Sources/Pane/Subagent/SubagentPopoverContent.swift
import SwiftUI

struct SubagentPopoverContent: View {
    @ObservedObject var store: SubagentRunStore

    var body: some View {
        FrostedPopover {
            VStack(alignment: .leading, spacing: 0) {
                header
                Divider().opacity(0.06).padding(.vertical, 6)
                ScrollView { rows }
                    .frame(maxHeight: 280)
            }
        }
    }

    private var header: some View {
        HStack {
            Text("Subagents")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(Color(red: 199/255, green: 155/255, blue: 255/255))
                .tracking(0.8)
                .textCase(.uppercase)
            Spacer()
            if store.runningCount > 0 {
                Text("\(store.runningCount) running")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
            }
        }
    }

    private var rows: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { ctx in
            VStack(spacing: 0) {
                ForEach(store.runs) { run in
                    SubagentRow(run: run, now: ctx.date)
                }
            }
        }
    }
}
```

- [ ] **Step 2: Write SubagentBadge**

```swift
// Sources/Pane/Subagent/SubagentBadge.swift
import SwiftUI

struct SubagentBadge: View {
    let runningCount: Int
    let totalCount: Int

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Text("⚙")
                .font(.system(size: 10))
            if runningCount > 0 {
                Text("\(runningCount)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .monospacedDigit()
            } else if totalCount > 0 {
                Text("·")
                    .font(.system(size: 10.5, design: .monospaced))
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .foregroundColor(Color(red: 199/255, green: 155/255, blue: 255/255))
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Color(red: 199/255, green: 155/255, blue: 255/255)
                       .opacity(hovering ? 0.20 : 0.10))
        )
        .onHover { hovering = $0 }
        .help("Subagents (\(runningCount) running, \(totalCount) total)")
    }
}
```

- [ ] **Step 3: Build**

Run: `swift build`
Expected: clean.

- [ ] **Step 4: Commit**

```bash
git add Sources/Pane/Subagent/SubagentPopoverContent.swift Sources/Pane/Subagent/SubagentBadge.swift
git commit -m "feat(subagent-ui): add SubagentBadge + SubagentPopoverContent"
```

---

### Task 19: Plug SubagentBadge into PaneFooterBar

**Files:**
- Modify: `Sources/Pane/PaneFooterBar.swift`

- [ ] **Step 1: Add the badge between chip and model label**

In `FooterRow.body`, modify the `HStack(spacing: 10)` block (currently around line 101-115). After `chip` and before `Text(modelLabel)`, insert:

```swift
            if kind == .claudeCode {
                let store = PaneAIRegistry.shared.subagentStore(for: paneId)
                if store.hasEverHadRuns {
                    SubagentBadge(runningCount: store.runningCount,
                                   totalCount: store.totalCount)
                        .onTapGesture { isSubagentPopoverOpen.toggle() }
                        .popover(
                            isPresented: $isSubagentPopoverOpen,
                            attachmentAnchor: .rect(.bounds),
                            arrowEdge: .top
                        ) {
                            SubagentPopoverContent(store: store)
                                .frame(width: 360)
                        }
                }
            }
```

Add the state variable to `FooterRow`:

```swift
    @State private var isSubagentPopoverOpen = false
```

Add the dependency:

```swift
    @ObservedObject private var aiRegistry: PaneAIRegistry = .shared
```

(May already exist in the parent; verify and remove the duplicate if so. The store needs an `@ObservedObject` to drive UI updates — wrap `subagentStore(for:)` access through an `@StateObject` if necessary. Read existing patterns first.)

- [ ] **Step 2: Resolve `paneId` access in `FooterRow`**

`FooterRow` does not currently have `paneId`. Add it:

```swift
private struct FooterRow: View {
    let paneId: UUID
    // ... existing fields
}
```

And in `PaneFooterBar.body`, pass it:

```swift
FooterRow(
    paneId: paneId,
    kind: kind,
    // ... rest
)
```

- [ ] **Step 3: Build**

Run: `swift build`
Expected: clean.

- [ ] **Step 4: Manual smoke**

Run nusto in a CC pane and trigger a subagent (e.g., ask Claude to dispatch an Explore agent). Confirm:
- Badge appears with `⚙ 1` while running. Pulse-purple `⟳` icon shows in the popover row.
- After completion, badge becomes `⚙ ·` (1 total, 0 running) — green ✓ in popover row, duration filled.
- Failed subagent shows × red and dim.
- Sort: newest completed at top below any running.
- Reset: end the CC session / start new one — badge disappears, popover would be empty.

- [ ] **Step 5: Commit**

```bash
git add Sources/Pane/PaneFooterBar.swift
git commit -m "feat(footer): mount SubagentBadge + popover on CC panes"
```

---

## Phase 5 — Model/Effort switcher (Feature 4)

### Task 20: ModelOptions + effortSupport

**Files:**
- Create: `Sources/Pane/ModelSwitcher/ModelOptions.swift`
- Create: `Tests/PaneTests/ModelOptionsTests.swift`

- [ ] **Step 1: Write the failing tests**

```swift
// Tests/PaneTests/ModelOptionsTests.swift
import XCTest
@testable import Nusto

final class ModelOptionsTests: XCTestCase {

    func testEffortSupport_opus47_full() {
        XCTAssertEqual(ModelOptions.effortSupport(for: "Opus 4.7"), .full)
    }

    func testEffortSupport_opus46_noXhigh() {
        XCTAssertEqual(ModelOptions.effortSupport(for: "Opus 4.6"), .noXhigh)
    }

    func testEffortSupport_sonnet46_noXhigh() {
        XCTAssertEqual(ModelOptions.effortSupport(for: "Sonnet 4.6"), .noXhigh)
    }

    func testEffortSupport_haiku_none() {
        XCTAssertEqual(ModelOptions.effortSupport(for: "Haiku 4.5"), .none)
    }

    func testEffortSupport_unknown_full() {
        // Unknown / nil → assume full so we don't gray things falsely.
        XCTAssertEqual(ModelOptions.effortSupport(for: nil), .full)
        XCTAssertEqual(ModelOptions.effortSupport(for: "GPT-5"), .full)
    }

    func testPrimaryModelsList_isExactly4() {
        XCTAssertEqual(ModelOptions.primaryModels.map(\.alias),
                       ["opus", "sonnet", "haiku", "default"])
    }

    func testExtendedModelsList_containsExpectedAliases() {
        XCTAssertEqual(Set(ModelOptions.extendedModels.map(\.alias)),
                       Set(["opusplan", "opus[1m]", "sonnet[1m]", "best"]))
    }

    func testEffortLevelsList_includesAll6() {
        XCTAssertEqual(ModelOptions.effortLevels.map(\.name),
                       ["low", "medium", "high", "xhigh", "max", "auto"])
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter ModelOptionsTests`
Expected: FAIL — `ModelOptions` doesn't exist.

- [ ] **Step 3: Write the file**

```swift
// Sources/Pane/ModelSwitcher/ModelOptions.swift
import Foundation

/// Static lists for the model/effort switcher popovers. Values are
/// pulled verbatim from https://code.claude.com/docs/en/model-config
/// (sections "Model aliases" and "Adjust effort level"). Update this
/// file when CC docs change; do not embed the lists elsewhere.
enum ModelOptions {

    struct ModelAlias: Equatable {
        let alias: String
        let description: String
    }

    struct EffortLevel: Equatable {
        let name: String
        let description: String?
    }

    static let primaryModels: [ModelAlias] = [
        .init(alias: "opus",    description: "Opus 4.7"),
        .init(alias: "sonnet",  description: "Sonnet 4.6"),
        .init(alias: "haiku",   description: "Haiku 4.5"),
        .init(alias: "default", description: "account default"),
    ]

    static let extendedModels: [ModelAlias] = [
        .init(alias: "opusplan",    description: "opus → sonnet"),
        .init(alias: "opus[1m]",    description: "opus · 1M ctx"),
        .init(alias: "sonnet[1m]",  description: "sonnet · 1M ctx"),
        .init(alias: "best",        description: "most capable"),
    ]

    static let effortLevels: [EffortLevel] = [
        .init(name: "low",    description: nil),
        .init(name: "medium", description: nil),
        .init(name: "high",   description: nil),
        .init(name: "xhigh",  description: "Opus 4.7 only"),
        .init(name: "max",    description: "session-only"),
        .init(name: "auto",   description: "model default"),
    ]

    enum EffortSupport: Equatable { case full, noXhigh, none }

    /// Classify by the prettified model label (e.g. "Opus 4.7"). Unknown
    /// or nil → `.full` so the popover doesn't gray things on speculation.
    /// `.none` triggers hiding the entire effort segment in the footer.
    static func effortSupport(for modelLabel: String?) -> EffortSupport {
        guard let raw = modelLabel?.lowercased(), !raw.isEmpty else { return .full }
        if raw.contains("opus 4.7") { return .full }
        if raw.contains("opus") || raw.contains("sonnet") { return .noXhigh }
        if raw.contains("haiku") { return .none }
        return .full
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter ModelOptionsTests`
Expected: PASS for all 8 tests.

- [ ] **Step 5: Commit**

```bash
git add Sources/Pane/ModelSwitcher/ModelOptions.swift Tests/PaneTests/ModelOptionsTests.swift
git commit -m "feat(model-switcher): add ModelOptions + effortSupport classifier"
```

---

### Task 21: ModelPopoverContent

**Files:**
- Create: `Sources/Pane/ModelSwitcher/ModelPopoverContent.swift`

- [ ] **Step 1: Write the file**

```swift
// Sources/Pane/ModelSwitcher/ModelPopoverContent.swift
import SwiftUI

struct ModelPopoverContent: View {
    let currentAlias: String?       // best-effort match of pane's current model
    let onPick: (String) -> Void

    @State private var moreOpen: Bool = false

    var body: some View {
        FrostedPopover {
            VStack(alignment: .leading, spacing: 0) {
                header
                Divider().opacity(0.06).padding(.vertical, 6)
                ForEach(ModelOptions.primaryModels, id: \.alias) { m in
                    ModelRow(alias: m.alias,
                             description: m.description,
                             isCurrent: m.alias == currentAlias,
                             onTap: { onPick(m.alias) })
                }
                DisclosureGroup(isExpanded: $moreOpen) {
                    ForEach(ModelOptions.extendedModels, id: \.alias) { m in
                        ModelRow(alias: m.alias,
                                 description: m.description,
                                 isCurrent: m.alias == currentAlias,
                                 onTap: { onPick(m.alias) })
                    }
                } label: {
                    Text("More aliases")
                        .font(.system(size: 11))
                        .foregroundColor(Color(red: 199/255, green: 155/255, blue: 255/255).opacity(0.7))
                }
                .padding(.top, 4)
            }
            .frame(width: 240, alignment: .leading)
        }
    }

    private var header: some View {
        HStack {
            Text("Model")
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.8)
                .textCase(.uppercase)
                .foregroundColor(Color(red: 199/255, green: 155/255, blue: 255/255))
            Text("/ Claude Code")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
            Spacer()
        }
    }
}

private struct ModelRow: View {
    let alias: String
    let description: String
    let isCurrent: Bool
    let onTap: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            if isCurrent {
                Text("●").foregroundColor(Color(red: 199/255, green: 155/255, blue: 255/255))
                    .font(.system(size: 7))
            }
            Text(alias)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(isCurrent
                                 ? Color(red: 199/255, green: 155/255, blue: 255/255)
                                 : .primary)
            Spacer()
            Text(description)
                .font(.system(size: 10.5))
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 5)
        .background(hovering ? Color.white.opacity(0.06) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onTap)
    }
}
```

- [ ] **Step 2: Build**

Run: `swift build`
Expected: clean.

- [ ] **Step 3: Commit**

```bash
git add Sources/Pane/ModelSwitcher/ModelPopoverContent.swift
git commit -m "feat(model-switcher): add ModelPopoverContent"
```

---

### Task 22: EffortPopoverContent

**Files:**
- Create: `Sources/Pane/ModelSwitcher/EffortPopoverContent.swift`

- [ ] **Step 1: Write the file**

```swift
// Sources/Pane/ModelSwitcher/EffortPopoverContent.swift
import SwiftUI

struct EffortPopoverContent: View {
    let currentLevel: String?
    let currentModelLabel: String?
    let onPick: (String) -> Void

    var body: some View {
        FrostedPopover {
            VStack(alignment: .leading, spacing: 0) {
                header
                Divider().opacity(0.06).padding(.vertical, 6)
                let support = ModelOptions.effortSupport(for: currentModelLabel)
                ForEach(ModelOptions.effortLevels, id: \.name) { lvl in
                    EffortRow(name: lvl.name,
                              description: lvl.description,
                              isCurrent: lvl.name == currentLevel,
                              isDisabled: isDisabled(level: lvl.name, support: support),
                              onTap: { onPick(lvl.name) })
                }
            }
            .frame(width: 240, alignment: .leading)
        }
    }

    private func isDisabled(level: String, support: ModelOptions.EffortSupport) -> Bool {
        switch support {
        case .full: return false
        case .noXhigh: return level == "xhigh"
        case .none:
            // Effort popover should rarely be reachable when support is .none
            // (footer hides the segment), but if it is — only `auto` enabled.
            return level != "auto"
        }
    }

    private var header: some View {
        HStack {
            Text("Effort")
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.8)
                .textCase(.uppercase)
                .foregroundColor(Color(red: 199/255, green: 155/255, blue: 255/255))
            Text(currentModelLabel.map { "/ \($0)" } ?? "")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
            Spacer()
        }
    }
}

private struct EffortRow: View {
    let name: String
    let description: String?
    let isCurrent: Bool
    let isDisabled: Bool
    let onTap: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            if isCurrent {
                Text("●").foregroundColor(Color(red: 199/255, green: 155/255, blue: 255/255))
                    .font(.system(size: 7))
            }
            Text(name)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(isDisabled ? .gray.opacity(0.5)
                                  : (isCurrent ? Color(red: 199/255, green: 155/255, blue: 255/255)
                                              : .primary))
            Spacer()
            if let d = description {
                Text(d)
                    .font(.system(size: 10.5))
                    .foregroundColor(isDisabled ? .gray.opacity(0.4) : .secondary)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 5)
        .background(hovering && !isDisabled ? Color.white.opacity(0.06) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 && !isDisabled }
        .onTapGesture {
            guard !isDisabled else { return }
            onTap()
        }
        .help(isDisabled ? (description ?? "Not supported on this model") : "")
    }
}
```

- [ ] **Step 2: Build**

Run: `swift build`
Expected: clean.

- [ ] **Step 3: Commit**

```bash
git add Sources/Pane/ModelSwitcher/EffortPopoverContent.swift
git commit -m "feat(model-switcher): add EffortPopoverContent with model-aware disabling"
```

---

### Task 23: Wire model + effort buttons into PaneFooterBar

**Files:**
- Modify: `Sources/Pane/PaneFooterBar.swift`

- [ ] **Step 1: Replace the model label rendering with a Button (CC only)**

In `FooterRow.body`, where the model label is currently rendered (around line 103-106), replace `Text(modelLabel)` with:

```swift
            if kind == .claudeCode {
                ModelLabelButton(
                    label: modelLabel,
                    isOpen: $isModelPopoverOpen,
                    onPick: pickModel,
                    currentAlias: detectedModelAlias()
                )
            } else {
                Text(modelLabel)
                    .font(.system(size: 11))
                    .foregroundColor(Color(red: 207/255, green: 209/255, blue: 213/255))
                    .lineLimit(1)
                    .help(kind == .codex ? "Click-to-switch is not yet supported for Codex" : "")
            }
```

(`modelLabel` here is the model+effort combined string. We need to split. See Step 2 for the wiring decisions.)

- [ ] **Step 2: Refactor the model and effort segments**

The current `modelLabel(for:)` returns a combined string `"Opus 4.7 · max"`. Split into two computed properties on `PaneFooterBar`:

```swift
    private func modelString(for kind: AIKind) -> String {
        if let m = aiRegistry.aiModelByPaneId[paneId] {
            return Self.prettyModel(m)
        }
        switch kind {
        case .codex:      return aiRegistry.codexDefaultModel.map(Self.prettyModel) ?? kind.displayName
        case .claudeCode: return aiRegistry.claudeDefaultModel.map(Self.prettyModel) ?? kind.displayName
        default:          return kind.displayName
        }
    }

    private func effortString(for kind: AIKind) -> String? {
        let raw: String? = {
            if let e = aiRegistry.aiEffortByPaneId[paneId] { return e }
            switch kind {
            case .codex:      return aiRegistry.codexDefaultEffort
            case .claudeCode: return aiRegistry.claudeDefaultEffort
            default:          return nil
            }
        }()
        return raw.flatMap { $0.isEmpty ? nil : $0 }
    }
```

Pass both into `FooterRow`. In `FooterRow.body`, replace the model label HStack region with:

```swift
            if kind == .claudeCode {
                ModelLabelButton(
                    label: modelString,
                    isOpen: $isModelPopoverOpen,
                    onPick: pickModel,
                    currentAlias: detectedModelAlias(modelString)
                )
                if let effort = effortString,
                   ModelOptions.effortSupport(for: modelString) != .none {
                    Text("·")
                        .foregroundColor(.secondary)
                    EffortLabelButton(
                        label: effort,
                        isOpen: $isEffortPopoverOpen,
                        onPick: pickEffort,
                        currentLevel: effort,
                        currentModelLabel: modelString
                    )
                }
            } else {
                Text(combinedLabel(modelString, effortString))   // existing layout
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .help(kind == .codex ? "Click-to-switch is not yet supported for Codex" : "")
            }
```

Add `@State` flags + the action helpers to `FooterRow`:

```swift
    @State private var isModelPopoverOpen = false
    @State private var isEffortPopoverOpen = false

    private func pickModel(_ alias: String) {
        isModelPopoverOpen = false
        injectCommand("/model \(alias)")
    }
    private func pickEffort(_ level: String) {
        isEffortPopoverOpen = false
        injectCommand("/effort \(level)")
    }
    private func injectCommand(_ s: String) {
        let view = PaneTerminalRegistry.shared.view(for: paneId)
        view?.injectText(s)
        view?.surface?.sendRemoteEnter()
    }
    private func detectedModelAlias(_ pretty: String) -> String? {
        // Match prettified label back to the alias when possible.
        let lower = pretty.lowercased()
        if lower.contains("opus 4.7") { return "opus" }
        if lower.contains("opus")     { return "opusplan" /* unknown — best guess; see spec §6.4 */ }
        if lower.contains("sonnet")   { return "sonnet" }
        if lower.contains("haiku")    { return "haiku" }
        return nil
    }
    private func combinedLabel(_ model: String, _ effort: String?) -> String {
        if let e = effort, !e.isEmpty { return "\(model) · \(e)" }
        return model
    }
```

- [ ] **Step 3: Add the ModelLabelButton + EffortLabelButton sub-views**

At the bottom of `PaneFooterBar.swift`:

```swift
private struct ModelLabelButton: View {
    let label: String
    @Binding var isOpen: Bool
    let onPick: (String) -> Void
    let currentAlias: String?

    @State private var hovering = false

    var body: some View {
        Button { isOpen.toggle() } label: {
            Text(label)
                .font(.system(size: 11))
                .foregroundColor(Color(red: 207/255, green: 209/255, blue: 213/255))
                .underline(hovering, pattern: .dash, color:
                    Color(red: 168/255, green: 191/255, blue: 238/255))
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .popover(isPresented: $isOpen, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
            ModelPopoverContent(currentAlias: currentAlias, onPick: onPick)
        }
    }
}

private struct EffortLabelButton: View {
    let label: String
    @Binding var isOpen: Bool
    let onPick: (String) -> Void
    let currentLevel: String?
    let currentModelLabel: String?

    @State private var hovering = false

    var body: some View {
        Button { isOpen.toggle() } label: {
            Text(label)
                .font(.system(size: 11))
                .foregroundColor(Color(red: 199/255, green: 155/255, blue: 255/255).opacity(0.85))
                .underline(hovering, pattern: .dash, color:
                    Color(red: 199/255, green: 155/255, blue: 255/255))
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .popover(isPresented: $isOpen, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
            EffortPopoverContent(
                currentLevel: currentLevel,
                currentModelLabel: currentModelLabel,
                onPick: onPick
            )
        }
    }
}
```

- [ ] **Step 4: Mutual exclusion of the two popovers**

Inside `FooterRow`, observe one to close the other:

```swift
        .onChange(of: isModelPopoverOpen) { _, new in
            if new { isEffortPopoverOpen = false }
        }
        .onChange(of: isEffortPopoverOpen) { _, new in
            if new { isModelPopoverOpen = false }
        }
```

Place after the main `HStack`'s closing brace, before any background/overlay modifiers.

- [ ] **Step 5: Build**

Run: `swift build`
Expected: clean.

- [ ] **Step 6: Manual smoke**

CC pane → click model name → Model popover → pick `sonnet`. Expect `/model sonnet` typed at prompt and Enter pressed; the actual model in the footer updates ONLY after the next CC assistant message reports the new model. Click effort → pick `low` → similar.

Codex pane → model and effort labels show as plain (no underline on hover, click does nothing); tooltip says "Click-to-switch is not yet supported for Codex".

Switch model to `haiku` (via the picker). Once footer reflects "Haiku 4.5", the `· effort` segment should vanish. Switch back to opus → effort segment returns.

While Sonnet 4.6 is current, open Effort picker → `xhigh` is grey + tooltip "Opus 4.7 only".

- [ ] **Step 7: Commit**

```bash
git add Sources/Pane/PaneFooterBar.swift
git commit -m "feat(footer): make CC model/effort labels clickable with switcher popovers"
```

---

## Self-Review

Spec coverage:

- §2.1 FrostedPopover material → Task 1 ✓
- §2.2 Brand palette / orange threshold → Task 9 ✓ (`contextColor` adjusted at 80)
- §2.3 Remove ◢◤ + ESC pill → Task 10 ✓ (grep step verifies)
- §3.x Subagents (data, store, parser, badge, popover, live counter) → Tasks 12-19 ✓
- §4.x Right-click menu (PaneTree, mouse-mode, RIS reset, Save-as-memory removal) → Tasks 4-7 ✓
- §5.x Context popover (header redesign, loading, ≥80% warning, expand toggle) → Tasks 8-11 ✓
- §6.x Model/effort switcher (lists, support classifier, popovers, footer wiring, Codex inert) → Tasks 20-23 ✓
- §7 Implementation order — followed: phase 1 (Tasks 1-3) before all dependents.

Placeholder scan:

- "Add appropriate error handling" — none present.
- "TODO" — one intentional placeholder in Task 6 step 2 fallback (`// TODO(spec-§4.3): wire when GhosttyKit exposes mouse-mode state`); kept because it's contingent on external API availability and the spec acknowledges the fallback in §8 Risks.
- All test code is concrete; all types referenced (`SubagentRun`, `SubagentDispatch`, etc.) are defined in Task 12 before use.

Type consistency:

- `SubagentRun`, `SubagentDispatch`, `SubagentResult` defined in Task 12 → used in Tasks 13, 14, 15, 17.
- `SubagentRunStore.ingestDispatch(_:parentModelLabel:)` signature consistent across Tasks 15, 16.
- `ModelOptions.EffortSupport.{full,noXhigh,none}` consistent in Tasks 20, 22, 23.
- `formatTokens` defined inline in Task 10 (private helper) — used only there.
- `prettyModel` exposed via `PaneFooterBar.prettyModelExposed` in Task 16; engineer note covers refactor option.

No gaps. No fixes needed inline.

---

## Execution Handoff

Plan complete and saved to `docs/superpowers/plans/2026-05-06-pane-popovers-and-subagents.md`. Two execution options:

**1. Subagent-Driven (recommended)** — I dispatch a fresh subagent per task, review between tasks, fast iteration.

**2. Inline Execution** — Execute tasks in this session using executing-plans, batch execution with checkpoints.

Which approach?
