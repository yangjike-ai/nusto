# Tab Drag Reorder (P4) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Tabs in the top `WorkspaceTabBar` can be reordered by drag & drop with a 2pt cyan gap indicator at the insertion edge; the new order is animated, persisted immediately, and survives relaunch; ⌘1–9 badges follow the new order; tap cadence / double-click rename / right-click menu are unchanged.

**Architecture:** Implements **only** section P4 (P4.1–P4.6) of `docs/superpowers/specs/2026-07-20-main-ui-fixes-design.md`. The cell drags a custom `Transferable` payload (`UTType app.nusto.tab`, never `String` — a String would light up the sidebar's `DropGap` views and would be pasted into the PTY by `GhosttyTerminalView`). Drop targets are dedicated `TabDropGap` views between cells (the sidebar's `DropGap` idiom rotated 90°), not overlays on the cells — an overlay would swallow taps/right-clicks headed for the cell. A drop resolves to `WorkspaceController.moveTab(in:fromIndex:toIndex:)`; the ContentView call site wraps it in `withAnimation(WorkspaceTabBarAnimation.standard)` (reorder fires neither existing `.animation(value:)` key) and calls `appModel.saveState()` (controller mutations don't autosave). No live cell shuffling.

**Tech Stack:** SwiftUI, UniformTypeIdentifiers, XcodeGen, xcodebuild

**Base / preconditions:** Stacked PR #4. Branches off main with P1–P3 merged. P2 added `WorkspaceTabBar.activeSpotFrame`, unified skirt rules (`showsLeadingSkirt = activeIdx != 0`, `showsTrailingSkirt = activeIdx != lastIdx`) and set the leading inset to 0; P3 added `WorkspaceController.mountedTabIdsByWorkspace` and the private `setActiveTab` funnel. `moveTab` is a brand-new method and conflicts with neither — the mounted set is keyed by tab *id*, so a pure array reorder needs no P3 follow-up. Do not re-do or "improve" P1–P3 code.

---

## File Structure

**New files:**
- `Sources/Workspace/UI/TabDragPayload.swift` — `UTType.nustoTab` (`app.nusto.tab`) + `TabDragPayload` (`Transferable` wrapper around the tab id).
- `Tests/WorkspaceTests/WorkspaceControllerMoveTabTests.swift` — `moveTab` unit tests (reorder semantics, no-op guards, `activeTabId` stability).

**Modified files:**
- `Sources/Workspace/WorkspaceController.swift` — add `moveTab(in:fromIndex:toIndex:)` in the `// MARK: - Tabs` section.
- `Sources/Workspace/UI/WorkspaceTabBar.swift` — add `onMoveTab` closure (defaulted), cell `.draggable`, `TabDropGap` + `TabDragPreview` private views, `performTabDrop` helper, gap views in the HStack.
- `Sources/App/ContentView.swift` — wire `onMoveTab` (`withAnimation` + `saveState`) at the `WorkspaceTabBar(...)` call site in `paneTreeContainer(workspace:)` (currently `ContentView.swift:263-271`; this is the only `WorkspaceTabBar(` call site in `Sources/`).
- `Resources/Info.plist` — declare the exported UTI `app.nusto.tab` (`UTExportedTypeDeclarations`) so `UTType(exportedAs:)` doesn't log runtime warnings.
- `docs/smoke-test.md` — new "Drag to reorder tabs" item in the Workspace Tabs section.
- `nusto.xcodeproj/project.pbxproj` — regenerated via `scripts/regenerate-xcodeproj.sh` (required after adding any Swift file; `project.yml` globs directories at generate time).

**Engineering facts (apply to every task):**
- After adding a Swift file, run `scripts/regenerate-xcodeproj.sh` before building.
- Build: `xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'`
- Test: `xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/<TestClassName>`
- Commit style (from `git log --oneline`): `feat(workspace-tabs): ...`, `docs(workspace-tabs): ...`.

---

## Task 1: `WorkspaceController.moveTab` + unit tests

**Files:**
- Create: `Tests/WorkspaceTests/WorkspaceControllerMoveTabTests.swift`
- Modify: `Sources/Workspace/WorkspaceController.swift`

- [ ] **Step 1** Write the failing test file `Tests/WorkspaceTests/WorkspaceControllerMoveTabTests.swift` with this exact content (style follows `Tests/WorkspaceTests/WorkspaceTabActivationTests.swift`):

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
@testable import Nusto

@MainActor
final class WorkspaceControllerMoveTabTests: XCTestCase {

    /// Default single-workspace controller with three tabs.
    /// Returns (controller, workspaceId, tabIds in current order).
    private func makeControllerWithThreeTabs() -> (WorkspaceController, UUID, [UUID]) {
        let controller = WorkspaceController()
        let wsId = controller.activeId!
        let first = controller.workspaces[0].tabs[0].id
        let second = controller.createTab(in: wsId, name: "docs").id
        let third = controller.createTab(in: wsId, name: "logs").id
        return (controller, wsId, [first, second, third])
    }

    private func tabIds(_ controller: WorkspaceController) -> [UUID] {
        controller.workspaces[0].tabs.map(\.id)
    }

    func testMoveTab_forward_reordersTabs() {
        let (controller, wsId, ids) = makeControllerWithThreeTabs()

        controller.moveTab(in: wsId, fromIndex: 0, toIndex: 2)

        XCTAssertEqual(tabIds(controller), [ids[1], ids[2], ids[0]])
    }

    func testMoveTab_backward_reordersTabs() {
        let (controller, wsId, ids) = makeControllerWithThreeTabs()

        controller.moveTab(in: wsId, fromIndex: 2, toIndex: 0)

        XCTAssertEqual(tabIds(controller), [ids[2], ids[0], ids[1]])
    }

    func testMoveTab_adjacentMove_swapsTabs() {
        let (controller, wsId, ids) = makeControllerWithThreeTabs()

        controller.moveTab(in: wsId, fromIndex: 0, toIndex: 1)

        XCTAssertEqual(tabIds(controller), [ids[1], ids[0], ids[2]])
    }

    func testMoveTab_sameIndex_isNoOp() {
        let (controller, wsId, ids) = makeControllerWithThreeTabs()

        controller.moveTab(in: wsId, fromIndex: 1, toIndex: 1)

        XCTAssertEqual(tabIds(controller), ids)
    }

    func testMoveTab_outOfRangeIndices_areNoOp() {
        let (controller, wsId, ids) = makeControllerWithThreeTabs()

        controller.moveTab(in: wsId, fromIndex: -1, toIndex: 1)
        controller.moveTab(in: wsId, fromIndex: 3, toIndex: 1)
        controller.moveTab(in: wsId, fromIndex: 0, toIndex: -1)
        controller.moveTab(in: wsId, fromIndex: 0, toIndex: 3)

        XCTAssertEqual(tabIds(controller), ids)
    }

    func testMoveTab_unknownWorkspaceId_isNoOp() {
        let (controller, _, ids) = makeControllerWithThreeTabs()

        controller.moveTab(in: UUID(), fromIndex: 0, toIndex: 2)

        XCTAssertEqual(tabIds(controller), ids)
    }

    func testMoveTab_preservesActiveTabId() {
        let (controller, wsId, ids) = makeControllerWithThreeTabs()
        controller.activateTab(tabId: ids[0], in: wsId)

        controller.moveTab(in: wsId, fromIndex: 0, toIndex: 2)

        XCTAssertEqual(controller.workspaces[0].activeTabId, ids[0],
                       "activeTabId is id-based; it must follow the tab through the reorder")
        XCTAssertEqual(controller.workspaces[0].tabs[2].id, ids[0])
    }

    func testMoveTab_doesNotTouchOtherWorkspaces() {
        let (controller, wsId, ids) = makeControllerWithThreeTabs()
        _ = controller.create(name: "other")
        let otherTabIds = controller.workspaces[1].tabs.map(\.id)

        controller.moveTab(in: wsId, fromIndex: 0, toIndex: 2)

        XCTAssertEqual(tabIds(controller), [ids[1], ids[2], ids[0]])
        XCTAssertEqual(controller.workspaces[1].tabs.map(\.id), otherTabIds)
    }
}
```

- [ ] **Step 2** Register the new test file in the Xcode project and confirm the test fails for the right reason (compile error: `moveTab` doesn't exist yet — that *is* the red state for this TDD step):

```bash
scripts/regenerate-xcodeproj.sh
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/WorkspaceControllerMoveTabTests
```

Expected: build failure with `value of type 'WorkspaceController' has no member 'moveTab'`.

- [ ] **Step 3** Implement `moveTab` in `Sources/Workspace/WorkspaceController.swift`. Insert it in the `// MARK: - Tabs` section immediately after `renameTab(tabId:in:to:)` (currently ends at `WorkspaceController.swift:572`), before the `/// Activates the tab at index…` doc comment. Guard style mirrors the neighbouring methods and the workspace-level `reorder(id:to:)` (`:101-106`):

```swift
    /// Moves a tab within a workspace. `toIndex` is the index in the
    /// array AFTER removal — the same convention as `reorder(id:to:)`
    /// for workspaces. No-op when the workspace id is unknown, either
    /// index is out of range, or the move would change nothing.
    /// `activeTabId` is id-based, so the active tab follows the reorder
    /// on its own; `mountedTabIdsByWorkspace` is id-keyed too and needs
    /// no update. Persistence is the caller's job (`AppModel.saveState`).
    func moveTab(in workspaceId: UUID, fromIndex: Int, toIndex: Int) {
        guard let w = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return }
        guard fromIndex >= 0, fromIndex < workspaces[w].tabs.count,
              toIndex >= 0, toIndex < workspaces[w].tabs.count,
              fromIndex != toIndex else { return }
        let tab = workspaces[w].tabs.remove(at: fromIndex)
        workspaces[w].tabs.insert(tab, at: toIndex)
    }
```

- [ ] **Step 4** Run the tests and confirm they pass:

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/WorkspaceControllerMoveTabTests
```

Expected: 8 tests pass.

- [ ] **Step 5** Also confirm the neighbouring tab tests still pass (guards the reorder against regressions in the shared section):

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/WorkspaceTabActivationTests
```

- [ ] **Step 6** Commit:

```bash
git add Sources/Workspace/WorkspaceController.swift Tests/WorkspaceTests/WorkspaceControllerMoveTabTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "feat(workspace-tabs): WorkspaceController.moveTab for drag reorder"
```

---

## Task 2: Custom drag payload type (`app.nusto.tab`)

**Files:**
- Create: `Sources/Workspace/UI/TabDragPayload.swift`
- Modify: `Resources/Info.plist`

Spec P4.1: the payload must not be a `String` — the sidebar's `DropGap` accepts any `String` (`SidebarShell.swift:590`) and `GhosttyTerminalView` pastes `.string` drops into the PTY (`GhosttyTerminalView.swift:964-979`).

- [ ] **Step 1** Create `Sources/Workspace/UI/TabDragPayload.swift` (header matches the other files in `Sources/Workspace/UI/`):

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// In-app drag type for top-bar tab reorder (spec P4.1). Declared in
    /// `Resources/Info.plist` under `UTExportedTypeDeclarations`.
    ///
    /// Deliberately NOT a String: the sidebar's `DropGap` accepts any
    /// String payload (SidebarShell.swift) and `GhosttyTerminalView`
    /// pastes `.string` drops into the PTY — a String payload would
    /// light up sidebar gaps mid-drag and paste a UUID into the shell
    /// on a terminal drop.
    static let nustoTab = UTType(exportedAs: "app.nusto.tab")
}

