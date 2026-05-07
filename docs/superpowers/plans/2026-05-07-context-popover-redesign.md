# Context Popover Redesign + Footer Polish — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Modernize the per-pane footer surface — wire per-item context breakdown into the popover, fix the Opus 4.7 default 1M ceiling, repaint the popover in Apple-style frosted glass with a slide-up animation, fix red-dot attention firing on visible panes, and turn the path / branch chip into copy-on-click affordances backed by an FSEvents-driven git refresh.

**Architecture:** Eight independent issues that all touch `Sources/Pane/` and the context store. Implementation order is bottom-up: pure-function fixes first (Issues 2, 5), then GitInfo's data-layer rewrite (Issue 8), then visible footer changes (Issues 6, 7), then scanner content events (Issue 1), then popover redesign + animation (Issues 3, 4).

**Tech Stack:** Swift / SwiftUI / Combine, FSEvents (CoreServices), `/usr/bin/git` subprocess invocations, XCTest.

Spec: `docs/superpowers/specs/2026-05-07-context-popover-redesign-design.md`

---

## File map

**Create:**
- `Sources/Pane/BranchIconShape.swift` — Powerline-style branch icon `Shape` + dots + `BranchIcon` view + `BranchState` color extension
- `Sources/Pane/CopiedToast.swift` — small reusable toast view used by both path & branch
- `Sources/Pane/BranchChip.swift` — branch chip (icon + name + ahead/behind + click-to-copy)
- `Tests/ContextTests/ContextWindowDefaultTests.swift` — `defaultContextWindow` mapping
- `Tests/AppTests/AttentionVisibilityTests.swift` — split-pane visibility integration test
- `Tests/PaneTests/GitInfoTests.swift` — `Snapshot.parse` + `BranchState` derivation + worktree resolution

**Modify:**
- `Sources/Context/State/ContextInventoryStore.swift`
- `Sources/Context/Streaming/ClaudeTranscriptScanner.swift`
- `Sources/Pane/ContextPopover/ContextPopoverContent.swift`
- `Sources/Pane/ContextPopover/CategoryList.swift`
- `Sources/Pane/ContextPopover/InventoryRow.swift`
- `Sources/Pane/PaneFooterBar.swift`
- `Sources/Pane/PaneTree.swift`
- `Sources/Pane/GitInfo.swift`
- `Sources/App/AppModel.swift`
- `Tests/AppTests/AppModelAttentionTests.swift`
- `Tests/PaneTests/PaneTreeTests.swift`

---

## Task 1: Default context window per model family

**Issue 2 in spec.** Replace `[1m]`-substring rule with a family-aware lookup so plain `claude-opus-4-7` resolves to 1M.

**Files:**
- Modify: `Sources/Context/State/ContextInventoryStore.swift:247`
- Test: `Tests/ContextTests/ContextWindowDefaultTests.swift` (new)

- [ ] **Step 1: Write the failing test**

Create `Tests/ContextTests/ContextWindowDefaultTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

final class ContextWindowDefaultTests: XCTestCase {
    func testOpus47_defaults1M() {
        XCTAssertEqual(
            ContextInventoryStore.defaultContextWindow(forModelId: "claude-opus-4-7"),
            1_000_000
        )
    }

    func testOpus48_defaults1M() {
        XCTAssertEqual(
            ContextInventoryStore.defaultContextWindow(forModelId: "claude-opus-4-8"),
            1_000_000
        )
    }

    func testOpus46_defaults200k() {
        XCTAssertEqual(
            ContextInventoryStore.defaultContextWindow(forModelId: "claude-opus-4-6"),
            200_000
        )
    }

    func testOpus46With1mSuffix_returns1M() {
        XCTAssertEqual(
            ContextInventoryStore.defaultContextWindow(forModelId: "claude-opus-4-6[1m]"),
            1_000_000
        )
    }

    func testSonnet46_defaults200k() {
        XCTAssertEqual(
            ContextInventoryStore.defaultContextWindow(forModelId: "claude-sonnet-4-6"),
            200_000
        )
    }

    func testSonnet46With1mSuffix_returns1M() {
        XCTAssertEqual(
            ContextInventoryStore.defaultContextWindow(forModelId: "claude-sonnet-4-6[1m]"),
            1_000_000
        )
    }

    func testHaiku45_defaults200k() {
        XCTAssertEqual(
            ContextInventoryStore.defaultContextWindow(forModelId: "claude-haiku-4-5"),
            200_000
        )
    }

    func testUnknown_defaults200k() {
        XCTAssertEqual(
            ContextInventoryStore.defaultContextWindow(forModelId: "gpt-4-turbo"),
            200_000
        )
    }

    func testEmpty_defaults200k() {
        XCTAssertEqual(
            ContextInventoryStore.defaultContextWindow(forModelId: ""),
            200_000
        )
    }

    func testAnthropicPrefix_handled() {
        XCTAssertEqual(
            ContextInventoryStore.defaultContextWindow(forModelId: "anthropic/claude-opus-4-7"),
            1_000_000
        )
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

```bash
swift test --filter ContextWindowDefaultTests
```

Expected: compile error or FAIL — `defaultContextWindow(forModelId:)` is not defined.

- [ ] **Step 3: Implement `defaultContextWindow` and rewrite `applyClaudeModelContextWindow`**

Replace the body of `applyClaudeModelContextWindow` and add the helper in `Sources/Context/State/ContextInventoryStore.swift`:

```swift
    /// Default context-window tier for a given Anthropic model id, in
    /// tokens. Used at first-usage to set `contextWindowMax` so the
    /// progress bar shows the right ceiling before we've observed any
    /// turn that exceeds 200k. The `[1m]` suffix always wins (matches
    /// the alias users select via `/model`); without it, we look up
    /// family + version: opus-4 ≥ 4.7 → 1M, everything else → 200k.
    static func defaultContextWindow(forModelId modelId: String) -> Int {
        guard !modelId.isEmpty else { return 200_000 }
        if modelId.contains("[1m]") { return 1_000_000 }

        let trimmed: String
        if let r = modelId.range(of: "claude-") {
            trimmed = String(modelId[r.upperBound...])
        } else {
            return 200_000
        }
        let parts = trimmed
            .split(separator: "-", omittingEmptySubsequences: true)
            .map(String.init)
        guard parts.count >= 3,
              let major = Int(parts[1]),
              let minor = Int(parts[2].split(separator: "[").first ?? Substring(parts[2]))
        else { return 200_000 }

        let family = parts[0]
        if family == "opus" && (major > 4 || (major == 4 && minor >= 7)) {
            return 1_000_000
        }
        return 200_000
    }

    /// Set `contextWindowMax` from the Claude model id. Anthropic's
    /// `[1m]` alias forces 1M; otherwise the default is family-aware
    /// (Opus 4.7+ ships with 1M context out of the box). The runtime
    /// snap-up logic in `ingest(.usage)` is preserved as a defense in
    /// depth for unknown-family ids.
    func applyClaudeModelContextWindow(modelId: String?) {
        guard let modelId, !modelId.isEmpty else { return }
        let resolved = Self.defaultContextWindow(forModelId: modelId)
        if contextWindowMax != resolved { contextWindowMax = resolved }
    }
```

(The minor-parsing trick uses `split(separator: "[")` so `"7[1m]"` still parses to 7.)

- [ ] **Step 4: Run the tests to verify they pass**

```bash
swift test --filter ContextWindowDefaultTests
```

Expected: 9 PASS.

Also re-run the existing context tests:

```bash
swift test --filter ContextTests
```

Expected: all green.

- [ ] **Step 5: Commit**

```bash
git add Sources/Context/State/ContextInventoryStore.swift Tests/ContextTests/ContextWindowDefaultTests.swift
git commit -m "$(cat <<'EOF'
fix(context): default Opus 4.7 to 1M ctx without [1m] suffix

Replace the substring-only [1m] rule with a family/version lookup so the
progress bar starts at /1.00M for Opus 4.7+, instead of pretending it's
still on the legacy 200k tier until usage crosses 200k.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 2: PaneTree.contains helper

**Issue 5 prerequisite.** Synchronous "is this paneId in this tree" lookup so attention gating doesn't depend on the lagged registry mirror.

**Files:**
- Modify: `Sources/Pane/PaneTree.swift`
- Test: `Tests/PaneTests/PaneTreeTests.swift`

- [ ] **Step 1: Write the failing tests**

Append to `Tests/PaneTests/PaneTreeTests.swift`:

```swift
    func testContains_leafMatchesItsId() {
        let pane = Pane(kind: .terminal)
        let tree = PaneTree(.leaf(pane))
        XCTAssertTrue(tree.contains(pane.id))
    }

    func testContains_returnsFalseForUnknownId() {
        let pane = Pane(kind: .terminal)
        let tree = PaneTree(.leaf(pane))
        XCTAssertFalse(tree.contains(UUID()))
    }

    func testContains_findsLeafInsideSplit() {
        let a = Pane(kind: .terminal)
        let b = Pane(kind: .terminal)
        var tree = PaneTree(.leaf(a))
        tree.splitRight(of: a.id, with: b)
        XCTAssertTrue(tree.contains(a.id))
        XCTAssertTrue(tree.contains(b.id))
        XCTAssertFalse(tree.contains(UUID()))
    }
```

- [ ] **Step 2: Run the tests to verify they fail**

```bash
swift test --filter PaneTreeTests
```

Expected: 3 new tests FAIL with "value of type 'PaneTree' has no member 'contains'".

- [ ] **Step 3: Implement `contains`**

In `Sources/Pane/PaneTree.swift`, add inside the struct (after `focus(paneId:)`, before `// MARK: - Private static recursion helpers`):

