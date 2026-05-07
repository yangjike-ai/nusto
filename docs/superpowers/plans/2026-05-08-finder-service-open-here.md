# Finder Service: Open in Nusto Here — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add macOS Finder Services entries that open the right-clicked folder (or file's parent directory) in Nusto, either as a new Workspace (with same-cwd reuse + footer toast cue) or as a new Pane (split-right) in the active Workspace.

**Architecture:** Three layers wire together. (1) `FinderService` NSObject exposes two `@objc` selector handlers and is registered as `NSApp.servicesProvider` in `applicationWillFinishLaunching`. (2) `WorkspaceController` gains `findWorkspace(matchingCwd:)` and a `splitFocusedRight(in:cwd:)` overload; `Workspace.init` is fixed to thread its `cwd` into the initial Pane (latent bug — `Workspace.cwd` was stored but never reached the spawning shell). (3) `AppModel` gains a small reusable footer-toast surface (`FooterToast` struct, `showFooterToast(_:duration:)`, 2s auto-clear cancellation `Task`) rendered by a new `FooterToastBar` SwiftUI view in the workspace area.

**Tech Stack:** Swift 5.10, SwiftUI, AppKit (`NSServicesProvider`, `NSPasteboard`), XCTest, XcodeGen (project regenerated from `project.yml`).

---

## File Structure

**New files:**
- `Sources/Services/FinderService.swift` — services provider + pasteboard parsing (~80 lines)
- `Sources/Pane/FooterToastBar.swift` — transient toast SwiftUI view (~60 lines)
- `Tests/ServicesTests/FinderServiceTests.swift` — pasteboard / dispatch logic
- `Tests/AppTests/FooterToastTests.swift` — `showFooterToast` publish + auto-clear
- `Scripts/refresh-services.sh` — dev-time `pbs -update` helper

**Modified files:**
- `Sources/Workspace/Workspace.swift` — thread `cwd` into initial `Pane.cwd`
- `Sources/Workspace/WorkspaceController.swift` — `findWorkspace(matchingCwd:)`, `splitFocusedRight(in:cwd:)` overload
- `Sources/App/AppModel.swift` — `FooterToast`, `showFooterToast`, `isReady` flag
- `Sources/App/AppDelegate.swift` — register `NSApp.servicesProvider`, raise main window post-action
- `Sources/App/ContentView.swift` — overlay `FooterToastBar` in workspace area
- `Resources/Info.plist` — `NSServices` array
- `project.yml` — register `Sources/Services` and `Tests/ServicesTests` paths
- `Tests/WorkspaceTests/WorkspaceControllerTests.swift` — extend with cwd / find / split-cwd cases

---

## Task 1: Thread `Workspace.cwd` into the initial Pane

**Why this exists:** `Workspace(name:cwd:)` currently stores the URL on the workspace but creates `Pane(kind: .terminal)` without a cwd. `PaneTreeView.swift:48` spawns the shell with `process: .shell(startingAt: pane.cwd)` — so the cwd was being silently dropped. The Finder service relies on this working.

**Files:**
- Modify: `Sources/Workspace/Workspace.swift:40-46`
- Modify: `Tests/WorkspaceTests/WorkspaceTests.swift` (add new test case)

- [ ] **Step 1.1: Write the failing test**

Append to `Tests/WorkspaceTests/WorkspaceTests.swift`:

```swift
func testInit_withCwd_seedsInitialPaneCwd() {
    let url = URL(fileURLWithPath: "/tmp/nusto-spec-init")
    let ws = Workspace(name: "spec", cwd: url)
    guard case .leaf(let pane) = ws.paneTree.root else {
        return XCTFail("Expected single leaf in fresh workspace")
    }
    XCTAssertEqual(pane.cwd, "/tmp/nusto-spec-init")
}

func testInit_withoutCwd_initialPaneCwdIsNil() {
    let ws = Workspace(name: "no-cwd")
    guard case .leaf(let pane) = ws.paneTree.root else {
        return XCTFail("Expected single leaf")
    }
    XCTAssertNil(pane.cwd)
}
```

- [ ] **Step 1.2: Run tests, expect failure**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/WorkspaceTests/testInit_withCwd_seedsInitialPaneCwd \
  test 2>&1 | tail -20
