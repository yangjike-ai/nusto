# Sidebar Workspace Pane Sub-Items Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Render every leaf pane (AI / plain terminal / browser) as a sub-row beneath each workspace in the sidebar, with a per-workspace fold control. Preserves existing AI sub-row behavior bit-for-bit while adding distinct glyphs and ⌘+click side effects for the two new pane types.

**Architecture:** `AISubtitleRow` is renamed/evolved into a generic `PaneSubItemRow` that branches on `pane.kind` + `aiKind`. `Workspace.aiSessions(using:)` is replaced by a broader `paneItems(using:)` that returns every leaf. `SidebarController` gains a persisted `collapsedWorkspaces: Set<UUID>` and `WorkspaceTabRow` adds a leading chevron that toggles that set.

**Tech Stack:** Swift / SwiftUI · macOS 13+ · XCTest · `xcodebuild`-driven test target. Project file: `project.yml` (XcodeGen). Scheme: `nusto`. Test target: `nustoTests`.

**Spec:** [`docs/superpowers/specs/2026-05-08-sidebar-pane-subitems-design.md`](../specs/2026-05-08-sidebar-pane-subitems-design.md)

---

## File Plan

**Modify:**
- `Sources/Workspace/Workspace.swift` — add `paneItems(using:)`, `PaneItem`, `leafCount`; remove `aiSessions(using:)` and `AISessionInfo` at end.
- `Sources/App/AppModel.swift:733-770` — migrate `requestCloseWorkspace` away from `aiSessions().count`; in `closeWorkspace`, post `nustoWorkspaceClosed` notification.
- `Sources/Shortcuts/ShortcutHandler.swift:20` — add `nustoWorkspaceClosed` to the existing `Notification.Name` extension.
- `Sources/Sidebar/SidebarController.swift` — add `collapsedWorkspaces`, `isCollapsed`, `toggleCollapsed`, `purgeCollapsedEntry`, persistence helpers, plus a `nustoWorkspaceClosed` observer in `init`.
- `Sources/Sidebar/WorkspaceTabRow.swift` — chevron button, new `isCollapsed` / `onToggleCollapse` inputs, swap `aiSessions` → `paneItems`, pass new sub-row inputs.
- `Sources/Sidebar/SidebarShell.swift:91-113` — wire chevron toggle + isCollapsed from controller into each `WorkspaceTabRow`.

**Rename:**
- `Sources/Sidebar/AISubtitleRow.swift` → `Sources/Sidebar/PaneSubItemRow.swift` (file + struct).

**Create:**
- `Sources/Sidebar/PaneTypeGlyphs.swift` — `TerminalGlyph` and `BrowserGlyph` `Shape` types.

**Tests modified/created:**
- `Tests/WorkspaceTests/WorkspaceTests.swift` — add `paneItems` order + classification tests.
- `Tests/SidebarTests/SidebarControllerTests.swift` — add collapsed-state persistence tests.

---

## Test Command Reference

Throughout the plan, the canonical test command is:

```bash
xcodebuild test -scheme nusto -destination 'platform=macOS' \
  -only-testing:nustoTests/<TargetClass>/<testName> 2>&1 | tail -40
```

For a full pass: drop the `-only-testing` flag. The project does not vendor a `scripts/test.sh`; if you make one, do it outside this plan.

---

## Task 1: `Workspace.paneItems(using:)` data layer

**Files:**
- Modify: `Sources/Workspace/Workspace.swift`
- Test: `Tests/WorkspaceTests/WorkspaceTests.swift`

**Why first:** The view layer in later tasks reads from this method. Land the data layer + its tests before touching SwiftUI.

- [ ] **Step 1: Write the failing leaf-order + classification test**

Append to `Tests/WorkspaceTests/WorkspaceTests.swift` (inside the `final class WorkspaceTests` body):

```swift
@MainActor
func testWorkspace_paneItemsLeafOrderAndClassification() {
    var ws = Workspace(name: "mixed")

    // Build [AI, plainTerm, browser, plainTerm] left-to-right.
    guard case .leaf(let p0) = ws.paneTree.root else { XCTFail(); return }
    let aiPane = Pane(kind: .terminal, aiKind: .claudeCode, cwd: "/tmp/ai")
    ws.paneTree.splitRight(of: p0.id, with: aiPane)
    let browserPane = Pane(kind: .browser, browser: .init(url: "https://github.com", owner: .free))
    ws.paneTree.splitRight(of: aiPane.id, with: browserPane)
    let extraTerm = Pane(kind: .terminal)
    ws.paneTree.splitRight(of: browserPane.id, with: extraTerm)

    let items = ws.paneItems()
    XCTAssertEqual(items.count, 4)
    // Order matches walkLeaves left→right.
    XCTAssertEqual(items.map { $0.pane.id },
                   [p0.id, aiPane.id, browserPane.id, extraTerm.id])
    // Classification: AI on aiPane only; browser always nil.
    XCTAssertNil(items[0].aiKind)        // plain term, no registry hint
    XCTAssertEqual(items[1].aiKind, .claudeCode)
    XCTAssertNil(items[2].aiKind)        // browser
    XCTAssertNil(items[3].aiKind)
}

@MainActor
func testWorkspace_paneItemsBrowserAlwaysNilAIKind() {
    // Even if registry has stale state for the browser pane id, the
    // classification function must not return an aiKind for browsers.
    var ws = Workspace(name: "b")
    guard case .leaf(let term) = ws.paneTree.root else { XCTFail(); return }
    let browser = Pane(kind: .browser, browser: .init(url: "https://x.test", owner: .free))
    ws.paneTree.splitRight(of: term.id, with: browser)

    let registry = PaneAIRegistry.shared
    registry.setKind(.codex, for: browser.id)   // shouldn't apply

    let items = ws.paneItems(using: registry)
    let browserItem = items.first { $0.pane.id == browser.id }!
    XCTAssertNil(browserItem.aiKind)

    // Cleanup so other tests don't see leaked state.
    registry.releasePaneData(for: browser.id)
}

@MainActor
func testWorkspace_leafCountMatchesTree() {
    var ws = Workspace(name: "lc")
    XCTAssertEqual(ws.leafCount, 1)
    guard case .leaf(let p) = ws.paneTree.root else { XCTFail(); return }
    ws.paneTree.splitRight(of: p.id, with: Pane(kind: .terminal))
    XCTAssertEqual(ws.leafCount, 2)
}
```