/// Payload carried by a tab-cell drag: just the tab's id. The receiving
/// insertion gap resolves it back to an index at drop time (the bar
/// does not live-shuffle, so indices stay stable for the drag's
/// duration).
struct TabDragPayload: Codable, Transferable {
    let tabId: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .nustoTab)
    }
}
```

- [ ] **Step 2** Declare the UTI in `Resources/Info.plist` (required for `UTType(exportedAs:)`; without it macOS logs "exported type not declared" warnings at runtime). Insert this block immediately before the existing `<key>NSServices</key>` line:

```xml
  <key>UTExportedTypeDeclarations</key>
  <array>
    <dict>
      <key>UTTypeIdentifier</key>
      <string>app.nusto.tab</string>
      <key>UTTypeDescription</key>
      <string>Nusto Tab</string>
      <key>UTTypeConformsTo</key>
      <array>
        <string>public.data</string>
      </array>
    </dict>
  </array>
```

- [ ] **Step 3** Regenerate the project and build:

```bash
scripts/regenerate-xcodeproj.sh
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'
```

Expected: build succeeds (nothing references the payload yet).

- [ ] **Step 4** Commit:

```bash
git add Sources/Workspace/UI/TabDragPayload.swift Resources/Info.plist nusto.xcodeproj/project.pbxproj
git commit -m "feat(workspace-tabs): custom app.nusto.tab drag payload type"
```

---

## Task 3: Cell `.draggable` + insertion-gap drop UI in `WorkspaceTabBar`

**Files:**
- Modify: `Sources/Workspace/UI/WorkspaceTabBar.swift`

Design notes (read before editing):
- Drops are handled by dedicated `TabDropGap` views at insertion slots — the sidebar's actual idiom (`DropGap`, `SidebarShell.swift:567-598`) rotated 90° for a horizontal strip. Do **not** put `.dropDestination` on the cell itself or on a full-cell overlay: an overlay would sit above the cell in hit-test order and swallow the tap cadence (`WorkspaceTabBar.swift:259-277`) and the context menu, breaking P4.6.
- Each gap is 6pt wide with `.padding(.horizontal, -3)` → **zero net layout width**, so P2's geometry (`perTabWidth`, `needsGalleryScroll`, `activeSpotFrame`) is untouched. `.zIndex(1)` lets the gap win hit-testing over the 3pt it overhangs on each neighbouring cell — the same trade-off as the sidebar's 6pt-tall dead zones between rows.
- The cell's existing `.id(tab.id)` (`:108`) is the `ScrollViewReader` anchor for gallery-mode `scrollTo` — keep it.
- `.draggable` coexists with the tap cadence and right-click menu (built-in minimum drag distance; precedent: `SidebarShell.swift:248-253` + `WorkspaceTabRow.swift:136-162`).
- The bar's closure API gains exactly one member, `onMoveTab`, defaulted so the bar stays constructible without it (previews/tests); ContentView wires it in Task 4. Everything else about the bar's surface is unchanged.

- [ ] **Step 1** Add the `onMoveTab` property to `WorkspaceTabBar`, right after `onRenameTab` (currently `WorkspaceTabBar.swift:43`):

```swift
    let onRenameTab: (UUID, String) -> Void   // (tabId, newName)
    /// (fromIndex, toIndex) — toIndex is the post-removal index, matching
    /// `WorkspaceController.moveTab`'s convention. Defaulted so the bar
    /// stays constructible without reorder support (previews, tests);
    /// ContentView always wires it.
    let onMoveTab: (_ fromIndex: Int, _ toIndex: Int) -> Void = { _, _ in }