```

Expected: FAIL — `pane.cwd` is `nil`, not `"/tmp/nusto-spec-init"`.

- [ ] **Step 1.3: Fix `Workspace.init`**

Change `Sources/Workspace/Workspace.swift:40-46` from:

```swift
init(id: UUID = UUID(), name: String, cwd: URL? = nil, createdAt: Date = Date()) {
    self.id = id
    self.name = name
    self.cwd = cwd
    self.createdAt = createdAt
    self.paneTree = PaneTree(.leaf(Pane(kind: .terminal)))
}
```

to:

```swift
init(id: UUID = UUID(), name: String, cwd: URL? = nil, createdAt: Date = Date()) {
    self.id = id
    self.name = name
    self.cwd = cwd
    self.createdAt = createdAt
    self.paneTree = PaneTree(.leaf(Pane(kind: .terminal, cwd: cwd?.path)))
}
```

- [ ] **Step 1.4: Re-run tests, expect pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/WorkspaceTests test 2>&1 | tail -10
```

Expected: all WorkspaceTests pass.

- [ ] **Step 1.5: Commit**

```bash
git add Sources/Workspace/Workspace.swift Tests/WorkspaceTests/WorkspaceTests.swift
git commit -m "$(cat <<'EOF'
fix(workspace): seed initial Pane.cwd from Workspace.cwd

Workspace stored cwd on itself but built its initial pane without one,
so PaneTreeView.swift:48 always spawned the shell without a starting
directory. The Finder service depends on this working; restore the link
between Workspace.cwd and the spawn-time pane cwd.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 2: `WorkspaceController.findWorkspace(matchingCwd:)`

**Files:**
- Modify: `Sources/Workspace/WorkspaceController.swift`
- Modify: `Tests/WorkspaceTests/WorkspaceControllerTests.swift`

- [ ] **Step 2.1: Write the failing test**

Append to `Tests/WorkspaceTests/WorkspaceControllerTests.swift`:

```swift
func testFindWorkspaceMatchingCwd_returnsExactMatch() {
    let ctrl = WorkspaceController()
    let url = URL(fileURLWithPath: "/tmp/nusto-find-a")
    _ = ctrl.create(name: "A", cwd: url)
    let other = URL(fileURLWithPath: "/tmp/nusto-find-b")
    _ = ctrl.create(name: "B", cwd: other)
    XCTAssertEqual(ctrl.findWorkspace(matchingCwd: url)?.name, "A")
}

func testFindWorkspaceMatchingCwd_returnsNilWhenNoneMatch() {
    let ctrl = WorkspaceController()
    _ = ctrl.create(name: "X", cwd: URL(fileURLWithPath: "/tmp/x"))
    XCTAssertNil(ctrl.findWorkspace(matchingCwd: URL(fileURLWithPath: "/tmp/y")))
}

func testFindWorkspaceMatchingCwd_collapsesSymlinkVariants() {
    // /tmp on macOS is a symlink to /private/tmp. URLs that point at the
    // same canonical path (after resolvingSymlinksInPath) must collapse.
    let ctrl = WorkspaceController()
    let viaTmp = URL(fileURLWithPath: "/tmp/nusto-find-symlink")
    _ = ctrl.create(name: "S", cwd: viaTmp)
    let viaPrivate = URL(fileURLWithPath: "/private/tmp/nusto-find-symlink")
    XCTAssertEqual(ctrl.findWorkspace(matchingCwd: viaPrivate)?.name, "S")
}

func testFindWorkspaceMatchingCwd_picksMostRecentOnCollision() {
    let ctrl = WorkspaceController()
    let url = URL(fileURLWithPath: "/tmp/nusto-find-collide")
    _ = ctrl.create(name: "old", cwd: url)
    _ = ctrl.create(name: "new", cwd: url)
    XCTAssertEqual(ctrl.findWorkspace(matchingCwd: url)?.name, "new")
}
```

- [ ] **Step 2.2: Run tests, expect failure**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/WorkspaceControllerTests/testFindWorkspaceMatchingCwd_returnsExactMatch \
  test 2>&1 | tail -10
```

Expected: FAIL — `findWorkspace` does not exist.

- [ ] **Step 2.3: Add the method**

Append to `Sources/Workspace/WorkspaceController.swift` inside the class (above `injectDemoAIPanes`):

```swift
/// Returns the most-recently-created Workspace whose `cwd`, after symlink
/// resolution and standardization, matches `target`. Returns nil if no
/// such Workspace exists. Used by the Finder service to reuse an existing
/// Space rather than create a duplicate when the user picks
/// "New Workspace in Nusto Here" on a folder that's already open.
func findWorkspace(matchingCwd target: URL) -> Workspace? {
    let canonical = Self.canonicalizeCwd(target)
    return workspaces.last { ws in
        ws.cwd.map(Self.canonicalizeCwd) == canonical
    }
}

private static func canonicalizeCwd(_ url: URL) -> URL {
    url.resolvingSymlinksInPath().standardizedFileURL
}
```

