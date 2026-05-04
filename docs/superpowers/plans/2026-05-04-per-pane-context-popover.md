# Per-pane context popover Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fix codex sidebar/footer not appearing, delete the global EXPANDBAR + ⌘⇧C + ForegroundProcessDetector, move context inventory UI into a per-pane SwiftUI popover anchored at PaneFooterBar's CTX segment, and add a Codex rollout transcript scanner so codex panes get a real CTX bar.

**Architecture:** Bug fix walks PTY foreground PID's children one level when the top PID's basename isn't recognized (handles node/bun/python wrappers). The per-pane popover replaces the global `BottomDrawerShell` — same `ContextInventoryStore` data, just rendered in a SwiftUI `.popover` anchored at each pane's CTX segment. A new `CodexRolloutScanner` mirrors `ClaudeTranscriptScanner`, parsing `~/.codex/sessions/rollout-*.jsonl` token_count events and feeding the same per-pane stores via cwd matching.

**Tech Stack:** Swift 5.10 + SwiftUI/AppKit, XCTest, FSEventStream, libproc (`proc_listpids`/`proc_pidpath`/`proc_pidinfo`), JSONSerialization, xcodegen for project regen.

**Spec:** `docs/superpowers/specs/2026-05-04-per-pane-context-popover-design.md`

---

## Verification commands (used throughout)

| Purpose | Command |
| --- | --- |
| Regenerate xcodeproj after add/remove/move files | `cd /Users/quying/work/gitlab/nusto && xcodegen generate` |
| Build the app | `xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 \| tail -40` |
| Run tests | `xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' test 2>&1 \| tail -40` |
| Run a single test class | `xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/<TestClass> test 2>&1 \| tail -30` |

If `xcodebuild` succeeds the last 4 lines contain `** BUILD SUCCEEDED **` (or `** TEST SUCCEEDED **`). Otherwise the failing file:line will be in the output.

---

## Task 1: Move `CategoryList` + `EvictSuggestPanel` to new directory

**Files:**
- Move: `Sources/Drawer/DrawerExpanded/CategoryList.swift` → `Sources/Pane/ContextPopover/CategoryList.swift`
- Move: `Sources/Drawer/DrawerExpanded/EvictSuggestPanel.swift` → `Sources/Pane/ContextPopover/EvictSuggestPanel.swift`
- Modify: `project.yml:35` (add `- path: Sources/Pane/ContextPopover` to the `nusto` target sources)

Both files stay in the same Swift module (`nusto`), so callers like `ExpandedDrawerView` continue to find them — this task is purely a relocation.

- [ ] **Step 1: Create the new directory and move both files via `git mv`**

```bash
cd /Users/quying/work/gitlab/nusto
mkdir -p Sources/Pane/ContextPopover
git mv Sources/Drawer/DrawerExpanded/CategoryList.swift Sources/Pane/ContextPopover/CategoryList.swift
git mv Sources/Drawer/DrawerExpanded/EvictSuggestPanel.swift Sources/Pane/ContextPopover/EvictSuggestPanel.swift
```

- [ ] **Step 2: Add the new directory to `project.yml`'s sources list**

Open `project.yml`, find the `targets.nusto.sources:` block (around line 18). Insert this new entry immediately after the existing `- path: Sources/Pane` line:

```yaml
      - path: Sources/Pane/ContextPopover
```

(xcodegen scans the listed paths; the new directory must be enumerated for `pbxproj` to pick up the moved files.)

- [ ] **Step 3: Regenerate xcodeproj**

```bash
cd /Users/quying/work/gitlab/nusto && xcodegen generate
```

Expected last line: `Created project at /Users/quying/work/gitlab/nusto/nusto.xcodeproj` (no warnings). xcodegen is idempotent.

- [ ] **Step 4: Build to confirm both moves compile**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 | tail -8
```

Expected: `** BUILD SUCCEEDED **`. If any file says "cannot find type 'CategoryList' in scope", the move broke the module — restore via `git checkout` and re-investigate.

- [ ] **Step 5: Commit**

```bash
cd /Users/quying/work/gitlab/nusto
git add Sources/Pane/ContextPopover Sources/Drawer/DrawerExpanded project.yml nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
refactor(context): relocate CategoryList + EvictSuggestPanel to per-pane home

Move two views from Drawer/DrawerExpanded to Pane/ContextPopover ahead of
the popover migration. Same module, no behavior change yet.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 2: `ProcUtils.childPIDs(of:)` helper + test