```

- [ ] **Step 2** Add the `performTabDrop` helper to `WorkspaceTabBar` (place it next to `activeTabIndex`, currently `:126-128`):

```swift
    /// Resolves a tab drop at insertion `slot` (0 = before the first
    /// cell, `tabs.count` = after the last) into an `onMoveTab` call.
    /// Returns false when the payload's tab isn't in this workspace
    /// (e.g. a drag from another window's tab bar) or the drop would be
    /// a no-op, so SwiftUI plays the reject animation.
    private func performTabDrop(_ draggedId: UUID, intoSlot slot: Int) -> Bool {
        guard let fromIndex = workspace.tabs.firstIndex(where: { $0.id == draggedId }) else { return false }
        // The slot is expressed against the pre-move array; convert to
        // moveTab's post-removal index convention.
        let toIndex = slot > fromIndex ? slot - 1 : slot
        guard toIndex != fromIndex else { return false }
        onMoveTab(fromIndex, toIndex)
        return true
    }
```

- [ ] **Step 3** Insert the gap views into the HStack inside `tabZStack(perTab:)` (currently `:89-118`). The complete replacement for that HStack:

```swift
            HStack(spacing: 0) {
                Spacer().frame(width: leadingInset)
                ForEach(Array(workspace.tabs.enumerated()), id: \.element.id) { idx, tab in
                    // Insertion gap for slot `idx` (this cell's leading
                    // edge). Zero net width: the 6pt hit strip straddles
                    // the cell boundary via negative padding.
                    TabDropGap { draggedId in
                        performTabDrop(draggedId, intoSlot: idx)
                    }
                    let isActive = tab.id == workspace.activeTabId
                    let nextIsActive = (idx + 1 < workspace.tabs.count)
                        && (workspace.tabs[idx + 1].id == workspace.activeTabId)
                    let isLast = idx == workspace.tabs.count - 1
                    let hasAttention = !isActive && tab.paneTree.allPaneIds.contains { aiRegistry.hasAttention($0) }
                    // Show a trailing divider on inactive cells whose right neighbor
                    // is also inactive. Suppress around the active cell so the
                    // hairline doesn't clash with the active spot's skirt arc.
                    let showsTrailingDivider = !isLast && !isActive && !nextIsActive
                    WorkspaceTabBarCell(
                        tab: tab, idx: idx, perTab: perTab,
                        isActive: isActive, hasAttention: hasAttention,
                        showsTrailingDivider: showsTrailingDivider,
                        onSelect: { onSelectTab(tab.id) },
                        onRename: { newName in onRenameTab(tab.id, newName) }
                    )
                    .id(tab.id)
                }
                // Final insertion slot: trailing edge of the last cell,
                // before the + button.
                TabDropGap { draggedId in
                    performTabDrop(draggedId, intoSlot: workspace.tabs.count)
                }
                Button(action: onNewTab) {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .light))
                        .foregroundColor(Color(white: 0.55))
                        .frame(width: 32, height: Self.spotHeight)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 24)
            }