- [ ] **Step 2.4: Re-run tests, expect pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/WorkspaceControllerTests test 2>&1 | tail -10
```

Expected: all four new tests pass.

- [ ] **Step 2.5: Commit**

```bash
git add Sources/Workspace/WorkspaceController.swift Tests/WorkspaceTests/WorkspaceControllerTests.swift
git commit -m "$(cat <<'EOF'
feat(workspace): findWorkspace(matchingCwd:) for finder-service reuse

Canonicalize via resolvingSymlinksInPath + standardizedFileURL so /tmp
and /private/tmp variants collapse. Returns the most-recently-created
match on collision (workspaces.last).

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 3: `splitFocusedRight(in:cwd:)` overload

**Files:**
- Modify: `Sources/Workspace/WorkspaceController.swift:93-97`
- Modify: `Tests/WorkspaceTests/WorkspaceControllerTests.swift`

- [ ] **Step 3.1: Write the failing test**

Append to `Tests/WorkspaceTests/WorkspaceControllerTests.swift`:

```swift
func testSplitFocusedRightWithCwd_threadsCwdToNewPane() {
    let ctrl = WorkspaceController()
    guard let workspaceId = ctrl.activeId else {
        return XCTFail("Expected initial workspace")
    }
    let originalIds = Set(
        ctrl.workspaces.first(where: { $0.id == workspaceId })?
            .paneTree.allPaneIds ?? []
    )
    ctrl.splitFocusedRight(in: workspaceId, cwd: URL(fileURLWithPath: "/tmp/nusto-split"))
    let updated = ctrl.workspaces.first(where: { $0.id == workspaceId })!
    let newId = updated.paneTree.allPaneIds.first { !originalIds.contains($0) }
    XCTAssertNotNil(newId)
    var foundCwd: String?
    var tree = updated.paneTree
    tree.updateLeaves { pane in
        if pane.id == newId { foundCwd = pane.cwd }
        return pane
    }
    XCTAssertEqual(foundCwd, "/tmp/nusto-split")
}
```

- [ ] **Step 3.2: Run, expect failure**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/WorkspaceControllerTests/testSplitFocusedRightWithCwd_threadsCwdToNewPane \
  test 2>&1 | tail -10
```

Expected: FAIL — overload doesn't exist.

- [ ] **Step 3.3: Extend the existing method with a default-argument cwd**

Replace `Sources/Workspace/WorkspaceController.swift:93-97` (the existing `splitFocusedRight(in:)`) with:

```swift
func splitFocusedRight(in workspaceId: UUID, cwd: URL? = nil) {
    guard let idx = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return }
    guard let focused = workspaces[idx].paneTree.focusedPaneId else { return }
    let pane = Pane(kind: .terminal, cwd: cwd?.path)
    workspaces[idx].paneTree.splitRight(of: focused, with: pane)
}
```

Existing callers (`ShortcutHandler`) continue to compile via the default argument.

- [ ] **Step 3.4: Re-run tests, expect pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/WorkspaceControllerTests test 2>&1 | tail -10
```

Expected: all WorkspaceControllerTests pass (including the existing `testSplitDoesNotDisposeExistingPaneIds` which calls the no-cwd form).

- [ ] **Step 3.5: Commit**

```bash
git add Sources/Workspace/WorkspaceController.swift Tests/WorkspaceTests/WorkspaceControllerTests.swift
git commit -m "$(cat <<'EOF'
feat(workspace): splitFocusedRight(in:cwd:) overload

Threads a cwd URL into the spawned Pane so the Finder service's
"New Pane in Nusto Here" can drop the user at the picked directory.
The no-arg form keeps the shortcut handler call site untouched.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 4: `AppModel.showFooterToast` + `FooterToast` model

**Files:**
- Modify: `Sources/App/AppModel.swift`
- Create: `Tests/AppTests/FooterToastTests.swift`

- [ ] **Step 4.1: Write the failing test**

Create `Tests/AppTests/FooterToastTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.

import XCTest
@testable import Nusto

final class FooterToastTests: XCTestCase {
    @MainActor
    private func makeIsolatedModel() -> AppModel {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-footer-toast-\(UUID())")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        return AppModel(
            persistence: WorkspacePersistence(directory: tempDir),
            settingsStore: SettingsStore(directory: tempDir),
            startsBackgroundServices: false
        )
    }

    @MainActor
    func testShowFooterToast_publishesMessage() {
        let app = makeIsolatedModel()
        app.showFooterToast("hello", duration: 10.0)
        XCTAssertEqual(app.footerToast?.message, "hello")
    }

    @MainActor
    func testShowFooterToast_autoClearsAfterDuration() async {
        let app = makeIsolatedModel()
        app.showFooterToast("bye", duration: 0.05)
        XCTAssertNotNil(app.footerToast)
        try? await Task.sleep(nanoseconds: 200_000_000) // 0.2s safety margin
        XCTAssertNil(app.footerToast)
    }

    @MainActor
    func testShowFooterToast_secondCallSupplantsFirst() async {
        let app = makeIsolatedModel()
        app.showFooterToast("first", duration: 0.05)
        app.showFooterToast("second", duration: 10.0)
        try? await Task.sleep(nanoseconds: 200_000_000)
        // The first call's auto-clear must NOT clear the second toast.
        XCTAssertEqual(app.footerToast?.message, "second")
    }
}
```

- [ ] **Step 4.2: Run, expect failure (compilation error)**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/FooterToastTests test 2>&1 | tail -15
```

