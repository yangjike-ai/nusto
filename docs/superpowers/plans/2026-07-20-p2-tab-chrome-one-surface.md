# Tab Chrome One-Surface (P2) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the active tab and the pane card read as one continuous surface on the translucent window (spec P2.1–P2.11): the spot and skirts become stroke-only (outline opacity starting at 0.10, final value owner-signed), the pane card's top hairline gains an animated gap that tracks the active spot from a single geometry source (`WorkspaceTabBar.activeSpotFrame`), the tab strip sits flush-left in both chrome modes (`floatingLeadingInset` 80 → 0, verified against the traffic-light buttons on a real window), both card top corners always stay 12pt, card border opacity unifies at 0.04, and in gallery-scroll mode the gap translates with the strip's scroll offset. Smoke-test items 12/13 are rewritten to match.

**Architecture:**
1. **One geometry source.** New static `WorkspaceTabBar.activeSpotFrame(containerWidth:tabCount:activeIndex:) -> CGRect?` is consumed by both the spot's `.offset` (inside `WorkspaceTabBar`) and the card's hairline gap (`ContentView.cardGapRect` → `PaneCardOutline`), so spot and gap can never drift apart.
2. **Stroke-only chrome.** `WorkspaceTabBarSpot` drops its solid `spotFill` and the two `TabSkirt(role: .fill)` lens overlays; `TabSkirt` loses its `Role` enum entirely. The outline is now the only active-tab boundary, so its opacity rises 0.04 → 0.10 (tunable constant; owner sign-off is the smoke acceptance gate).
3. **Gapped hairline.** New `Sources/Workspace/UI/PaneCardOutline.swift` — an open-perimeter `Shape` whose top edge yields a gap. `animatableData` interpolates `gapX`/`gapWidth` so the gap slides with the spot during the 0.18s `activeTabId` animation instead of teleporting.
4. **Gallery mode.** The tab strip's horizontal scroll offset is reported to `ContentView` via a `[UUID: CGFloat]` `PreferenceKey` (the `SidebarShell` `WorkspaceScrollOffsetKey` pattern, keyed by workspace id); the gap is translated, clamped to the card, and omitted when the active tab scrolls fully out of view.

**Tech Stack:** SwiftUI, XcodeGen, xcodebuild

**Spec:** `docs/superpowers/specs/2026-07-20-main-ui-fixes-design.md`, section **P2** (P2.1–P2.11), the P2 entries in **Deltas**, and the P2 rows of **Testing** / **Files touched**. P1/P3/P4 are out of scope for this plan.

**Engineering facts (do not skip):**
- After adding any new Swift file, run `scripts/regenerate-xcodeproj.sh` (XcodeGen globs sources at generate time) and include `nusto.xcodeproj/project.pbxproj` in that task's commit.
- Build: `xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS'`
- Test: `xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/<TestClassName>` (test target is `nustoTests`, app module is `Nusto` → tests use `@testable import Nusto`).
- Commit style (from `git log --oneline -10`): `feat(tab-chrome): …`, `test(tab-chrome): …`, `docs(tab-chrome): …`.
- P1 (sidebar) is already merged and does not touch any file in this plan; this plan is written against the current tree.