```

- [ ] **Step 4** Add `.draggable` to `WorkspaceTabBarCell`'s body, immediately after the existing `.contextMenu` block (currently ends at `:282`). The tap cadence, `contentShape`, and context menu above stay byte-identical:

```swift
        .contextMenu {
            Button(String(localized: "sidebar.workspace.menu.rename")) {
                renameVM.startEditing(currentName: tab.name)
            }
        }
        // Drag-to-reorder (spec P4). `.draggable` has a built-in minimum
        // distance, so the tap cadence above and the right-click menu
        // keep working — same coexistence as the sidebar workspace rows
        // (SidebarShell.swift). Drops are handled by the TabDropGap
        // views between cells, not on the cell itself.
        .draggable(TabDragPayload(tabId: tab.id)) {
            TabDragPreview(name: tab.name)
        }
```

- [ ] **Step 5** Add the two new private views at the end of `Sources/Workspace/UI/WorkspaceTabBar.swift`, after `WorkspaceTabBarCell`:

```swift
/// Insertion gap between tab cells — a 6pt-wide drop zone straddling a
/// cell boundary. Rotated-90° version of the sidebar's `DropGap`
/// (SidebarShell.swift:567-598): while a tab payload hovers, a 2pt cyan
/// Capsule marks the exact insertion edge. No live cell shuffling
/// (spec P4.2). Negative horizontal padding gives it zero net layout
/// width so the strip's geometry (perTabWidth / activeSpotFrame) is
/// unaffected; `.zIndex(1)` keeps its hit strip above the cell faces.
private struct TabDropGap: View {
    /// Returns true if the drop was applied. SwiftUI uses the return
    /// value to pick the visual accept/reject feedback.
    let perform: (UUID) -> Bool