Expected: build failure — `showFooterToast` and `footerToast` don't exist.

- [ ] **Step 4.3: Add `FooterToast` and the API to `AppModel`**

Add to `Sources/App/AppModel.swift`. First, add the type at file scope above `class AppModel` (or just below the existing top-level declarations near line 40):

```swift
struct FooterToast: Equatable {
    let id: UUID
    let message: String
}
```

Inside `AppModel`, add the published property near the existing `@Published` block (around `pendingWorkspaceClose`):

```swift
@Published var footerToast: FooterToast?
private var footerToastTask: Task<Void, Never>?
```

Add the API method (near the existing `requestCloseWorkspace` / `confirmPendingWorkspaceClose` group):

```swift
/// Shows a transient one-line message in the workspace area's footer
/// toast surface. Auto-clears after `duration`. Calling again before the
/// auto-clear cancels the previous timer and replaces the toast.
func showFooterToast(_ message: String, duration: TimeInterval = 2.0) {
    footerToastTask?.cancel()
    let toast = FooterToast(id: UUID(), message: message)
    footerToast = toast
    let nanos = UInt64(max(0, duration) * 1_000_000_000)
    footerToastTask = Task { @MainActor [weak self] in
        do {
            try await Task.sleep(nanoseconds: nanos)
        } catch {
            return // cancelled — newer toast won
        }
        if self?.footerToast?.id == toast.id {
            self?.footerToast = nil
        }
    }
}
```

- [ ] **Step 4.4: Run tests, expect pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/FooterToastTests test 2>&1 | tail -10
```

Expected: all three tests pass.

- [ ] **Step 4.5: Update XcodeGen project file (test source path was already covered by Tests/AppTests in `project.yml`, no change needed) and verify**

```bash
grep -n "Tests/AppTests" project.yml
```

Expected output: `      - path: Tests/AppTests` (already present, no edit needed).

- [ ] **Step 4.6: Commit**

```bash
git add Sources/App/AppModel.swift Tests/AppTests/FooterToastTests.swift
git commit -m "$(cat <<'EOF'
feat(app): reusable footer-toast surface on AppModel

Adds AppModel.footerToast (@Published) plus showFooterToast(_:duration:)
with cancellation-on-supplant. 2s default auto-clear; the duration
override exists for tests so we can validate clearing in <0.2s without
slowing the suite. Pattern mirrors PaneFooterBar's pathToastTask
(commit 9311214).

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 5: `FooterToastBar` SwiftUI view

**Files:**
- Create: `Sources/Pane/FooterToastBar.swift`

- [ ] **Step 5.1: Write the view**

Create `Sources/Pane/FooterToastBar.swift`:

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

import SwiftUI

/// Transient one-line status message rendered above the active pane's
/// footer. Source of truth is `AppModel.footerToast`; this view only
/// observes and animates. Auto-clearing logic lives in AppModel so the
/// signal stays accurate across view-tree rebuilds (e.g. workspace
/// switches).
struct FooterToastBar: View {
    let toast: FooterToast?

    var body: some View {
        ZStack {
            if let toast {
                Text(toast.message)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(.white.opacity(0.85))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        Capsule(style: .continuous)
                            .fill(.regularMaterial)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
                    )
                    .id(toast.id)
                    .transition(
                        .move(edge: .bottom)
                            .combined(with: .opacity)
                    )
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: toast?.id)
        .allowsHitTesting(false)
    }
}
```

- [ ] **Step 5.2: Build to verify it compiles**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -quiet build 2>&1 | tail -5
```

Expected: build succeeds. (No test for this view — visual surface, verified manually in Task 13.)

- [ ] **Step 5.3: Commit**

```bash
git add Sources/Pane/FooterToastBar.swift
git commit -m "$(cat <<'EOF'
feat(pane): FooterToastBar view bound to AppModel.footerToast

Capsule-shaped, regularMaterial-backed, monospaced text with a
slide-up + fade transition keyed to toast id so back-to-back toasts
re-trigger the animation. allowsHitTesting(false) keeps it
non-interactive — pure status surface.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 6: Render `FooterToastBar` in the workspace area

**Files:**
- Modify: `Sources/App/ContentView.swift:190-202`

- [ ] **Step 6.1: Anchor the toast to the workspace area**

Replace the `workspaceArea` computed property in `Sources/App/ContentView.swift` (currently lines 190-202) with:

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
    .overlay(alignment: .bottomTrailing) {
        FooterToastBar(toast: appModel.footerToast)
            .padding(.trailing, 16)
            .padding(.bottom, 16)
    }
}
```