**Files:**
- Modify: `Sources/Terminal/ProcUtils.swift` (append new static method)
- Test: `Tests/ContextTests/ProcUtilsTests.swift` (new file)
- Modify: `project.yml` if `Sources/Terminal` not already a tests source (it isn't — but the helper test file goes under `Tests/ContextTests/` which is already covered)

- [ ] **Step 1: Write the failing test**

Create `Tests/ContextTests/ProcUtilsTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import nusto

final class ProcUtilsTests: XCTestCase {
    /// `launchd` (PID 1) on macOS always has children. The exact set varies,
    /// but it must be non-empty on a running system.
    func testChildPIDs_launchd_isNonEmpty() {
        let kids = ProcUtils.childPIDs(of: 1)
        XCTAssertFalse(kids.isEmpty, "launchd should have at least one child")
    }

    /// PID 0 is reserved (kernel) and never has reported children.
    /// We just check the helper doesn't crash.
    func testChildPIDs_zero_doesNotCrash() {
        _ = ProcUtils.childPIDs(of: 0)
    }

    /// Bogus negative PID — buffer probe should return zero count.
    func testChildPIDs_invalidPID_returnsEmpty() {
        let kids = ProcUtils.childPIDs(of: -1)
        XCTAssertTrue(kids.isEmpty)
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

```bash
cd /Users/quying/work/gitlab/nusto && xcodegen generate
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/ProcUtilsTests test 2>&1 | tail -20
```

Expected: compile error `Type 'ProcUtils' has no member 'childPIDs'`.

- [ ] **Step 3: Implement the helper**

Append to `Sources/Terminal/ProcUtils.swift` (inside the `enum ProcUtils { ... }` block, after `processCwd`):

```swift
    /// Direct children of `pid` (one level only). Used by the AI poller's
    /// fallback path — when a pane's foreground process is `node`/`bun`/etc.
    /// (a wrapper script that spawned the real AI binary), we walk one
    /// level of children to find e.g. the actual `codex` binary.
    ///
    /// `proc_listpids(PROC_PPID_ONLY, pid, ...)` is documented in
    /// `<libproc.h>`; it returns the byte count of pids written, or 0
    /// if the parent has no children or the syscall failed.
    static func childPIDs(of pid: Int32) -> [Int32] {
        // Probe — pass nil/0 to ask for the total byte count.
        let probe = proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(pid), nil, 0)
        guard probe > 0 else { return [] }
        let stride = MemoryLayout<Int32>.stride
        let cap = Int(probe) / stride + 8 // +8 slack so concurrent fork doesn't truncate
        var buf = [Int32](repeating: 0, count: cap)
        let written = buf.withUnsafeMutableBufferPointer { ptr -> Int32 in
            proc_listpids(
                UInt32(PROC_PPID_ONLY),
                UInt32(pid),
                ptr.baseAddress,
                Int32(buf.count * stride)
            )
        }
        guard written > 0 else { return [] }
        let n = max(0, Int(written) / stride)
        return Array(buf.prefix(n)).filter { $0 > 0 }
    }
```

- [ ] **Step 4: Run the test to verify it passes**

```bash
cd /Users/quying/work/gitlab/nusto
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/ProcUtilsTests test 2>&1 | tail -15
```

Expected: `** TEST SUCCEEDED **` and three `Test Case '-[nusto.ProcUtilsTests …]' passed`.

- [ ] **Step 5: Commit**

```bash
cd /Users/quying/work/gitlab/nusto
git add Sources/Terminal/ProcUtils.swift Tests/ContextTests/ProcUtilsTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
feat(procutils): childPIDs(of:) helper via proc_listpids

One-level children enumeration. Used by the upcoming PaneAIPoller fix
that detects AI binaries hiding behind a node/bun/python wrapper.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 3: Fix `PaneAIPoller` codex detection (walk children once)

**Files:**
- Modify: `Sources/Sidebar/PaneAIPoller.swift:72-84` (`resolve(pids:)` body)

No automated test (depends on a live codex process). The validation step lives in Task 11 / smoke test.

- [ ] **Step 1: Replace `resolve(pids:)`**

Open `Sources/Sidebar/PaneAIPoller.swift`. Replace the existing `private func resolve(pids:)` body with:

```swift
    private func resolve(pids: [UUID: Int32]) {
        var kinds: [UUID: AIKind] = [:]
        var cwds: [UUID: String] = [:]
        for (paneId, pid) in pids {
            let topName = ProcUtils.processName(pid: pid)
            if let kind = AIKind.detect(executable: topName) {
                kinds[paneId] = kind
                if let cwd = ProcUtils.processCwd(pid: pid) {
                    cwds[paneId] = cwd
                }
                continue
            }
            // Wrapper case (node/bun/python/...): walk one level of children.
            // Codex installed via npm is `#!/usr/bin/env node` calling spawn()
            // on the real Rust binary; the PTY foreground PID is `node`,
            // not `codex`. Look one level deeper for the actual AI binary.
            for childPID in ProcUtils.childPIDs(of: pid) {
                let childName = ProcUtils.processName(pid: childPID)
                guard let kind = AIKind.detect(executable: childName) else { continue }
                kinds[paneId] = kind
                if let cwd = ProcUtils.processCwd(pid: childPID) {
                    cwds[paneId] = cwd
                }
                break
            }
        }
        registry.updateAll(kinds: kinds, cwds: cwds)
    }
```

- [ ] **Step 2: Build to confirm it compiles**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 | tail -8
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 3: Commit**

```bash
cd /Users/quying/work/gitlab/nusto
git add Sources/Sidebar/PaneAIPoller.swift
git commit -m "$(cat <<'EOF'
fix(sidebar): detect codex hiding behind node wrapper

PaneAIPoller now walks one level of children when the PTY foreground
PID's basename isn't recognized. npm-installed codex runs via a
node-shim that doesn't change process group, so the foreground PID
was `node` and AIKind.detect returned nil — sidebar subtitle and
PaneFooterBar both went missing for codex panes.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 4: Add `ContextCategory` cases for codex breakdowns

**Files:**
- Modify: `Sources/Context/State/ContextCategory.swift:19-41`

- [ ] **Step 1: Edit the enum + extensions**

Replace the file body of `Sources/Context/State/ContextCategory.swift` (keep header comment block) with:

```swift
import SwiftUI

enum ContextCategory: String, CaseIterable, Codable {
    case system, memory, files, turns, toolResults
    case codexInputFresh
    case codexInputCached

    var label: String {
        switch self {
        case .system: "System"
        case .memory: "Memory"
        case .files: "Files"
        case .turns: "Turns"
        case .toolResults: "Tool Results"
        case .codexInputFresh: "Input · fresh"
        case .codexInputCached: "Input · cached"
        }
    }

    var color: Color {
        switch self {
        case .system: Palette.purpleClaude
        case .memory: Palette.warning
        case .files: Palette.blueCodex
        case .turns: Palette.success
        case .toolResults: Palette.subtleText
        case .codexInputFresh: Palette.blueCodex
        case .codexInputCached: Palette.cyan.opacity(0.65)
        }
    }
}
```

- [ ] **Step 2: Build to confirm it compiles**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 | tail -8
```

Expected: `** BUILD SUCCEEDED **`. (Existing enum exhaustive switches in the codebase don't reference these cases, but if they did, the compiler would surface it here.)

- [ ] **Step 3: Commit**

```bash
cd /Users/quying/work/gitlab/nusto
git add Sources/Context/State/ContextCategory.swift
git commit -m "$(cat <<'EOF'
feat(context): add codexInputFresh / codexInputCached categories