```swift
    /// Synchronous tree membership check used by attention gating to
    /// answer "is this pane visible in the active workspace right now"
    /// without going through the lagged `PaneAIRegistry.focusedPaneId`
    /// mirror.
    func contains(_ paneId: UUID) -> Bool {
        Self.containing(node: root, paneId: paneId)
    }
```

Then in the static helpers section (after `firstLeafId`), add:

```swift
    private static func containing(node: PaneNode, paneId: UUID) -> Bool {
        switch node {
        case .leaf(let p): return p.id == paneId
        case .split(_, _, let l, let r):
            return containing(node: l, paneId: paneId)
                || containing(node: r, paneId: paneId)
        }
    }
```

- [ ] **Step 4: Run the tests to verify they pass**

```bash
swift test --filter PaneTreeTests
```

Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/Pane/PaneTree.swift Tests/PaneTests/PaneTreeTests.swift
git commit -m "$(cat <<'EOF'
feat(pane): add PaneTree.contains(paneId:) membership check

Used by attention gating to determine pane visibility synchronously,
bypassing the focus-mirror lag in PaneAIRegistry.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 3: Attention badge gates on visibility

**Issue 5.** Replace `paneIsFocused` parameter with `paneIsVisible` and compute it from `PaneTree.contains` at call sites.

**Files:**
- Modify: `Sources/App/AppModel.swift:24-39, 345-386`
- Modify: `Tests/AppTests/AppModelAttentionTests.swift`
- Test: `Tests/AppTests/AttentionVisibilityTests.swift` (new)

- [ ] **Step 1: Update existing tests + add the visibility integration test**

Replace `Tests/AppTests/AppModelAttentionTests.swift` body with:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

final class AppModelAttentionTests: XCTestCase {
    func testDecision_appActiveAndPaneVisible_doesNothing() {
        let d = AttentionDecision.compute(
            isAppActive: true,
            paneIsVisible: true)
        XCTAssertFalse(d.setRedDot)
        XCTAssertFalse(d.postNotification)
    }

    func testDecision_appActiveAndPaneNotVisible_redDotOnly() {
        let d = AttentionDecision.compute(
            isAppActive: true,
            paneIsVisible: false)
        XCTAssertTrue(d.setRedDot)
        XCTAssertFalse(d.postNotification)
    }

    func testDecision_appBackgrounded_redDotAndNotification() {
        let d = AttentionDecision.compute(
            isAppActive: false,
            paneIsVisible: false)
        XCTAssertTrue(d.setRedDot)
        XCTAssertTrue(d.postNotification)
    }

    func testDecision_appBackgroundedEvenIfWasVisible_redDotAndNotification() {
        let d = AttentionDecision.compute(
            isAppActive: false,
            paneIsVisible: true)
        XCTAssertTrue(d.setRedDot)
        XCTAssertTrue(d.postNotification)
    }
}
```

Create `Tests/AppTests/AttentionVisibilityTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