- [ ] **Step 6.2: Build, expect pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -quiet build 2>&1 | tail -5
```

Expected: build succeeds.

- [ ] **Step 6.3: Manual smoke check**

Run the app from Xcode. From an LLDB break in `MainWindowController` or temporarily wire a debug-only key shortcut, call `appModel.showFooterToast("test")`. (If no easy debug surface, skip — Task 12 exercises this end-to-end via the actual Finder service.)

- [ ] **Step 6.4: Commit**

```bash
git add Sources/App/ContentView.swift
git commit -m "$(cat <<'EOF'
feat(app): mount FooterToastBar in the workspace area

Bottom-trailing overlay inside the workspace card so the toast doesn't
bleed onto the sidebar. 16pt inset matches the existing chrome
breathing room.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 7: `AppModel.isReady` flag

**Files:**
- Modify: `Sources/App/AppModel.swift`
- Modify: `Tests/AppTests/FooterToastTests.swift` (or new test file — choose existing for one less file)

- [ ] **Step 7.1: Write the failing test**

Append to `Tests/AppTests/FooterToastTests.swift` (uses the existing `makeIsolatedModel` helper):

```swift
@MainActor
func testIsReady_trueAfterInit() {
    let app = makeIsolatedModel()
    XCTAssertTrue(app.isReady)
}
```

- [ ] **Step 7.2: Run, expect failure**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/FooterToastTests/testIsReady_trueAfterInit test 2>&1 | tail -10
```

Expected: build failure — `isReady` doesn't exist.

- [ ] **Step 7.3: Add the flag**

In `Sources/App/AppModel.swift`, add near the other `@Published` properties:

```swift
/// Set true at the end of init once persisted workspaces have been
/// hydrated and core controllers are wired. The Finder service handler
/// uses this to defer cold-launch actions that arrive before hydration
/// finishes.
@Published private(set) var isReady: Bool = false
```

At the very end of `AppModel.init`, after all setup completes (last line of the initializer body), add:

```swift
isReady = true
```

- [ ] **Step 7.4: Re-run, expect pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/FooterToastTests test 2>&1 | tail -10
```

Expected: all FooterToastTests pass.

- [ ] **Step 7.5: Commit**

```bash
git add Sources/App/AppModel.swift Tests/AppTests/FooterToastTests.swift
git commit -m "$(cat <<'EOF'
feat(app): AppModel.isReady flag for cold-launch defer

The Finder services provider may receive a request before AppModel has
finished hydrating workspaces from disk. isReady flips true at the end
of init; the service handler awaits it via a one-shot main-queue retry
loop (next commit).

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 8: `FinderService.swift`

**Files:**
- Create: `Sources/Services/FinderService.swift`
- Create: `Tests/ServicesTests/FinderServiceTests.swift`

This task introduces a new source folder. Edits to `project.yml` and a `xcodegen` regen happen in Task 10 (the regen also picks up `Tests/ServicesTests`). Until then `xcodebuild` won't compile the new files. We write the code first, then wire the project.

- [ ] **Step 8.1: Write the failing test (deferred build — see note above)**

Create `Tests/ServicesTests/FinderServiceTests.swift`:

```swift
// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.

import XCTest
@testable import Nusto

@MainActor
final class FinderServiceTests: XCTestCase {
    func testResolveDirectory_directoryURLPassesThrough() {
        let dir = FileManager.default.temporaryDirectory
        XCTAssertEqual(FinderService.resolveDirectory(from: dir), dir.standardizedFileURL)
    }

    func testResolveDirectory_fileURLReturnsParent() {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-finder-svc-test-\(UUID().uuidString).txt")
        FileManager.default.createFile(atPath: tmp.path, contents: Data())
        defer { try? FileManager.default.removeItem(at: tmp) }
        XCTAssertEqual(
            FinderService.resolveDirectory(from: tmp),
            tmp.deletingLastPathComponent().standardizedFileURL
        )
    }

    func testUniqueWorkspaceName_appendsSuffixOnCollision() {
        let existing = ["nusto", "nusto (2)"]
        XCTAssertEqual(FinderService.uniqueWorkspaceName("nusto", existing: existing), "nusto (3)")
    }