**Task-order note (deviation from the briefing's suggested order, deliberate):** `floatingLeadingInset` 80 → 0 lands in **Task 1** together with the real-window traffic-light verification (spec P2.5 is explicitly a "verify-then-commit step"), not in Task 5. Reason: `activeSpotFrame` computes x without any leading inset, so every consumer (spot offset in Task 2, card gap in Task 4) is only consistent once the inset is 0 — landing the inset later would leave intermediate commits with the spot/gap misaligned by 80pt in floating mode. Task 5 keeps the remaining unification work (12/12 corners, skirt-rule tests already landed in Task 2, border-opacity cleanup already landed in Task 4, stale-comment deletion).

---

## File Structure

**New:**
- `Sources/Workspace/UI/PaneCardOutline.swift` — open-perimeter card outline `Shape` with an animated top-hairline gap (`animatableData`: `gapX`/`gapWidth`).
- `Tests/WorkspaceTests/PaneCardOutlineTests.swift` — `ContentView.cardGapRect` geometry tests + `PaneCardOutline` path/`animatableData` tests.

**Modified:**
- `Sources/Workspace/UI/WorkspaceTabBar.swift` — `floatingLeadingInset` 80 → 0; `plusButtonWidth`/`trailingSpacerMinLength` constants; `activeSpotFrame`; `showsLeadingSkirt`/`showsTrailingSkirt` statics (unified rule, P2.7); `content(containerWidth:)` restructure; spot offset via `activeSpotFrame`; gallery-branch scroll-offset emission (`TabStripScrollOffsetKey`).
- `Sources/Workspace/UI/WorkspaceTabBarSpot.swift` — remove all fills; `outlineColor` 0.04 → 0.10.
- `Sources/Workspace/UI/WorkspaceTabBarSkirt.swift` — remove the `Role` enum and the two `.fill` path cases (stroke-only now).
- `Sources/App/ContentView.swift` — `paneTreeContainer` GeometryReader + shared `clipShape`/`PaneCardOutline` overlay; `cardGapRect`; `paneCardShape` → static, all corners 12; delete `paneCardBorderOpacity`; rewrite/delete the three stale comment blocks (`:208-211`, `:323-333`, `:358-361`); `tabStripScrollOffsets` `@State` + `onPreferenceChange`.
- `Tests/WorkspaceTests/WorkspaceTabBarLayoutTests.swift` — inset / `activeSpotFrame` / skirt-matrix / `paneCardShape` tests.
- `docs/smoke-test.md` — rewrite items 12 and 13.

**Explicitly not touched:** `Sources/Sidebar/*` (P1), `Sources/Workspace/WorkspaceController.swift` (P3/P4), `WorkspaceTabBarAnimation.swift` (unchanged, only referenced), `TabSpotOutline.swift` (unchanged idiom — `PaneCardOutline` follows its open-path pattern).

---

## Pre-flight

- [ ] **Step 0.1: Clean tree + baseline green**

```bash
git status
git log --oneline -3
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' 2>&1 | tail -5
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/WorkspaceTabBarLayoutTests 2>&1 | tail -10
```

Expected: clean working tree; `** BUILD SUCCEEDED **`; `** TEST SUCCEEDED **` (13 existing tests).

- [ ] **Step 0.2: Read the spec section once, end to end**

Read `docs/superpowers/specs/2026-07-20-main-ui-fixes-design.md` P2.1–P2.11 before touching code. The spec is the source of truth — do not re-litigate approved decisions; open questions (final outline opacity, ≤4pt pad) are resolved in Task 1 / Task 3 with owner sign-off as instructed there.

---

## Task 1: Verify the traffic-light assumption on a real window, land `floatingLeadingInset` 80 → 0 (P2.5)

**Files:**
- Modify: `Sources/Workspace/UI/WorkspaceTabBar.swift` (one constant + its comment)
- Modify: `Tests/WorkspaceTests/WorkspaceTabBarLayoutTests.swift` (one test)

Spec P2.5: the 0518 reasoning says the strip sits fully below the titlebar accessory, but two code comments claim the 80pt "clears traffic lights" — so this is verify-then-commit. The verification needs a real window; a unit test cannot see the titlebar.

- [ ] **Step 1.1: Write the failing inset test**

Append to `Tests/WorkspaceTests/WorkspaceTabBarLayoutTests.swift`, inside `final class WorkspaceTabBarLayoutTests`, after the `needsGalleryScroll` MARK block:

```swift
    // MARK: - floatingLeadingInset (P2.5)

    func testFloatingLeadingInset_isZero() {
        // Tab strip flush with the pane card's leading edge in both chrome
        // modes. If the real-window check (plan Task 1) calls for a ≤4pt
        // corner pad, update this to the chosen value.
        XCTAssertEqual(WorkspaceTabBar.floatingLeadingInset, 0)
    }
```

Run:

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/WorkspaceTabBarLayoutTests/testFloatingLeadingInset_isZero 2>&1 | tail -10
```

Expected: **FAIL** — current value is 80.

- [ ] **Step 1.2: Set the inset to 0**

In `Sources/Workspace/UI/WorkspaceTabBar.swift:15`, replace:

```swift
    static let floatingLeadingInset: CGFloat = 80  // clears traffic lights
```

with:

```swift
    /// Tab strip leading inset. 0 since P2.5 — the first tab sits flush
    /// with the pane card's leading edge in both chrome modes (the old 80pt
    /// traffic-light offset was dropped after real-window verification).
    /// If the first tab ever crowds the window's rounded corner, raise to
    /// ≤ 4pt (visual decision, owner sign-off) — `activeSpotFrame` reads the
    /// same constant so spot frame and card gap stay aligned.
    static let floatingLeadingInset: CGFloat = 0
```

Run the same test command as Step 1.1. Expected: **PASS**.

- [ ] **Step 1.3: Build and launch the real app**

```bash
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' 2>&1 | tail -5
APP_PATH=$(xcodebuild -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -showBuildSettings 2>/dev/null | awk -F' = ' '/TARGET_BUILD_DIR/{d=$2} /FULL_PRODUCT_NAME/{n=$2} END{print d"/"n}')
open "$APP_PATH"
```

- [ ] **Step 1.4: Manual verification checklist (the P2.5 risk gate)**

In the running app, sidebar **unpinned** (floating chrome — toggle with ⌘B):

1. The entire tab strip — including the first tab at the pane card's left edge — renders **fully below the traffic-light buttons**. No overlap at default size, after resizing the window narrow, and after resizing wide.
2. Open enough tabs (8–10) to trigger gallery scroll; the strip still never touches the traffic lights.
3. Look at the first tab against the window's rounded corner: does it crowd the corner? Expected answer is **no** (0518 reasoning). If yes, see Step 1.5.
4. Re-pin the sidebar (⌘B): pinned mode looks unchanged (its inset was already 0).

**If check 1 or 2 fails** (strip overlaps the traffic lights): the P2.5 assumption is false. Revert immediately and STOP — report back for a design decision instead of continuing:

```bash
git checkout -- Sources/Workspace/UI/WorkspaceTabBar.swift Tests/WorkspaceTests/WorkspaceTabBarLayoutTests.swift
```

- [ ] **Step 1.5: (Only if Step 1.4.3 shows corner crowding) ≤4pt pad, with owner sign-off**

Ask the owner to confirm the pad visually. Then, keeping spot frame and card gap aligned (single source, P2.4):

1. Set `floatingLeadingInset` to the chosen value (≤ 4).
2. In the same file, change the private computed `leadingInset` to return `Self.floatingLeadingInset` **unconditionally** (drop the `mode == .floating ?` conditional) so pinned and floating stay consistent with the helper's budget math landing in Task 2.
3. Update `testFloatingLeadingInset_isZero` to assert the chosen value and rename it accordingly.

If no pad is needed (expected), skip this step entirely.

- [ ] **Step 1.6: Commit**

```bash
git add Sources/Workspace/UI/WorkspaceTabBar.swift Tests/WorkspaceTests/WorkspaceTabBarLayoutTests.swift
git commit -m "feat(tab-chrome): drop floating tab-strip inset to 0

Verified on a real window: the tab strip renders fully below the
traffic-light buttons at all window widths and in gallery-scroll mode
(spec P2.5). No first-tab corner pad needed."
```

(If Step 1.5 added a pad, say so instead: replace the last sentence with `First-tab corner pad set to N pt, owner-approved.` and the title with `feat(tab-chrome): floating tab-strip inset 80 -> N`.)

---

## Task 2: `activeSpotFrame` helper + unified skirt rule + spot offset rewiring (P2.4, P2.7)

**Files:**
- Modify: `Sources/Workspace/UI/WorkspaceTabBar.swift`
- Modify: `Tests/WorkspaceTests/WorkspaceTabBarLayoutTests.swift`

The skirt-rule unification (P2.7) lands here, not later: Task 2 rewrites the spot construction anyway, and with the inset already 0 (Task 1) the old `mode == .floating ||` prefix would paint a stray leading skirt at x=0 in floating mode.

- [ ] **Step 2.1: Write the failing tests**

Append to `Tests/WorkspaceTests/WorkspaceTabBarLayoutTests.swift`, inside the test class:

```swift
    // MARK: - activeSpotFrame (P2.4)

    func testActiveSpotFrame_noActiveIndex_returnsNil() {
        XCTAssertNil(WorkspaceTabBar.activeSpotFrame(containerWidth: 800, tabCount: 3, activeIndex: nil))
    }

    func testActiveSpotFrame_zeroTabs_returnsNil() {
        XCTAssertNil(WorkspaceTabBar.activeSpotFrame(containerWidth: 800, tabCount: 0, activeIndex: 0))
    }

    func testActiveSpotFrame_firstTab_startsAtLeadingEdge() {
        // container 800 → available 800-0-32-24 = 744; 3 tabs → 248 each,
        // clamped to maxTabWidth 180.
        let frame = WorkspaceTabBar.activeSpotFrame(containerWidth: 800, tabCount: 3, activeIndex: 0)
        XCTAssertEqual(frame?.minX ?? -1, 0, accuracy: 0.5)
        XCTAssertEqual(frame?.width ?? -1, 180, accuracy: 0.5)
    }

    func testActiveSpotFrame_middleTab_offsetsByPerTab() {
        // container 556 → available 500; 4 tabs → 125 each.
        let frame = WorkspaceTabBar.activeSpotFrame(containerWidth: 556, tabCount: 4, activeIndex: 2)
        XCTAssertEqual(frame?.minX ?? -1, 250, accuracy: 0.5)
        XCTAssertEqual(frame?.width ?? -1, 125, accuracy: 0.5)
        XCTAssertEqual(frame?.minY ?? -1, 1, accuracy: 0.01)
        XCTAssertEqual(frame?.height ?? -1, WorkspaceTabBar.spotHeight, accuracy: 0.01)
    }

    func testActiveSpotFrame_galleryMode_usesScrollContentCoordinates() {
        // container 556 → available 500; 10 tabs × 60 = 600 > 500 → gallery
        // scroll. The frame is in scroll-content coordinates (not clamped to
        // the visible width); ContentView translates by the scroll offset.
        let frame = WorkspaceTabBar.activeSpotFrame(containerWidth: 556, tabCount: 10, activeIndex: 7)
        XCTAssertEqual(frame?.minX ?? -1, 420, accuracy: 0.5)
        XCTAssertEqual(frame?.width ?? -1, WorkspaceTabBar.minTabWidth, accuracy: 0.5)
    }

    // MARK: - Skirt visibility (P2.7)

    func testShowsLeadingSkirt_onlyWhenNotFirst() {
        XCTAssertFalse(WorkspaceTabBar.showsLeadingSkirt(activeIndex: 0))
        XCTAssertTrue(WorkspaceTabBar.showsLeadingSkirt(activeIndex: 1))
    }

    func testShowsTrailingSkirt_onlyWhenNotLast() {
        XCTAssertFalse(WorkspaceTabBar.showsTrailingSkirt(activeIndex: 2, tabCount: 3))
        XCTAssertTrue(WorkspaceTabBar.showsTrailingSkirt(activeIndex: 1, tabCount: 3))
        XCTAssertTrue(WorkspaceTabBar.showsTrailingSkirt(activeIndex: 0, tabCount: 3))
    }

    func testSkirtMatrix_singleTab_noSkirts() {
        XCTAssertFalse(WorkspaceTabBar.showsLeadingSkirt(activeIndex: 0))
        XCTAssertFalse(WorkspaceTabBar.showsTrailingSkirt(activeIndex: 0, tabCount: 1))
    }
```

Run:

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/WorkspaceTabBarLayoutTests 2>&1 | tail -15
```

Expected: **compile failure** (`activeSpotFrame`, `showsLeadingSkirt`, `showsTrailingSkirt` do not exist) — that is the red state.

- [ ] **Step 2.2: Add the constants, helper, and skirt statics to `WorkspaceTabBar`**

In `Sources/Workspace/UI/WorkspaceTabBar.swift`:

(a) Extend the constants block (after Task 1 it starts with `stripHeight`): add the two new constants after `maxTabWidth`:

```swift
    static let stripHeight: CGFloat = 32
    static let spotHeight: CGFloat = 31
    /// Tab strip leading inset. 0 since P2.5 — the first tab sits flush
    /// with the pane card's leading edge in both chrome modes (the old 80pt
    /// traffic-light offset was dropped after real-window verification).
    /// If the first tab ever crowds the window's rounded corner, raise to
    /// ≤ 4pt (visual decision, owner sign-off) — `activeSpotFrame` reads the
    /// same constant so spot frame and card gap stay aligned.
    static let floatingLeadingInset: CGFloat = 0
    static let minTabWidth: CGFloat = 60
    static let maxTabWidth: CGFloat = 180
    /// Width of the "+" button at the strip's trailing end.
    static let plusButtonWidth: CGFloat = 32
    /// Minimum trailing spacer after the "+" button.
    static let trailingSpacerMinLength: CGFloat = 24
```

(b) Add the helper and skirt statics right after `needsGalleryScroll`:

```swift
    /// Single geometry source for the active spot's frame — consumed by the
    /// spot's offset (below) and by the pane card's hairline gap
    /// (`ContentView.cardGapRect`), so the two can never drift apart (P2.4).
    ///
    /// `containerWidth` is the tab bar's width, which equals the pane card's
    /// width (same `VStack(spacing: 0)`, no intermediate padding). The
    /// strip's usable width subtracts the leading inset, the "+" button and
    /// the trailing spacer — the same budget `content(containerWidth:)`
    /// computes from the GeometryReader.
    ///
    /// Returns the frame in strip-content coordinates; in gallery-scroll
    /// mode these are the ScrollView's content coordinates, so callers
    /// drawing outside the strip must translate by the strip's scroll
    /// offset (P2.10). `nil` only when there is no active tab.
    static func activeSpotFrame(containerWidth: CGFloat, tabCount: Int, activeIndex: Int?) -> CGRect? {
        guard let activeIndex, tabCount > 0 else { return nil }
        let availableWidth = max(0, containerWidth - Self.floatingLeadingInset - Self.plusButtonWidth - Self.trailingSpacerMinLength)
        let perTab = perTabWidth(availableWidth: availableWidth, tabCount: tabCount)
        return CGRect(
            x: Self.floatingLeadingInset + CGFloat(activeIndex) * perTab,
            y: 1,
            width: perTab,
            height: spotHeight
        )
    }

    /// A skirt is drawn only when a neighbour exists on that side — the same
    /// rule in both chrome modes (P2.7; the `mode == .floating ||` prefix was
    /// dropped with the 80pt inset). At the strip's leading edge (x = 0) a
    /// leading skirt would paint outside the pane card.
    static func showsLeadingSkirt(activeIndex: Int) -> Bool {
        activeIndex != 0
    }

    static func showsTrailingSkirt(activeIndex: Int, tabCount: Int) -> Bool {
        activeIndex != tabCount - 1
    }
```

- [ ] **Step 2.3: Rewire `body`/`content`/`tabZStack` to the helper**

Replace `body`, `content(availableWidth:)`, and `tabZStack(perTab:)` (currently `WorkspaceTabBar.swift:45-120`) with:

```swift
    var body: some View {
        GeometryReader { geo in
            content(containerWidth: max(0, geo.size.width))
        }
        .frame(height: Self.stripHeight, alignment: .bottom)
        .animation(WorkspaceTabBarAnimation.standard, value: workspace.activeTabId)
        .animation(WorkspaceTabBarAnimation.standard, value: workspace.tabs.count)
    }

    @ViewBuilder
    private func content(containerWidth: CGFloat) -> some View {
        let availableWidth = max(0, containerWidth - leadingInset - Self.plusButtonWidth - Self.trailingSpacerMinLength)
        let perTab = Self.perTabWidth(availableWidth: availableWidth, tabCount: workspace.tabs.count)
        let scrolls = Self.needsGalleryScroll(availableWidth: availableWidth, tabCount: workspace.tabs.count)
        let spotFrame = Self.activeSpotFrame(
            containerWidth: containerWidth,
            tabCount: workspace.tabs.count,
            activeIndex: activeTabIndex
        )

        if scrolls {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    tabZStack(perTab: perTab, spotFrame: spotFrame)
                }
                .onChange(of: workspace.activeTabId) { newId in
                    withAnimation(WorkspaceTabBarAnimation.standard) {
                        proxy.scrollTo(newId, anchor: .center)
                    }
                }
            }
        } else {
            tabZStack(perTab: perTab, spotFrame: spotFrame)
        }
    }

    @ViewBuilder
    private func tabZStack(perTab: CGFloat, spotFrame: CGRect?) -> some View {
        ZStack(alignment: .bottomLeading) {
            if let activeIdx = activeTabIndex, let spotFrame {
                WorkspaceTabBarSpot(
                    width: spotFrame.width,
                    height: Self.spotHeight,
                    topLeadingRadius: topLeadingRadiusFor(activeIdx),
                    topTrailingRadius: topTrailingRadiusFor(activeIdx),
                    showsLeadingSkirt: Self.showsLeadingSkirt(activeIndex: activeIdx),
                    showsTrailingSkirt: Self.showsTrailingSkirt(activeIndex: activeIdx, tabCount: workspace.tabs.count)
                )
                .offset(x: spotFrame.minX, y: spotFrame.minY)
            }
            HStack(spacing: 0) {
                Spacer().frame(width: leadingInset)
                ForEach(Array(workspace.tabs.enumerated()), id: \.element.id) { idx, tab in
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
                Button(action: onNewTab) {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .light))
                        .foregroundColor(Color(white: 0.55))
                        .frame(width: Self.plusButtonWidth, height: Self.spotHeight)
                }
                .buttonStyle(.plain)
                Spacer(minLength: Self.trailingSpacerMinLength)
            }
        }
    }
```

Notes on what changed vs. the old code (for the commit message, do not paste into the file):
- `content` now takes `containerWidth` and derives `availableWidth` internally; the budget uses the new named constants.
- The spot's offset and width come from `activeSpotFrame` (P2.4) instead of hand-computed `leadingInset + CGFloat(activeIdx) * perTab`. `spotFrame.minY` is 1, matching the old `y: 1`.
- Skirt arguments use the new unified statics (P2.7) — the `mode == .floating ||` prefix is gone.
- The "+" button and trailing spacer use the named constants.

- [ ] **Step 2.4: Build + run the full layout test class**

```bash
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' 2>&1 | tail -5
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/WorkspaceTabBarLayoutTests 2>&1 | tail -15
```

Expected: build succeeds; all tests pass (14 existing — 13 pre-existing plus the inset test from Task 1 — + 8 new).

- [ ] **Step 2.5: Visual sanity check (manual, quick)**

Build & launch as in Step 1.3. In both chrome modes: the spot still sits exactly under the active cell, slides during tab switches, and — in floating mode — no skirt arc sticks out past the pane card's left/right edge when the first/last tab is active.

- [ ] **Step 2.6: Commit**

```bash
git add Sources/Workspace/UI/WorkspaceTabBar.swift Tests/WorkspaceTests/WorkspaceTabBarLayoutTests.swift
git commit -m "feat(tab-chrome): single activeSpotFrame geometry source + unified skirt rule

P2.4: static WorkspaceTabBar.activeSpotFrame(containerWidth:tabCount:
activeIndex:) now feeds the spot's offset; the pane card's hairline gap
(Task 4) will consume the same helper. P2.7: skirt visibility unified to
activeIndex != 0 / != lastIdx in both chrome modes."
```

---

## Task 3: Spot and skirts go stroke-only; outline opacity 0.04 → 0.10 (P2.1, P2.2)

**Files:**
- Modify: `Sources/Workspace/UI/WorkspaceTabBarSpot.swift` (full rewrite, below)
- Modify: `Sources/Workspace/UI/WorkspaceTabBarSkirt.swift` (remove `Role`/fill cases)

No unit tests — this is pure rendering. Verification is build + visual; the opacity's final value is an owner-sign-off gate in smoke item 12 (Task 7).

- [ ] **Step 3.1: Rewrite `WorkspaceTabBarSpot.swift`**

Replace the whole file with:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

/// The active-tab outline. Sits 1pt below the tab strip's bottom so the
/// seam with the pane card disappears.
///
/// Visual (P2, "one surface" model):
/// - NO fill anywhere — the pane card below is unfilled translucent, so a
///   filled spot read as a solid patch. Spot and card now share the
///   window's backdrop and read as one surface (approved mockup
///   `spot-fill-options.html` option 1).
/// - Outline: top + left + right only via the TabSpotOutline custom Shape,
///   plus TabSkirt arc strokes at BL/BR. NO bottom border — that is where
///   the pane card's gapped top hairline runs (P2.3).
/// - NO cyan rim — the active signal is the spot outline + skirts + the
///   opacity contrast on inactive tabs.
/// - Hit-testing is unaffected by the missing fill: the spot has no
///   gestures and sits behind the cells, each of which has a full-frame
///   `.contentShape`.
struct WorkspaceTabBarSpot: View {
    let width: CGFloat
    let height: CGFloat
    let topLeadingRadius: CGFloat
    let topTrailingRadius: CGFloat
    let showsLeadingSkirt: Bool
    let showsTrailingSkirt: Bool

    static let skirtRadius: CGFloat = 14
    /// Stroke colour for the spot outline and skirt arcs. With no fill, the
    /// outline is the only active-tab boundary, so it starts brighter than
    /// the card hairline (0.04). P2.2: the final value is picked visually
    /// with owner sign-off — smoke-test item 12 is the acceptance gate.
    private static let outlineColor = Color.white.opacity(0.10)
    private static let outlineWidth: CGFloat = 0.5

    var body: some View {
        let outline = TabSpotOutline(
            topLeadingRadius: topLeadingRadius,
            topTrailingRadius: topTrailingRadius,
            leadingSkirtRadius: showsLeadingSkirt ? Self.skirtRadius : 0,
            trailingSkirtRadius: showsTrailingSkirt ? Self.skirtRadius : 0
        )

        ZStack(alignment: .topLeading) {
            if showsLeadingSkirt {
                TabSkirt(side: .leading)
                    .stroke(Self.outlineColor, lineWidth: Self.outlineWidth)
                    .frame(width: Self.skirtRadius, height: Self.skirtRadius)
                    .offset(x: -Self.skirtRadius, y: height - Self.skirtRadius)
            }
            if showsTrailingSkirt {
                TabSkirt(side: .trailing)
                    .stroke(Self.outlineColor, lineWidth: Self.outlineWidth)
                    .frame(width: Self.skirtRadius, height: Self.skirtRadius)
                    .offset(x: width, y: height - Self.skirtRadius)
            }
            // Spot body — outline only. The open bottom lets the skirt
            // strokes continue past the spot's BL/BR into the card hairline.
            outline
                .stroke(Self.outlineColor, lineWidth: Self.outlineWidth)
                .frame(width: width, height: height)
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }
}
```

- [ ] **Step 3.2: Remove the fill role from `TabSkirt`**

Replace the whole of `Sources/Workspace/UI/WorkspaceTabBarSkirt.swift` with:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

/// Quarter-arc fillet stroke at the bottom corner of the active tab spot.
///
/// Geometry (unchanged):
/// - The skirt's bounding box is W × W, attached at the spot's BL or BR.
/// - The arc's centre of curvature is at the OUTER UPPER corner of the box.
/// - Tangent is VERTICAL where the arc meets the spot's vertical edge,
///   HORIZONTAL where it meets the pane card top. No 90° kink.
///
/// P2: the fill role was removed — skirts are stroke-only so the spot area
/// shares the window's translucent backdrop with the pane card.
///
/// We use a cubic-bezier approximation of the quarter circle (Kappa
/// constant) so the path is unambiguous and doesn't depend on the
/// SwiftUI `addArc(clockwise:)` interpretation.
struct TabSkirt: Shape {
    enum Side { case leading, trailing }

    let side: Side

    /// Kappa constant for cubic-bezier approximation of a quarter circle.
    /// Control points sit at distance R*kappa from the endpoints along the tangents.
    private static let kappa: CGFloat = 0.5522847498307933

    func path(in rect: CGRect) -> Path {
        let W = min(rect.width, rect.height)
        let c = W * Self.kappa
        var p = Path()

        switch side {
        case .leading:
            // Bare arc from (W, 0) to (0, W).
            p.move(to: CGPoint(x: W, y: 0))
            p.addCurve(
                to: CGPoint(x: 0, y: W),
                control1: CGPoint(x: W, y: c),
                control2: CGPoint(x: c, y: W)
            )

        case .trailing:
            // Bare arc from (0, 0) to (W, W).
            p.move(to: CGPoint(x: 0, y: 0))
            p.addCurve(
                to: CGPoint(x: W, y: W),
                control1: CGPoint(x: 0, y: c),
                control2: CGPoint(x: W - c, y: W)
            )
        }
        return p
    }
}
```

- [ ] **Step 3.3: Build + confirm no stray references**

```bash
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' 2>&1 | tail -5
rg -n "spotFill|role: \.fill|Role" Sources/Workspace/UI/ || echo "clean"
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/WorkspaceTabBarLayoutTests 2>&1 | tail -10
```

Expected: build succeeds; `rg` prints `clean` (no remaining `spotFill` / `.fill` role / `Role` references); tests still pass (no API they use has changed).

- [ ] **Step 3.4: Visual check (manual)**

Build & launch as in Step 1.3. Expected: the active spot area is transparent (same translucent backdrop as the pane card), bounded only by the 0.5pt outline and skirt arcs at 0.10 white. Known transient state, fixed in the very next task: the card's top hairline still runs full-width and crosses the now-transparent spot — that is exactly the defect P2.3 removes in Task 4.

- [ ] **Step 3.5: Commit**

```bash
git add Sources/Workspace/UI/WorkspaceTabBarSpot.swift Sources/Workspace/UI/WorkspaceTabBarSkirt.swift
git commit -m "feat(tab-chrome): stroke-only spot and skirts at 0.10 outline opacity

P2.1: spot body + skirt lens fills removed (one-surface model, approved
mockup spot-fill-options option 1); TabSkirt's Role enum deleted. P2.2:
outline opacity 0.04 -> 0.10 as the starting point; final value pending
owner sign-off (smoke item 12 gate)."
```

---

## Task 4: `PaneCardOutline` + the pane card's animated hairline gap (P2.3, P2.9, P2.4 consumer, border-opacity half of P2.8)

**Files:**
- Create: `Sources/Workspace/UI/PaneCardOutline.swift`
- Create: `Tests/WorkspaceTests/PaneCardOutlineTests.swift`
- Modify: `Sources/App/ContentView.swift`

This task also deletes `paneCardBorderOpacity` (its last two callers are the overlays being replaced) and thereby lands the "unify to 0.04" half of P2.8.

- [ ] **Step 4.1: Write the failing tests**

Create `Tests/WorkspaceTests/PaneCardOutlineTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import XCTest
import SwiftUI
@testable import Nusto

final class PaneCardOutlineTests: XCTestCase {

    // MARK: - ContentView.cardGapRect (P2.3, P2.4, P2.10)

    func testCardGapRect_noSpot_returnsNil() {
        XCTAssertNil(ContentView.cardGapRect(
            spotFrame: nil, activeIndex: 0, tabCount: 1,
            containerWidth: 800, scrollOffset: 0
        ))
    }

    func testCardGapRect_firstTab_extendsOnlyTrailing() {
        // Spot [0, 180]; first of 3 → no leading skirt, trailing skirt 14.
        let gap = ContentView.cardGapRect(
            spotFrame: CGRect(x: 0, y: 1, width: 180, height: 31),
            activeIndex: 0, tabCount: 3, containerWidth: 800, scrollOffset: 0
        )
        XCTAssertEqual(gap?.minX ?? -1, 0, accuracy: 0.01)
        XCTAssertEqual(gap?.width ?? -1, 194, accuracy: 0.01)
    }

    func testCardGapRect_middleTab_extendsBothSidesBySkirtRadius() {
        // Spot [180, 360] → gap [166, 374].
        let gap = ContentView.cardGapRect(
            spotFrame: CGRect(x: 180, y: 1, width: 180, height: 31),
            activeIndex: 1, tabCount: 3, containerWidth: 800, scrollOffset: 0
        )
        XCTAssertEqual(gap?.minX ?? -1, 166, accuracy: 0.01)
        XCTAssertEqual(gap?.width ?? -1, 208, accuracy: 0.01)
    }

    func testCardGapRect_lastTab_extendsOnlyLeading() {
        // Spot [360, 540]; last of 3 → leading 14, no trailing extension.
        let gap = ContentView.cardGapRect(
            spotFrame: CGRect(x: 360, y: 1, width: 180, height: 31),
            activeIndex: 2, tabCount: 3, containerWidth: 800, scrollOffset: 0
        )
        XCTAssertEqual(gap?.minX ?? -1, 346, accuracy: 0.01)
        XCTAssertEqual(gap?.maxX ?? -1, 540, accuracy: 0.01)
    }

    func testCardGapRect_galleryScroll_translatesByOffset() {
        // Spot [420, 480] in scroll-content coords, offset 400, middle tab →
        // gap [420-14-400, 480+14-400] = [6, 94] in card coords.
        let gap = ContentView.cardGapRect(
            spotFrame: CGRect(x: 420, y: 1, width: 60, height: 31),
            activeIndex: 7, tabCount: 10, containerWidth: 556, scrollOffset: 400
        )
        XCTAssertEqual(gap?.minX ?? -1, 6, accuracy: 0.01)
        XCTAssertEqual(gap?.maxX ?? -1, 94, accuracy: 0.01)
    }

    func testCardGapRect_galleryScroll_clampsToCardBounds() {
        // First tab, spot [0, 60] in content coords, offset 30 →
        // [0-0-30, 60+14-30] = [-30, 44] clamped to [0, 44].
        let gap = ContentView.cardGapRect(
            spotFrame: CGRect(x: 0, y: 1, width: 60, height: 31),
            activeIndex: 0, tabCount: 10, containerWidth: 556, scrollOffset: 30
        )
        XCTAssertEqual(gap?.minX ?? -1, 0, accuracy: 0.01)
        XCTAssertEqual(gap?.maxX ?? -1, 44, accuracy: 0.01)
    }

    func testCardGapRect_activeTabFullyScrolledOut_returnsNil() {
        // Spot [420, 480], offset 600 → entirely left of the card → no gap
        // (the hairline runs full-width; the spot isn't visible anyway).
        XCTAssertNil(ContentView.cardGapRect(
            spotFrame: CGRect(x: 420, y: 1, width: 60, height: 31),
            activeIndex: 7, tabCount: 10, containerWidth: 556, scrollOffset: 600
        ))
    }

    // MARK: - PaneCardOutline shape (P2.3, P2.9)

    func testAnimatableData_roundTripsGap() {
        var shape = PaneCardOutline(cornerRadius: 12, gapRect: CGRect(x: 100, y: 0, width: 200, height: 0))
        XCTAssertEqual(shape.animatableData.first, 100, accuracy: 0.01)
        XCTAssertEqual(shape.animatableData.second, 200, accuracy: 0.01)
        shape.animatableData = AnimatablePair(150, 220)
        XCTAssertEqual(shape.gapX, 150, accuracy: 0.01)
        XCTAssertEqual(shape.gapWidth, 220, accuracy: 0.01)
    }

    func testPath_withoutGap_coversFullTopEdge() {
        let shape = PaneCardOutline(cornerRadius: 12, gapRect: nil)
        let path = shape.path(in: CGRect(x: 0, y: 0, width: 400, height: 300))
        let stroked = path.cgPath.copy(
            strokingWithWidth: 1, lineCap: .butt, lineJoin: .miter,
            miterLimit: 1, transform: .identity
        )
        XCTAssertTrue(stroked.contains(CGPoint(x: 200, y: 0.25)))
    }

    func testPath_withGap_omitsTopEdgeUnderSpot() {
        let shape = PaneCardOutline(cornerRadius: 12, gapRect: CGRect(x: 100, y: 0, width: 200, height: 0))
        let path = shape.path(in: CGRect(x: 0, y: 0, width: 400, height: 300))
        let stroked = path.cgPath.copy(
            strokingWithWidth: 1, lineCap: .butt, lineJoin: .miter,
            miterLimit: 1, transform: .identity
        )
        XCTAssertFalse(stroked.contains(CGPoint(x: 200, y: 0.25)))  // inside the gap
        XCTAssertTrue(stroked.contains(CGPoint(x: 50, y: 0.25)))    // left of the gap
        XCTAssertTrue(stroked.contains(CGPoint(x: 350, y: 0.25)))   // right of the gap
    }
}
```

Regenerate the project (new files) and run:

```bash
scripts/regenerate-xcodeproj.sh
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/PaneCardOutlineTests 2>&1 | tail -15
```

Expected: **compile failure** (`ContentView.cardGapRect`, `PaneCardOutline` do not exist) — that is the red state.

- [ ] **Step 4.2: Create `Sources/Workspace/UI/PaneCardOutline.swift`**

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

import SwiftUI

/// Open-perimeter outline for the pane card, following the TabSpotOutline
/// idiom: one open `Path` covering the whole rounded-rect perimeter EXCEPT
/// a gap in the top edge under the active spot (P2.3). The gap removes the
/// stroke overlap directly under the (now unfilled) spot so spot outline +
/// skirt arcs + card hairline read as one continuous 0.5pt line.
///
/// The gap rect is prepared by the caller (`ContentView.cardGapRect`):
/// already extended by the skirt radius on each skirted side and translated
/// by the tab strip's scroll offset in gallery mode. This shape only knows
/// how to draw around it.
///
/// Stroke this with `.stroke(...)` at 0.5pt (NOT `.strokeBorder` — the path
/// is open). The path insets itself by 0.25pt so the centered stroke lands
/// fully inside the card bounds, matching the old strokeBorder appearance.
///
/// `animatableData` interpolates `gapX`/`gapWidth` so the gap slides with
/// the spot during the 0.18s `activeTabId` animation instead of
/// teleporting (P2.9).
struct PaneCardOutline: Shape {
    /// Corner radius applied to all four corners — matches the pane card's
    /// clip shape (both top corners stay 12pt in both chrome modes, P2.6).
    var cornerRadius: CGFloat
    /// Leading edge of the top-hairline gap, in card coordinates.
    /// Ignored when `hasGap` is false. Animated via `animatableData`.
    var gapX: CGFloat
    /// Width of the top-hairline gap. Ignored when `hasGap` is false.
    var gapWidth: CGFloat
    /// Whether the top hairline yields a gap under the active spot.
    var hasGap: Bool

    init(cornerRadius: CGFloat, gapRect: CGRect?) {
        self.cornerRadius = cornerRadius
        self.gapX = gapRect?.minX ?? 0
        self.gapWidth = gapRect?.width ?? 0
        self.hasGap = gapRect != nil
    }

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(gapX, gapWidth) }
        set { gapX = newValue.first; gapWidth = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        // Half the 0.5pt stroke, so the centered .stroke stays in bounds.
        let r = rect.insetBy(dx: 0.25, dy: 0.25)
        let c = min(cornerRadius, r.width / 2, r.height / 2)
        // Clamp the gap to the straight part of the top edge so the corner
        // arcs are never swallowed. If the clamped ends cross (degenerate
        // input), the tiny overdraw is a same-colour 0.5pt stroke — invisible.
        let g0 = max(gapX, r.minX + c)
        let g1 = max(min(gapX + gapWidth, r.maxX - c), r.minX + c)

        var p = Path()
        // With a gap: start at the gap's trailing edge, end at its leading
        // edge — one open path covering the perimeter minus the gap.
        // Without a gap: start/end at the TL corner's top-edge endpoint, so
        // the perimeter is visually complete without closeSubpath.
        p.move(to: CGPoint(x: hasGap ? g1 : r.minX + c, y: r.minY))
        // Top edge (right segment when gapped)
        p.addLine(to: CGPoint(x: r.maxX - c, y: r.minY))
        // Top-right corner (centre at (maxX - c, minY + c))
        p.addArc(
            center: CGPoint(x: r.maxX - c, y: r.minY + c),
            radius: c,
            startAngle: .degrees(270),
            endAngle: .degrees(0),
            clockwise: false
        )
        // Right edge
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c))
        // Bottom-right corner
        p.addArc(
            center: CGPoint(x: r.maxX - c, y: r.maxY - c),
            radius: c,
            startAngle: .degrees(0),
            endAngle: .degrees(90),
            clockwise: false
        )
        // Bottom edge
        p.addLine(to: CGPoint(x: r.minX + c, y: r.maxY))
        // Bottom-left corner
        p.addArc(
            center: CGPoint(x: r.minX + c, y: r.maxY - c),
            radius: c,
            startAngle: .degrees(90),
            endAngle: .degrees(180),
            clockwise: false
        )
        // Left edge
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + c))
        // Top-left corner — ends at (r.minX + c, r.minY)
        p.addArc(
            center: CGPoint(x: r.minX + c, y: r.minY + c),
            radius: c,
            startAngle: .degrees(180),
            endAngle: .degrees(270),
            clockwise: false
        )
        if hasGap {
            // Top edge, left segment — stops at the gap. Open path.
            p.addLine(to: CGPoint(x: g0, y: r.minY))
        }
        return p
    }
}
```

- [ ] **Step 4.3: Add `ContentView.cardGapRect` and rewire `paneTreeContainer`**

In `Sources/App/ContentView.swift`:

(a) Add the static gap helper next to `paneCardShape` (keep `paneCardShape` as-is for now; Task 5 rewrites it):

```swift
    /// The pane card's top-hairline gap, in card coordinates (P2.3, P2.4).
    ///
    /// `spotFrame` comes from `WorkspaceTabBar.activeSpotFrame` — strip-
    /// content coordinates, which equal card coordinates when the strip
    /// doesn't scroll (the bar's width equals the card's width). The gap
    /// spans the spot extended by the skirt radius on each side where a
    /// skirt is drawn (stroke-only skirts no longer cover the hairline
    /// there), then is translated by `scrollOffset` and clamped to the card
    /// (P2.10). `nil` when there is no active spot or the active tab is
    /// scrolled fully out of view — then the hairline runs full-width.
    static func cardGapRect(
        spotFrame: CGRect?,
        activeIndex: Int,
        tabCount: Int,
        containerWidth: CGFloat,
        scrollOffset: CGFloat
    ) -> CGRect? {
        guard let spotFrame else { return nil }
        let skirt = WorkspaceTabBarSpot.skirtRadius
        let lead = activeIndex > 0 ? skirt : 0
        let trail = activeIndex < tabCount - 1 ? skirt : 0
        let lo = max(spotFrame.minX - lead - scrollOffset, 0)
        let hi = min(spotFrame.maxX + trail - scrollOffset, containerWidth)
        guard hi > lo else { return nil }
        return CGRect(x: lo, y: 0, width: hi - lo, height: 0)
    }