@MainActor
final class AttentionVisibilityTests: XCTestCase {
    private func makeIsolatedModel() -> AppModel {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-attvis-\(UUID())")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        return AppModel(
            persistence: WorkspacePersistence(directory: tempDir),
            settingsStore: SettingsStore(directory: tempDir),
            startsBackgroundServices: false
        )
    }

    /// Two-leaf split workspace; both leaves should report as visible
    /// because they belong to the active workspace's pane tree. The
    /// pure-function decision in AppModelAttentionTests already covers
    /// the `(active, visible)` cell — this test asserts that the
    /// "compute visibility from authoritative state" path actually
    /// returns true for split-but-not-focused leaves.
    func testSplitPane_bothLeavesVisibleInActiveWorkspace() {
        let model = makeIsolatedModel()
        let wsId = model.workspaces.activeId!
        model.workspaces.splitFocusedRight(in: wsId)
        let activeWs = model.workspaces.workspaces.first { $0.id == wsId }!
        let leaves = activeWs.paneTree.allPaneIds
        XCTAssertEqual(leaves.count, 2)

        // Mirrors paneIsVisible(_:) inside AppModel.
        for leaf in leaves {
            XCTAssertTrue(activeWs.paneTree.contains(leaf))
        }
        // A foreign UUID must not match.
        XCTAssertFalse(activeWs.paneTree.contains(UUID()))
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

```bash
swift test --filter AppModelAttentionTests
swift test --filter AttentionVisibilityTests
```

Expected: tests FAIL on `paneIsVisible:` parameter not found.

- [ ] **Step 3: Update `AttentionDecision` and the call sites**

In `Sources/App/AppModel.swift`, replace lines 20-39:

```swift
/// Pure attention-routing decision. Computed from `(isAppActive,
/// paneIsVisible)` so the routing logic is testable without standing
/// up a real AppModel / AppKit session.
struct AttentionDecision: Equatable {
    let setRedDot: Bool
    let postNotification: Bool

    static func compute(isAppActive: Bool, paneIsVisible: Bool) -> AttentionDecision {
        // App active + the pane is on screen → user can see it,
        // no need for a badge or banner.
        if isAppActive && paneIsVisible {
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

Replace `handlePaneTaskFinished` (around line 345):

```swift
    private func handlePaneTaskFinished(paneId: UUID) {
        let registry = PaneAIRegistry.shared
        let decision = AttentionDecision.compute(
            isAppActive: NSApp.isActive,
            paneIsVisible: paneIsVisible(paneId)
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

Replace `handleDesktopNotification` (around line 365):

```swift
    func handleDesktopNotification(paneId: UUID, title: String, body: String) {
        let registry = PaneAIRegistry.shared
        let decision = AttentionDecision.compute(
            isAppActive: NSApp.isActive,
            paneIsVisible: paneIsVisible(paneId)
        )
        if decision.setRedDot {
            registry.setAttention(paneId)
        }
        if decision.postNotification {
            let kind = registry.aiKindByPaneId[paneId]
            let resolvedTitle = title.isEmpty ? nil : title
            let resolvedBody = body.isEmpty ? nil : body
            taskNotifier.post(
                paneId: paneId,
                kind: kind,
                cwd: nil,
                titleOverride: resolvedTitle,
                bodyOverride: resolvedBody
            )
        }
    }
```

Add a new helper next to `syncFocusToRegistry()`:

```swift
    /// True when the pane is currently rendered to the user — i.e.,
    /// belongs to the active workspace's pane tree. Computed
    /// synchronously from authoritative state so attention gating
    /// doesn't race the registry's lagged focus mirror.
    private func paneIsVisible(_ paneId: UUID) -> Bool {
        guard let activeId = workspaces.activeId,
              let ws = workspaces.workspaces.first(where: { $0.id == activeId })
        else { return false }
        return ws.paneTree.contains(paneId)
    }
```

- [ ] **Step 4: Run the tests to verify they pass**

```bash
swift test --filter AppModelAttentionTests
swift test --filter AttentionVisibilityTests
swift build
```

Expected: all green; build clean.

- [ ] **Step 5: Commit**

```bash
git add Sources/App/AppModel.swift Tests/AppTests/AppModelAttentionTests.swift Tests/AppTests/AttentionVisibilityTests.swift
git commit -m "$(cat <<'EOF'
fix(attention): gate red-dot on visibility, not lagged keyboard focus

paneIsFocused came from PaneAIRegistry's mirror of WorkspaceController,
synced via objectWillChange one runloop later — race produced spurious
red dots on panes the user was actively looking at. Replace with a
synchronous "pane is in the active workspace's tree" check; split-view
non-focused panes also stop raising the badge since the user can see
them just fine.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 4: GitInfo new Snapshot shape + BranchState + parser

**Issue 8 foundation.** Pure-function refactor — extend the snapshot type and add the `Snapshot.parse` parser. Don't change the timer yet.

**Files:**
- Modify: `Sources/Pane/GitInfo.swift`
- Test: `Tests/PaneTests/GitInfoTests.swift` (new)

- [ ] **Step 1: Write the failing tests**

Create `Tests/PaneTests/GitInfoTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import XCTest
@testable import Nusto

final class GitInfoSnapshotParseTests: XCTestCase {
    func testParse_cleanSyncedBranchWithUpstream() {
        let s = GitInfo.Snapshot.parse(
            branch: "master",
            porcelain: "",
            aheadBehindRaw: "0\t0"
        )
        XCTAssertEqual(s.branch, "master")
        XCTAssertFalse(s.isDirty)
        XCTAssertEqual(s.ahead, 0)
        XCTAssertEqual(s.behind, 0)
        XCTAssertTrue(s.hasUpstream)
        XCTAssertTrue(s.isRepo)
        XCTAssertEqual(s.state, .clean)
    }

    func testParse_dirtyBranchWithUpstream() {
        let s = GitInfo.Snapshot.parse(
            branch: "feat/ui",
            porcelain: " M Sources/Pane/PaneFooterBar.swift\n",
            aheadBehindRaw: "0\t0"
        )
        XCTAssertTrue(s.isDirty)
        XCTAssertEqual(s.state, .dirty)
    }

    func testParse_aheadOnlyIsClean() {
        let s = GitInfo.Snapshot.parse(
            branch: "master",
            porcelain: "",
            aheadBehindRaw: "0\t2"
        )
        XCTAssertEqual(s.ahead, 2)
        XCTAssertEqual(s.behind, 0)
        XCTAssertTrue(s.hasUpstream)
        XCTAssertEqual(s.state, .clean)
    }

    func testParse_behindOnlyIsClean() {
        let s = GitInfo.Snapshot.parse(
            branch: "master",
            porcelain: "",
            aheadBehindRaw: "3\t0"
        )
        XCTAssertEqual(s.ahead, 0)
        XCTAssertEqual(s.behind, 3)
        XCTAssertEqual(s.state, .clean)
    }

    func testParse_divergedBranchClean() {
        let s = GitInfo.Snapshot.parse(
            branch: "master",
            porcelain: "",
            aheadBehindRaw: "1\t2"
        )
        XCTAssertEqual(s.ahead, 2)
        XCTAssertEqual(s.behind, 1)
        XCTAssertEqual(s.state, .diverged)
    }

    func testParse_dirtyTrumpsDiverged() {
        let s = GitInfo.Snapshot.parse(
            branch: "master",
            porcelain: " M Sources/x.swift",
            aheadBehindRaw: "1\t2"
        )
        XCTAssertTrue(s.isDirty)
        XCTAssertEqual(s.state, .dirty)
    }

    func testParse_noUpstream_aheadBehindZero() {
        let s = GitInfo.Snapshot.parse(
            branch: "feat/local-only",
            porcelain: "",
            aheadBehindRaw: nil           // rev-list failed (no @{u})
        )
        XCTAssertFalse(s.hasUpstream)
        XCTAssertEqual(s.ahead, 0)
        XCTAssertEqual(s.behind, 0)
        XCTAssertEqual(s.state, .clean)
    }

    func testParse_detachedHeadOrEmptyBranch() {
        let s = GitInfo.Snapshot.parse(
            branch: "HEAD",
            porcelain: "",
            aheadBehindRaw: nil
        )
        // "HEAD" is the literal output of rev-parse --abbrev-ref on a
        // detached state. Treat it as in-repo but with no real branch.
        XCTAssertEqual(s.branch, "HEAD")
        XCTAssertTrue(s.isRepo)
    }

    func testParse_nilBranch_notARepo() {
        let s = GitInfo.Snapshot.parse(
            branch: nil,
            porcelain: nil,
            aheadBehindRaw: nil
        )
        XCTAssertFalse(s.isRepo)
        XCTAssertNil(s.branch)
    }
}

final class GitInfoResolveGitDirTests: XCTestCase {
    func testResolveGitDir_directRepo() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let dotGit = tmp.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: dotGit, withIntermediateDirectories: true)

        let resolved = GitInfo.resolveGitDir(forCwd: tmp.path)
        XCTAssertEqual(resolved?.standardizedFileURL.path, dotGit.standardizedFileURL.path)
    }

    func testResolveGitDir_worktreePointer() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let realGitDir = tmp.appendingPathComponent("real-gitdir")
        try FileManager.default.createDirectory(at: realGitDir, withIntermediateDirectories: true)

        let dotGitFile = tmp.appendingPathComponent(".git")
        try "gitdir: \(realGitDir.path)\n".write(to: dotGitFile, atomically: true, encoding: .utf8)

        let resolved = GitInfo.resolveGitDir(forCwd: tmp.path)
        XCTAssertEqual(resolved?.standardizedFileURL.path, realGitDir.standardizedFileURL.path)
    }

    func testResolveGitDir_notARepo() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        XCTAssertNil(GitInfo.resolveGitDir(forCwd: tmp.path))
    }

    private func makeTempDir() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("nusto-gittest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

```bash
swift test --filter GitInfo
```

Expected: all FAIL — `Snapshot.parse`, `resolveGitDir`, `BranchState`, `state`, `ahead`, `behind`, `hasUpstream` not defined.

- [ ] **Step 3: Reshape `Snapshot` and add `BranchState` + `parse` + `resolveGitDir`**

Replace the `Snapshot` struct in `Sources/Pane/GitInfo.swift` (around line 14-18) and add the new types/parsers. Full new content of the relevant section:

```swift
import Foundation
import Combine
import CoreServices

/// Branch health states surfaced through the footer chip color. dirty
/// trumps diverged when both apply (uncommitted work is the more
/// actionable signal). ahead-only or behind-only against upstream is
/// still considered clean — the working tree is consistent, the user
/// just needs to push or pull.
enum BranchState: Equatable {
    case clean
    case dirty
    case diverged
}

/// Lightweight git status fetcher used by the per-pane footer.
@MainActor
final class GitInfo: ObservableObject {
    struct Snapshot: Equatable {
        var branch: String?
        var isDirty: Bool
        var ahead: Int
        var behind: Int
        var hasUpstream: Bool
        var isRepo: Bool

        var state: BranchState {
            if isDirty { return .dirty }
            if hasUpstream && ahead > 0 && behind > 0 { return .diverged }
            return .clean
        }

        static let empty = Snapshot(
            branch: nil, isDirty: false, ahead: 0, behind: 0,
            hasUpstream: false, isRepo: false
        )

        /// Build a Snapshot from raw git command output.
        ///
        /// `branch`        — `git rev-parse --abbrev-ref HEAD`
        /// `porcelain`     — `git status --porcelain --untracked-files=no`
        /// `aheadBehindRaw`— `git rev-list --left-right --count @{u}...HEAD`
        ///                   format: `<behind>\t<ahead>` (left = upstream).
        ///                   nil when no upstream is configured.
        static func parse(
            branch: String?,
            porcelain: String?,
            aheadBehindRaw: String?
        ) -> Snapshot {
            guard let branchTrim = branch?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !branchTrim.isEmpty
            else {
                return .empty
            }
            let dirty = !(porcelain ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            var ahead = 0
            var behind = 0
            var hasUpstream = false
            if let raw = aheadBehindRaw?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty {
                // git output: "<behind>\t<ahead>"
                let parts = raw.split(whereSeparator: { $0 == "\t" || $0 == " " })
                if parts.count >= 2,
                   let b = Int(parts[0]),
                   let a = Int(parts[1]) {
                    behind = b
                    ahead = a
                    hasUpstream = true
                }
            }
            return Snapshot(
                branch: branchTrim,
                isDirty: dirty,
                ahead: ahead,
                behind: behind,
                hasUpstream: hasUpstream,
                isRepo: true
            )
        }
    }

    @Published private(set) var snapshotByCwd: [String: Snapshot] = [:]

    private var refreshTimers: [String: Timer] = [:]
    private let refreshInterval: TimeInterval = 5

    /// Asks for a snapshot of the given cwd. First call kicks off an
    /// async git query and starts a periodic refresh. Subsequent calls
    /// return whatever's cached.
    func snapshot(for cwd: String) -> Snapshot {
        if refreshTimers[cwd] == nil { schedule(cwd: cwd) }
        return snapshotByCwd[cwd] ?? .empty
    }

    private func schedule(cwd: String) {
        refresh(cwd: cwd)
        let t = Timer.scheduledTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh(cwd: cwd) }
        }
        refreshTimers[cwd] = t
    }

    private func refresh(cwd: String) {
        Task {
            let snap = await Task.detached { Self.runGit(cwd: cwd) }.value
            if snapshotByCwd[cwd] != snap {
                snapshotByCwd[cwd] = snap
            }
        }
    }

    /// Resolve `<cwd>/.git` to its actual directory. Worktrees use a
    /// `.git` file containing a `gitdir: <path>` pointer. Returns nil
    /// for cwds that aren't repos at all.
    nonisolated static func resolveGitDir(forCwd cwd: String) -> URL? {
        let dotGit = URL(fileURLWithPath: cwd).appendingPathComponent(".git")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDir)
        else { return nil }
        if isDir.boolValue {
            return dotGit.standardizedFileURL
        }
        // .git is a file → worktree pointer
        guard let text = try? String(contentsOf: dotGit, encoding: .utf8) else { return nil }
        for raw in text.split(whereSeparator: { $0.isNewline }) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let prefix = "gitdir:"
            guard line.hasPrefix(prefix) else { continue }
            let rest = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            let resolved: URL = (rest as NSString).isAbsolutePath
                ? URL(fileURLWithPath: rest)
                : URL(fileURLWithPath: cwd).appendingPathComponent(rest)
            return resolved.standardizedFileURL
        }
        return nil
    }

    nonisolated private static func runGit(cwd: String) -> Snapshot {
        let branch = git(["rev-parse", "--abbrev-ref", "HEAD"], cwd: cwd)
        guard let branchTrim = branch?.trimmingCharacters(in: .whitespacesAndNewlines),
              !branchTrim.isEmpty
        else {
            return .empty
        }
        let porcelain = git(["status", "--porcelain", "--untracked-files=no",
                              "--no-optional-locks"], cwd: cwd)
        let aheadBehindRaw = git(["rev-list", "--left-right", "--count",
                                   "@{u}...HEAD"], cwd: cwd)
        return Snapshot.parse(
            branch: branchTrim,
            porcelain: porcelain,
            aheadBehindRaw: aheadBehindRaw
        )
    }

    nonisolated private static func git(_ args: [String], cwd: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        let stdout = Pipe()
        let stderr = Pipe()
        p.standardOutput = stdout
        p.standardError = stderr
        do { try p.run() } catch { return nil }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
```

The compatibility shim: `Snapshot.empty` replaces the old `Snapshot(branch: nil, isDirty: false, isRepo: false)` initializer site for callers; everything else reads through computed properties.

- [ ] **Step 4: Run the tests to verify they pass**

```bash
swift test --filter GitInfo
swift build
```

Expected: GitInfoSnapshotParseTests + GitInfoResolveGitDirTests all PASS; build green (the existing `pathSegment` reads `snap?.branch` and `snap?.isDirty` which still work).

- [ ] **Step 5: Commit**

```bash
git add Sources/Pane/GitInfo.swift Tests/PaneTests/GitInfoTests.swift
git commit -m "$(cat <<'EOF'
feat(git): extend GitInfo.Snapshot with ahead/behind/upstream + state

Adds the data-model layer for the new branch chip: BranchState (clean /
dirty / diverged), ahead/behind counts, hasUpstream flag, and a pure
parser separate from process invocations. Worktree resolution helper
included so the upcoming FSEvents watcher can find the real git dir.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 5: GitInfo parallel git spawn

**Issue 8 — performance.** Spawn the three git commands concurrently so wall time is max(rev-parse, status, rev-list) ≈ 30ms instead of 90ms serial.

**Files:**
- Modify: `Sources/Pane/GitInfo.swift`

- [ ] **Step 1: Convert `git` to async + run three commands in parallel**

In `Sources/Pane/GitInfo.swift`, replace `runGit` and the sync `git` helper with async versions:

```swift
    nonisolated private static func runGit(cwd: String) async -> Snapshot {
        async let branchTask        = git(["rev-parse", "--abbrev-ref", "HEAD"], cwd: cwd)
        async let porcelainTask     = git(["status", "--porcelain", "--untracked-files=no",
                                            "--no-optional-locks"], cwd: cwd)
        async let aheadBehindTask   = git(["rev-list", "--left-right", "--count",
                                            "@{u}...HEAD"], cwd: cwd)
        let branch       = await branchTask
        let porcelain    = await porcelainTask
        let aheadBehind  = await aheadBehindTask
        return Snapshot.parse(
            branch: branch,
            porcelain: porcelain,
            aheadBehindRaw: aheadBehind
        )
    }

    nonisolated private static func git(_ args: [String], cwd: String) async -> String? {
        await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
                p.arguments = args
                p.currentDirectoryURL = URL(fileURLWithPath: cwd)
                let stdout = Pipe()
                let stderr = Pipe()
                p.standardOutput = stdout
                p.standardError = stderr
                do { try p.run() } catch { cont.resume(returning: nil); return }
                p.waitUntilExit()
                guard p.terminationStatus == 0 else { cont.resume(returning: nil); return }
                let data = stdout.fileHandleForReading.readDataToEndOfFile()
                let s = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                cont.resume(returning: s)
            }
        }
    }
```

Update `refresh(cwd:)` to await:

```swift
    private func refresh(cwd: String) {
        Task { [weak self] in
            let snap = await Self.runGit(cwd: cwd)
            guard let self else { return }
            await MainActor.run {
                if self.snapshotByCwd[cwd] != snap {
                    self.snapshotByCwd[cwd] = snap
                }
            }
        }
    }
```

- [ ] **Step 2: Run all GitInfo tests + build**

```bash
swift test --filter GitInfo
swift build
```

Expected: green; existing parse-from-fixture tests still pass; build succeeds.

- [ ] **Step 3: Commit**

```bash
git add Sources/Pane/GitInfo.swift
git commit -m "$(cat <<'EOF'
perf(git): spawn rev-parse / status / rev-list in parallel

Shaves the per-cwd refresh from ~90ms (serial) down to ~max(30ms) using
async let. Sets up the FSEvents-driven refresh that follows: when an
event arrives we want the snapshot computed quickly enough that 250ms
debounce + git work fits comfortably under a second.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 6: GitInfo FSEvents + debounce + lifecycle

**Issue 8 — main course.** Replace the unconditional 5s timer with FSEvents on the resolved git dir, 250ms debounce, 60s safety timer, and active/inactive lifecycle hooks.

**Files:**
- Modify: `Sources/Pane/GitInfo.swift`
- Modify: `Sources/App/AppModel.swift`

- [ ] **Step 1: Replace the timer-only schedule with FSEvents primary + 60s safety**

In `Sources/Pane/GitInfo.swift`, replace the `refreshTimers` storage and `schedule(cwd:)` with:

```swift
    private struct CwdWatcher {
        var fsStream: FSEventStreamRef?
        var safetyTimer: Timer?
        var debounceTask: Task<Void, Never>?
        var lastRefresh: Date = .distantPast
    }

    private var watchersByCwd: [String: CwdWatcher] = [:]
    private var isAppActive: Bool = true
    private let safetyInterval: TimeInterval = 60

    /// Asks for a snapshot of the given cwd. First call registers an
    /// FSEvents watcher on the cwd's git dir + a 60s safety timer, and
    /// kicks off an immediate refresh.
    func snapshot(for cwd: String) -> Snapshot {
        if watchersByCwd[cwd] == nil { startWatching(cwd: cwd) }
        return snapshotByCwd[cwd] ?? .empty
    }

    /// Tell GitInfo whether the app is in the foreground. While
    /// inactive, the safety timer is paused. On reactivate, all known
    /// cwds get an immediate refresh — that's exactly the moment the
    /// user is about to glance at the chip.
    func setAppActive(_ active: Bool) {
        guard isAppActive != active else { return }
        isAppActive = active
        if active {
            for cwd in watchersByCwd.keys {
                refresh(cwd: cwd)
                resumeSafetyTimer(cwd: cwd)
            }
        } else {
            for (cwd, var w) in watchersByCwd {
                w.safetyTimer?.invalidate()
                w.safetyTimer = nil
                watchersByCwd[cwd] = w
            }
        }
    }

    private func startWatching(cwd: String) {
        var watcher = CwdWatcher()
        watchersByCwd[cwd] = watcher
        refresh(cwd: cwd)

        guard let gitDir = Self.resolveGitDir(forCwd: cwd) else {
            // Not a repo — nothing to watch, but we keep the entry so
            // we don't re-attempt on every snapshot read.
            return
        }
        let paths = [gitDir.path] as CFArray
        var ctx = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let g = Unmanaged<GitInfo>.fromOpaque(info).takeUnretainedValue()
            let pathArr = unsafeBitCast(paths, to: CFArray.self) as! [String]
            let n = Int(count)
            let touched = (0..<n).map { pathArr[$0] }
            Task { @MainActor in g.onFSEvents(cwd: cwd, paths: touched) }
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
            0.05, flags
        ) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        watcher.fsStream = stream
        watchersByCwd[cwd] = watcher

        if isAppActive { resumeSafetyTimer(cwd: cwd) }
    }

    private func resumeSafetyTimer(cwd: String) {
        guard var w = watchersByCwd[cwd] else { return }
        w.safetyTimer?.invalidate()
        w.safetyTimer = Timer.scheduledTimer(withTimeInterval: safetyInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self,
                      let last = self.watchersByCwd[cwd]?.lastRefresh
                else { return }
                if Date().timeIntervalSince(last) >= self.safetyInterval - 0.5 {
                    self.refresh(cwd: cwd)
                }
            }
        }
        watchersByCwd[cwd] = w
    }

    private func onFSEvents(cwd: String, paths: [String]) {
        let interestingNames: Set<String> = [
            "HEAD", "index", "packed-refs",
            "MERGE_HEAD", "REBASE_HEAD", "CHERRY_PICK_HEAD", "FETCH_HEAD",
            "ORIG_HEAD"
        ]
        let interesting = paths.contains { p in
            let leaf = (p as NSString).lastPathComponent
            if interestingNames.contains(leaf) { return true }
            return p.contains("/refs/heads/") || p.contains("/refs/remotes/")
        }
        guard interesting else { return }
        guard var w = watchersByCwd[cwd] else { return }
        w.debounceTask?.cancel()
        w.debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
            self?.refresh(cwd: cwd)
        }
        watchersByCwd[cwd] = w
    }

    private func refresh(cwd: String) {
        Task { [weak self] in
            let snap = await Self.runGit(cwd: cwd)
            guard let self else { return }
            await MainActor.run {
                if self.snapshotByCwd[cwd] != snap {
                    self.snapshotByCwd[cwd] = snap
                }
                if var w = self.watchersByCwd[cwd] {
                    w.lastRefresh = Date()
                    self.watchersByCwd[cwd] = w
                }
            }
        }
    }

    deinit {
        for w in watchersByCwd.values {
            if let s = w.fsStream {
                FSEventStreamStop(s)
                FSEventStreamInvalidate(s)
                FSEventStreamRelease(s)
            }
            w.safetyTimer?.invalidate()
        }
    }
```

Delete the now-unused `refreshTimers` property, the old `schedule(cwd:)`, and the old `refresh(cwd:)` body that was kept for Task 5 — both are replaced above.

- [ ] **Step 2: Wire app lifecycle in AppModel**

In `Sources/App/AppModel.swift`, find the `init()` body (around line 200-230 — where `GhosttyActionDispatcher` sinks are registered). Add a new GitInfo bridge:

```swift
        // Pause / resume GitInfo's safety polling around app activity.
        // The FSEvents watchers stay subscribed (kernel-driven, free
        // when idle) so the chip is fresh the moment the user comes back.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil, queue: .main
        ) { _ in
            Task { @MainActor in
                GitInfoCoordinator.shared.setAppActive(true)
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willResignActiveNotification,
            object: nil, queue: .main
        ) { _ in
            Task { @MainActor in
                GitInfoCoordinator.shared.setAppActive(false)
            }
        }
```

Add a small singleton coordinator at the top of `Sources/Pane/GitInfo.swift`:

```swift
/// Process-wide coordinator that fans `setAppActive` out to every
/// live `GitInfo` instance. Each pane owns its own GitInfo (via
/// @StateObject on PaneFooterBar), so a singleton broker is the
/// simplest way to route lifecycle without threading the AppModel
/// reference through every footer.
@MainActor
final class GitInfoCoordinator {
    static let shared = GitInfoCoordinator()
    private var instances: [WeakBox] = []

    private struct WeakBox { weak var ref: GitInfo? }

    func register(_ g: GitInfo) {
        instances.append(WeakBox(ref: g))
        instances.removeAll { $0.ref == nil }
    }

    func setAppActive(_ active: Bool) {
        instances.removeAll { $0.ref == nil }
        for box in instances { box.ref?.setAppActive(active) }
    }
}
```

In `GitInfo.init()` (or the implicit one) — add an explicit `init` if missing — register with the coordinator:

```swift
    init() {
        Task { @MainActor in
            GitInfoCoordinator.shared.register(self)
        }
    }
```

- [ ] **Step 3: Build + run all existing tests**

```bash
swift build
swift test
```

Expected: clean build, all green. (FSEvents code paths can't be unit-tested without a real fs; we cover them by hand and rely on the existing parse tests for correctness of the data layer.)

- [ ] **Step 4: Manual smoke check (notes for the reviewer, no automation)**

Open the app pointing at this repo, then in another terminal:
```
touch ~/.tmp-trigger
git -C /Users/quying/work/worktree_path/nusto commit --allow-empty -m "smoke"
```

Within ~300ms the chip should show `↑1`. Run `git push` (or simulate by resetting the upstream ref) and confirm it returns to clean.

- [ ] **Step 5: Commit**

```bash
git add Sources/Pane/GitInfo.swift Sources/App/AppModel.swift
git commit -m "$(cat <<'EOF'
perf(git): replace 5s polling with FSEvents + 60s safety timer

Watches the resolved git dir (HEAD / index / refs/heads / refs/remotes /
*_HEAD / packed-refs) and refreshes within ~300ms of any commit, fetch,
or checkout. Safety timer pauses while the app is backgrounded; on
reactivate every cwd gets an immediate refresh so the chip is fresh the
moment the user looks at it.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 7: CopiedToast reusable view

**Issues 6 + 7 prerequisite.** Tiny SwiftUI view used by both path-copy and branch-copy.

**Files:**
- Create: `Sources/Pane/CopiedToast.swift`

- [ ] **Step 1: Write the view**

Create `Sources/Pane/CopiedToast.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// Small green pill that appears above a tappable footer element when
/// the user clicks to copy. Used by the path segment and branch chip.
/// Self-contained: parent flips `visible` to true, view animates in,
/// caller's task hides it after ~900ms.
struct CopiedToast: View {
    let message: String
    let visible: Bool
    let reduceMotion: Bool

    var body: some View {
        Text(message)
            .font(.system(size: 10, weight: .medium))
            .foregroundColor(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color(red: 46/255, green: 160/255, blue: 67/255).opacity(0.95))
            )
            .opacity(visible ? 1 : 0)
            .offset(y: visible ? 0 : 4)
            .animation(
                reduceMotion
                    ? .easeInOut(duration: 0.12)
                    : .easeOut(duration: 0.18),
                value: visible
            )
            .allowsHitTesting(false)
    }
}
```

- [ ] **Step 2: Build to verify it compiles**

```bash
swift build
```

Expected: clean.

- [ ] **Step 3: Commit**

```bash
git add Sources/Pane/CopiedToast.swift
git commit -m "$(cat <<'EOF'
feat(pane): add CopiedToast reusable view

Used by upcoming path / branch copy interactions. Slides up 4pt and
fades in over 180ms (120ms with reduce-motion).

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 8: BranchIconShape Powerline glyph + state colors

**Issue 7 prerequisite.** SwiftUI `Shape` for the icon and a small color extension on `BranchState`.

**Files:**
- Create: `Sources/Pane/BranchIconShape.swift`

- [ ] **Step 1: Write the shape + view**

Create `Sources/Pane/BranchIconShape.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI

/// Powerline-style branch glyph used in the per-pane footer.
/// Drawn in a 14×14 viewBox; renders crisply at 11×11 in the footer.
struct BranchIconShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 14
        var p = Path()
        // vertical commit lane
        p.move(to: CGPoint(x: 3 * s, y: 2.5 * s))
        p.addLine(to: CGPoint(x: 3 * s, y: 11.5 * s))
        // branch off: horizontal then up
        p.move(to: CGPoint(x: 3 * s, y: 8 * s))
        p.addLine(to: CGPoint(x: 7 * s, y: 8 * s))
        p.addLine(to: CGPoint(x: 9 * s, y: 6 * s))
        p.addLine(to: CGPoint(x: 9 * s, y: 3 * s))
        return p
    }
}