    func testUniqueWorkspaceName_passesThroughWhenFree() {
        XCTAssertEqual(FinderService.uniqueWorkspaceName("solo", existing: ["other"]), "solo")
    }
}
```

- [ ] **Step 8.2: Write `FinderService.swift`**

Create `Sources/Services/FinderService.swift`:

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
import Combine

/// macOS Finder Services entry points. Registered as
/// `NSApp.servicesProvider` in `applicationWillFinishLaunching`. The
/// two `@objc` selectors are referenced by `NSMessage` keys in the
/// `NSServices` array of `Resources/Info.plist`.
@MainActor
final class FinderService: NSObject {
    private let appModel: AppModel
    /// Pending action that arrived before `appModel.isReady`. We hold a
    /// single closure (not a queue) — repeated cold-launch invocations
    /// while still hydrating are vanishingly rare, and overwriting with
    /// the latest matches the user's most recent intent.
    private var pendingAction: (() -> Void)?
    private var readinessCancellable: AnyCancellable?

    init(appModel: AppModel) {
        self.appModel = appModel
        super.init()
        // Drain pendingAction once isReady flips true. Cancels itself
        // after firing so we don't keep a strong sink around.
        readinessCancellable = appModel.$isReady
            .filter { $0 }
            .sink { [weak self] _ in
                guard let self else { return }
                self.pendingAction?()
                self.pendingAction = nil
                self.readinessCancellable?.cancel()
            }
    }

    // MARK: - Service handlers (must remain @objc with this exact shape)

    @objc func openWorkspace(
        _ pasteboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard let dir = Self.firstDirectory(from: pasteboard) else {
            error.pointee = "No file or folder selected" as NSString
            return
        }
        run { [weak self] in self?.handleNewWorkspace(at: dir) }
    }

    @objc func openPane(
        _ pasteboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard let dir = Self.firstDirectory(from: pasteboard) else {
            error.pointee = "No file or folder selected" as NSString
            return
        }
        run { [weak self] in self?.handleNewPane(at: dir) }
    }

    // MARK: - Action handlers

    private func handleNewWorkspace(at dir: URL) {
        if let existing = appModel.workspaces.findWorkspace(matchingCwd: dir) {
            appModel.workspaces.activate(id: existing.id)
            appModel.showFooterToast("Reused existing Space \"\(existing.name)\"")
        } else {
            let existingNames = appModel.workspaces.workspaces.map(\.name)
            let name = Self.uniqueWorkspaceName(
                dir.lastPathComponent,
                existing: existingNames
            )
            _ = appModel.workspaces.create(name: name, cwd: dir)
        }
        Self.bringWindowForward()
    }

    private func handleNewPane(at dir: URL) {
        if let activeId = appModel.workspaces.activeId {
            appModel.workspaces.splitFocusedRight(in: activeId, cwd: dir)
        } else {
            handleNewWorkspace(at: dir)
        }
        Self.bringWindowForward()
    }

    // MARK: - Helpers

    /// If `appModel.isReady`, run on the main queue immediately; else
    /// stash the action for the readiness sink to drain.
    private func run(_ action: @escaping () -> Void) {
        if appModel.isReady {
            DispatchQueue.main.async { action() }
        } else {
            pendingAction = action
        }
    }

    /// Resolves a pasteboard payload to a directory URL. File URLs return
    /// their parent directory. Returns nil if no usable URL is present.
    static func firstDirectory(from pasteboard: NSPasteboard) -> URL? {
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL],
              let first = urls.first else {
            return nil
        }
        return resolveDirectory(from: first)
    }

    /// File URL → its parent. Directory URL → itself. Both standardized.
    static func resolveDirectory(from url: URL) -> URL {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        let dir: URL = (exists && isDir.boolValue)
            ? url
            : url.deletingLastPathComponent()
        return dir.standardizedFileURL
    }

    /// Returns `base` if no Workspace already uses it, else `base (2)`,
    /// `base (3)`, etc. Mirrors macOS Finder's duplicate-naming style.
    static func uniqueWorkspaceName(_ base: String, existing: [String]) -> String {
        if !existing.contains(base) { return base }
        var n = 2
        while existing.contains("\(base) (\(n))") {
            n += 1
        }
        return "\(base) (\(n))"
    }

    private static func bringWindowForward() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first { $0.canBecomeKey }?.makeKeyAndOrderFront(nil)
    }
}
```

- [ ] **Step 8.3: Commit (build wiring comes next; commit the source first)**