    @State private var hovering = false

    var body: some View {
        ZStack {
            Color.clear
            if hovering {
                Capsule()
                    .fill(Palette.cyan)
                    .frame(width: 2)
                    .padding(.vertical, 6)
            }
        }
        .frame(width: 6, height: WorkspaceTabBar.spotHeight)
        .contentShape(Rectangle())
        .dropDestination(for: TabDragPayload.self) { items, _ in
            guard let payload = items.first else { return false }
            return perform(payload.tabId)
        } isTargeted: { value in
            hovering = value
        }
        .padding(.horizontal, -3)
        .zIndex(1)
    }
}

/// Floating preview under the cursor while dragging a tab cell. Mimics
/// the cell's name pill so the drag visual reads as "the tab you
/// grabbed" rather than SwiftUI's default ghosted text snippet —
/// mirrors `WorkspaceDragPreview` in the sidebar.
private struct TabDragPreview: View {
    let name: String

    var body: some View {
        Text(name)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundColor(.white)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(0.78))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Palette.cyan.opacity(0.45), lineWidth: 0.5)
                    )
            )
            .frame(maxWidth: 200)
    }
}
```

- [ ] **Step 6** Build, and run the tab-bar layout tests to confirm P2's geometry assertions still hold with the gap views in the HStack:

```bash
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/WorkspaceTabBarLayoutTests
```

Expected: build succeeds; layout tests pass (gap views are zero-net-width, so `perTabWidth` / `activeSpotFrame` values are unchanged).

- [ ] **Step 7** Commit:

```bash
git add Sources/Workspace/UI/WorkspaceTabBar.swift
git commit -m "feat(workspace-tabs): drag cells + cyan gap drop indicator in tab bar"
```

---

## Task 4: Wire the drop — animation + immediate persistence

**Files:**
- Modify: `Sources/App/ContentView.swift`

Spec P4.3: reorder changes neither `activeTabId` nor `tabs.count`, so the bar's existing `.animation(value:)` keys don't fire — wrap in `withAnimation` explicitly. Controller mutations don't autosave (`saveState()` today runs only at quit, split-ratio commit, and settings changes) — call it explicitly after the drop. Precedent for the save: `ContentView.swift:309` (`onSplitRatioChanged`).

- [ ] **Step 1** Add the `onMoveTab` argument to the `WorkspaceTabBar(...)` call in `paneTreeContainer(workspace:)` (currently `ContentView.swift:263-271`), immediately after `onRenameTab:` (note the added trailing comma on the `onRenameTab` line). Match the existing two-space alignment of the surrounding closure labels:

```swift
            WorkspaceTabBar(
                workspace: ws,
                mode: chromeMode,
                aiRegistry: PaneAIRegistry.shared,
                onSelectTab:  { id in appModel.workspaces.activateTab(tabId: id, in: ws.id) },
                onCloseTab:   { id in appModel.requestCloseTab(tabId: id, in: ws.id) },
                onNewTab:     { _ = appModel.workspaces.createTab(in: ws.id, name: WorkspaceTabBar.defaultTabName(for: ws)) },
                onRenameTab:  { id, newName in try? appModel.workspaces.renameTab(tabId: id, in: ws.id, to: newName) },
                onMoveTab:    { fromIndex, toIndex in
                    // Reorder changes neither activeTabId nor tabs.count,
                    // so the bar's .animation(value:) keys don't fire —
                    // animate explicitly (spec P4.3). Mutations don't
                    // autosave, so persist immediately — same precedent
                    // as onSplitRatioChanged below.
                    withAnimation(WorkspaceTabBarAnimation.standard) {
                        appModel.workspaces.moveTab(in: ws.id, fromIndex: fromIndex, toIndex: toIndex)
                    }
                    appModel.saveState()
                }
            )