/// Three filled commit dots overlaid on the branch lines. Same viewBox.
struct BranchIconDots: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 14
        let r: CGFloat = 1.2 * s
        let centers: [(CGFloat, CGFloat)] = [(3, 2.5), (3, 11.5), (9, 3)]
        var p = Path()
        for (cx, cy) in centers {
            p.addEllipse(in: CGRect(
                x: cx * s - r, y: cy * s - r,
                width: 2 * r, height: 2 * r
            ))
        }
        return p
    }
}

/// Composite branch icon — strokes the branch lines and fills the
/// commit dots in a single tinted color.
struct BranchIcon: View {
    let color: Color
    var size: CGFloat = 11

    var body: some View {
        ZStack {
            BranchIconShape()
                .stroke(color, style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
            BranchIconDots()
                .fill(color)
        }
        .frame(width: size, height: size)
    }
}

extension BranchState {
    /// Color shared by the branch icon and the branch name text.
    /// dirty trumps diverged at the state level (see `Snapshot.state`).
    var color: Color {
        switch self {
        case .clean:
            return Color(red: 158/255, green: 227/255, blue: 125/255)  // #9ee37d
        case .dirty:
            return Color(red: 255/255, green: 209/255, blue: 102/255)  // #ffd166
        case .diverged:
            return Color(red: 255/255, green: 138/255, blue: 138/255)  // #ff8a8a
        }
    }
}
```

- [ ] **Step 2: Build**

```bash
swift build
```

Expected: clean.

- [ ] **Step 3: Commit**

```bash
git add Sources/Pane/BranchIconShape.swift
git commit -m "$(cat <<'EOF'
feat(pane): add BranchIconShape Powerline glyph + state colors

Self-drawn SwiftUI Shape avoids depending on Powerline-patched terminal
fonts. BranchState.color extension keeps the icon and the branch name
in the same tint per state (clean green / dirty amber / diverged red).

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 9: BranchChip view

**Issue 7.** The full chip: icon + name + ahead/behind + click-to-copy + hover affordance.

**Files:**
- Create: `Sources/Pane/BranchChip.swift`

- [ ] **Step 1: Write the view**

Create `Sources/Pane/BranchChip.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import SwiftUI
import AppKit

/// Footer branch chip — icon + name + ahead/behind + click to copy.
/// Color tracks BranchState (icon + name share one tint).
struct BranchChip: View {
    let snap: GitInfo.Snapshot
    let onCopy: (String) -> Void

    @State private var hovered = false

    private static let aheadColor  = Color(red: 130/255, green: 210/255, blue: 255/255)  // #82d2ff
    private static let behindColor = Color(red: 255/255, green: 138/255, blue: 138/255)  // #ff8a8a

    var body: some View {
        let tint = snap.state.color
        HStack(spacing: 4) {
            BranchIcon(color: tint)
            Text(snap.branch ?? "?")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(tint)
            if snap.hasUpstream {
                if snap.ahead > 0 {
                    Text("↑\(snap.ahead)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(Self.aheadColor)
                }
                if snap.behind > 0 {
                    Text("↓\(snap.behind)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(Self.behindColor)
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .background(
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(hovered ? Color.white.opacity(0.06) : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture {
            if let name = snap.branch, !name.isEmpty {
                onCopy(name)
            }
        }
    }
}
```

- [ ] **Step 2: Build**

```bash
swift build
```

Expected: clean.

- [ ] **Step 3: Commit**

```bash
git add Sources/Pane/BranchChip.swift
git commit -m "$(cat <<'EOF'
feat(pane): add BranchChip with state colors + click-to-copy

Pulls together the icon + name + ahead/behind indicators. Click copies
branch name; the parent footer renders the toast.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 10: Wire path click-to-copy + toast in PaneFooterBar

**Issue 6.**

**Files:**
- Modify: `Sources/Pane/PaneFooterBar.swift:248-303`

- [ ] **Step 1: Replace pathSegment with copy-aware version + branch chip rendering**

In `Sources/Pane/PaneFooterBar.swift`, find `FooterRow` struct's `@State` declarations near line 88:

```swift
    @State private var isCtxPopoverOpen = false
    @State private var ctxHovered = false
    @State private var isModelPopoverOpen = false
    @State private var isEffortPopoverOpen = false
```

Add:

```swift
    @State private var pathToastVisible = false
    @State private var branchToastVisible = false
    @State private var pathToastTask: Task<Void, Never>?
    @State private var branchToastTask: Task<Void, Never>?
```

Replace `pathSegment(cwd:snap:)` (lines 250-295) with:

```swift
    @ViewBuilder
    private func pathSegment(cwd: String?, snap: GitInfo.Snapshot?) -> some View {
        if let cwd {
            HStack(spacing: 4) {
                Text(homeRelative(cwd))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Color(red: 207/255, green: 209/255, blue: 213/255))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(pathHovered ? Color.white.opacity(0.06) : Color.clear)
                    )
                    .background(
                        Group {
                            if commandHeld && pathHovered {
                                Rectangle()
                                    .fill(Palette.cyan)
                                    .frame(height: 1)
                                    .offset(y: 8)
                            }
                        },
                        alignment: .bottom
                    )
                    .overlay(alignment: .top) {
                        CopiedToast(
                            message: "路径已复制",
                            visible: pathToastVisible,
                            reduceMotion: appModel.settings.appearance.reduceMotion
                        )
                        .offset(y: -22)
                    }
                    .onHover { pathHovered = $0 }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if NSEvent.modifierFlags.contains(.command) {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cwd)])
                        } else {
                            copyToPasteboard(cwd)
                            triggerPathToast()
                        }
                    }

                if let snap, snap.isRepo, !(snap.branch ?? "").isEmpty {
                    Text("on")
                        .font(.system(size: 11))
                        .foregroundColor(Color(red: 90/255, green: 93/255, blue: 98/255))
                    BranchChip(snap: snap) { name in
                        copyToPasteboard(name)
                        triggerBranchToast()
                    }
                    .overlay(alignment: .top) {
                        CopiedToast(
                            message: "分支已复制",
                            visible: branchToastVisible,
                            reduceMotion: appModel.settings.appearance.reduceMotion
                        )
                        .offset(y: -22)
                    }
                }
            }
        }
    }

    private func copyToPasteboard(_ s: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(s, forType: .string)
    }

    private func triggerPathToast() {
        pathToastTask?.cancel()
        pathToastVisible = true
        pathToastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 900_000_000)
            if !Task.isCancelled { pathToastVisible = false }
        }
    }

    private func triggerBranchToast() {
        branchToastTask?.cancel()
        branchToastVisible = true
        branchToastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 900_000_000)
            if !Task.isCancelled { branchToastVisible = false }
        }
    }