```bash
git add Sources/Services/FinderService.swift Tests/ServicesTests/FinderServiceTests.swift
git commit -m "$(cat <<'EOF'
feat(services): FinderService source for finder-services provider

NSObject with two @objc selectors (openWorkspace / openPane) suitable
for NSApp.servicesProvider. Cold-launch races are handled with a
pendingAction stash drained when AppModel.isReady flips true via a
$isReady sink. Pasteboard parsing and unique-name logic live in
static helpers so unit tests can drive them without spinning up an
AppModel.

Wiring into project.yml + Info.plist + AppDelegate follows in the
next commits.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 9: Register provider in `AppDelegate`

**Files:**
- Modify: `Sources/App/AppDelegate.swift`

- [ ] **Step 9.1: Add property + register in `applicationWillFinishLaunching`**

In `Sources/App/AppDelegate.swift`, add a stored property near the existing `let appModel` line:

```swift
private(set) lazy var finderService = FinderService(appModel: appModel)
```

Add the new lifecycle method above `applicationDidFinishLaunching` (line 31):

```swift
func applicationWillFinishLaunching(_ notification: Notification) {
    // Register early so service messages dispatched while the app is
    // still launching don't get dropped. FinderService's pendingAction
    // path covers the case where a request arrives before AppModel has
    // finished hydrating workspaces from disk.
    NSApp.servicesProvider = finderService
    NSUpdateDynamicServices()
}
```

- [ ] **Step 9.2: Build, expect pass**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -quiet build 2>&1 | tail -5
```

Note: this will FAIL until Task 10 regenerates the Xcode project so `Sources/Services/` is picked up. That's expected — we run the regen in Task 10 and verify together.

- [ ] **Step 9.3: Commit**

```bash
git add Sources/App/AppDelegate.swift
git commit -m "$(cat <<'EOF'
feat(app): register FinderService as services provider on launch

Wired in applicationWillFinishLaunching so Finder service requests
that arrive while the app is still launching aren't dropped.
NSUpdateDynamicServices nudges macOS to re-scan in dev — production
builds get registered automatically by Launch Services on install.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 10: Wire new source folders into `project.yml` and regen

**Files:**
- Modify: `project.yml`

- [ ] **Step 10.1: Add the new paths**

In `project.yml`, under `targets.nusto.sources` (around line 31-54), append:

```yaml
      - path: Sources/Services
```

Under `targets.nustoTests.sources` (around lines 103-116), append:

```yaml
      - path: Tests/ServicesTests
```

- [ ] **Step 10.2: Regenerate the Xcode project**

```bash
xcodegen generate
```

Expected: `Generated project successfully`. Re-confirm by:

```bash
grep -c "FinderService.swift" nusto.xcodeproj/project.pbxproj
```

Expected: at least `2` (one PBXFileReference + one PBXBuildFile entry).

- [ ] **Step 10.3: Full build to verify the new target paths compile**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -quiet build 2>&1 | tail -10
```

Expected: build succeeds.

- [ ] **Step 10.4: Run the new test target**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto \
  -only-testing:nustoTests/FinderServiceTests test 2>&1 | tail -10
```

Expected: all four FinderServiceTests pass.

- [ ] **Step 10.5: Commit**

```bash
git add project.yml nusto.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
chore(project): register Services source + ServicesTests folders

xcodegen regen pulls Sources/Services and Tests/ServicesTests into
the Xcode targets so the new FinderService unit compiles into Nusto
and FinderServiceTests runs as part of nustoTests.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 11: Add `NSServices` to `Info.plist`

**Files:**
- Modify: `Resources/Info.plist`

- [ ] **Step 11.1: Insert the array**

In `Resources/Info.plist`, before the closing `</dict>` (line 43), insert:

```xml
  <key>NSServices</key>
  <array>
    <dict>
      <key>NSMessage</key>
      <string>openWorkspace</string>
      <key>NSPortName</key>
      <string>Nusto</string>
      <key>NSSendTypes</key>
      <array>
        <string>public.folder</string>
        <string>public.item</string>
      </array>
      <key>NSMenuItem</key>
      <dict>
        <key>default</key>
        <string>New Workspace in Nusto Here</string>
        <key>zh-Hans</key>
        <string>在此处新建 Nusto 工作区</string>
      </dict>
    </dict>
    <dict>
      <key>NSMessage</key>
      <string>openPane</string>
      <key>NSPortName</key>
      <string>Nusto</string>
      <key>NSSendTypes</key>
      <array>
        <string>public.folder</string>
        <string>public.item</string>
      </array>
      <key>NSMenuItem</key>
      <dict>
        <key>default</key>
        <string>New Pane in Nusto Here</string>
        <key>zh-Hans</key>
        <string>在此处新建 Nusto 分屏</string>
      </dict>
    </dict>
  </array>
```

- [ ] **Step 11.2: Validate the plist**

```bash
plutil -lint Resources/Info.plist
```

Expected: `Resources/Info.plist: OK`.

- [ ] **Step 11.3: Build to ensure the bundle still produces a valid Info.plist**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -quiet build 2>&1 | tail -5
```

Expected: build succeeds.

- [ ] **Step 11.4: Commit**

```bash
git add Resources/Info.plist
git commit -m "$(cat <<'EOF'
feat(plist): NSServices entries for Open in Nusto Here