Used by the upcoming codex rollout scanner to populate the per-pane
CategoryList for codex panes. Color choice: blueCodex for fresh,
cyan.opacity(0.65) for cached (visually parallel to existing tags).

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 5: Extend `ContextInventoryStore` with `ingestCodexUsage` + tests

**Files:**
- Modify: `Sources/Context/State/ContextInventoryStore.swift:30` and append `ingestCodexUsage` method
- Test: `Tests/ContextTests/ContextInventoryStoreTests.swift` (append new test cases)

- [ ] **Step 1: Write the failing tests**

Append at the end of `Tests/ContextTests/ContextInventoryStoreTests.swift` (inside the existing `ContextInventoryStoreTests` class, before the closing `}`):

```swift
    // MARK: - Codex ingestion

    func testIngestCodexUsage_setsTotalAndCached() {
        let s = ContextInventoryStore()
        s.ingestCodexUsage(input: 100_000, cached: 60_000, contextWindow: 258_400)
        XCTAssertEqual(s.totalTokens, 100_000)
        XCTAssertEqual(s.cachedTokens, 60_000)
        XCTAssertEqual(s.contextWindowMax, 258_400)
        XCTAssertEqual(s.fillPercent, Int(100_000.0 / 258_400.0 * 100))
    }

    func testIngestCodexUsage_populatesCodexCategoriesOnly() {
        let s = ContextInventoryStore()
        s.ingestCodexUsage(input: 100_000, cached: 60_000, contextWindow: 258_400)
        XCTAssertEqual(s.tokens(in: .codexInputFresh), 40_000)
        XCTAssertEqual(s.tokens(in: .codexInputCached), 60_000)
        XCTAssertEqual(s.tokens(in: .system), 0)
        XCTAssertEqual(s.tokens(in: .files), 0)
    }

    func testIngestCodexUsage_replacesPriorCodexItems() {
        let s = ContextInventoryStore()
        s.ingestCodexUsage(input: 100_000, cached: 60_000, contextWindow: 258_400)
        s.ingestCodexUsage(input: 130_000, cached: 90_000, contextWindow: 258_400)
        XCTAssertEqual(s.totalTokens, 130_000)
        XCTAssertEqual(s.tokens(in: .codexInputFresh), 40_000)
        XCTAssertEqual(s.tokens(in: .codexInputCached), 90_000)
        // Should not duplicate items.
        XCTAssertEqual(s.items(in: .codexInputFresh).count, 1)
        XCTAssertEqual(s.items(in: .codexInputCached).count, 1)
    }

    func testIngestCodexUsage_zeroFresh_omitsFreshItem() {
        let s = ContextInventoryStore()
        s.ingestCodexUsage(input: 50_000, cached: 50_000, contextWindow: 258_400)
        XCTAssertEqual(s.tokens(in: .codexInputFresh), 0)
        XCTAssertEqual(s.items(in: .codexInputFresh).count, 0)
    }
```

- [ ] **Step 2: Run the tests to verify they fail**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/ContextInventoryStoreTests test 2>&1 | tail -20
```

Expected: compile error `Value of type 'ContextInventoryStore' has no member 'ingestCodexUsage'`.

- [ ] **Step 3: Make `contextWindowMax` mutable + add `ingestCodexUsage`**

In `Sources/Context/State/ContextInventoryStore.swift`, change line 30:

```swift
    let contextWindowMax: Int
```

to:

```swift
    private(set) var contextWindowMax: Int
```

Then, before the closing `}` of the class (after `func ingest(_ event: StreamEvent) { ... }` ends), append:

```swift
    /// Codex-flavored ingestion. Codex rollouts publish per-turn token
    /// usage (input / cached / output / reasoning); only `input_tokens`
    /// is in the next prompt — that's the context fill. We split it into
    /// fresh vs cached as the only two category rows for codex panes.
    /// Replaces any prior codex items so each call is idempotent.
    func ingestCodexUsage(input: Int, cached: Int, contextWindow: Int) {
        if contextWindowMax != contextWindow { contextWindowMax = contextWindow }
        totalTokens = input
        cachedTokens = cached

        allItems.removeAll {
            $0.category == .codexInputFresh || $0.category == .codexInputCached
        }
        let fresh = max(0, input - cached)
        if fresh > 0 {
            allItems.append(ContextItem(
                category: .codexInputFresh,
                displayName: "Input · fresh",
                tokenCount: fresh
            ))
        }
        if cached > 0 {
            allItems.append(ContextItem(
                category: .codexInputCached,
                displayName: "Input · cached",
                tokenCount: cached,
                cachedTokenCount: cached
            ))
        }
        historyRecorder.record(store: self)
    }
```

- [ ] **Step 4: Run the tests to verify they pass**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/ContextInventoryStoreTests test 2>&1 | tail -25
```

Expected: `** TEST SUCCEEDED **` with all existing tests still passing AND the four new ones green.

- [ ] **Step 5: Commit**