```

(The `if let snap, snap.isRepo, !(snap.branch ?? "").isEmpty` form keeps `snap.branch` readable inside the block via the chip without binding an unused local.)

- [ ] **Step 2: Build + manual UI smoke**

```bash
swift build
```

Expected: clean.

Manually: open a workspace with a git cwd, click the path → copies absolute path + 路径已复制 toast; ⌘+click → still reveals in Finder; click the branch → copies branch name + 分支已复制 toast. Branch state color matches dirty / clean / diverged correctly.

- [ ] **Step 3: Commit**

```bash
git add Sources/Pane/PaneFooterBar.swift
git commit -m "$(cat <<'EOF'
feat(footer): clickable path + branch chip with copy toasts

Path: plain click copies absolute cwd to pasteboard with 路径已复制 toast;
⌘+click preserves the existing reveal-in-Finder behavior. Branch: switch
from raw text + dirty asterisk to BranchChip — Powerline-style icon,
state-driven color, ahead/behind indicators, click-to-copy with
分支已复制 toast.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 11: ClaudeTranscriptScanner — emit content events

**Issue 1, part 1.** Walk `message.content[]` on assistant + user lines and emit `.toolUse / .toolResult / .assistantText / .userMessage` so the per-item breakdown populates.

**Files:**
- Modify: `Sources/Context/Streaming/ClaudeTranscriptScanner.swift:187-277`