- [ ] **Step 2: Run test to verify it fails**

```bash
xcodebuild test -scheme nusto -destination 'platform=macOS' \
  -only-testing:nustoTests/WorkspaceTests/testWorkspace_paneItemsLeafOrderAndClassification 2>&1 | tail -10
```

Expected: build error — `Value of type 'Workspace' has no member 'paneItems'` and `'leafCount'`.

- [ ] **Step 3: Implement `PaneItem`, `paneItems(using:)`, and `leafCount`**

In `Sources/Workspace/Workspace.swift`, add (keep `aiSessions` and `AISessionInfo` for now — Tasks 2 & 3 retire them):

```swift
struct PaneItem: Identifiable, Equatable {
    let pane: Pane
    /// Non-nil only for terminal panes that the registry has classified
    /// as an AI session OR whose `pane.aiKind` was seeded at spawn time.
    /// Browser panes are always nil here.
    let aiKind: AIKind?
    let cwd: String?
    var id: UUID { pane.id }
}

extension Workspace {
    /// Walks the pane tree in left-to-right order and returns one
    /// `PaneItem` per leaf, with `aiKind` populated only for terminal
    /// panes the registry recognizes (or that were spawned with an
    /// `aiKind` hint). Browser panes always carry `aiKind == nil`.
    @MainActor
    func paneItems(using registry: PaneAIRegistry = .shared) -> [PaneItem] {
        var out: [PaneItem] = []
        Self.walkLeaves(node: paneTree.root) { pane in
            let ai = pane.kind == .terminal ? registry.aiKind(for: pane) : nil
            let cwd = registry.cwd(for: pane)
            out.append(PaneItem(pane: pane, aiKind: ai, cwd: cwd))
        }
        return out
    }

    /// Number of leaf panes in this workspace. Used by the sidebar to
    /// hide the fold chevron on single-pane workspaces.
    var leafCount: Int {
        var n = 0
        Self.walkLeaves(node: paneTree.root) { _ in n += 1 }
        return n
    }
}
```

`walkLeaves` already exists as `private static` on `Workspace` — the new code reuses it via `Self.walkLeaves`.

- [ ] **Step 4: Run tests to verify they pass**

```bash
xcodebuild test -scheme nusto -destination 'platform=macOS' \
  -only-testing:nustoTests/WorkspaceTests/testWorkspace_paneItemsLeafOrderAndClassification \
  -only-testing:nustoTests/WorkspaceTests/testWorkspace_paneItemsBrowserAlwaysNilAIKind \
  -only-testing:nustoTests/WorkspaceTests/testWorkspace_leafCountMatchesTree 2>&1 | tail -10
```

Expected: 3 passes.

- [ ] **Step 5: Commit**

```bash
git add Sources/Workspace/Workspace.swift Tests/WorkspaceTests/WorkspaceTests.swift
git commit -m "feat(workspace): paneItems(using:) returns every leaf with kind classification"
```

---

## Task 2: Migrate `AppModel.requestCloseWorkspace` to `paneItems`

**Files:**
- Modify: `Sources/App/AppModel.swift:748-762`

**Why:** `aiSessions(using:)` is the last non-test caller; replace with `paneItems(...).filter { $0.aiKind != nil }.count` so Task 3 can delete it.

- [ ] **Step 1: Edit `requestCloseWorkspace`**

Replace the body of `requestCloseWorkspace(id:)` in `Sources/App/AppModel.swift`:

```swift
func requestCloseWorkspace(id: UUID) {
    guard let ws = workspaces.workspaces.first(where: { $0.id == id }) else { return }
    let aiCount = ws.paneItems().filter { $0.aiKind != nil }.count
    if aiCount == 0 {
        closeWorkspace(id: id)
    } else {
        pendingWorkspaceClose = PendingWorkspaceClose(
            id: id,
            name: ws.name,
            aiCount: aiCount
        )
    }
}
```

- [ ] **Step 2: Run AppModel tests to confirm no regression**

```bash
xcodebuild test -scheme nusto -destination 'platform=macOS' \
  -only-testing:nustoTests/AppModelTests 2>&1 | tail -20
```

Expected: all pass.

- [ ] **Step 3: Commit**

```bash
git add Sources/App/AppModel.swift
git commit -m "refactor(app): requestCloseWorkspace uses paneItems for AI count"
```

---

## Task 3: Delete `aiSessions(using:)` and `AISessionInfo`

**Files:**
- Modify: `Sources/Workspace/Workspace.swift`
- Modify: `Sources/Sidebar/WorkspaceTabRow.swift:79` — temporary stub (Task 6 will replace).

**Why:** The data API is dead with Task 2 done. Removing it now prevents the WorkspaceTabRow rewrite from referencing two parallel APIs.

- [ ] **Step 1: Verify only one source caller remains**

```bash
grep -rn "aiSessions" Sources/ Tests/ 2>&1 | tail -20
```

Expected: only `Sources/Sidebar/WorkspaceTabRow.swift:79` remains. (If anything else shows up, migrate it first by mirroring Task 2's filter pattern. Don't delete `aiSessions` while live callers reference it.)

- [ ] **Step 2: Stub the WorkspaceTabRow caller temporarily**

In `Sources/Sidebar/WorkspaceTabRow.swift`, replace the `ForEach(workspace.aiSessions(using: aiRegistry))` block with:

```swift
ForEach(workspace.paneItems(using: aiRegistry).filter { $0.aiKind != nil }) { item in
    AISubtitleRow(
        kind: item.aiKind!,
        cwd: item.cwd,
        isBusy: aiRegistry.isBusy(item.pane.id),
        hasAttention: aiRegistry.hasAttention(item.pane.id),
        reduceMotion: reduceMotion,
        onFocus: { onFocusPane(item.pane.id) }
    )
}
```