```

(b) Replace the whole `paneTreeContainer` function (currently `ContentView.swift:259-321`) with:

```swift
    @ViewBuilder
    private func paneTreeContainer(workspace ws: Workspace) -> some View {
        let chromeMode: WorkspaceChromeMode = sidebar.isPinned ? .pinned : .floating
        GeometryReader { containerGeo in
            let containerWidth = containerGeo.size.width
            let activeIdx = ws.tabs.firstIndex(where: { $0.id == ws.activeTabId })
            let gapRect = Self.cardGapRect(
                spotFrame: WorkspaceTabBar.activeSpotFrame(
                    containerWidth: containerWidth,
                    tabCount: ws.tabs.count,
                    activeIndex: activeIdx
                ),
                activeIndex: activeIdx ?? 0,
                tabCount: ws.tabs.count,
                containerWidth: containerWidth,
                scrollOffset: 0  // gallery-mode tracking wired in Task 6 (P2.10)
            )
            VStack(spacing: 0) {
                WorkspaceTabBar(
                    workspace: ws,
                    mode: chromeMode,
                    aiRegistry: PaneAIRegistry.shared,
                    onSelectTab:  { id in appModel.workspaces.activateTab(tabId: id, in: ws.id) },
                    onCloseTab:   { id in appModel.requestCloseTab(tabId: id, in: ws.id) },
                    onNewTab:     { _ = appModel.workspaces.createTab(in: ws.id, name: WorkspaceTabBar.defaultTabName(for: ws)) },
                    onRenameTab:  { id, newName in try? appModel.workspaces.renameTab(tabId: id, in: ws.id, to: newName) }
                )

                // Plan 3 §A.9: an empty workspace renders the EmptyWorkspaceView
                // instead of the (stale) pane tree. The CTA posts .nustoNewPane,
                // which AppModel routes to splitFocusedRight — `paneTree.split-
                // Right` reseeds the empty tree with the new pane (see
                // PaneTree.reseedRoot).
                Group {
                    if ws.activeTab?.paneTree.isEmpty ?? true {
                        EmptyWorkspaceView(onNewPane: {
                            appModel.workspaces.reseedEmptyTree(in: ws.id)
                        })
                    } else {
                        PaneTreeView(
                            root: ws.activeTab!.paneTree.root,
                            focusedPaneId: ws.activeTab?.paneTree.focusedPaneId,
                            reduceMotion: appModel.settings.appearance.reduceMotion,
                            onPaneFocus: { paneId in
                                appModel.workspaces.focusPane(paneId, in: ws.id)
                            },
                            onTerminalReady: { pane, view in
                                appModel.remote.sessionRegistry.upsertTerminal(
                                    RemoteTerminalHandle.live(
                                        paneId: pane.id,
                                        title: pane.title,
                                        workspaceName: ws.name,
                                        view: view
                                    )
                                )
                            },
                            onRestart: { paneId in appModel.restartPane(paneId: paneId) },
                            onClose: { paneId in appModel.closePaneCascading(paneId: paneId) },
                            onCommandClickURL: { paneId, url in
                                appModel.workspaces.spawnBrowserPane(near: paneId, url: url.absoluteString)
                            },
                            onSplitRatioChanged: { splitId, ratio in
                                appModel.workspaces.setSplitRatio(in: ws.id, splitId: splitId, to: ratio)
                                appModel.saveState()
                            }
                        )
                    }
                }
                // No fill — share the window's translucent backdrop directly, same as
                // the pinned sidebar (see SidebarShell.sidebarBackground). The outline's
                // top hairline yields a gap under the active spot (extended over the
                // skirt arcs) so spot + card read as one surface (P2.3). The gap slides
                // with the spot during the 0.18s animation via PaneCardOutline's
                // animatableData (P2.9). Border opacity is 0.04 in both modes (P2.8).
                .clipShape(paneCardShape(workspace: ws, mode: chromeMode))
                .overlay(
                    PaneCardOutline(cornerRadius: Self.surfaceCorner, gapRect: gapRect)
                        .stroke(Color.white.opacity(0.04), lineWidth: 0.5)
                )
            }
            .animation(WorkspaceTabBarAnimation.standard, value: ws.activeTabId)
            .animation(WorkspaceTabBarAnimation.standard, value: ws.tabs.count)
        }
    }