- [ ] **Step 1: Add a per-(cwd, sessionId) turn counter and thread the URL through**

In `Sources/Context/Streaming/ClaudeTranscriptScanner.swift`, add a property near line 29:

```swift
    /// Per-session turn counter. Claude transcripts don't carry an
    /// explicit turn index; we increment on every user line that
    /// contains real text content (not just tool_result wrappers).
    /// Key: `<cwd>::<sessionFilenameStem>`.
    private var turnByKey: [String: Int] = [:]
```

Update `tailScan(url:lines:)` to pass the URL:

```swift
        for line in allLines.suffix(n) { processLine(line, url: url) }
```

Update `readNewBytes(at:)` to pass URL:

```swift
        for line in text.components(separatedBy: "\n") where !line.isEmpty {
            processLine(line, url: url)
        }
```

Change `processLine`'s signature:

```swift
    private func processLine(_ line: String, url: URL) {
```

- [ ] **Step 2: Add content-event emission alongside the existing usage path**

Replace the `if type == "assistant"` ... `else if type == "user"` block with:

```swift
        let timestamp = (obj["timestamp"] as? String).flatMap {
            ISO8601DateFormatter().date(from: $0)
        } ?? Date()
        let sessionStem = url.deletingPathExtension().lastPathComponent
        let turnKey = "\(cwd)::\(sessionStem)"
        let matchedPanes = panesMatching(cwd: cwd)

        if type == "assistant" {
            // --- Usage (context bar) ---
            if let usage = message["usage"] as? [String: Any] {
                let event = StreamEvent.usage(.init(
                    inputTokens: usage["input_tokens"] as? Int ?? 0,
                    outputTokens: usage["output_tokens"] as? Int ?? 0,
                    cacheCreationInputTokens: usage["cache_creation_input_tokens"] as? Int ?? 0,
                    cacheReadInputTokens: usage["cache_read_input_tokens"] as? Int ?? 0
                ))
                let model = message["model"] as? String
                if let model { registry.claudeDefaultModel = model }
                for paneId in matchedPanes {
                    let store = storeProvider(paneId)
                    store.applyClaudeModelContextWindow(modelId: model)
                    store.ingest(event)
                    if let model { registry.setModel(model, for: paneId) }
                }
            }

            // --- Assistant content blocks ---
            let content = message["content"] as? [[String: Any]] ?? []
            let currentTurn = turnByKey[turnKey] ?? 0
            for item in content {
                guard let kind = item["type"] as? String else { continue }
                switch kind {
                case "text":
                    let text = item["text"] as? String ?? ""
                    guard !text.isEmpty else { continue }
                    let evt = StreamEvent.assistantText(.init(text: text, turnIndex: currentTurn))
                    for paneId in matchedPanes {
                        storeProvider(paneId).ingest(evt)
                    }
                case "tool_use":
                    guard let id = item["id"] as? String,
                          let name = item["name"] as? String,
                          let input = item["input"] as? [String: Any]
                    else { continue }
                    let strArgs: [String: String] = Dictionary(uniqueKeysWithValues:
                        input.compactMap { (k, v) -> (String, String)? in
                            if let s = v as? String { return (k, s) }
                            if let n = v as? NSNumber { return (k, n.stringValue) }
                            return nil
                        }
                    )
                    let evt = StreamEvent.toolUse(.init(
                        name: name, arguments: strArgs, id: id
                    ))
                    for paneId in matchedPanes {
                        storeProvider(paneId).ingest(evt)
                    }
                    // Subagent dispatch (Task tool) — preserve existing routing.
                    if name == "Task" {
                        let subagentType = input["subagent_type"] as? String ?? ""
                        let descriptionRaw = input["description"] as? String ?? ""
                        let firstLine = descriptionRaw.split(separator: "\n").first.map(String.init) ?? ""
                        let description = String(firstLine.prefix(120))
                        let modelOverrideRaw = input["model"] as? String
                        let modelOverride: String? = (modelOverrideRaw?.isEmpty ?? true) ? nil : modelOverrideRaw
                        let dispatch = SubagentDispatch(
                            id: id,
                            subagentType: subagentType,
                            modelOverride: modelOverride,
                            description: description,
                            prompt: input["prompt"] as? String ?? "",
                            timestamp: timestamp
                        )
                        for paneId in matchedPanes {
                            let parentLabel = registry.aiModelByPaneId[paneId]
                                .map(PaneFooterBar.prettyModel)
                            subagentStoreProvider(paneId).ingestDispatch(dispatch, parentModelLabel: parentLabel)
                        }
                    }
                default:
                    continue
                }
            }
        } else if type == "user" {
            let msgContent = message["content"] as? [[String: Any]] ?? []
            // First decide: is this a real user prompt, or only tool_results?
            let hasPlainText = msgContent.contains { item in
                (item["type"] as? String) == "text" && !((item["text"] as? String) ?? "").isEmpty
            }
            if hasPlainText {
                let nextTurn = (turnByKey[turnKey] ?? 0) + 1
                turnByKey[turnKey] = nextTurn
                for item in msgContent where (item["type"] as? String) == "text" {
                    let text = item["text"] as? String ?? ""
                    guard !text.isEmpty else { continue }
                    let evt = StreamEvent.userMessage(.init(text: text, turnIndex: nextTurn))
                    for paneId in matchedPanes {
                        storeProvider(paneId).ingest(evt)
                    }
                }
            }
            for item in msgContent {
                guard (item["type"] as? String) == "tool_result",
                      let id = item["tool_use_id"] as? String
                else { continue }
                let isError = item["is_error"] as? Bool ?? false
                let contentStr = (item["content"] as? String)
                    ?? (item["content"] as? [[String: Any]])?
                        .compactMap { $0["text"] as? String }
                        .joined(separator: "\n")
                    ?? ""
                let evt = StreamEvent.toolResult(.init(
                    toolUseId: id,
                    content: contentStr
                ))
                for paneId in matchedPanes {
                    storeProvider(paneId).ingest(evt)
                }
                let result = SubagentResult(id: id, isError: isError, timestamp: timestamp)
                for paneId in matchedPanes {
                    subagentStoreProvider(paneId).ingestResult(result)
                }
            }
        }
```

(Verify the existing `StreamEvent` cases match these field names; if any of `assistantText`, `userMessage`, `toolUse`, `toolResult` use slightly different field names in `StreamEvent.swift`, adjust the call sites here. The implementation in `ContextInventoryStore.ingest()` already references these tags.)

- [ ] **Step 3: Build + run existing context tests**

```bash
swift build
swift test --filter ContextTests
```

Expected: clean build + green tests. If a `StreamEvent` case has a slightly different shape, fix the call site to match.

- [ ] **Step 4: Commit**