This preserves identical visible behavior; Task 6 will broaden the iteration to all panes.

- [ ] **Step 3: Delete `aiSessions(using:)` and `AISessionInfo`**

In `Sources/Workspace/Workspace.swift`, remove:

```swift
@MainActor
func aiSessions(using registry: PaneAIRegistry = .shared) -> [AISessionInfo] {
    var out: [AISessionInfo] = []
    Self.walkLeaves(node: paneTree.root) { pane in
        guard let kind = registry.aiKind(for: pane) else { return }
        let cwd = registry.cwd(for: pane)
        out.append(AISessionInfo(pane: pane, kind: kind, cwd: cwd))
    }
    return out
}
```

…and the trailing `struct AISessionInfo: Identifiable, Equatable { … }` declaration.

- [ ] **Step 4: Verify build + tests**

```bash
xcodebuild test -scheme nusto -destination 'platform=macOS' 2>&1 | tail -30
```

Expected: full test suite green.

- [ ] **Step 5: Commit**

```bash
git add Sources/Workspace/Workspace.swift Sources/Sidebar/WorkspaceTabRow.swift
git commit -m "refactor(workspace): remove aiSessions/AISessionInfo (replaced by paneItems)"
```

---

## Task 4: Rename `AISubtitleRow` → `PaneSubItemRow` (mechanical)

**Files:**
- Rename: `Sources/Sidebar/AISubtitleRow.swift` → `Sources/Sidebar/PaneSubItemRow.swift`
- Modify: `Sources/Sidebar/WorkspaceTabRow.swift` — single call site.

**Why:** Future tasks add three branches to this view. Rename first while the file is still untouched, so the diffs in subsequent tasks read as additions to a generic component, not "AI logic creeping into a generic component."

- [ ] **Step 1: Rename the file with `git mv`**

```bash
git mv Sources/Sidebar/AISubtitleRow.swift Sources/Sidebar/PaneSubItemRow.swift
```

- [ ] **Step 2: Rename the struct inside**

In `Sources/Sidebar/PaneSubItemRow.swift`, change the struct name (only — no other edits):

```swift
struct PaneSubItemRow: View {
    // ... body unchanged
}
```

Keep the existing leading-doc comment text. Keep the helper `extension View { onModifierKeysChanged… }` and the private `ModifierKeyMonitor` class as-is — they're still file-private.

- [ ] **Step 3: Update the single call site**

In `Sources/Sidebar/WorkspaceTabRow.swift`, replace `AISubtitleRow(` with `PaneSubItemRow(`. The arguments don't change in this task.

- [ ] **Step 4: Verify build**

```bash
xcodebuild build -scheme nusto -destination 'platform=macOS' 2>&1 | tail -20
```

Expected: `BUILD SUCCEEDED`.

- [ ] **Step 5: Verify tests**

```bash
xcodebuild test -scheme nusto -destination 'platform=macOS' 2>&1 | tail -20
```

Expected: full pass.

- [ ] **Step 6: Update XcodeGen project file if needed**

```bash
grep -n "AISubtitleRow" project.yml nusto.xcodeproj/project.pbxproj 2>&1 | tail -10
```

If `project.pbxproj` references the old filename, regenerate the project:

```bash
xcodegen generate
```

If `xcodegen` is not installed, `brew install xcodegen` first. Re-verify build after regen.

- [ ] **Step 7: Commit**

```bash
git add -A
git commit -m "refactor(sidebar): rename AISubtitleRow → PaneSubItemRow"
```

---

## Task 5: New shape file — `TerminalGlyph` + `BrowserGlyph`

**Files:**
- Create: `Sources/Sidebar/PaneTypeGlyphs.swift`

**Why:** Subsequent tasks reference these `Shape` types. Land them in their own file so the diff that wires them into `PaneSubItemRow` reads cleanly.

- [ ] **Step 1: Create the file**

Write `Sources/Sidebar/PaneTypeGlyphs.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// 14×14 line glyphs used by `PaneSubItemRow` for plain-terminal and
/// browser panes. Both shapes draw inside the rect they're given. Stroke
/// color is left to the parent (`.foregroundColor(...)`) — the shapes
/// themselves are colorless `Path`s.

/// macOS Terminal.app silhouette: rounded window, three traffic-light
/// dots in the title bar, and a `>` prompt mark in the body.
struct TerminalGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 14.0
        var p = Path()
        // Window outline
        let windowRect = CGRect(
            x: rect.minX + 0.6 * s, y: rect.minY + 2 * s,
            width: 12.8 * s, height: 10 * s
        )
        p.addRoundedRect(in: windowRect,
                         cornerSize: CGSize(width: 1.6 * s, height: 1.6 * s))
        // Title bar separator
        p.move(to: CGPoint(x: rect.minX + 0.6 * s, y: rect.minY + 4.4 * s))
        p.addLine(to: CGPoint(x: rect.minX + 13.4 * s, y: rect.minY + 4.4 * s))
        // Three traffic-light dots
        for cx in [2.4, 4.0, 5.6] {
            let center = CGPoint(x: rect.minX + cx * s, y: rect.minY + 3.1 * s)
            p.addEllipse(in: CGRect(
                x: center.x - 0.5 * s, y: center.y - 0.5 * s,
                width: 1.0 * s, height: 1.0 * s
            ))
        }
        // `>` prompt
        p.move(to: CGPoint(x: rect.minX + 2.6 * s, y: rect.minY + 7.4 * s))
        p.addLine(to: CGPoint(x: rect.minX + 4.2 * s, y: rect.minY + 8.8 * s))
        p.addLine(to: CGPoint(x: rect.minX + 2.6 * s, y: rect.minY + 10.2 * s))
        return p
    }
}

/// Globe: outer circle, equator, two longitude curves. Matches the
/// SF Symbol `globe` silhouette but drawn as a `Shape` so we can stroke
/// at exactly stroke-width 1.2 like the terminal glyph.
struct BrowserGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 14.0
        var p = Path()
        // Outer circle
        p.addEllipse(in: CGRect(
            x: rect.minX + 1 * s, y: rect.minY + 1 * s,
            width: 12 * s, height: 12 * s
        ))
        // Equator
        p.move(to: CGPoint(x: rect.minX + 1 * s, y: rect.minY + 7 * s))
        p.addLine(to: CGPoint(x: rect.minX + 13 * s, y: rect.minY + 7 * s))
        // Two longitude meridians (left + right)
        p.move(to: CGPoint(x: rect.minX + 7 * s, y: rect.minY + 1 * s))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + 7 * s, y: rect.minY + 13 * s),
            control: CGPoint(x: rect.minX + 4.5 * s, y: rect.minY + 7 * s)
        )
        p.move(to: CGPoint(x: rect.minX + 7 * s, y: rect.minY + 1 * s))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + 7 * s, y: rect.minY + 13 * s),
            control: CGPoint(x: rect.minX + 9.5 * s, y: rect.minY + 7 * s)
        )
        return p
    }
}
```