```

What changed vs. the old code (for the commit message, do not paste into the file):
- Root is now a `GeometryReader` supplying `containerWidth` (the bar's width equals the card's width — same VStack, no intermediate padding). Layout is preserved: both `EmptyWorkspaceView` and `PaneTreeView` expand to fill, and the container sits in a `maxWidth/maxHeight: .infinity` ZStack frame.
- The per-branch `clipShape`/`overlay` pairs collapse into one shared `clipShape` + `PaneCardOutline` overlay on the `Group`. The clip still uses the existing `paneCardShape(workspace:mode:)` (Task 5 simplifies it).
- The overlay is stroked at a unified `0.04` in both modes (P2.8 half 1).

(c) Delete the now-unused `paneCardBorderOpacity` function **and its doc comment** (`ContentView.swift:355-364`, the stale 80pt rationale of P2.8's `:358-361`):

```swift
    // DELETE this whole block:
    /// Border opacity for the pane card stroke.
    ///
    /// In floating mode the tab strip is offset 80pt from the leading edge,
    /// leaving that region without a tab above for contrast. A slightly higher
    /// opacity (0.06 vs 0.04) makes the top hairline readable across the full
    /// window width — the traffic lights float above it, undisturbed.
    /// Pinned mode keeps the subtle 0.04 value (sidebar provides the contrast).
    private func paneCardBorderOpacity(mode: WorkspaceChromeMode) -> Double {
        mode == .floating ? 0.06 : 0.04
    }