```

- [ ] **Step 2** Build and run the full Workspace test suite (controller + tab-bar tests share the touched files):

```bash
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/WorkspaceControllerMoveTabTests -only-testing:nustoTests/WorkspaceTabActivationTests -only-testing:nustoTests/WorkspaceTabBarLayoutTests
```

Expected: build succeeds; all listed tests pass.

- [ ] **Step 3** Commit:

```bash
git add Sources/App/ContentView.swift
git commit -m "feat(workspace-tabs): wire drag reorder with animation + immediate save"
```

---

## Task 5: Smoke-test checklist item + final verification

**Files:**
- Modify: `docs/smoke-test.md`

Spec Testing ("New: drag tab to reorder — gap indicator, ⌘N badges follow, click / double-click cadence unaffected, order survives relaunch"). Append as item 16 at the end of the `## Workspace Tabs` section (after item 15) so existing item numbers don't shift — P2 already rewrote items 12 & 13, don't touch them.

- [ ] **Step 1** Append to `docs/smoke-test.md`, after the line for item 15 (`15. **Restart nusto**; …`):

```markdown
16. **Drag to reorder tabs**: drag a tab sideways in the top tab bar. While hovering near a cell boundary, expect a 2 pt cyan vertical gap indicator at the insertion edge; drop — the cells and the active spot animate to the new order.
    - The `⌘1`–`⌘9` badges follow the new order immediately, and pressing `⌘1`…`⌘9` activates the tab now at that position.
    - While dragging over the sidebar, its workspace drop gaps do NOT light up; dropping the tab onto a terminal pane does NOT paste anything into the shell (custom `app.nusto.tab` payload, not a String).
    - Single-click select, second-click rename, and the right-click menu still work on every cell (click the cell body, not the thin insertion gaps between cells).
    - Gallery-scroll mode (many tabs): drag reorder works; the strip does NOT auto-scroll during the drag.
    - Quit and relaunch: the new tab order persists.
```