- [ ] **Step 2: Regenerate project + build**

```bash
xcodegen generate && xcodebuild build -scheme nusto -destination 'platform=macOS' 2>&1 | tail -10
```

Expected: `BUILD SUCCEEDED`. The new file isn't referenced yet — Task 6 wires it in.

- [ ] **Step 3: Commit**

```bash
git add Sources/Sidebar/PaneTypeGlyphs.swift nusto.xcodeproj/project.pbxproj
git commit -m "feat(sidebar): TerminalGlyph + BrowserGlyph 14×14 line shapes"
```

---

## Task 6: Branch `PaneSubItemRow` on pane kind / aiKind

**Files:**
- Modify: `Sources/Sidebar/PaneSubItemRow.swift`
- Modify: `Sources/Sidebar/WorkspaceTabRow.swift` — caller updated in same commit.

**Why:** This is the meat of the visual change. Atomic update: extend the row's signature, branch the renderer, and update the single caller in one commit so neither side ever references a partial signature.

- [ ] **Step 1: Replace `PaneSubItemRow.swift`**

Overwrite the file (preserving the file header comment from Task 4):

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI
import AppKit

/// One pane sub-row under a workspace: type-specific glyph + leading-
/// ellipsis primary text. Plain click focuses the corresponding pane.
/// ⌘+click triggers a per-kind side effect:
/// - terminal (AI or plain): reveals cwd in Finder.
/// - browser: copies the URL to the system pasteboard.
struct PaneSubItemRow: View {
    let pane: Pane
    let aiKind: AIKind?
    let cwd: String?
    let isFocused: Bool
    let isBusy: Bool
    let hasAttention: Bool
    let reduceMotion: Bool
    var onFocus: () -> Void = {}

    @State private var isHovered = false
    @State private var commandHeld = false

    var body: some View {
        HStack(spacing: 7) {
            iconView
            Text(primaryText)
                .font(.system(size: 11))
                .lineLimit(1)
                .truncationMode(.head)
                .foregroundColor(textColor)
                .frame(maxWidth: .infinity, alignment: .leading)
            statusGlyph
        }
        .padding(.leading, 30)
        .padding(.trailing, 12)
        .padding(.vertical, 3)
        .frame(height: 20)
        .background(rowBackground)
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
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onModifierKeysChanged { commandHeld = $0.contains(.command) }
        .onTapGesture {
            // SwiftUI on macOS 13 doesn't expose tap-with-modifiers directly,
            // so we sample NSEvent's current modifier state at click time.
            if NSEvent.modifierFlags.contains(.command) {
                handleCommandClick()
            } else {
                onFocus()
            }
        }
        .help(helpText)
    }

    // MARK: - Branches

    @ViewBuilder
    private var iconView: some View {
        switch (pane.kind, aiKind) {
        case (.terminal, .some(let kind)):
            AIIcon(kind: kind)
        case (.terminal, .none):
            TerminalGlyph()
                .stroke(style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                .foregroundColor(Palette.subtleText)
                .frame(width: 14, height: 14)
        case (.browser, _):
            BrowserGlyph()
                .stroke(style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                .foregroundColor(Palette.subtleText)
                .frame(width: 14, height: 14)
        }
    }

    private var primaryText: String {
        switch (pane.kind, aiKind) {
        case (.terminal, .some(let kind)):
            return displayPath ?? kind.displayName
        case (.terminal, .none):
            return displayPath ?? pane.title
        case (.browser, _):
            let raw = pane.browser?.url ?? ""
            if let host = URL(string: raw)?.host, !host.isEmpty {
                return host
            }
            return pane.title
        }
    }

    private var displayPath: String? {
        guard let cwd, !cwd.isEmpty else { return nil }
        let home = NSString(string: NSHomeDirectory()).expandingTildeInPath
        if cwd.hasPrefix(home) {
            return "~" + cwd.dropFirst(home.count)
        }
        return cwd
    }

    private var helpText: String {
        switch pane.kind {
        case .terminal:
            return cwd.map { "Click to focus pane · ⌘+click to reveal in Finder: \($0)" }
                ?? (aiKind?.displayName ?? "Terminal pane")
        case .browser:
            let url = pane.browser?.url ?? ""
            return url.isEmpty
                ? "Browser pane"
                : "Click to focus pane · ⌘+click to copy URL: \(url)"
        }
    }

    private func handleCommandClick() {
        switch pane.kind {
        case .terminal:
            guard let cwd, !cwd.isEmpty else { return }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cwd)])
        case .browser:
            guard let url = pane.browser?.url, !url.isEmpty else { return }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(url, forType: .string)
        }
    }

    /// Right-aligned status indicator. Only AI panes can be busy or hold
    /// the user's attention; non-AI panes render an empty trailing slot.
    @ViewBuilder
    private var statusGlyph: some View {
        ZStack {
            if aiKind != nil {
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
        }
        .animation(
            nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
            value: GlyphState(isBusy: isBusy, hasAttention: hasAttention, hasAI: aiKind != nil)
        )
    }

    private var textColor: Color {
        if isHovered {
            return Color(red: 207/255, green: 209/255, blue: 213/255)
        }
        return Color(red: 140/255, green: 143/255, blue: 149/255)
    }

    @ViewBuilder
    private var rowBackground: some View {
        if isHovered && commandHeld {
            Rectangle().fill(Color(red: 108/255, green: 208/255, blue: 232/255).opacity(0.06))
        } else if isHovered {
            Rectangle().fill(Color.white.opacity(0.02))
        } else {
            Rectangle().fill(Color.clear)
        }
    }
}