```

- [ ] **Step 4.4: Regenerate, build, test**

```bash
scripts/regenerate-xcodeproj.sh
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' 2>&1 | tail -5
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/PaneCardOutlineTests 2>&1 | tail -15
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/WorkspaceTabBarLayoutTests 2>&1 | tail -10
```

Expected: build succeeds; both test classes pass.

- [ ] **Step 4.5: Visual check (manual)**

Build & launch as in Step 1.3, both chrome modes:
1. The card's top hairline yields a gap under the active spot, including over the skirt arcs (first/middle/last tab).
2. Switch tabs a few times: the gap **slides** with the spot during the 0.18s animation (P2.9) — it must not teleport and the hairline must not cross the moving spot.
3. No doubled line anywhere along the card's top edge.

- [ ] **Step 4.6: Commit**

```bash
git add Sources/Workspace/UI/PaneCardOutline.swift Sources/App/ContentView.swift Tests/WorkspaceTests/PaneCardOutlineTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "feat(tab-chrome): gapped pane-card hairline tracking the active spot

P2.3/P2.4: new PaneCardOutline shape draws the card perimeter minus a gap
spanning activeSpotFrame() extended by the skirt radius per skirted side.
P2.9: animatableData (gapX/gapWidth) slides the gap with the 0.18s spot
animation. P2.8 (half): card border opacity unified at 0.04 both modes;
paneCardBorderOpacity and its stale 80pt rationale deleted."
```

---

## Task 5: Card corners always 12/12 + stale-comment deletion (P2.6, comment half of P2.8)

**Files:**
- Modify: `Sources/App/ContentView.swift`
- Modify: `Tests/WorkspaceTests/WorkspaceTabBarLayoutTests.swift`

- [ ] **Step 5.1: Write the failing test**

Append to `Tests/WorkspaceTests/WorkspaceTabBarLayoutTests.swift`:

```swift
    // MARK: - paneCardShape (P2.6)

    func testPaneCardShape_allCornersAlways12() {
        // Both top corners stay 12pt in both chrome modes — the pinned-mode
        // corner flattening next to edge tabs was overturned (spec Deltas,
        // P2.6). The shape no longer depends on mode or active-tab position.
        let shape = ContentView.paneCardShape()
        XCTAssertEqual(shape.topLeadingRadius, 12, accuracy: 0.01)
        XCTAssertEqual(shape.topTrailingRadius, 12, accuracy: 0.01)
        XCTAssertEqual(shape.bottomLeadingRadius, 12, accuracy: 0.01)
        XCTAssertEqual(shape.bottomTrailingRadius, 12, accuracy: 0.01)
    }