- [ ] **Step 2** Final full verification — build + entire test suite:

```bash
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'
```

Expected: build succeeds; the whole `nustoTests` suite passes.

- [ ] **Step 3** Commit:

```bash
git add docs/smoke-test.md
git commit -m "docs(workspace-tabs): add drag-reorder smoke checklist item"
```

---

## Spec coverage self-check

| Spec item | Covered by |
|---|---|
| P4.1 custom payload, never String | Task 2 (`TabDragPayload`, `UTType.nustoTab`, Info.plist UTI); smoke 16 bullet 2 (no sidebar light-up, no terminal paste) |
| P4.2 `.dropDestination` + gap indicator, no live shuffle | Task 3 (`TabDropGap`, `performTabDrop`) |
| P4.3 `moveTab` guards; `withAnimation` + `saveState` at call site | Task 1 (method + tests); Task 4 (wiring) |
| P4.4 ⌘1–9 badges follow (index-derived, no code) | smoke 16 bullet 1 |
| P4.5 gallery-scroll: drag works, no auto-scroll | smoke 16 bullet 4 (gaps live inside the scrolling content) |
| P4.6 tap cadence / rename / context menu unchanged | Task 3 design note (no drop overlay on cells; `.draggable` precedent); smoke 16 bullet 3 |
| Testing: `WorkspaceControllerMoveTabTests` | Task 1 (8 tests) |
| Testing: smoke "New: drag tab to reorder" | Task 5 |