private struct GlyphState: Equatable {
    let isBusy: Bool
    let hasAttention: Bool
    let hasAI: Bool
}

/// Modifier-key monitor used by `PaneSubItemRow`'s ⌘-click affordance.
extension View {
    @ViewBuilder
    func onModifierKeysChanged(_ handler: @escaping (NSEvent.ModifierFlags) -> Void) -> some View {
        self.background(
            ModifierKeyMonitor(onChange: handler)
        )
    }
}

private struct ModifierKeyMonitor: NSViewRepresentable {
    let onChange: (NSEvent.ModifierFlags) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = MonitorView()
        v.onChange = onChange
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? MonitorView)?.onChange = onChange
    }

    private final class MonitorView: NSView {
        var onChange: ((NSEvent.ModifierFlags) -> Void)?
        nonisolated(unsafe) private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
                    self?.onChange?(e.modifierFlags)
                    return e
                }
            } else if window == nil, let m = monitor {
                NSEvent.removeMonitor(m)
                monitor = nil
            }
        }

        deinit {
            if let m = monitor { NSEvent.removeMonitor(m) }
        }
    }
}
```

Notes on parity with the old `AISubtitleRow`:
- `padding(.leading, 30)` is unchanged in this task; Task 7 bumps it to 38.
- The `focused-bg` background isn't here yet; Task 8 adds it.
- The ZStack/overlay/help/onModifierKeysChanged scaffold is preserved verbatim from the rename in Task 4 — this is just a content-layer extension.

- [ ] **Step 2: Update the WorkspaceTabRow caller**

In `Sources/Sidebar/WorkspaceTabRow.swift`, replace the temporary stub from Task 3 with:

```swift
ForEach(workspace.paneItems(using: aiRegistry)) { item in
    PaneSubItemRow(
        pane: item.pane,
        aiKind: item.aiKind,
        cwd: item.cwd,
        isFocused: false,                         // wired in Task 11
        isBusy: aiRegistry.isBusy(item.pane.id),
        hasAttention: aiRegistry.hasAttention(item.pane.id),
        reduceMotion: reduceMotion,
        onFocus: { onFocusPane(item.pane.id) }
    )
}
```

`isFocused: false` is a placeholder until Task 11 threads the active workspace's focused pane id down. Task 8 will already render the focused-bg branch — but with `isFocused == false` everywhere, the branch is dormant.

- [ ] **Step 3: Build + test**

```bash
xcodebuild test -scheme nusto -destination 'platform=macOS' 2>&1 | tail -30
```

Expected: full pass. Manually launch the app: every workspace should show all leaf panes. AI panes look identical to before, plain terminals show the new TerminalGlyph + cwd, browsers show BrowserGlyph + URL host.

- [ ] **Step 4: Commit**

```bash
git add Sources/Sidebar/PaneSubItemRow.swift Sources/Sidebar/WorkspaceTabRow.swift
git commit -m "feat(sidebar): PaneSubItemRow renders all pane kinds with per-kind ⌘+click"
```

---

## Task 7: Bump sub-row leading padding 30 → 38

**Files:**
- Modify: `Sources/Sidebar/PaneSubItemRow.swift`

**Why:** Task 11 adds a chevron that pushes workspace title text ~16pt to the right. Bump sub-row indent so it still reads as nested below the title. Doing this in its own commit makes the visual diff easy to revert if a designer wants to tune the value.

- [ ] **Step 1: Change the padding value**

In `Sources/Sidebar/PaneSubItemRow.swift`, change:

```swift
.padding(.leading, 30)
```

to:

```swift
.padding(.leading, 38)
```

- [ ] **Step 2: Build**

```bash
xcodebuild build -scheme nusto -destination 'platform=macOS' 2>&1 | tail -5
```

Expected: `BUILD SUCCEEDED`. Visually: sub-rows shift right 8pt. Workspace title still has its old position because the chevron isn't there yet — the indent looks slightly extra-deep until Task 11 lands. That's expected and corrects itself in Task 11.

- [ ] **Step 3: Commit**

```bash
git add Sources/Sidebar/PaneSubItemRow.swift
git commit -m "feat(sidebar): bump pane sub-row leading padding 30→38 for chevron"
```

---

## Task 8: Add focused-bg branch to `PaneSubItemRow`

**Files:**
- Modify: `Sources/Sidebar/PaneSubItemRow.swift`

**Why:** The focused-cyan background is the chosen "active pane" indicator. Task 11 threads the `isFocused: true` value through; doing the rendering branch first means Task 11's wiring change has no other behavioral surprise.

- [ ] **Step 1: Update `rowBackground`**

In `Sources/Sidebar/PaneSubItemRow.swift`, replace the `rowBackground` computed property:

```swift
@ViewBuilder
private var rowBackground: some View {
    if isFocused {
        Rectangle().fill(Color(red: 108/255, green: 208/255, blue: 232/255).opacity(0.08))
    } else if isHovered && commandHeld {
        Rectangle().fill(Color(red: 108/255, green: 208/255, blue: 232/255).opacity(0.06))
    } else if isHovered {
        Rectangle().fill(Color.white.opacity(0.02))
    } else {
        Rectangle().fill(Color.clear)
    }
}
```

The order matters: `isFocused` wins over hover states. A focused row that the user happens to be ⌘-hovering still reads as focused.

- [ ] **Step 2: Build**

```bash
xcodebuild build -scheme nusto -destination 'platform=macOS' 2>&1 | tail -5
```

Expected: `BUILD SUCCEEDED`. No visual change yet because `isFocused` is hard-coded `false` from Task 6 — Task 11 turns it on.

- [ ] **Step 3: Commit**

```bash
git add Sources/Sidebar/PaneSubItemRow.swift
git commit -m "feat(sidebar): add focused-bg branch to pane sub-row"
```

---

## Task 9: SidebarController fold-state persistence (TDD)

**Files:**
- Modify: `Sources/Sidebar/SidebarController.swift`
- Test: `Tests/SidebarTests/SidebarControllerTests.swift`

**Why:** This is the only fully testable behavior in the whole plan beyond data layer. Get it green before threading it into the view.

- [ ] **Step 1: Write the failing tests**

Append to `Tests/SidebarTests/SidebarControllerTests.swift`:

```swift
private static let collapsedKeyForTests = "nusto.sidebar.collapsedWorkspaces"