```bash
git add Sources/Context/Streaming/ClaudeTranscriptScanner.swift
git commit -m "$(cat <<'EOF'
feat(context): emit per-item events from claude transcript content

Walks message.content[] on assistant / user lines and emits
.assistantText / .toolUse / .toolResult / .userMessage in addition to
the existing .usage events. Populates the popover's per-item breakdown
that's been silently empty since launch.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 12: ClaudeTranscriptScanner — full-file bootstrap

**Issue 1, part 2.** Replace `tailScan(lines: 12)` with a full-file scan on first attach so older content events backfill.

**Files:**
- Modify: `Sources/Context/Streaming/ClaudeTranscriptScanner.swift:103-144`

- [ ] **Step 1: Replace `tailScan` with `bootstrapScan` (full file end-to-end)**

Replace `bootstrapExistingFiles` and `tailScan` in `Sources/Context/Streaming/ClaudeTranscriptScanner.swift`:

```swift
    private func bootstrapExistingFiles() {
        guard let enumerator = FileManager.default.enumerator(
            at: projectsURL,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        var candidates: [(URL, Date)] = []
        for case let url as URL in enumerator {
            guard url.pathExtension == "jsonl",
                  let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  v.isRegularFile == true else { continue }
            candidates.append((url, v.contentModificationDate ?? .distantPast))
        }
        let recent = candidates
            .sorted(by: { $0.1 > $1.1 })
            .prefix(8)
            .map(\.0)
        for url in recent { bootstrapScan(url: url) }
    }

    /// Reads the entire JSONL file end-to-end and feeds every event
    /// through `processLine`. Used at attach time so per-item content
    /// events backfill — `tailScan(lines: 12)` (the old approach) only
    /// worked for usage events because the last assistant turn carries
    /// cumulative usage; per-item events spread across the whole file.
    private func bootstrapScan(url: URL) {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else {
            byteOffsets[url] = UInt64(0)
            return
        }
        for line in text.components(separatedBy: "\n") where !line.isEmpty {
            processLine(line, url: url)
        }
        byteOffsets[url] = UInt64(data.count)
    }
```

- [ ] **Step 2: Build + run all tests**

```bash
swift build
swift test
```

Expected: green.

- [ ] **Step 3: Manual smoke (notes for reviewer)**

Open the app on a running Claude session that already has 10+ turns in the transcript. The popover's category list should now show file names from earlier Reads, not just the most recent turn.

- [ ] **Step 4: Commit**

```bash
git add Sources/Context/Streaming/ClaudeTranscriptScanner.swift
git commit -m "$(cat <<'EOF'
feat(context): full-file bootstrap so per-item events backfill on attach

The old tail-scan worked for usage events (last assistant turn carries
cumulative totals) but missed everything else. Now we read the whole
JSONL on first attach. One-time cost per session file; FSEvents-driven
incremental reads continue from EOF afterwards.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 13: ContextPopoverContent — frosted header + stacked bar + ticks

**Issue 3, part 1.** Drop the cyan top line, redo the header typography, add the stacked bar + tick row.

**Files:**
- Modify: `Sources/Pane/ContextPopover/ContextPopoverContent.swift`

- [ ] **Step 1: Replace the body and header**

Open `Sources/Pane/ContextPopover/ContextPopoverContent.swift` and replace the body of the struct from `var body` through the helpers (lines 21-154). Use this drop-in replacement:

```swift
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            barAndTicks
            Divider().background(Color.white.opacity(0.06))

            ZStack {
                if store.allItems.isEmpty && store.totalTokens == 0 {
                    emptyState.transition(.opacity)
                } else if store.allItems.isEmpty {
                    sparseState.transition(.opacity)
                } else {
                    bodyList.transition(.opacity)
                }
            }
            .animation(
                nustoAnimation(.nustoInline, reduceMotion: reduceMotion),
                value: store.allItems.isEmpty
            )

            Divider().background(Color.white.opacity(0.06))
            footer
        }
        .frame(width: 320)
        .frame(minHeight: 200, maxHeight: 460)
        .background(VisualEffect(material: .hudWindow, blending: .behindWindow))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
        )
        .shadow(color: Color.black.opacity(0.45), radius: 25, x: 0, y: 24)
        .shadow(color: Color.black.opacity(0.30), radius: 8,  x: 0, y: 8)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if store.isLoading {
                shimmerRect(width: 70, height: 26)
                shimmerRect(width: 30, height: 13)
            } else {
                Text(formatTokens(store.totalTokens))
                    .font(.system(size: 22, weight: .semibold, design: .default))
                    .foregroundStyle(.primary)
                    .monospacedDigit()
                Text("\(store.fillPercent)%")
                    .font(.system(size: 12))
                    .foregroundStyle(percentColor(store.fillPercent))
                    .monospacedDigit()
            }
            Spacer()
            Text("/ \(formatTokens(store.contextWindowMax))")
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    /// Stacked horizontal bar + per-category tick row. Hidden when
    /// there's no breakdown yet (sparse state).
    @ViewBuilder
    private var barAndTicks: some View {
        if !store.allItems.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                stackedBar
                tickRow
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        } else {
            // Reserve a thin strip so the header→divider gap doesn't jump
            // when items show up.
            Spacer().frame(height: 8)
        }
    }

    private var stackedBar: some View {
        let total = max(store.totalTokens, 1)
        return GeometryReader { geo in
            HStack(spacing: 0) {
                ForEach(visibleCategories, id: \.self) { cat in
                    let frac = CGFloat(store.tokens(in: cat)) / CGFloat(total)
                    Rectangle()
                        .fill(cat.color.opacity(0.85))
                        .frame(width: max(2, geo.size.width * frac))
                }
            }
        }
        .frame(height: 3)
        .background(Color.white.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 1.5))
    }

    private var tickRow: some View {
        HStack {
            ForEach(Array(visibleCategories.enumerated()), id: \.offset) { _, cat in
                let pct = Int((Double(store.tokens(in: cat)) / Double(max(store.totalTokens, 1))) * 100)
                Text("\(cat.label) \(pct)%")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color.white.opacity(0.45))
                if cat != visibleCategories.last { Spacer(minLength: 0) }
            }
        }
    }

    private var visibleCategories: [ContextCategory] {
        ContextCategory.allCases.filter { store.tokens(in: $0) > 0 }
    }

    private var bodyList: some View {
        CategoryList(store: store, reduceMotion: reduceMotion, allExpanded: $allExpanded)
            .padding(.horizontal, 0)
            .padding(.vertical, 4)
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black, location: 0.04),
                        .init(color: .black, location: 0.96),
                        .init(color: .clear, location: 1.0),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
            )
    }

    private var footer: some View {
        HStack {
            Text(footerLeftText)
                .font(.system(size: 10))
                .foregroundStyle(Color.white.opacity(0.42))
            Spacer()
            Text("expand")
                .font(.system(size: 10))
                .foregroundStyle(Color.white.opacity(0.42))
            Text("⇧E")
                .font(.system(size: 9.5, design: .monospaced))
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.white.opacity(0.06))
                )
                .foregroundStyle(Color.white.opacity(0.7))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var footerLeftText: String {
        let tier = store.contextWindowMax >= 1_000_000
            ? "1M"
            : "\(store.contextWindowMax / 1_000)k"
        return "ctx \(tier)"
    }

    private var sparseState: some View {
        VStack(spacing: 6) {
            Text("NO PER-FILE DATA YET")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .tracking(LetterSpacing.tag)
            Text("Send the first message to populate the breakdown.")
                .font(.system(size: 11))
                .foregroundColor(Palette.mutedText)
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 14)
        .padding(.vertical, 22)
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Text("NO CONTEXT YET")
                .font(Typography.tag)
                .foregroundColor(Palette.subtleText)
                .tracking(LetterSpacing.tag)
            Text(emptyStateHint)
                .font(.system(size: 11))
                .foregroundColor(Palette.mutedText)
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 14)
        .padding(.vertical, 22)
    }

    private var emptyStateHint: String {
        switch kind {
        case .claudeCode:
            return "Send the first message to populate the context inventory."
        case .codex:
            return "Waiting for the first turn from Codex…"
        default:
            return "Waiting for the AI session to start."
        }
    }

    private func percentColor(_ p: Int) -> Color {
        if p >= 95 { return Color(red: 255/255, green:  81/255, blue:  81/255) }
        if p >= 80 { return Color(red: 255/255, green: 161/255, blue:  74/255) }
        return Color(red: 130/255, green: 210/255, blue: 255/255)
    }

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

- [ ] **Step 2: Update PaneFooterBar's popover frame**

In `Sources/Pane/PaneFooterBar.swift`, find the existing popover at line 367-378:

```swift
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
```

Replace `.frame(width: 340)` with no frame (the popover view sets its own width / height bounds now):

```swift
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
        }
```

- [ ] **Step 3: Build + manual smoke**

```bash
swift build
```

Expected: clean.

Open the app and click the CTX chip. The popover should now:
- have NO cyan top line
- show the new typography
- show the stacked bar + tick row when there's data
- be 320pt wide
- top out at 460pt tall before scrolling
- show "NO PER-FILE DATA YET" before the per-item events show up
- show "NO CONTEXT YET" before any usage event lands

- [ ] **Step 4: Commit**

```bash
git add Sources/Pane/ContextPopover/ContextPopoverContent.swift Sources/Pane/PaneFooterBar.swift
git commit -m "$(cat <<'EOF'
feat(popover): apple-style frame + stacked bar + sparse-state copy

Drops the cyan top hairline, locks the popover to 320×{200,460}pt,
adds a 3pt stacked bar + per-category tick row, and splits the empty
state into "no usage yet" vs "have totals but no per-item data" so the
distinction is legible.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 14: Restyle CategoryList rows

**Issue 3, part 2.** Left-edge swatches on category rows; child rows indented with no swatch.

**Files:**
- Modify: `Sources/Pane/ContextPopover/CategoryList.swift`
- Modify: `Sources/Pane/ContextPopover/InventoryRow.swift`

- [ ] **Step 1: Rewrite category and child row views**

Replace `Sources/Pane/ContextPopover/CategoryList.swift` body (struct contents, lines 19-88):