Two entries — New Workspace in Nusto Here / New Pane in Nusto Here —
each bilingual (en + zh-Hans) and triggered on public.folder OR
public.item single selection. NSMessage names match FinderService's
@objc selectors.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 12: Dev-time service refresh helper

**Files:**
- Create: `Scripts/refresh-services.sh`

- [ ] **Step 12.1: Write the script**

Create `Scripts/refresh-services.sh`:

```bash
#!/usr/bin/env bash
# refresh-services.sh — make Finder pick up Nusto's NSServices changes
# in development. Production installs get registered automatically by
# Launch Services; in dev, macOS caches service definitions per-app and
# only re-reads after pbs is nudged.
#
# Usage:
#   ./Scripts/refresh-services.sh
#
# After running: right-click a folder in Finder; the new entries should
# appear under Services. If they don't, log out + back in (the most
# reliable cache flush).

set -euo pipefail

/System/Library/CoreServices/pbs -update
killall pbs 2>/dev/null || true
echo "Services refreshed. Right-click a folder in Finder to verify."
```

- [ ] **Step 12.2: Make it executable**

```bash
chmod +x Scripts/refresh-services.sh
```

- [ ] **Step 12.3: Commit**

```bash
git add Scripts/refresh-services.sh
git commit -m "$(cat <<'EOF'
chore(scripts): refresh-services.sh for dev-time NSServices reload

macOS caches service definitions per-app at install time. During
development the cache outlives a rebuild, so editing Info.plist
NSServices doesn't show up in Finder until pbs is poked. This script
runs pbs -update + killall pbs.

Co-Authored-By: Claude Opus 4.7 (1M context) <noreply@anthropic.com>
EOF
)"
```

---

## Task 13: End-to-end manual smoke test

**Files:** none (verification step)

- [ ] **Step 13.1: Run the full test suite once**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto test 2>&1 | tail -20
```

Expected: all tests pass.

- [ ] **Step 13.2: Build a Debug archive into `~/Applications/Nusto.app` and refresh services**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug \
  -derivedDataPath /tmp/nusto-derived build 2>&1 | tail -5

rm -rf "$HOME/Applications/Nusto.app"
mkdir -p "$HOME/Applications"
cp -R /tmp/nusto-derived/Build/Products/Debug/Nusto.app "$HOME/Applications/Nusto.app"
./Scripts/refresh-services.sh
```

- [ ] **Step 13.3: Manual matrix**

Open Finder. For each row, verify the expected behavior:

| Action | Expected |
|---|---|
| Right-click any folder → Services → "New Workspace in Nusto Here" (Nusto not running) | Nusto launches, sidebar shows a new Space named after the folder, terminal opens at that path |
| Same folder again, Nusto already running | Existing Space activates; footer toast: *Reused existing Space "..."* slides up bottom-right ~2s |
| Right-click a single file → "New Workspace in Nusto Here" | Same as folder, but cwd = parent directory |
| With a Space already active, right-click a folder → "New Pane in Nusto Here" | Active Space's focused pane gains a right split; new pane's shell starts at the picked folder |
| Right-click two folders selected → service items hidden | Items absent (single-selection only) |
| Switch macOS to Simplified Chinese → Right-click | Items show as "在此处新建 Nusto 工作区" / "在此处新建 Nusto 分屏" |

If any row fails, file the failure mode and stop — fix in the relevant task and re-run.

- [ ] **Step 13.4: Push**

Once the matrix passes:

```bash
git push origin master
```

---

## Self-Review Notes

- Spec's "Reuse cue" → Tasks 4 (model), 5 (view), 6 (mount), 8 (call from handler). ✓
- Spec's "Cold-launch handling" → Task 7 (`isReady`) + Task 8 (`run`/`pendingAction` + `$isReady` sink) + Task 9 (provider in `applicationWillFinishLaunching`). ✓
- Spec's "Naming with (2), (3) suffix" → Task 8 `uniqueWorkspaceName`. ✓
- Spec's symlink-canonicalize requirement → Task 2 `canonicalizeCwd`. ✓
- Spec's "splitFocusedRight cwd-carrying overload" → Task 3. ✓
- Spec's "fallback to Workspace creation when no active Space" → Task 8 `handleNewPane`. ✓
- Spec's `Workspace.cwd` → spawn-time pane cwd link → Task 1. ✓
- Spec's bilingual menu items → Task 11. ✓
- Spec's dev refresh script → Task 12. ✓
- All `@objc` selector names match between Task 8 source and Task 11 plist (`openWorkspace`, `openPane`). ✓