override func setUp() async throws {
    UserDefaults.standard.removeObject(forKey: SidebarController.pinPersistKey)
    UserDefaults.standard.removeObject(forKey: Self.collapsedKeyForTests)
}

override func tearDown() async throws {
    UserDefaults.standard.removeObject(forKey: SidebarController.pinPersistKey)
    UserDefaults.standard.removeObject(forKey: Self.collapsedKeyForTests)
}

func testCollapsed_togglePersistsAndRoundTrips() {
    let controller = SidebarController()
    let id = UUID()
    XCTAssertFalse(controller.isCollapsed(id))

    controller.toggleCollapsed(id)
    XCTAssertTrue(controller.isCollapsed(id))

    // New instance should observe the persisted value.
    let reloaded = SidebarController()
    XCTAssertTrue(reloaded.isCollapsed(id))
}

func testCollapsed_purgeRemovesEntry() {
    let controller = SidebarController()
    let id = UUID()
    controller.toggleCollapsed(id)
    XCTAssertTrue(controller.isCollapsed(id))

    controller.purgeCollapsedEntry(id)
    XCTAssertFalse(controller.isCollapsed(id))

    let reloaded = SidebarController()
    XCTAssertFalse(reloaded.isCollapsed(id))
}

func testCollapsed_loadTolerantOfBadData() {
    UserDefaults.standard.set(["not-a-uuid", "also-bad"],
                              forKey: Self.collapsedKeyForTests)
    let controller = SidebarController()
    // Garbage strings are filtered out — loading must not crash.
    XCTAssertEqual(controller.collapsedWorkspaces, [])
}
```

NB: above redeclares `setUp` / `tearDown`. The original file has versions that only clear `pinPersistKey`; replace those (don't append duplicates). If the file has additional lifecycle setup, merge — don't lose it.

- [ ] **Step 2: Run tests to verify they fail**

```bash
xcodebuild test -scheme nusto -destination 'platform=macOS' \
  -only-testing:nustoTests/SidebarControllerTests/testCollapsed_togglePersistsAndRoundTrips 2>&1 | tail -10
```

Expected: build error — `isCollapsed`, `toggleCollapsed`, `purgeCollapsedEntry`, `collapsedWorkspaces` not defined.

- [ ] **Step 3: Implement the controller API**

In `Sources/Sidebar/SidebarController.swift`, add at class level:

```swift
static let collapsedKey = "nusto.sidebar.collapsedWorkspaces"

@Published private(set) var collapsedWorkspaces: Set<UUID> = SidebarController.loadCollapsed()

func isCollapsed(_ id: UUID) -> Bool {
    collapsedWorkspaces.contains(id)
}

func toggleCollapsed(_ id: UUID) {
    if collapsedWorkspaces.contains(id) {
        collapsedWorkspaces.remove(id)
    } else {
        collapsedWorkspaces.insert(id)
    }
    persistCollapsed()
}

func purgeCollapsedEntry(_ id: UUID) {
    guard collapsedWorkspaces.contains(id) else { return }
    collapsedWorkspaces.remove(id)
    persistCollapsed()
}

private func persistCollapsed() {
    UserDefaults.standard.set(
        collapsedWorkspaces.map { $0.uuidString }.sorted(),
        forKey: Self.collapsedKey
    )
}

private static func loadCollapsed() -> Set<UUID> {
    guard let raw = UserDefaults.standard.array(forKey: collapsedKey) as? [String] else {
        return []
    }
    return Set(raw.compactMap(UUID.init(uuidString:)))
}
```

Place these adjacent to the existing pin persistence so future maintainers see the two persistence groups together.

- [ ] **Step 4: Run tests to verify they pass**

```bash
xcodebuild test -scheme nusto -destination 'platform=macOS' \
  -only-testing:nustoTests/SidebarControllerTests 2>&1 | tail -20