```swift
struct CategoryList: View {
    @ObservedObject var store: ContextInventoryStore
    let reduceMotion: Bool
    @Binding var allExpanded: Bool
    @State private var expanded: Set<ContextCategory> = []

    var body: some View {
        ScrollView {
            VStack(spacing: 1) {
                ForEach(ContextCategory.allCases, id: \.self) { cat in
                    let total = store.tokens(in: cat)
                    if total > 0 {
                        categoryHeader(cat, total: total)
                        if expanded.contains(cat) {
                            ForEach(store.items(in: cat)) { item in
                                InventoryRow(item: item, isCached: cachedFraction(for: cat) > 0.5)
                                    .padding(.leading, 30)
                                    .padding(.trailing, 14)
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
        .scrollIndicators(.hidden)
        .onChange(of: allExpanded) { newValue in
            if newValue {
                expanded = Set(ContextCategory.allCases.filter { store.tokens(in: $0) > 0 })
            } else {
                expanded.removeAll()
            }
        }
    }

    private func categoryHeader(_ cat: ContextCategory, total: Int) -> some View {
        Button {
            if expanded.contains(cat) { expanded.remove(cat) } else { expanded.insert(cat) }
        } label: {
            HStack(spacing: 8) {
                Rectangle()
                    .fill(cat.color)
                    .frame(width: 3, height: 14)
                    .clipShape(RoundedRectangle(cornerRadius: 1))
                Text(cat.label)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundColor(Color.white.opacity(0.92))
                let n = store.items(in: cat).count
                if n > 1 {
                    Text("(\(n))")
                        .font(.system(size: 11))
                        .foregroundColor(Color.white.opacity(0.45))
                }
                Spacer()
                Text(formatK(total))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Color.white.opacity(0.55))
            }
            .padding(.horizontal, 14)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func cachedFraction(for cat: ContextCategory) -> Double {
        let items = store.items(in: cat)
        let total = items.reduce(0) { $0 + $1.tokenCount }
        let cached = items.reduce(0) { $0 + $1.cachedTokenCount }
        return total > 0 ? Double(cached) / Double(total) : 0
    }

    private func formatK(_ n: Int) -> String {
        if n < 1_000 { return "\(n)" }
        let k = Double(n) / 1_000.0
        return String(format: "%.1fk", k)
    }
}
```

Replace `Sources/Pane/ContextPopover/InventoryRow.swift` (the row body) with:

```swift
import SwiftUI

struct InventoryRow: View {
    let item: ContextItem
    let isCached: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(item.displayName)
                .font(.system(size: 11.5))
                .foregroundColor(Color.white.opacity(0.65))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Text(formatK(item.tokenCount))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundColor(Color.white.opacity(0.42))
                .monospacedDigit()
        }
        .frame(height: 18)
    }

    private func formatK(_ n: Int) -> String {
        if n < 1_000 { return "\(n)" }
        let k = Double(n) / 1_000.0
        return String(format: "%.1fk", k)
    }
}
```

- [ ] **Step 2: Build + smoke**

```bash
swift build
```

Expected: clean.

Open the popover with a populated session — categories show left-edge color swatches, item rows are quietly indented and ellipsize on long names, monospaced k values right-align cleanly.

- [ ] **Step 3: Commit**

```bash
git add Sources/Pane/ContextPopover/CategoryList.swift Sources/Pane/ContextPopover/InventoryRow.swift
git commit -m "$(cat <<'EOF'
style(popover): left-edge swatch on category rows, quieter children

Swatches read as data marks rather than UI chrome; child rows lose
their dot decoration and lean on indentation + softer text color so
the eye sweeps the value column cleanly.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 15: Slide-up popover open/close animation

**Issue 4.** Custom 220ms slide-up + 160ms slide-down with reduce-motion fallback.

**Files:**
- Modify: `Sources/Aesthetic/ModalTransition.swift` — add `.nustoPopover` curve + transition
- Modify: `Sources/Pane/ContextPopover/ContextPopoverContent.swift` — wrap content in animated transition
- Modify: `Sources/Pane/PaneFooterBar.swift` — drive `presented` flag

- [ ] **Step 1: Add the popover animation tokens**

In `Sources/Aesthetic/ModalTransition.swift`, append to the `extension Animation { ... }` block:

```swift
    /// 0.22s cubic-bezier(0.22, 1, 0.36, 1). Used for the context
    /// popover slide-up open. ease-out-expo curve so the panel decelerates
    /// firmly into place.
    static let nustoPopoverOpen: Animation =
        .timingCurve(0.22, 1, 0.36, 1, duration: 0.22)

    /// 0.16s ease-in for the close. Faster + accelerating so dismissal
    /// feels snappy.
    static let nustoPopoverClose: Animation =
        .timingCurve(0.4, 0, 1, 1, duration: 0.16)
```

And to the `extension AnyTransition { ... }`:

```swift
    /// Slide up 10pt + opacity in; slide down 6pt + opacity out.
    /// Used by the per-pane CTX popover.
    nonisolated(unsafe) static let nustoPopover: AnyTransition = .asymmetric(
        insertion: .modifier(
            active:    NustoPopoverModifier(offsetY: 10, opacity: 0),
            identity:  NustoPopoverModifier(offsetY: 0,  opacity: 1)
        ),
        removal: .modifier(
            active:    NustoPopoverModifier(offsetY: 6,  opacity: 0),
            identity:  NustoPopoverModifier(offsetY: 0,  opacity: 1)
        )
    )
```

Add the modifier struct at the bottom of the file:

```swift
private struct NustoPopoverModifier: ViewModifier {
    let offsetY: CGFloat
    let opacity: Double
    func body(content: Content) -> some View {
        content
            .offset(y: offsetY)
            .opacity(opacity)
    }
}
```

- [ ] **Step 2: Wrap popover content with the transition**

In `Sources/Pane/ContextPopover/ContextPopoverContent.swift`, change the outermost `body`:

```swift
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // ... existing body content ...
        }
        // ... existing modifiers ...
        .transition(.nustoPopover)
    }
```

(Add `.transition(.nustoPopover)` as the last modifier on the outer VStack-with-frame stack.)

- [ ] **Step 3: Drive the transition from `PaneFooterBar`**

The native `.popover` modifier doesn't respect inner transitions reliably. Wrap `ContextPopoverContent` in a small `Group` whose presence is driven by an internal-to-the-popover `@State` that flips one runloop after the popover appears:

In `Sources/Pane/PaneFooterBar.swift`, replace the existing `.popover { ... }` block with:

```swift
        .popover(
            isPresented: $isCtxPopoverOpen,
            attachmentAnchor: .rect(.bounds),
            arrowEdge: .top
        ) {
            CtxPopoverHost(
                store: store,
                kind: kind,
                reduceMotion: appModel.settings.appearance.reduceMotion
            )
        }
```

And add a host view at the end of the file:

```swift
/// Wrapper that defers showing the popover content for one runloop so
/// SwiftUI can apply the slide-up transition. Without this dance, the
/// content appears at its identity offset before the animation starts.
private struct CtxPopoverHost: View {
    @ObservedObject var store: ContextInventoryStore
    let kind: AIKind
    let reduceMotion: Bool

    @State private var presented = false

    var body: some View {
        Group {
            if presented {
                ContextPopoverContent(
                    store: store,
                    kind: kind,
                    reduceMotion: reduceMotion
                )
            }
        }
        .animation(
            reduceMotion
                ? .easeInOut(duration: 0.12)
                : .nustoPopoverOpen,
            value: presented
        )
        .onAppear {
            // One runloop hop so the asymmetric transition activates.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1)
                presented = true
            }
        }
    }
}
```

- [ ] **Step 4: Build + manual smoke**

```bash
swift build
```

Expected: clean.

Open the CTX popover repeatedly. It should slide up 10pt + fade in over ~220ms; close should be a snappier 160ms slide down. With `Reduce Motion` enabled in System Settings → Accessibility, both transitions collapse to a 120ms fade.

- [ ] **Step 5: Commit**

```bash
git add Sources/Aesthetic/ModalTransition.swift Sources/Pane/ContextPopover/ContextPopoverContent.swift Sources/Pane/PaneFooterBar.swift
git commit -m "$(cat <<'EOF'
feat(popover): slide-up open + slide-down close animation

Adds .nustoPopover transition (10pt slide-up insert, 6pt slide-down
remove) with separate open / close timing curves and a reduce-motion
fallback. CtxPopoverHost defers the inner content one runloop so the
transition has somewhere to start from.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Self-review

Run through this list before declaring the plan ready:

- [ ] **Spec coverage** — every spec section has a task that implements it:
  - Issue 1 (per-item breakdown) → Tasks 11, 12
  - Issue 2 (1M context default) → Task 1
  - Issue 3 (popover redesign) → Tasks 13, 14
  - Issue 4 (slide-up animation) → Task 15
  - Issue 5 (attention badge) → Tasks 2, 3
  - Issue 6 (path copy) → Task 10
  - Issue 7 (branch chip) → Tasks 7, 8, 9, 10
  - Issue 8 (git refresh strategy) → Tasks 4, 5, 6
- [ ] **Placeholder scan** — no TBD / TODO / "implement later" / "add appropriate handling".
- [ ] **Type consistency**:
  - `Snapshot.parse(branch:porcelain:aheadBehindRaw:)` is the same signature in Tasks 4 + 5
  - `BranchState` cases (clean / dirty / diverged) are stable across Tasks 4 + 8 + 9
  - `BranchIcon(color:)` consumes Color in Task 8 and is consumed by Task 9
  - `CopiedToast(message:visible:reduceMotion:)` is a `Bool` not `Binding<Bool>` in Tasks 7 + 10
  - `setAppActive(_:)` exists on both `GitInfo` and `GitInfoCoordinator` (Task 6)
- [ ] **Build + test smoke** at the end of every task

---

## Execution Handoff

Plan complete and saved to `docs/superpowers/plans/2026-05-07-context-popover-redesign.md`. Two execution options:

1. **Subagent-Driven (recommended)** — fresh subagent per task, review between tasks, fast iteration.
2. **Inline Execution** — execute tasks in this session using executing-plans, batch with checkpoints.

Which approach?