```bash
cd /Users/quying/work/gitlab/nusto
git add Sources/Context/State/ContextInventoryStore.swift Tests/ContextTests/ContextInventoryStoreTests.swift
git commit -m "$(cat <<'EOF'
feat(context): ingestCodexUsage on ContextInventoryStore

Lets the soon-to-be-added CodexRolloutScanner feed per-pane stores.
contextWindowMax is now mutable (private(set)) so codex's 258k window
can override the claude-default 200k. ingestCodexUsage replaces any
prior codex items, keeping repeat ingest idempotent.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 6: Create `ContextPopoverContent` view

**Files:**
- Create: `Sources/Pane/ContextPopover/ContextPopoverContent.swift`

This view consumes the moved `CategoryList` and `EvictSuggestPanel`. Composition only — no new logic.

- [ ] **Step 1: Write the new view**

Create `Sources/Pane/ContextPopover/ContextPopoverContent.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// Bound to a single pane's `ContextInventoryStore`. Rendered inside a
/// SwiftUI `.popover` anchored at `PaneFooterBar`'s CTX segment.
///
/// Layout: header (token total · context window · ESC hint) → CategoryList
/// (only categories with non-zero data render) → EvictSuggestPanel for
/// claude panes, hidden for codex (codex rollouts don't expose per-item
/// data, so eviction has nothing to suggest).
struct ContextPopoverContent: View {
    @ObservedObject var store: ContextInventoryStore
    let kind: AIKind

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().background(Color.white.opacity(0.06))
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
        .background(
            ZStack {
                Color(red: 8/255, green: 8/255, blue: 14/255).opacity(0.95)
                ScanLinesBackground(opacity: 0.014).allowsHitTesting(false)
            }
        )
        .overlay(alignment: .top) {
            Rectangle().fill(Palette.cyan).frame(height: 1)
        }
    }

    private var header: some View {
        HStack {
            Text("◢◤ CONTEXT · \(store.totalTokens / 1000)k / \(store.contextWindowMax / 1000)k")
                .font(Typography.sectionLabel)
                .foregroundColor(Palette.cyan)
                .tracking(LetterSpacing.sectionLabel)
            Spacer()
            Text("ESC")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .tracking(LetterSpacing.tag)
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
    }
}
```

- [ ] **Step 2: Regenerate xcodeproj**

```bash
cd /Users/quying/work/gitlab/nusto && xcodegen generate
```

- [ ] **Step 3: Build**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 | tail -8
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 4: Commit**

```bash
cd /Users/quying/work/gitlab/nusto
git add Sources/Pane/ContextPopover/ContextPopoverContent.swift nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
feat(pane): ContextPopoverContent view

Composes CategoryList and (claude-only) EvictSuggestPanel inside a
header-divider-content layout. Header shows ◢◤ CONTEXT · Nk / Nk · ESC.
Per spec §4.3.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 7: Make `PaneFooterBar` CTX segment a popover button

**Files:**
- Modify: `Sources/Pane/PaneFooterBar.swift` — `FooterRow` struct: add state, modify `contextSegment` to be a button with hover + popover

- [ ] **Step 1: Add state to `FooterRow`**

Open `Sources/Pane/PaneFooterBar.swift`. Locate the `private struct FooterRow: View { ... }` declaration (around line 59). After the existing `@Binding var pathHovered: Bool` line, add:

```swift
    @State private var isCtxPopoverOpen = false
    @State private var ctxHovered = false
```

- [ ] **Step 2: Replace the `contextSegment` body**

Find the existing `contextSegment` computed property (around line 219) and replace its entire body — the `HStack(spacing: 6) { ... }` — with:

```swift
    @ViewBuilder
    private var contextSegment: some View {
        let pct = store.fillPercent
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
                Rectangle()
                    .fill(color)
                    .frame(width: 84 * CGFloat(pct) / 100, height: 6)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
            }

            Text(pct == 0 ? "—" : "\(pct)%")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(pct == 0 ? Color(red: 90/255, green: 93/255, blue: 98/255) : color)
                .frame(minWidth: 28, alignment: .trailing)

            Text(isCtxPopoverOpen ? "▴" : "▾")
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundColor(Palette.cyan)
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
            ContextPopoverContent(store: store, kind: kind)
                .frame(width: 340)
        }
    }

    private var ctxButtonFill: Color {
        if isCtxPopoverOpen { return Palette.cyan.opacity(0.10) }
        if ctxHovered { return Palette.cyan.opacity(0.06) }
        return Color.clear
    }

    private var ctxButtonStroke: Color {
        if isCtxPopoverOpen { return Palette.cyan }
        if ctxHovered { return Palette.cyan.opacity(0.25) }
        return Color.clear
    }
```

(Note: keep the existing `contextColor(for:)` method as-is — only the segment body and the two new fill/stroke computed properties are added.)

- [ ] **Step 3: Build**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 | tail -8
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 4: Commit**

```bash
cd /Users/quying/work/gitlab/nusto
git add Sources/Pane/PaneFooterBar.swift
git commit -m "$(cat <<'EOF'
feat(pane): CTX segment becomes a popover button

The CTX progress + percent inside PaneFooterBar.FooterRow gains a
chevron, hover/active states, and a SwiftUI .popover(arrowEdge: .top)
that mounts ContextPopoverContent for the pane's store + kind.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 8: Codex rollout parser + tests (pure logic, no FSEvent yet)

**Files:**
- Create: `Sources/Context/Streaming/CodexRolloutParser.swift` (pure parser, no IO)
- Test: `Tests/ContextTests/CodexRolloutParserTests.swift` (new file)

Splitting parser from FSEvent driver lets us unit-test parsing without filesystem fixtures. Task 9 wraps this with FSEvent + scanner.

- [ ] **Step 1: Write the failing test**

Create `Tests/ContextTests/CodexRolloutParserTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import nusto

final class CodexRolloutParserTests: XCTestCase {
    func testParseSessionMeta_returnsCwd() {
        let line = #"{"timestamp":"2026-05-03T02:39:40.042Z","type":"session_meta","payload":{"cwd":"/Users/me/proj","cli_version":"0.128.0"}}"#
        let event = CodexRolloutParser.parse(line: line)
        guard case .sessionMeta(let cwd) = event else {
            XCTFail("Expected .sessionMeta, got \(String(describing: event))"); return
        }
        XCTAssertEqual(cwd, "/Users/me/proj")
    }

    func testParseTurnContext_returnsCwdAndModel() {
        let line = #"{"type":"turn_context","payload":{"cwd":"/tmp/x","model":"gpt-5.5"}}"#
        let event = CodexRolloutParser.parse(line: line)
        guard case .turnContext(let cwd, let model) = event else {
            XCTFail("Expected .turnContext, got \(String(describing: event))"); return
        }
        XCTAssertEqual(cwd, "/tmp/x")
        XCTAssertEqual(model, "gpt-5.5")
    }