```

Expected: all SidebarControllerTests pass (the three new tests + any pre-existing ones).

- [ ] **Step 5: Commit**

```bash
git add Sources/Sidebar/SidebarController.swift Tests/SidebarTests/SidebarControllerTests.swift
git commit -m "feat(sidebar): SidebarController persists per-workspace fold state"
```

---

## Task 10: Purge collapsed entry on workspace close (via NotificationCenter)

**Files:**
- Modify: `Sources/App/AppModel.swift` — post a notification in `closeWorkspace`.
- Modify: `Sources/Sidebar/SidebarController.swift` — subscribe and purge.

**Why:** Without this, closed-workspace UUIDs accumulate in `UserDefaults` forever. `SidebarController` is owned by `ContentView` (`Sources/App/ContentView.swift:21`), not by `AppModel`, so we can't call its method directly without a non-trivial DI rewrite. The codebase already uses `NotificationCenter` for cross-layer signals (`nustoToggleSidebarPin`, `nustoOpenAtlasFullMode`); follow that pattern.

- [ ] **Step 1: Define the notification name**

All `nusto*` `Notification.Name`s currently live in the `extension Notification.Name { ... }` block at `Sources/Shortcuts/ShortcutHandler.swift:20`. Add the new name beside `nustoToggleSidebarPin`:

```swift
static let nustoWorkspaceClosed = Notification.Name("nustoWorkspaceClosed")
```

The notification's `userInfo` will carry the closed workspace's UUID under key `"id"`.

- [ ] **Step 2: Post from `AppModel.closeWorkspace`**

Replace the body of `AppModel.closeWorkspace(id:)`:

```swift
@discardableResult
func closeWorkspace(id: UUID) -> [UUID] {
    let closedPaneIds = workspaces.close(id: id)
    closedPaneIds.forEach { releasePaneResources(for: $0) }
    NotificationCenter.default.post(
        name: .nustoWorkspaceClosed,
        object: nil,
        userInfo: ["id": id]
    )
    return closedPaneIds
}
```

- [ ] **Step 3: Subscribe in `SidebarController.init`**

In `Sources/Sidebar/SidebarController.swift`, the existing `init` already does `UserDefaults` reads. Append the subscription:

```swift
init(hoverDelay: Duration = .milliseconds(150),
     hoverExitDelay: Duration = .milliseconds(140)) {
    // ...existing body unchanged...

    NotificationCenter.default.addObserver(
        forName: .nustoWorkspaceClosed,
        object: nil,
        queue: .main
    ) { [weak self] note in
        guard let id = note.userInfo?["id"] as? UUID else { return }
        Task { @MainActor in self?.purgeCollapsedEntry(id) }
    }
}
```

The `Task { @MainActor in ... }` hop is needed because `purgeCollapsedEntry` is `@MainActor`-isolated and the observer block isn't.

- [ ] **Step 4: Add a regression test**

Append to `Tests/SidebarTests/SidebarControllerTests.swift`:

```swift
func testCollapsed_notificationPurges() async {
    let controller = SidebarController()
    let id = UUID()
    controller.toggleCollapsed(id)
    XCTAssertTrue(controller.isCollapsed(id))

    NotificationCenter.default.post(
        name: .nustoWorkspaceClosed,
        object: nil,
        userInfo: ["id": id]
    )

    // Notification handler hops onto MainActor; yield until it lands.
    try? await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertFalse(controller.isCollapsed(id))
}
```

- [ ] **Step 5: Build + test**

```bash
xcodebuild test -scheme nusto -destination 'platform=macOS' \
  -only-testing:nustoTests/SidebarControllerTests \
  -only-testing:nustoTests/AppModelTests 2>&1 | tail -30