```

Run:

```bash
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/WorkspaceTabBarLayoutTests/testPaneCardShape_allCornersAlways12 2>&1 | tail -10
```

Expected: **compile failure** (`ContentView.paneCardShape()` static does not exist) — the red state.

- [ ] **Step 5.2: Replace `paneCardShape` with the static 12/12 version**

In `Sources/App/ContentView.swift`, replace the whole `paneCardShape` function **including its doc comment** (currently `:323-353`, the stale per P2.8 `:323-333` block) with:

```swift
    /// The pane card's clip shape: 12pt continuous corners on all four
    /// corners, in both chrome modes and regardless of the active tab's
    /// position (P2.6 — no corner flattening anywhere; the pinned-mode
    /// flattening next to edge tabs was overturned, see spec Deltas;
    /// approved mockup `tab-flush-edge-v2.html` option A).
    static func paneCardShape() -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: Self.surfaceCorner,
            bottomLeadingRadius: Self.surfaceCorner,
            bottomTrailingRadius: Self.surfaceCorner,
            topTrailingRadius: Self.surfaceCorner,
            style: .continuous
        )
    }
```

And update its single call site (in `paneTreeContainer`, from Task 4):

```swift
                .clipShape(Self.paneCardShape())
```

- [ ] **Step 5.3: Rewrite the stale floating-insets comment (P2.8's `:208-211`)**

In `workspaceArea`, replace:

```swift
        // In floating mode the pane card extends to the window's left edge
        // (per spec) so the tab bar can place its first cell exactly 80pt
        // from window-left, flush after the traffic lights. Pinned mode
        // keeps the standard 8pt breathing room next to the sidebar.