    func testParseTokenCount_withInfo_returnsUsage() {
        let line = #"""
        {"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":123811,"cached_input_tokens":60288,"output_tokens":2477,"reasoning_output_tokens":1640,"total_tokens":126288},"model_context_window":258400}}}
        """#
        let event = CodexRolloutParser.parse(line: line.trimmingCharacters(in: .whitespacesAndNewlines))
        guard case .tokenCount(let usage) = event else {
            XCTFail("Expected .tokenCount, got \(String(describing: event))"); return
        }
        XCTAssertEqual(usage.inputTokens, 123811)
        XCTAssertEqual(usage.cachedInputTokens, 60288)
        XCTAssertEqual(usage.modelContextWindow, 258400)
    }

    func testParseTokenCount_withoutInfo_returnsNil() {
        // Early codex turns emit a token_count event with `"info": null`.
        // Those are useful only to the rate-limits-driven QuotaPoller; for
        // context tracking we skip them.
        let line = #"{"type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{}}}"#
        let event = CodexRolloutParser.parse(line: line)
        XCTAssertNil(event)
    }

    func testParseUnrelatedEvent_returnsNil() {
        let line = #"{"type":"event_msg","payload":{"type":"agent_message","payload":{"text":"hi"}}}"#
        XCTAssertNil(CodexRolloutParser.parse(line: line))
    }

    func testParseMalformedJson_returnsNil() {
        XCTAssertNil(CodexRolloutParser.parse(line: "{not json"))
        XCTAssertNil(CodexRolloutParser.parse(line: ""))
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

```bash
cd /Users/quying/work/gitlab/nusto && xcodegen generate
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/CodexRolloutParserTests test 2>&1 | tail -15
```

Expected: compile error `Cannot find 'CodexRolloutParser' in scope`.

- [ ] **Step 3: Implement the parser**

Create `Sources/Context/Streaming/CodexRolloutParser.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation

/// Stateless parser for one line of a codex rollout JSONL file. Recognises
/// the three event types the per-pane context bar cares about and ignores
/// everything else (response_item, exec_command_end, agent_message, etc.).
///
/// Decoupled from FSEvent / file IO so unit tests can run without
/// filesystem fixtures.
enum CodexRolloutParser {
    /// Per-turn token usage extracted from `event_msg.payload.type=="token_count"`
    /// when `info` is present (early-session events have `info: null` and are
    /// skipped — they're rate-limits-only and consumed by `CodexUsageReader`).
    struct TokenCountUsage: Equatable {
        let inputTokens: Int
        let cachedInputTokens: Int
        let modelContextWindow: Int
    }

    enum Event: Equatable {
        case sessionMeta(cwd: String)
        case turnContext(cwd: String, model: String?)
        case tokenCount(TokenCountUsage)
    }

    static func parse(line: String) -> Event? {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        let type = obj["type"] as? String

        if type == "session_meta",
           let payload = obj["payload"] as? [String: Any],
           let cwd = payload["cwd"] as? String {
            return .sessionMeta(cwd: cwd)
        }

        if type == "turn_context",
           let payload = obj["payload"] as? [String: Any],
           let cwd = payload["cwd"] as? String {
            let model = payload["model"] as? String
            return .turnContext(cwd: cwd, model: model)
        }

        if type == "event_msg",
           let payload = obj["payload"] as? [String: Any],
           payload["type"] as? String == "token_count",
           let info = payload["info"] as? [String: Any],
           let last = info["last_token_usage"] as? [String: Any],
           let input = (last["input_tokens"] as? NSNumber)?.intValue,
           let window = (info["model_context_window"] as? NSNumber)?.intValue {
            let cached = (last["cached_input_tokens"] as? NSNumber)?.intValue ?? 0
            return .tokenCount(TokenCountUsage(
                inputTokens: input,
                cachedInputTokens: cached,
                modelContextWindow: window
            ))
        }

        return nil
    }
}
```

- [ ] **Step 4: Run the tests to verify they pass**

```bash
cd /Users/quying/work/gitlab/nusto && xcodegen generate
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/CodexRolloutParserTests test 2>&1 | tail -15
```

Expected: `** TEST SUCCEEDED **` with all six tests green.

- [ ] **Step 5: Commit**

```bash
cd /Users/quying/work/gitlab/nusto
git add Sources/Context/Streaming/CodexRolloutParser.swift Tests/ContextTests/CodexRolloutParserTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
feat(context): codex rollout JSONL line parser

Pure-function parser. Recognizes session_meta / turn_context /
event_msg(token_count) — emits an Event enum with the cwd / model /
TokenCountUsage payloads needed by the upcoming scanner. Other
event types (response_item, agent_message, etc.) return nil.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 9: Codex FSEvent scanner + AppModel wiring

**Files:**
- Create: `Sources/Context/Streaming/CodexRolloutScanner.swift`
- Modify: `Sources/App/AppModel.swift` — add scanner property + start

No automated test for the FSEvent driver (would need filesystem fixtures + async timing). Manual validation in Task 11 / smoke test.

- [ ] **Step 1: Write `CodexRolloutScanner`**

Create `Sources/Context/Streaming/CodexRolloutScanner.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation
import Combine

/// Watches `~/.codex/sessions/` for rollout JSONL changes and feeds
/// per-pane `ContextInventoryStore`s with codex-flavored token usage.
///
/// Mirrors `ClaudeTranscriptScanner`: FSEvents driven, per-file resume
/// offsets, bootstrap tail-scan of recent files. Differences: the
/// directory layout is `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`
/// (recursive watch), and per-file state also tracks the most recently
/// observed cwd so token_count events can be matched to a pane without
/// re-scanning the file head.
@MainActor
final class CodexRolloutScanner: ObservableObject {
    private let rootURL: URL
    private let registry: PaneAIRegistry
    private let storeProvider: (UUID) -> ContextInventoryStore

    nonisolated(unsafe) private var fsStream: FSEventStreamRef?

    private struct FileState {
        var resumeOffset: UInt64 = 0
        var currentCwd: String?
        var currentModel: String?
    }
    private var fileStates: [URL: FileState] = [:]

    init(
        rootURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/sessions", isDirectory: true),
        registry: PaneAIRegistry = .shared,
        storeProvider: @escaping (UUID) -> ContextInventoryStore
    ) {
        self.rootURL = rootURL
        self.registry = registry
        self.storeProvider = storeProvider
    }

    func start() {
        guard fsStream == nil else { return }
        guard FileManager.default.fileExists(atPath: rootURL.path) else { return }

        let paths = [rootURL.path] as CFArray
        var ctx = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let scanner = Unmanaged<CodexRolloutScanner>.fromOpaque(info)
                .takeUnretainedValue()
            let pathArr = unsafeBitCast(paths, to: CFArray.self) as! [String]
            let n = Int(count)
            let urls = (0..<n).map { URL(fileURLWithPath: pathArr[$0]) }
            Task { @MainActor in scanner.handleEvents(urls: urls) }
        }
        let flags: UInt32 = UInt32(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
                | kFSEventStreamCreateFlagUseCFTypes
        )
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault, callback, &ctx,
            paths,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.3, flags
        ) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        fsStream = stream

        bootstrapExistingFiles()
    }

    deinit {
        if let s = fsStream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
        }
    }

    // MARK: - Bootstrap

    private func bootstrapExistingFiles() {
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        var candidates: [(URL, Date)] = []
        for case let url as URL in enumerator {
            guard url.lastPathComponent.hasPrefix("rollout-"),
                  url.pathExtension == "jsonl",
                  let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  v.isRegularFile == true else { continue }
            candidates.append((url, v.contentModificationDate ?? .distantPast))
        }
        let recent = candidates
            .sorted(by: { $0.1 > $1.1 })
            .prefix(8)
            .map(\.0)
        for url in recent { tailScan(url: url, lines: 12) }
    }

    private func tailScan(url: URL, lines n: Int) {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else {
            fileStates[url] = FileState(resumeOffset: 0)
            return
        }
        let allLines = text.components(separatedBy: "\n").filter { !$0.isEmpty }
        // Always read the file head for session_meta — needed for cwd before
        // we trust later-line token_count events.
        for line in allLines.prefix(8) { processLine(line, in: url) }
        for line in allLines.suffix(n) { processLine(line, in: url) }
        fileStates[url, default: FileState()].resumeOffset = UInt64(data.count)
    }

    // MARK: - FSEvent handling

    private func handleEvents(urls: [URL]) {
        for url in urls {
            guard url.lastPathComponent.hasPrefix("rollout-"),
                  url.pathExtension == "jsonl" else { continue }
            readNewBytes(at: url)
        }
    }

    private func readNewBytes(at url: URL) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            fileStates[url] = nil
            return
        }
        defer { try? handle.close() }
        let prev = fileStates[url]?.resumeOffset ?? 0
        do {
            try handle.seek(toOffset: prev)
        } catch {
            fileStates[url] = FileState(resumeOffset: 0)
            return
        }
        let fresh = handle.availableData
        guard !fresh.isEmpty else { return }
        fileStates[url, default: FileState()].resumeOffset = prev + UInt64(fresh.count)

        guard let text = String(data: fresh, encoding: .utf8) else { return }
        for line in text.components(separatedBy: "\n") where !line.isEmpty {
            processLine(line, in: url)
        }
    }

    // MARK: - Parse + dispatch

    private func processLine(_ line: String, in url: URL) {
        guard let event = CodexRolloutParser.parse(line: line) else { return }
        switch event {
        case .sessionMeta(let cwd):
            fileStates[url, default: FileState()].currentCwd = cwd
        case .turnContext(let cwd, let model):
            fileStates[url, default: FileState()].currentCwd = cwd
            if let model { fileStates[url, default: FileState()].currentModel = model }
        case .tokenCount(let usage):
            guard let cwd = fileStates[url]?.currentCwd else { return }
            let model = fileStates[url]?.currentModel
            for paneId in panesMatching(cwd: cwd) {
                storeProvider(paneId).ingestCodexUsage(
                    input: usage.inputTokens,
                    cached: usage.cachedInputTokens,
                    contextWindow: usage.modelContextWindow
                )
                if let model { registry.setModel(model, for: paneId) }
            }
        }
    }

    private func panesMatching(cwd: String) -> [UUID] {
        registry.aiCwdByPaneId.compactMap { (paneId, paneCwd) in
            paneCwd == cwd ? paneId : nil
        }
    }
}
```

- [ ] **Step 2: Wire it into `AppModel`**

In `Sources/App/AppModel.swift`, after the `private(set) var claudeEventListener: NustoClaudeEventListener!` line (around line 29), add:

```swift
    private(set) var codexRolloutScanner: CodexRolloutScanner!
```

Then in `init`, after the line `claudeEventListener.start()` (around line 89), add:

```swift

        // Codex rollout transcripts: ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl.
        // Provides per-pane CTX bar / category fill for codex panes the same
        // way ClaudeTranscriptScanner does for claude panes.
        self.codexRolloutScanner = CodexRolloutScanner(
            storeProvider: { [weak self] paneId in
                self?.contextStore(for: paneId) ?? ContextInventoryStore()
            }
        )
        codexRolloutScanner.start()
```

- [ ] **Step 3: Regenerate xcodeproj**

```bash
cd /Users/quying/work/gitlab/nusto && xcodegen generate
```

- [ ] **Step 4: Build**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 | tail -8
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 5: Commit**

```bash
cd /Users/quying/work/gitlab/nusto
git add Sources/Context/Streaming/CodexRolloutScanner.swift Sources/App/AppModel.swift nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
feat(context): CodexRolloutScanner watches ~/.codex/sessions

FSEvent-driven scanner mirrors ClaudeTranscriptScanner. Tail-scans
recent rollouts on bootstrap so the CTX bar reflects in-flight codex
sessions immediately. Wired into AppModel.init alongside the existing
scanners.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 10: Delete EXPANDBAR + drawer files + ContentView/Shortcuts cleanup + dead tests

This is the destructive task. All deletions and edits must land in **one commit** because the deleted code is referenced by the edited code (ContentView, Shortcuts) — splitting would leave intermediate states that don't build.

**Files:**
- Delete: `Sources/Drawer/BottomDrawerShell.swift`
- Delete: `Sources/Drawer/DrawerCollapsedStrip.swift`
- Delete: `Sources/Drawer/DrawerVisibility.swift`
- Delete: `Sources/Drawer/DrawerExpanded/ExpandedDrawerView.swift`
- Delete: `Sources/Drawer/DrawerExpanded/VerticalBar.swift`
- Delete: `Sources/Drawer/DrawerExpanded/HistorySparkline.swift`
- Delete: `Sources/Drawer/DrawerExpanded/InventoryRow.swift`
- Delete: `Sources/Context/Detection/ForegroundProcessDetector.swift`
- Delete: `Tests/DrawerTests/DrawerVisibilityTests.swift`
- Delete: `Tests/ContextTests/ForegroundProcessDetectorTests.swift`
- Modify: `Sources/App/ContentView.swift` (delete drawer/fg-detector wiring — see Step 2)
- Modify: `Sources/Shortcuts/ShortcutDefinitions.swift` (delete `toggleContextDrawer` enum case + binding)
- Modify: `Sources/Shortcuts/ShortcutHandler.swift` (delete `nustoToggleContextDrawer` Notification.Name + handler arm)
- Modify: `Sources/Shortcuts/ShortcutPersistence.swift` (delete two map entries)
- Modify: `project.yml` (remove `- path: Sources/Drawer` and `- path: Tests/DrawerTests`; remove `- path: Sources/Context/Detection` if it's separately listed — it's not in current yml, but verify)

- [ ] **Step 1: Delete the source files**

```bash
cd /Users/quying/work/gitlab/nusto
git rm Sources/Drawer/BottomDrawerShell.swift \
       Sources/Drawer/DrawerCollapsedStrip.swift \
       Sources/Drawer/DrawerVisibility.swift \
       Sources/Drawer/DrawerExpanded/ExpandedDrawerView.swift \
       Sources/Drawer/DrawerExpanded/VerticalBar.swift \
       Sources/Drawer/DrawerExpanded/HistorySparkline.swift \
       Sources/Drawer/DrawerExpanded/InventoryRow.swift \
       Sources/Context/Detection/ForegroundProcessDetector.swift \
       Tests/DrawerTests/DrawerVisibilityTests.swift \
       Tests/ContextTests/ForegroundProcessDetectorTests.swift
# Remove the now-empty directories
rmdir Sources/Drawer/DrawerExpanded Sources/Drawer Sources/Context/Detection Tests/DrawerTests 2>/dev/null || true
```

- [ ] **Step 2: Edit `ContentView.swift`**

Open `Sources/App/ContentView.swift`. Make these surgical edits to the `ContentView` struct body:

**Remove these lines (around the `@StateObject`/`@State` declarations near the top of the struct):**

```swift
    @StateObject private var drawerVisibility = DrawerVisibility()
    @StateObject private var fgDetector = ForegroundProcessDetector()
    @State private var focusedAIKind: AICliKind = .none
    @State private var fgTimer: Timer?
```

**Remove the two `.onAppear` / `.onDisappear` modifiers in `body`:**

```swift
        .onAppear { startForegroundDetection() }
        .onDisappear { stopForegroundDetection() }
```

**Remove the two private helper methods `startForegroundDetection()` and `stopForegroundDetection()` and the entire `focusedSourceLabel` computed property** (search for `private func startForegroundDetection`, `private func stopForegroundDetection`, and `private var focusedSourceLabel`).

**Inside `mainContent`, remove the `.onChange(of: focusedAIKind)` line.**

**Inside `workspaceArea`, remove the entire `if let pid = focusedPaneId { BottomDrawerShell(...) }` block.** The result should look like:

```swift
    private var workspaceArea: some View {
        VStack(spacing: 8) {
            ZStack {
                ForEach(appModel.workspaces.workspaces) { ws in
                    paneTreeContainer(workspace: ws)
                        .opacity(ws.id == appModel.workspaces.activeId ? 1 : 0)
                        .allowsHitTesting(ws.id == appModel.workspaces.activeId)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(Self.contentInset)
    }
```

**Remove the comment block above `focusedPaneId` referring to the process-wide detector** (the multi-line comment starting `// focusedAIKind is driven by ForegroundProcessDetector...`).

**`focusedPaneId` itself stays** — it's used by `paneTreeContainer` callers, but verify after edits whether anything still references it. If nothing does, delete it too.

After edits, the file should not reference `DrawerVisibility`, `ForegroundProcessDetector`, `AICliKind`, `BottomDrawerShell`, `focusedAIKind`, `fgTimer`, `fgDetector`, `focusedSourceLabel`, `startForegroundDetection`, or `stopForegroundDetection`.

- [ ] **Step 3: Edit `ShortcutDefinitions.swift`**

In `Sources/Shortcuts/ShortcutDefinitions.swift`:

- Around line 30, **delete** `case toggleContextDrawer` from the `ShortcutAction` enum.
- Around line 61, **delete** the binding entry: `.init(key: "c", modifiers: [.command, .shift], action: .toggleContextDrawer),`

- [ ] **Step 4: Edit `ShortcutHandler.swift`**

In `Sources/Shortcuts/ShortcutHandler.swift`:

- Around line 21, **delete** the line `static let nustoToggleContextDrawer = Notification.Name("nustoToggleContextDrawer")`
- Around lines 74-75, **delete** the entire arm:

```swift
        case .toggleContextDrawer:
            NotificationCenter.default.post(name: .nustoToggleContextDrawer, object: nil)
```

- [ ] **Step 5: Edit `ShortcutPersistence.swift`**

In `Sources/Shortcuts/ShortcutPersistence.swift`:

- Around line 105, **delete** the line `case .toggleContextDrawer:    "toggleContextDrawer"`
- Around line 169, **delete** the line `case "toggleContextDrawer":  return .toggleContextDrawer`

- [ ] **Step 6: Edit `project.yml` to remove deleted source paths**

In `project.yml`, in the `targets.nusto.sources` block, **delete** the line `- path: Sources/Drawer`.

In the `targets.nustoTests.sources` block, **delete** the line `- path: Tests/DrawerTests`.

(`Sources/Context/Detection` was never separately listed; it's covered by `- path: Sources/Context`. Verify by searching for "Detection" in project.yml — if not present, no action needed.)

- [ ] **Step 7: Regenerate xcodeproj**

```bash
cd /Users/quying/work/gitlab/nusto && xcodegen generate
```

- [ ] **Step 8: Build — must succeed**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 | tail -20
```

Expected: `** BUILD SUCCEEDED **`. If build fails with a `cannot find type/value` error, locate the offending reference (likely a stray usage of `DrawerVisibility` / `AICliKind` / `BottomDrawerShell` / `nustoToggleContextDrawer` somewhere not yet cleaned) and remove it.

- [ ] **Step 9: Run all tests**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' test 2>&1 | tail -25
```

Expected: `** TEST SUCCEEDED **`. Existing claude-related tests must still pass; deleted DrawerVisibility / ForegroundProcessDetector tests are gone.

- [ ] **Step 10: Commit**

```bash
cd /Users/quying/work/gitlab/nusto
git add -A Sources Tests project.yml nusto.xcodeproj
git commit -m "$(cat <<'EOF'
refactor: remove global EXPANDBAR + ⌘⇧C + ForegroundProcessDetector

Drawer + DrawerExpanded views, DrawerVisibility, the bottom
DrawerCollapsedStrip, and the process-wide ForegroundProcessDetector
are gone — their job is now done per-pane via the new
ContextPopoverContent anchored at PaneFooterBar's CTX segment.

ContentView no longer mounts BottomDrawerShell, no longer polls
ForegroundProcessDetector, and no longer carries focusedAIKind /
fgTimer / drawerVisibility state. The ⌘⇧C ShortcutAction is gone.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 11: Final smoke build + manual-test handoff

**Files:** none (verification only)

- [ ] **Step 1: Full clean build**

```bash
cd /Users/quying/work/gitlab/nusto && xcodegen generate
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' clean build 2>&1 | tail -10
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 2: Full test pass**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' test 2>&1 | tail -15
```

Expected: `** TEST SUCCEEDED **`. All existing tests + new ProcUtils / ContextInventoryStore (codex) / CodexRolloutParser tests green.

- [ ] **Step 3: Locate the built `.app`**

```bash
APP=$(xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -showBuildSettings 2>/dev/null | awk -F' = ' '/^[ ]*BUILT_PRODUCTS_DIR/ {print $2}' | head -1)
echo "App at: $APP/nusto.app"
ls -la "$APP/nusto.app/Contents/MacOS/nusto" 2>/dev/null
```

Expected: a binary path printed.

- [ ] **Step 4: Hand off to user (no auto-launch)**

Print the manual test checklist for the user to run on wake-up:

```
1. Launch nusto.app
2. Open one pane → terminal
3. Verify: no global EXPANDBAR at the bottom of the workspace; ⌘⇧C does nothing
4. Type `claude` in pane #1 → sidebar shows asterisk subtitle, footer appears with CTX bar
5. ⌘D to split, type `codex` in pane #2 → sidebar shows codex glyph subtitle, footer appears (this validates the bug fix)
6. Wait for codex to respond once → CTX bar should fill (validates the codex rollout scanner)
7. Click CTX button in codex pane → popover shows Categories with `Input · fresh` / `Input · cached`, no Evict panel; ESC closes
8. Click CTX button in claude pane → popover shows category rows + Evict panel; ESC closes
9. Click outside the popover → it dismisses
```

Do NOT automatically launch the app — the user explicitly said they want to manually run it on wake-up.

- [ ] **Step 5: Final commit (only if any tracking files changed; usually none here)**

```bash
cd /Users/quying/work/gitlab/nusto
git status --short
# If nothing to commit, skip.
```

---

## Risks during execution

1. **`proc_listpids(PROC_PPID_ONLY)` returning short** — symptoms: codex still doesn't show subtitle/footer. Workaround: in `ProcUtils.childPIDs`, fall back to a sysctl `KERN_PROC_ALL` walk filtered by `e_ppid == pid`. The deleted `ForegroundProcessDetector.liveSysctlSnapshot` had the technique; copy it into `ProcUtils` if needed.

2. **`xcodegen` not picking up new directory** — symptoms: build error "Cannot find ContextPopoverContent in scope". Fix: re-run `xcodegen generate`; verify `Sources/Pane/ContextPopover` is in `project.yml`.

3. **SwiftUI `.popover` arrow placement on macOS 13** — `arrowEdge:` overload is macOS 14+. On macOS 13 the system positions the popover automatically. Symptom: build fails with "Cannot infer contextual base in reference". Fix: drop `arrowEdge: .top` and `attachmentAnchor: .rect(.bounds)` — call `.popover(isPresented: $isCtxPopoverOpen) { ... }` and let SwiftUI choose. Re-test after.

4. **Test runner taking long on first run** — first `xcodebuild test` after `clean build` rebuilds the test target from scratch (~90s). Subsequent runs are fast. Don't interpret "no output for 60s" as a hang.

5. **xcodeproj merge noise** — every `xcodegen generate` re-orders some `pbxproj` lines. Always `git add nusto.xcodeproj/project.pbxproj` after running it.