```

Expected: pass.

- [ ] **Step 6: Manually verify in app**

Build, run, collapse a workspace, close it via context menu, quit, relaunch. Run:

```bash
defaults read com.nusto.app nusto.sidebar.collapsedWorkspaces 2>/dev/null
```

Expected: the closed UUID does not appear in the array. (Bundle id may differ — find it in `project.yml` under `bundleIdPrefix` if the command above returns empty.)

- [ ] **Step 7: Commit**

```bash
git add Sources/App/AppModel.swift Sources/Sidebar/SidebarController.swift Tests/SidebarTests/SidebarControllerTests.swift
git commit -m "fix(sidebar): purge collapsed entry when workspace closes"
```

---

## Task 11: WorkspaceTabRow chevron + active-pane wiring

**Files:**
- Modify: `Sources/Sidebar/WorkspaceTabRow.swift`
- Modify: `Sources/Sidebar/SidebarShell.swift:91-113`

**Why:** Final UI piece. Adds the chevron, threads `isCollapsed` and `onToggleCollapse` through, and turns on `isFocused` for the actual focused pane in the active workspace.

- [ ] **Step 1: Add new inputs and chevron to `WorkspaceTabRow`**

In `Sources/Sidebar/WorkspaceTabRow.swift`, add the two new stored properties just below the existing `let onFocusPane` line:

```swift
let isCollapsed: Bool
let onToggleCollapse: () -> Void
```

Update the initializer parameter list to include them (with no default — callers must provide). Match the order in the `init(...)` parameter signature.

Replace the body of `WorkspaceTabRow`:

```swift
var body: some View {
    VStack(alignment: .leading, spacing: 0) {
        tabRow
        if !isCollapsed {
            ForEach(workspace.paneItems(using: aiRegistry)) { item in
                PaneSubItemRow(
                    pane: item.pane,
                    aiKind: item.aiKind,
                    cwd: item.cwd,
                    isFocused: isActive && workspace.paneTree.focusedPaneId == item.pane.id,
                    isBusy: aiRegistry.isBusy(item.pane.id),
                    hasAttention: aiRegistry.hasAttention(item.pane.id),
                    reduceMotion: reduceMotion,
                    onFocus: { onFocusPane(item.pane.id) }
                )
            }
        }
    }
}
```

Replace `tabRow`'s opening `HStack`:

```swift
private var tabRow: some View {
    HStack(spacing: 4) {
        Button(action: onToggleCollapse) {
            Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(Palette.subtleText.opacity(0.6))
                .frame(width: 12, height: 12)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(workspace.leafCount > 1 ? 1 : 0)
        .allowsHitTesting(workspace.leafCount > 1)

        ZStack {
            // ...existing rename / Text block, unchanged...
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
        // ...existing capsule overlay, unchanged...
    }
    .contentShape(Rectangle())
    .onTapGesture { handleTap() }
    .contextMenu {
        Button("Rename") { renameVM.startEditing(currentName: workspace.name) }
        Button("New Browser Pane") { onNewBrowserPane() }
        Button("Close", role: .destructive) { onClose() }
    }
}
```

The chevron has its own button hit area; the row-level `onTapGesture` is unaffected because button hits are consumed before the gesture sees them.

- [ ] **Step 2: Wire SidebarShell**

In `Sources/Sidebar/SidebarShell.swift`, update the `WorkspaceTabRow` instantiation in `visualLayer` to pass the two new closures:

```swift
ForEach(workspaces.workspaces) { ws in
    WorkspaceTabRow(
        workspace: ws,
        isActive: ws.id == workspaces.activeId,
        isIdle: false,
        reduceMotion: appModel.settings.appearance.reduceMotion,
        onSelect: { workspaces.activate(id: ws.id) },
        onRename: { newName in
            try? workspaces.rename(id: ws.id, to: newName)
        },
        onClose: { appModel.requestCloseWorkspace(id: ws.id) },
        onNewBrowserPane: {
            guard let focused = ws.paneTree.focusedPaneId else { return }
            workspaces.spawnBrowserPane(near: focused)
        },
        onFocusPane: { paneId in
            if workspaces.activeId != ws.id {
                workspaces.activate(id: ws.id)
            }
            workspaces.focusPane(paneId, in: ws.id)
        },
        isCollapsed: controller.isCollapsed(ws.id),
        onToggleCollapse: { controller.toggleCollapsed(ws.id) }
    )
}
```

- [ ] **Step 3: Build + run automated tests**

```bash
xcodebuild test -scheme nusto -destination 'platform=macOS' 2>&1 | tail -30
```

Expected: full pass.

- [ ] **Step 4: Commit**

```bash
git add Sources/Sidebar/WorkspaceTabRow.swift Sources/Sidebar/SidebarShell.swift
git commit -m "feat(sidebar): workspace fold chevron + focused-pane wiring"
```

---

## Task 12: Manual smoke test — regression + new functionality

**Files:** none modified.

**Why:** The bulk of behavior is UI; the user explicitly required "保证现有功能不被影响". This task is the gate before declaring done.

- [ ] **Step 1: Build a fresh debug bundle**

```bash
xcodebuild build -scheme nusto -destination 'platform=macOS' -configuration Debug 2>&1 | tail -5
```

Expected: `BUILD SUCCEEDED`. Then launch the built app from Xcode (⌘R) so you can interact with it.

- [ ] **Step 2: Regression — existing AI sub-row**

Walk through every line below. Mark a line ✅ when verified, ❌ if it fails. **A single ❌ blocks the task.** If anything fails, stop and file a fix before re-running.

```
[ ] AI chip render — spawn a claude pane in any workspace; sidebar sub-row shows the orange asterisk chip + cwd. (Repeat for codex / gemini / cursor / aider / ghCopilot / continueDev if reachable via "Inject demo AI panes" menu.)
[ ] AI single click — click the AI sub-row; main view focuses that pane.
[ ] AI ⌘+click reveal — ⌘+click an AI sub-row with a real cwd; Finder opens with the directory selected.
[ ] AI ⌘+click no cwd — claude pane spawned without cwd: ⌘+click is a no-op, no error pane.
[ ] AI ⌘-hover — hold ⌘ + hover an AI sub-row; cyan vertical bar appears on the left, row gets faint cyan tint.
[ ] AI busy → spinner — start a long claude task; sub-row shows a mini spinner on the right.
[ ] AI busy → idle while unfocused → red dot — focus another workspace, wait for claude to finish, switch back; the AI sub-row has a red dot until clicked.
[ ] AI .help tooltip — hover for ~1s; tooltip text matches the existing format ("Click to focus pane · ⌘+click to reveal in Finder: <cwd>").
```

- [ ] **Step 3: New functionality — terminal + browser sub-rows**

```
[ ] Plain terminal sub-row renders — open a workspace with a default zsh pane; sub-row shows the TerminalGlyph + cwd.
[ ] Plain terminal nil cwd — spawn a terminal with no cwd; sub-row falls back to "Terminal".
[ ] Browser sub-row renders — spawn a browser pane on https://github.com/foo/bar; sub-row shows the BrowserGlyph + "github.com".
[ ] Browser empty URL — open a brand-new browser pane (URL field empty); sub-row falls back to "Browser".
[ ] Mixed-leaf ordering — split panes [AI, term, browser, AI] left-to-right; sub-rows appear in that exact order.
[ ] Chevron hidden for single-pane workspace — workspace with one pane: chevron is not visible, click on its space does nothing.
[ ] Chevron toggles fold — multi-pane workspace: click chevron → sub-rows hide; click again → return.
[ ] Fold persistence — collapse workspace A, quit (⌘Q), relaunch app; A is still collapsed.
[ ] Fold cleanup on close — collapse A, close A via context menu, relaunch; defaults read no longer contains A's UUID for `nusto.sidebar.collapsedWorkspaces`.
[ ] Focused-bg appears — activate workspace A pane 2; that sub-row gets the cyan tint. Activate workspace B; A's sub-row tint clears.
[ ] Terminal ⌘+click — ⌘+click a plain-terminal sub-row with a real cwd; Finder reveals it.
[ ] Browser ⌘+click — ⌘+click a browser sub-row; run `pbpaste` in any terminal, the URL appears.
[ ] Browser ⌘+click empty URL — ⌘+click a browser sub-row with no URL set; clipboard is unchanged.
[ ] Active-workspace capsule preserved — the active workspace row still has the cyan capsule on its left edge.
```

- [ ] **Step 4: Commit smoke-test sign-off (no code change)**

If everything is green:

```bash
git commit --allow-empty -m "test(sidebar): smoke-tested pane sub-items regression + new behavior"
```

If anything is red, file a fix (its own task), re-run the affected line, and only sign off after green.

---

## Self-Review Notes

After writing this plan, I cross-referenced each spec section to the tasks above:

| Spec section | Task |
|---|---|
| §1 Decision summary (all rows) | Encoded into Tasks 5/6/7/8/11 |
| §2 Architecture | Whole plan |
| §3 `Workspace.paneItems(using:)` | Task 1 |
| §4 `PaneSubItemRow` | Tasks 4 (rename), 6 (branches), 7 (padding), 8 (focused-bg) |
| §5 New shape files | Task 5 |
| §6 `WorkspaceTabRow` chevron + folding | Task 11 |
| §7 `SidebarController` persistence | Task 9 + AppModel hook in Task 10 |
| §8 Edge cases | Covered behaviorally inside the relevant tasks (Task 6 nil-cwd / empty URL fallbacks; Task 10 close-cleanup; Task 9 garbage-load tolerance) |
| Testing — regression | Task 12 §2 |
| Testing — new functionality | Task 12 §3 |
| Unit tests | Task 1 (`paneItems` x3) + Task 9 (collapsed persistence x3) |
| Migration notes | Tasks 2 (caller migration) + 3 (delete `aiSessions`) |

No outstanding placeholders. No spec section without a task.