```

with:

```swift
        // In floating mode the pane card extends to the window's left edge
        // so the tab strip's first tab sits flush with the card's leading
        // edge (P2.5 — the old 80pt traffic-light offset is gone; the strip
        // renders fully below the titlebar buttons). Pinned mode keeps the
        // standard 8pt breathing room next to the sidebar.
```

(The third stale block, `:358-361`, already went away with `paneCardBorderOpacity` in Task 4.)

- [ ] **Step 5.4: Build + run the full layout test class**

```bash
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' 2>&1 | tail -5
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/WorkspaceTabBarLayoutTests 2>&1 | tail -15
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/PaneCardOutlineTests 2>&1 | tail -10
```

Expected: all pass.

- [ ] **Step 5.5: Visual check (manual)**

Build & launch. **Pinned** mode with the first (or last) tab active: the card's top corner next to the spot now stays rounded at 12pt (previously flattened to 0). Floating mode unchanged (was already 12/12).

- [ ] **Step 5.6: Commit**

```bash
git add Sources/App/ContentView.swift Tests/WorkspaceTests/WorkspaceTabBarLayoutTests.swift
git commit -m "feat(tab-chrome): uniform 12pt card corners, stale 80pt comments removed

P2.6: paneCardShape is now static and always 12/12/12/12 in both modes
(overturns pinned-mode corner flattening, spec Deltas). P2.8 (half):
deleted the two remaining stale comment blocks referencing the 80pt
floating offset."
```

---

## Task 6: Gallery-scroll gap tracking via PreferenceKey (P2.10)

**Files:**
- Modify: `Sources/Workspace/UI/WorkspaceTabBar.swift` (preference emission + key)
- Modify: `Sources/App/ContentView.swift` (`@State`, `onPreferenceChange`, real `scrollOffset`)

Skipping the gap in gallery mode is not an option: the full-width hairline would cross the transparent spot — the exact defect P2.3 removed (spec review finding).

- [ ] **Step 6.1: Add the PreferenceKey and scroll-offset emission to `WorkspaceTabBar`**

(a) Add the coordinate-space constant to the constants block in `Sources/Workspace/UI/WorkspaceTabBar.swift`:

```swift
    /// Coordinate-space name of the gallery-mode ScrollView, used to sample
    /// the strip's horizontal scroll offset (P2.10).
    private static let scrollCoordinateSpace = "nusto.tabStripScroll"
```

(b) Replace the gallery branch inside `content(containerWidth:)` with:

```swift
        if scrolls {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    tabZStack(perTab: perTab, spotFrame: spotFrame)
                        .background(
                            // Sample the strip's horizontal scroll offset so
                            // ContentView can translate the pane card's
                            // hairline gap (P2.10) — same PreferenceKey
                            // pattern as SidebarShell's WorkspaceScrollOffsetKey.
                            GeometryReader { geo in
                                Color.clear.preference(
                                    key: TabStripScrollOffsetKey.self,
                                    value: [workspace.id: max(0, -geo.frame(in: .named(Self.scrollCoordinateSpace)).minX)]
                                )
                            }
                        )
                }
                .coordinateSpace(name: Self.scrollCoordinateSpace)
                .onChange(of: workspace.activeTabId) { newId in
                    withAnimation(WorkspaceTabBarAnimation.standard) {
                        proxy.scrollTo(newId, anchor: .center)
                    }
                }
            }
        } else {
            tabZStack(perTab: perTab, spotFrame: spotFrame)
        }
```

(c) Append the key at the bottom of `WorkspaceTabBar.swift` (file scope, after the `WorkspaceTabBarCell` struct):

```swift
/// Horizontal scroll offsets of gallery-mode tab strips, keyed by workspace
/// id (one tab bar is mounted per workspace, so the values are merged into
/// a dictionary rather than last-write-wins). Written from a hidden
/// GeometryReader inside each strip's ScrollView; consumed by ContentView
/// to translate the pane card's hairline gap (P2.10). Entries for closed
/// workspaces linger harmlessly — lookups are by live workspace id only.
struct TabStripScrollOffsetKey: PreferenceKey {
    static let defaultValue: [UUID: CGFloat] = [:]
    static func reduce(value: inout [UUID: CGFloat], nextValue: () -> [UUID: CGFloat]) {
        value.merge(nextValue()) { _, new in new }
    }
}
```

- [ ] **Step 6.2: Consume the offset in `ContentView`**

(a) Add the `@State` near the other `@State` declarations at the top of `ContentView`:

```swift
    /// Horizontal scroll offsets of gallery-mode tab strips, keyed by
    /// workspace id. Drives the pane card's hairline-gap translation (P2.10).
    @State private var tabStripScrollOffsets: [UUID: CGFloat] = [:]
```

(b) Attach the preference listener to the workspace `ZStack` inside `workspaceArea` (ancestor of every tab bar):

```swift
            ZStack {
                ForEach(appModel.workspaces.workspaces) { ws in
                    paneTreeContainer(workspace: ws)
                        .opacity(ws.id == appModel.workspaces.activeId ? 1 : 0)
                        .allowsHitTesting(ws.id == appModel.workspaces.activeId)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onPreferenceChange(TabStripScrollOffsetKey.self) { tabStripScrollOffsets = $0 }
```

(c) In `paneTreeContainer`, replace the `scrollOffset: 0  // gallery-mode tracking wired in Task 6 (P2.10)` placeholder line and its `gapRect` computation with:

```swift
            // In gallery-scroll mode the strip's content is wider than the
            // card: translate the gap by the strip's scroll offset and clamp
            // it to the card (P2.10). A stale offset is ignored once the
            // strip fits without scrolling again (window resized wider).
            let stripAvailable = max(0, containerWidth - WorkspaceTabBar.plusButtonWidth - WorkspaceTabBar.trailingSpacerMinLength)
            let scrollOffset = WorkspaceTabBar.needsGalleryScroll(availableWidth: stripAvailable, tabCount: ws.tabs.count)
                ? (tabStripScrollOffsets[ws.id] ?? 0)
                : 0
            let gapRect = Self.cardGapRect(
                spotFrame: WorkspaceTabBar.activeSpotFrame(
                    containerWidth: containerWidth,
                    tabCount: ws.tabs.count,
                    activeIndex: activeIdx
                ),
                activeIndex: activeIdx ?? 0,
                tabCount: ws.tabs.count,
                containerWidth: containerWidth,
                scrollOffset: scrollOffset
            )
```

- [ ] **Step 6.3: Build + full test suite of the touched classes**

```bash
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' 2>&1 | tail -5
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/WorkspaceTabBarLayoutTests 2>&1 | tail -10
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' -only-testing:nustoTests/PaneCardOutlineTests 2>&1 | tail -10
```

Expected: build succeeds; all pass (the gallery translation/clamping logic itself is already covered by `cardGapRect` tests from Task 4 — this task is wiring).

- [ ] **Step 6.4: Visual check (manual, gallery mode)**

Build & launch. Open 8–10 tabs so the strip scrolls (narrow the window if needed):
1. Drag-scroll the strip horizontally: the hairline gap tracks the active spot in real time and clamps at the card edges when the spot is half-scrolled off.
2. Scroll until the active tab is fully out of view: the hairline runs the full card width (no orphan gap).
3. Switch to a tab that is scrolled off — the strip auto-centers it (existing behaviour) and the gap lands under it.
4. Widen the window until the strip no longer scrolls: gap stays correct (stale offset ignored).

- [ ] **Step 6.5: Commit**

```bash
git add Sources/Workspace/UI/WorkspaceTabBar.swift Sources/App/ContentView.swift
git commit -m "feat(tab-chrome): track tab-strip scroll offset for the card hairline gap

P2.10: gallery-mode scroll offset reported via TabStripScrollOffsetKey
([UUID: CGFloat] PreferenceKey, SidebarShell pattern, keyed by workspace
id); ContentView translates the gap, clamps it to the card, and omits it
when the active tab is scrolled fully out of view."
```

---

## Task 7: Rewrite smoke-test items 12 and 13 (P2.11)

**Files:**
- Modify: `docs/smoke-test.md`

Current item 13 asserts the 80pt offset and a full-width hairline — both are wrong after P2.5/P2.3, so both items are rewritten per the spec's Testing section. Item 12 additionally carries the P2.2 owner-sign-off acceptance gate for the outline opacity.

- [ ] **Step 7.1: Replace items 12 and 13**

In `docs/smoke-test.md` (currently lines 33-34), replace:

```markdown
12. **Visual continuity** (after the polish round): the active tab's spot + skirts + the pane card top edge should form one unbroken 0.5 pt outline (rgba(255,255,255,0.04)). No doubled lines at the arc joints, no cyan rim leaking past the spot's rounded corners.
13. **Floating mode**: hide the sidebar (or switch the chrome mode toggle). Expect the pane card top hairline to extend across the entire window — visible even in the 80 pt region under the traffic lights. The active tab still appears 80 pt from the window's left edge.
```

with:

```markdown
12. **One-surface chrome**: the active tab's spot + skirt outlines and the pane card's gapped top hairline read as one visually continuous 0.5 pt line; the hairline yields under the active spot, including over the skirt arcs. The spot area is unfilled and shows the same translucent backdrop as the pane card; no doubled lines at the arc joints; no cyan rim leaking past the spot's rounded corners. Switch tabs a few times — the hairline gap slides with the spot during the 0.18 s animation instead of jumping. **Acceptance gate (owner sign-off):** the spot/skirt stroke opacity (shipped at white 0.10 in `WorkspaceTabBarSpot`) is confirmed visually by the owner; if it is tuned, the constant matches the signed-off value before merge.
13. **Floating mode**: hide the sidebar (or switch the chrome mode toggle). Expect the first tab flush against the pane card's left edge with its rounded corners kept, and the tab strip fully below the traffic-light buttons. The pane card top hairline runs the full width except the gap under the active spot. With many tabs open (gallery scroll), scroll the strip horizontally — the gap tracks the active spot, clamps at the card edges, and the hairline runs full-width again once the active tab is scrolled fully out of view.
```

- [ ] **Step 7.2: Commit**

```bash
git add docs/smoke-test.md
git commit -m "docs(tab-chrome): rewrite smoke items 12/13 for one-surface chrome

P2.11: item 12 asserts the gapped hairline + unfilled spot + sliding gap +
the P2.2 owner sign-off gate for the outline opacity; item 13 asserts the
flush-left strip below the traffic lights and gallery-mode gap tracking
(old 80pt/full-width-hairline assertions were wrong after P2.5/P2.3)."
```

---

## Task 8: Full verification

- [ ] **Step 8.1: Clean build + full test suite**

```bash
xcodebuild build -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' 2>&1 | tail -5
xcodebuild test -project nusto.xcodeproj -scheme nusto -destination 'platform=macOS' 2>&1 | tail -30
```

Expected: `** BUILD SUCCEEDED **`, `** TEST SUCCEEDED **` — no regressions anywhere in `nustoTests`.

- [ ] **Step 8.2: Manual smoke pass**

Run smoke-test items 9, 10, 12, 13 from `docs/smoke-test.md` (⌘N hints, gallery scroll, the two rewritten items) plus a quick regression look at item 3 (split + switch tabs). Confirm the owner-sign-off gate in item 12 is scheduled with the owner before merge.

- [ ] **Step 8.3: Diff review**

```bash
git log --oneline master..HEAD 2>/dev/null || git log --oneline -8
git diff --stat $(git merge-base HEAD master 2>/dev/null || echo HEAD~7)..HEAD -- Sources Tests docs
```

Expected: seven commits (Tasks 1–7), touching exactly the files listed in File Structure — no `Sidebar/*`, no `WorkspaceController.swift`, no `WorkspaceTabBarAnimation.swift`, no `TabSpotOutline.swift`.

---

## Spec coverage map

| Spec item | Where it lands |
|---|---|
| P2.1 spot/skirts stroke-only | Task 3 (Steps 3.1–3.2) |
| P2.2 outline opacity 0.10 start, owner sign-off gate | Task 3 (Step 3.1 constant) + Task 7 (item 12 gate) |
| P2.3 gapped top hairline via `PaneCardOutline` | Task 4 (Steps 4.2–4.3) |
| P2.4 `activeSpotFrame` single geometry source; skirt-radius extension | Task 2 (Steps 2.2–2.3) + Task 4 (`cardGapRect`) |
| P2.5 `floatingLeadingInset` 80 → 0, verify-then-commit; ≤4pt pad contingency | Task 1 (Steps 1.1–1.6) |
| P2.6 top corners always 12/12 both modes (overturns pinned flattening) | Task 5 (Steps 5.1–5.2) |
| P2.7 skirt rule unified `!= 0` / `!= lastIdx` | Task 2 (Steps 2.1–2.3) |
| P2.8 border opacity unified 0.04; delete stale comments `:208-211`, `:323-333`, `:358-361` | Task 4 (Step 4.3c: `:358-361` + function) + Task 5 (Steps 5.2–5.3) |
| P2.9 `animatableData` gap slide with 0.18s spot animation | Task 4 (Step 4.2 + overlay animation context in 4.3b) |
| P2.10 gallery scroll-offset tracking, clamp, omit-when-invisible | Task 6 + `cardGapRect` tests (Task 4) |
| P2.11 smoke items 12/13 rewritten | Task 7 |

## Open questions carried into implementation (spec section "Open questions")

- Final spot/skirt stroke opacity (starts 0.10) — owner sign-off, smoke item 12 gate. Only the P2-relevant questions apply; `opacity(0)` vs `.hidden()` and seam-brightness matching are P3/visual-tuning follow-ups, the brightness-step question is resolved together with the opacity sign-off in smoke item 12.
- ≤4pt first-tab pad — resolved in Task 1 Step 1.4/1.5 (expected: no pad).
