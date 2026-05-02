# nusto Plan 1 · Foundation Implementation

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship a macOS app that opens windows, manages workspaces + panes, and runs Claude Code / Codex / shell processes inside Ghostty-rendered terminal panes. Bare-bones visuals (replaced by Plan 2). End state: user can launch nusto, switch workspaces, split panes, and run `claude` in a pane.

**Architecture:** Swift + SwiftUI/AppKit hybrid. ghostty submodule from `manaflow-ai/ghostty` fork (same as cmux). GhosttyKit Swift bindings build to `.xcframework`. Workspace + Pane infrastructure follows cmux patterns but is implemented fresh under `Sources/`. Settings persisted to `~/.config/nusto/settings.json`. Project structure mirrors cmux's `GhosttyTabs.xcodeproj` structure with `nusto.xcodeproj`.

**Tech Stack:** Swift 5.10+, Xcode 15+, SwiftUI, AppKit, libghostty (Zig submodule), Sentry (crash reporting), PostHog (DAU signal). License: AGPL-3.0+ (matches cmux's relicense 2026-02-14).

**License/attribution:** Code patterns adapted from `manaflow-ai/cmux`. Files copied from cmux must preserve original license headers and add nusto attribution. New files use AGPL-3.0+ headers.

---

## File Structure

```
nusto.xcodeproj/                       # Xcode project (created in Task 1)
nusto-Bridging-Header.h                # Swift ↔ C bridging for libghostty
ghostty/                                # Submodule from manaflow-ai/ghostty
GhosttyKit.xcframework                  # Built binary (gitignored, regenerated)
Package.swift                           # SwiftPM manifest for shared kit packages
scripts/
  setup.sh                              # Init submodules + build GhosttyKit
  reload.sh                             # Tagged debug build like cmux's reload
Sources/
  App/
    NustoApp.swift                      # @main entry point
    AppDelegate.swift                   # Lifecycle hooks
    AppModel.swift                      # ObservableObject app state
  Window/
    MainWindowController.swift          # Main NSWindowController
    WindowAccessor.swift                # SwiftUI → NSWindow access bridge
  Workspace/
    Workspace.swift                     # Single workspace state
    WorkspaceController.swift           # Manages list of workspaces
    WorkspacePersistence.swift          # Save/load workspace tree
  Pane/
    Pane.swift                          # Pane model (terminal/browser type)
    PaneTree.swift                      # Recursive split tree
    PaneController.swift                # Split/focus/close logic
  Terminal/
    TerminalPane.swift                  # SwiftUI wrapper for GhosttyTerminalView
    GhosttyTerminalView.swift           # AppKit view hosting ghostty surface (port from cmux)
    TerminalProcess.swift               # PTY launch + lifecycle
  Settings/
    SettingsModel.swift                 # Codable settings type
    SettingsStore.swift                 # Load/save ~/.config/nusto/settings.json
    SettingsFileWatcher.swift           # FSEvents-based reload on disk change
  Shortcuts/
    ShortcutDefinitions.swift           # All keyboard shortcut bindings
    ShortcutHandler.swift               # AppDelegate menu/key dispatcher
Tests/
  WorkspaceTests/
    WorkspaceTests.swift
    WorkspacePersistenceTests.swift
  PaneTests/
    PaneTreeTests.swift
    PaneControllerTests.swift
  SettingsTests/
    SettingsModelTests.swift
    SettingsStoreTests.swift
docs/
  ghostty-fork.md                       # Notes on submodule usage
```

---

### Task 1: Initialize Xcode project

**Files:**
- Create: `nusto.xcodeproj/` (via Xcode)
- Create: `Package.swift`
- Create: `.gitignore` additions
- Create: `nusto-Bridging-Header.h` (empty initially)

- [ ] **Step 1: Create Xcode project**

In Xcode 15+:
- File → New → Project → macOS → App
- Product Name: `nusto`
- Team: (your dev team)
- Bundle Identifier: `com.nusto.app`
- Interface: SwiftUI
- Language: Swift
- Storage: None
- Include Tests: yes (creates `nustoTests/`)

Save into `/Users/quying/work/gitlab/nusto/`. Move `.xcodeproj` and resulting `nusto/` source folder to repo root.

- [ ] **Step 2: Move sources into structured folders**

```bash
cd /Users/quying/work/gitlab/nusto
mkdir -p Sources/App Sources/Window Sources/Workspace Sources/Pane \
         Sources/Terminal Sources/Settings Sources/Shortcuts \
         Tests/WorkspaceTests Tests/PaneTests Tests/SettingsTests
mv nusto/nustoApp.swift Sources/App/NustoApp.swift
mv nusto/ContentView.swift Sources/App/ContentView.swift
mv nusto/Assets.xcassets ./Assets.xcassets
rmdir nusto
```

Update `nusto.xcodeproj` to reference new paths (drag folders in Xcode).

- [ ] **Step 3: Configure Bridging Header**

Create `nusto-Bridging-Header.h`:

```c
#ifndef nusto_Bridging_Header_h
#define nusto_Bridging_Header_h

#import <ghostty.h>

#endif
```

In Build Settings: set `SWIFT_OBJC_BRIDGING_HEADER` to `nusto-Bridging-Header.h`.

- [ ] **Step 4: Add to .gitignore**

Append to `/Users/quying/work/gitlab/nusto/.gitignore`:

```
# Build artifacts
build/
DerivedData/
*.xcuserdatad/
*.xcuserstate
xcuserdata/

# Built ghostty binary
GhosttyKit.xcframework/

# Local overrides
Package.resolved
```

- [ ] **Step 5: Build & commit**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug build
```

Expected: `** BUILD SUCCEEDED **`

```bash
git add nusto.xcodeproj nusto-Bridging-Header.h Sources/ Assets.xcassets/ .gitignore
git commit -m "scaffold: init nusto Xcode project structure"
```

---

### Task 2: Add ghostty submodule

**Files:**
- Modify: `.gitmodules` (created on first submodule add)
- Create: `ghostty/` (submodule)
- Create: `scripts/setup.sh`
- Create: `docs/ghostty-fork.md`

- [ ] **Step 1: Add submodule pinned to manaflow-ai fork**

```bash
cd /Users/quying/work/gitlab/nusto
git submodule add https://github.com/manaflow-ai/ghostty.git ghostty
cd ghostty
# Use the same SHA cmux is currently pinned to. Look up via:
# cd /Users/quying/work/github/cmux && git ls-tree HEAD ghostty
git checkout <sha-from-cmux>
cd ..
```

- [ ] **Step 2: Write setup.sh**

Create `scripts/setup.sh`:

```bash
#!/usr/bin/env bash
set -euo pipefail

# Initialize submodules + build GhosttyKit.xcframework

cd "$(dirname "$0")/.."

echo "[nusto] init submodules"
git submodule update --init --recursive

echo "[nusto] build GhosttyKit (universal, ReleaseFast)"
cd ghostty
zig build -Demit-xcframework=true \
          -Dxcframework-target=universal \
          -Doptimize=ReleaseFast

echo "[nusto] copy xcframework to repo root"
cd ..
rm -rf GhosttyKit.xcframework
cp -R ghostty/macos/GhosttyKit.xcframework ./

echo "[nusto] setup complete"
```

```bash
chmod +x scripts/setup.sh
```

- [ ] **Step 3: Run setup**

```bash
./scripts/setup.sh
```

Expected: `[nusto] setup complete`. `GhosttyKit.xcframework/` exists at repo root.

- [ ] **Step 4: Document fork**

Create `docs/ghostty-fork.md`:

```markdown
# Ghostty Submodule Notes

nusto pins `ghostty/` to the `manaflow-ai/ghostty` fork (same fork used by cmux).
This ensures we get cmux's terminal patches automatically.

## Updating

```bash
cd ghostty
git fetch origin
git checkout main
git merge origin/main
cd ..
git add ghostty
git commit -m "deps: bump ghostty submodule"
```

After bumping, rebuild GhosttyKit:

```bash
./scripts/setup.sh
```

## Conflicts with upstream

If patches diverge from upstream `ghostty-org/ghostty`, document conflicts here.
```

- [ ] **Step 5: Commit**

```bash
git add .gitmodules ghostty scripts/setup.sh docs/ghostty-fork.md
git commit -m "scaffold: add ghostty submodule + setup script"
```

---

### Task 3: Link GhosttyKit.xcframework into Xcode project

**Files:**
- Modify: `nusto.xcodeproj/project.pbxproj` (via Xcode UI)

- [ ] **Step 1: Drag xcframework into project**

In Xcode:
- Select `nusto` target
- General tab → Frameworks, Libraries, and Embedded Content
- Click `+` → Add Other → Add Files
- Select `GhosttyKit.xcframework`
- Embed: `Embed & Sign`

- [ ] **Step 2: Verify build**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug build
```

Expected: `** BUILD SUCCEEDED **`. The framework is linked but no Swift code uses it yet.

- [ ] **Step 3: Smoke test ghostty bridge**

Modify `Sources/App/NustoApp.swift`:

```swift
import SwiftUI
import GhosttyKit

@main
struct NustoApp: App {
    init() {
        // Smoke test: verify ghostty linker sees C symbols
        let version = ghostty_info_version()
        print("[nusto] ghostty version: \(String(cString: version))")
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
```

Run via Xcode (⌘R). Expected console output: `[nusto] ghostty version: <version-string>`.

- [ ] **Step 4: Commit**

```bash
git add nusto.xcodeproj Sources/App/NustoApp.swift
git commit -m "scaffold: link GhosttyKit + verify linker"
```

---

### Task 4: Create AppDelegate + AppModel

**Files:**
- Create: `Sources/App/AppDelegate.swift`
- Create: `Sources/App/AppModel.swift`
- Modify: `Sources/App/NustoApp.swift`

- [ ] **Step 1: Write failing test for AppModel initial state**

Create `Tests/AppTests/AppModelTests.swift`:

```swift
import XCTest
@testable import nusto

final class AppModelTests: XCTestCase {
    func testInitialState_hasOneWorkspace() {
        let model = AppModel()
        XCTAssertEqual(model.workspaces.count, 1)
        XCTAssertNotNil(model.activeWorkspace)
    }

    func testInitialState_activeWorkspaceIsFirst() {
        let model = AppModel()
        XCTAssertEqual(model.activeWorkspace?.id, model.workspaces.first?.id)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Add a new test target via Xcode, or use the auto-generated `nustoTests`. Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug \
           -destination 'platform=macOS' test
```

Expected: FAIL with "AppModel not defined" or similar.

- [ ] **Step 3: Implement AppModel**

Create `Sources/App/AppModel.swift`:

```swift
import Foundation
import Combine

@MainActor
final class AppModel: ObservableObject {
    @Published var workspaces: [Workspace] = []
    @Published var activeWorkspaceId: UUID?

    var activeWorkspace: Workspace? {
        workspaces.first(where: { $0.id == activeWorkspaceId })
    }

    init() {
        let initial = Workspace(name: "Workspace 1")
        self.workspaces = [initial]
        self.activeWorkspaceId = initial.id
    }
}
```

We'll create `Workspace` properly in Task 6; for now, add a stub:

Create `Sources/Workspace/Workspace.swift`:

```swift
import Foundation

struct Workspace: Identifiable, Equatable {
    let id: UUID
    var name: String

    init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name
    }
}
```

- [ ] **Step 4: Run test, expect pass**

Run tests again. Expected: PASS for both test cases.

- [ ] **Step 5: Implement AppDelegate**

Create `Sources/App/AppDelegate.swift`:

```swift
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appModel = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
```

Wire into `NustoApp.swift`:

```swift
import SwiftUI

@main
struct NustoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appDelegate.appModel)
        }
    }
}
```

- [ ] **Step 6: Build + commit**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto build
```

```bash
git add Sources/App/ Sources/Workspace/Workspace.swift Tests/AppTests/
git commit -m "feat(app): AppModel + AppDelegate scaffold"
```

---

### Task 5: Workspace model with full state

**Files:**
- Modify: `Sources/Workspace/Workspace.swift`
- Create: `Tests/WorkspaceTests/WorkspaceTests.swift`

- [ ] **Step 1: Write failing tests**

Create `Tests/WorkspaceTests/WorkspaceTests.swift`:

```swift
import XCTest
@testable import nusto

final class WorkspaceTests: XCTestCase {
    func testWorkspace_hasUniqueIDByDefault() {
        let a = Workspace(name: "A")
        let b = Workspace(name: "B")
        XCTAssertNotEqual(a.id, b.id)
    }

    func testWorkspace_canBeRenamed() {
        var ws = Workspace(name: "Original")
        ws.name = "Renamed"
        XCTAssertEqual(ws.name, "Renamed")
    }

    func testWorkspace_serializesToJSON() throws {
        let ws = Workspace(name: "test", cwd: URL(fileURLWithPath: "/tmp"))
        let data = try JSONEncoder().encode(ws)
        let decoded = try JSONDecoder().decode(Workspace.self, from: data)
        XCTAssertEqual(decoded.id, ws.id)
        XCTAssertEqual(decoded.name, ws.name)
        XCTAssertEqual(decoded.cwd, ws.cwd)
    }

    func testWorkspace_namingValidatesNonEmpty() {
        XCTAssertThrowsError(try Workspace.validateName(""))
        XCTAssertNoThrow(try Workspace.validateName("Workspace 1"))
    }

    func testWorkspace_nameMaxLength() {
        let tooLong = String(repeating: "a", count: 41)
        XCTAssertThrowsError(try Workspace.validateName(tooLong))
        XCTAssertNoThrow(try Workspace.validateName(String(repeating: "a", count: 40)))
    }
}
```

- [ ] **Step 2: Run, expect fail**

```bash
xcodebuild -scheme nusto -destination 'platform=macOS' test
```

Expected: FAILures on missing `cwd`, `validateName`, etc.

- [ ] **Step 3: Implement full Workspace**

Replace `Sources/Workspace/Workspace.swift`:

```swift
import Foundation

struct Workspace: Identifiable, Equatable, Codable {
    let id: UUID
    var name: String
    var cwd: URL?
    var createdAt: Date

    enum NameError: LocalizedError {
        case empty
        case tooLong(maxLength: Int)

        var errorDescription: String? {
            switch self {
            case .empty: "Workspace name cannot be empty."
            case .tooLong(let max): "Workspace name must be \(max) characters or fewer."
            }
        }
    }

    static let maxNameLength = 40

    init(id: UUID = UUID(), name: String, cwd: URL? = nil, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.cwd = cwd
        self.createdAt = createdAt
    }

    static func validateName(_ name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { throw NameError.empty }
        if trimmed.count > maxNameLength {
            throw NameError.tooLong(maxLength: maxNameLength)
        }
    }
}
```

- [ ] **Step 4: Run, expect pass**

Expected: all 5 tests pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/Workspace/Workspace.swift Tests/WorkspaceTests/
git commit -m "feat(workspace): Workspace model + validation"
```

---

### Task 6: WorkspaceController

**Files:**
- Create: `Sources/Workspace/WorkspaceController.swift`
- Create: `Tests/WorkspaceTests/WorkspaceControllerTests.swift`

- [ ] **Step 1: Write failing tests**

Create `Tests/WorkspaceTests/WorkspaceControllerTests.swift`:

```swift
import XCTest
@testable import nusto

@MainActor
final class WorkspaceControllerTests: XCTestCase {
    func testCreateWorkspace_appendsToList() {
        let ctrl = WorkspaceController()
        let initial = ctrl.workspaces.count
        let new = ctrl.create(name: "Project A")
        XCTAssertEqual(ctrl.workspaces.count, initial + 1)
        XCTAssertEqual(ctrl.workspaces.last?.id, new.id)
    }

    func testCreateWorkspace_becomesActive() {
        let ctrl = WorkspaceController()
        let new = ctrl.create(name: "Project A")
        XCTAssertEqual(ctrl.activeId, new.id)
    }

    func testCloseWorkspace_focusesNeighbor() {
        let ctrl = WorkspaceController()
        let a = ctrl.create(name: "A")
        let b = ctrl.create(name: "B")
        ctrl.activate(id: a.id)
        ctrl.close(id: a.id)
        XCTAssertEqual(ctrl.activeId, b.id)
    }

    func testCloseLastWorkspace_createsReplacement() {
        let ctrl = WorkspaceController()
        ctrl.workspaces.forEach { ctrl.close(id: $0.id) }
        XCTAssertEqual(ctrl.workspaces.count, 1, "Should always keep at least 1 workspace")
    }

    func testRename_updatesName() {
        let ctrl = WorkspaceController()
        let ws = ctrl.create(name: "old")
        try? ctrl.rename(id: ws.id, to: "new")
        XCTAssertEqual(ctrl.workspaces.first(where: { $0.id == ws.id })?.name, "new")
    }

    func testRename_rejectsInvalidName() {
        let ctrl = WorkspaceController()
        let ws = ctrl.create(name: "ok")
        XCTAssertThrowsError(try ctrl.rename(id: ws.id, to: ""))
    }

    func testReorder_movesByIndex() {
        let ctrl = WorkspaceController()
        let a = ctrl.create(name: "A")
        let b = ctrl.create(name: "B")
        ctrl.reorder(id: b.id, to: 0)
        XCTAssertEqual(ctrl.workspaces.first?.id, b.id)
    }
}
```

- [ ] **Step 2: Run, expect fail**

Expected: type `WorkspaceController` not defined.

- [ ] **Step 3: Implement WorkspaceController**

Create `Sources/Workspace/WorkspaceController.swift`:

```swift
import Foundation
import Combine

@MainActor
final class WorkspaceController: ObservableObject {
    @Published private(set) var workspaces: [Workspace]
    @Published private(set) var activeId: UUID?

    init(initial: [Workspace] = []) {
        if initial.isEmpty {
            let first = Workspace(name: "Workspace 1")
            self.workspaces = [first]
            self.activeId = first.id
        } else {
            self.workspaces = initial
            self.activeId = initial.first?.id
        }
    }

    @discardableResult
    func create(name: String, cwd: URL? = nil) -> Workspace {
        let ws = Workspace(name: name, cwd: cwd)
        workspaces.append(ws)
        activeId = ws.id
        return ws
    }

    func activate(id: UUID) {
        guard workspaces.contains(where: { $0.id == id }) else { return }
        activeId = id
    }

    func close(id: UUID) {
        guard let idx = workspaces.firstIndex(where: { $0.id == id }) else { return }
        let wasActive = activeId == id
        workspaces.remove(at: idx)

        if workspaces.isEmpty {
            // Always keep at least one workspace; create a replacement.
            let replacement = Workspace(name: "Workspace 1")
            workspaces.append(replacement)
            activeId = replacement.id
            return
        }

        if wasActive {
            // Focus the neighbor (next, falling back to previous).
            let nextIdx = min(idx, workspaces.count - 1)
            activeId = workspaces[nextIdx].id
        }
    }

    func rename(id: UUID, to newName: String) throws {
        try Workspace.validateName(newName)
        guard let idx = workspaces.firstIndex(where: { $0.id == id }) else { return }
        workspaces[idx].name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func reorder(id: UUID, to newIndex: Int) {
        guard let oldIdx = workspaces.firstIndex(where: { $0.id == id }) else { return }
        guard newIndex >= 0 && newIndex < workspaces.count else { return }
        let ws = workspaces.remove(at: oldIdx)
        workspaces.insert(ws, at: newIndex)
    }
}
```

- [ ] **Step 4: Run, expect pass**

All 7 tests should pass.

- [ ] **Step 5: Wire into AppModel**

Update `Sources/App/AppModel.swift`:

```swift
import Foundation
import Combine

@MainActor
final class AppModel: ObservableObject {
    let workspaces = WorkspaceController()
    // (delete previous @Published workspaces / activeWorkspaceId; the controller owns these now)
}
```

Update `Tests/AppTests/AppModelTests.swift`:

```swift
final class AppModelTests: XCTestCase {
    @MainActor
    func testInitialState_hasOneWorkspace() {
        let model = AppModel()
        XCTAssertEqual(model.workspaces.workspaces.count, 1)
    }

    @MainActor
    func testInitialState_activeWorkspaceSet() {
        let model = AppModel()
        XCTAssertNotNil(model.workspaces.activeId)
    }
}
```

- [ ] **Step 6: Commit**

```bash
git add Sources/Workspace/WorkspaceController.swift \
        Sources/App/AppModel.swift \
        Tests/WorkspaceTests/WorkspaceControllerTests.swift \
        Tests/AppTests/AppModelTests.swift
git commit -m "feat(workspace): WorkspaceController with create/activate/close/rename/reorder"
```

---

### Task 7: Pane + PaneTree models

**Files:**
- Create: `Sources/Pane/Pane.swift`
- Create: `Sources/Pane/PaneTree.swift`
- Create: `Tests/PaneTests/PaneTreeTests.swift`

- [ ] **Step 1: Write failing tests**

Create `Tests/PaneTests/PaneTreeTests.swift`:

```swift
import XCTest
@testable import nusto

final class PaneTreeTests: XCTestCase {
    func testSingleLeaf_isRoot() {
        let tree = PaneTree(.leaf(Pane(kind: .terminal)))
        XCTAssertEqual(tree.leafCount, 1)
    }

    func testSplit_horizontal_createsTwoLeaves() {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        guard case .leaf(let firstPane) = tree.root else { XCTFail(); return }
        tree.splitRight(of: firstPane.id, with: Pane(kind: .terminal))
        XCTAssertEqual(tree.leafCount, 2)
    }

    func testSplit_then_close_restoresSingleLeaf() {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        guard case .leaf(let first) = tree.root else { XCTFail(); return }
        let second = Pane(kind: .terminal)
        tree.splitRight(of: first.id, with: second)
        tree.close(paneId: second.id)
        XCTAssertEqual(tree.leafCount, 1)
    }

    func testSplit_down_keepsExistingPane_left() {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        guard case .leaf(let first) = tree.root else { XCTFail(); return }
        let second = Pane(kind: .terminal)
        tree.splitDown(of: first.id, with: second)

        let panes = tree.allPaneIds
        XCTAssertTrue(panes.contains(first.id))
        XCTAssertTrue(panes.contains(second.id))
    }

    func testFocusedPane_defaultsToFirstLeaf() {
        let tree = PaneTree(.leaf(Pane(kind: .terminal)))
        XCTAssertNotNil(tree.focusedPaneId)
    }

    func testFocusedPane_canBeChanged() {
        var tree = PaneTree(.leaf(Pane(kind: .terminal)))
        guard case .leaf(let first) = tree.root else { XCTFail(); return }
        let second = Pane(kind: .terminal)
        tree.splitRight(of: first.id, with: second)
        tree.focus(paneId: second.id)
        XCTAssertEqual(tree.focusedPaneId, second.id)
    }
}
```

- [ ] **Step 2: Run, expect fail**

Expected: types not found.

- [ ] **Step 3: Implement Pane**

Create `Sources/Pane/Pane.swift`:

```swift
import Foundation

struct Pane: Identifiable, Equatable, Codable {
    let id: UUID
    var kind: Kind
    var title: String

    enum Kind: String, Codable {
        case terminal
        case browser
    }

    init(id: UUID = UUID(), kind: Kind, title: String = "") {
        self.id = id
        self.kind = kind
        self.title = title.isEmpty ? Self.defaultTitle(for: kind) : title
    }

    private static func defaultTitle(for kind: Kind) -> String {
        switch kind {
        case .terminal: "Terminal"
        case .browser: "Browser"
        }
    }
}
```

- [ ] **Step 4: Implement PaneTree**

Create `Sources/Pane/PaneTree.swift`:

```swift
import Foundation

/// Recursive split tree. Each node is either a leaf (single pane) or a split (two children).
indirect enum PaneNode: Equatable {
    case leaf(Pane)
    case split(direction: SplitDirection, ratio: Double, left: PaneNode, right: PaneNode)
}

enum SplitDirection: String, Codable {
    case horizontal  // children stacked vertically (split top/bottom)
    case vertical    // children side-by-side (split left/right)
}

struct PaneTree {
    private(set) var root: PaneNode
    private(set) var focusedPaneId: UUID?

    init(_ root: PaneNode) {
        self.root = root
        self.focusedPaneId = Self.firstLeafId(in: root)
    }

    var leafCount: Int { Self.count(in: root) }
    var allPaneIds: [UUID] { Self.allIds(in: root) }

    mutating func splitRight(of paneId: UUID, with newPane: Pane) {
        root = Self.splitting(
            node: root, paneId: paneId,
            direction: .vertical, newPane: newPane, putNewOn: .right
        )
        focusedPaneId = newPane.id
    }

    mutating func splitDown(of paneId: UUID, with newPane: Pane) {
        root = Self.splitting(
            node: root, paneId: paneId,
            direction: .horizontal, newPane: newPane, putNewOn: .right
        )
        focusedPaneId = newPane.id
    }

    mutating func close(paneId: UUID) {
        if let collapsed = Self.removing(node: root, paneId: paneId) {
            root = collapsed
            if focusedPaneId == paneId {
                focusedPaneId = Self.firstLeafId(in: root)
            }
        }
    }

    mutating func focus(paneId: UUID) {
        guard allPaneIds.contains(paneId) else { return }
        focusedPaneId = paneId
    }

    // MARK: - Private static recursion helpers

    private enum Side { case left, right }

    private static func count(in node: PaneNode) -> Int {
        switch node {
        case .leaf: 1
        case .split(_, _, let l, let r): count(in: l) + count(in: r)
        }
    }

    private static func allIds(in node: PaneNode) -> [UUID] {
        switch node {
        case .leaf(let p): [p.id]
        case .split(_, _, let l, let r): allIds(in: l) + allIds(in: r)
        }
    }

    private static func firstLeafId(in node: PaneNode) -> UUID? {
        switch node {
        case .leaf(let p): p.id
        case .split(_, _, let l, _): firstLeafId(in: l)
        }
    }

    private static func splitting(
        node: PaneNode, paneId: UUID,
        direction: SplitDirection, newPane: Pane, putNewOn side: Side
    ) -> PaneNode {
        switch node {
        case .leaf(let pane) where pane.id == paneId:
            let newLeaf: PaneNode = .leaf(newPane)
            let existingLeaf: PaneNode = .leaf(pane)
            return side == .right
                ? .split(direction: direction, ratio: 0.5, left: existingLeaf, right: newLeaf)
                : .split(direction: direction, ratio: 0.5, left: newLeaf, right: existingLeaf)
        case .leaf:
            return node
        case .split(let dir, let ratio, let l, let r):
            return .split(
                direction: dir, ratio: ratio,
                left: splitting(node: l, paneId: paneId, direction: direction, newPane: newPane, putNewOn: side),
                right: splitting(node: r, paneId: paneId, direction: direction, newPane: newPane, putNewOn: side)
            )
        }
    }

    private static func removing(node: PaneNode, paneId: UUID) -> PaneNode? {
        switch node {
        case .leaf(let p) where p.id == paneId: return nil
        case .leaf: return node
        case .split(let dir, let ratio, let l, let r):
            let lAfter = removing(node: l, paneId: paneId)
            let rAfter = removing(node: r, paneId: paneId)
            switch (lAfter, rAfter) {
            case (nil, nil): return nil
            case (nil, let only?): return only
            case (let only?, nil): return only
            case (let l?, let r?): return .split(direction: dir, ratio: ratio, left: l, right: r)
            }
        }
    }
}

extension PaneNode: Codable {
    enum CodingKeys: String, CodingKey { case kind, pane, direction, ratio, left, right }
    enum Kind: String, Codable { case leaf, split }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(Kind.self, forKey: .kind)
        switch kind {
        case .leaf:
            self = .leaf(try c.decode(Pane.self, forKey: .pane))
        case .split:
            self = .split(
                direction: try c.decode(SplitDirection.self, forKey: .direction),
                ratio: try c.decode(Double.self, forKey: .ratio),
                left: try c.decode(PaneNode.self, forKey: .left),
                right: try c.decode(PaneNode.self, forKey: .right)
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .leaf(let p):
            try c.encode(Kind.leaf, forKey: .kind)
            try c.encode(p, forKey: .pane)
        case .split(let dir, let ratio, let l, let r):
            try c.encode(Kind.split, forKey: .kind)
            try c.encode(dir, forKey: .direction)
            try c.encode(ratio, forKey: .ratio)
            try c.encode(l, forKey: .left)
            try c.encode(r, forKey: .right)
        }
    }
}
```

- [ ] **Step 5: Run, expect pass**

All 6 tests should pass.

- [ ] **Step 6: Commit**

```bash
git add Sources/Pane/ Tests/PaneTests/
git commit -m "feat(pane): Pane + recursive PaneTree (split/close/focus)"
```

---

### Task 8: Wire PaneTree into Workspace

**Files:**
- Modify: `Sources/Workspace/Workspace.swift`
- Modify: `Tests/WorkspaceTests/WorkspaceTests.swift`

- [ ] **Step 1: Add failing tests for paneTree**

Append to `Tests/WorkspaceTests/WorkspaceTests.swift`:

```swift
extension WorkspaceTests {
    func testWorkspace_hasInitialPaneTree() {
        let ws = Workspace(name: "test")
        XCTAssertEqual(ws.paneTree.leafCount, 1)
    }

    func testWorkspace_serializesPaneTree() throws {
        var ws = Workspace(name: "test")
        guard case .leaf(let pane) = ws.paneTree.root else { XCTFail(); return }
        ws.paneTree.splitRight(of: pane.id, with: Pane(kind: .terminal))
        let data = try JSONEncoder().encode(ws)
        let decoded = try JSONDecoder().decode(Workspace.self, from: data)
        XCTAssertEqual(decoded.paneTree.leafCount, 2)
    }
}
```

- [ ] **Step 2: Run, expect fail**

- [ ] **Step 3: Add paneTree to Workspace**

Modify `Sources/Workspace/Workspace.swift`:

```swift
struct Workspace: Identifiable, Equatable, Codable {
    let id: UUID
    var name: String
    var cwd: URL?
    var createdAt: Date
    var paneTree: PaneTree

    // ... (rest unchanged)

    init(id: UUID = UUID(), name: String, cwd: URL? = nil, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.cwd = cwd
        self.createdAt = createdAt
        self.paneTree = PaneTree(.leaf(Pane(kind: .terminal)))
    }

    // ... (validateName unchanged)
}

// Make PaneTree Codable
extension PaneTree: Codable {
    enum CodingKeys: String, CodingKey { case root, focusedPaneId }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let root = try c.decode(PaneNode.self, forKey: .root)
        self.init(root)
        let focused = try c.decodeIfPresent(UUID.self, forKey: .focusedPaneId)
        if let focused, allPaneIds.contains(focused) {
            self.focus(paneId: focused)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(root, forKey: .root)
        try c.encode(focusedPaneId, forKey: .focusedPaneId)
    }
}
```

- [ ] **Step 4: Run, expect pass**

- [ ] **Step 5: Commit**

```bash
git add Sources/Workspace/Workspace.swift Sources/Pane/PaneTree.swift Tests/
git commit -m "feat(workspace): Workspace owns PaneTree with codable serialization"
```

---

### Task 9: Settings model + store

**Files:**
- Create: `Sources/Settings/SettingsModel.swift`
- Create: `Sources/Settings/SettingsStore.swift`
- Create: `Tests/SettingsTests/SettingsModelTests.swift`
- Create: `Tests/SettingsTests/SettingsStoreTests.swift`

- [ ] **Step 1: Write failing model tests**

Create `Tests/SettingsTests/SettingsModelTests.swift`:

```swift
import XCTest
@testable import nusto

final class SettingsModelTests: XCTestCase {
    func testDefaultSettings_hasReasonableValues() {
        let s = SettingsModel.defaults
        XCTAssertEqual(s.appearance.windowOpacity, 0.78, accuracy: 0.001)
        XCTAssertEqual(s.appearance.backgroundBlur, 20)
        XCTAssertTrue(s.appearance.sidebarInheritsBackground)
        XCTAssertFalse(s.appearance.reduceMotion)
    }

    func testSettings_codableRoundTrip() throws {
        var s = SettingsModel.defaults
        s.appearance.windowOpacity = 0.5
        s.appearance.backgroundBlur = 30
        let data = try JSONEncoder().encode(s)
        let decoded = try JSONDecoder().decode(SettingsModel.self, from: data)
        XCTAssertEqual(decoded.appearance.windowOpacity, 0.5, accuracy: 0.001)
        XCTAssertEqual(decoded.appearance.backgroundBlur, 30)
    }

    func testWindowOpacity_clampsTo0_1() {
        var s = SettingsModel.defaults
        s.appearance.windowOpacity = 1.5
        XCTAssertEqual(s.appearance.windowOpacity, 1.0, accuracy: 0.001)
        s.appearance.windowOpacity = -0.2
        XCTAssertEqual(s.appearance.windowOpacity, 0.0, accuracy: 0.001)
    }

    func testBackgroundBlur_clampsTo0_40() {
        var s = SettingsModel.defaults
        s.appearance.backgroundBlur = 50
        XCTAssertEqual(s.appearance.backgroundBlur, 40)
        s.appearance.backgroundBlur = -5
        XCTAssertEqual(s.appearance.backgroundBlur, 0)
    }
}
```

- [ ] **Step 2: Run, expect fail**

- [ ] **Step 3: Implement SettingsModel**

Create `Sources/Settings/SettingsModel.swift`:

```swift
import Foundation

struct SettingsModel: Codable, Equatable {
    var appearance: Appearance

    static let defaults = SettingsModel(appearance: .defaults)

    struct Appearance: Codable, Equatable {
        private var _windowOpacity: Double
        private var _backgroundBlur: Int
        var sidebarInheritsBackground: Bool
        var reduceMotion: Bool

        var windowOpacity: Double {
            get { _windowOpacity }
            set { _windowOpacity = max(0, min(1, newValue)) }
        }

        var backgroundBlur: Int {
            get { _backgroundBlur }
            set { _backgroundBlur = max(0, min(40, newValue)) }
        }

        static let defaults = Appearance(
            _windowOpacity: 0.78,
            _backgroundBlur: 20,
            sidebarInheritsBackground: true,
            reduceMotion: false
        )

        init(
            _windowOpacity: Double = 0.78,
            _backgroundBlur: Int = 20,
            sidebarInheritsBackground: Bool = true,
            reduceMotion: Bool = false
        ) {
            self._windowOpacity = max(0, min(1, _windowOpacity))
            self._backgroundBlur = max(0, min(40, _backgroundBlur))
            self.sidebarInheritsBackground = sidebarInheritsBackground
            self.reduceMotion = reduceMotion
        }

        // Custom Codable: serialize without underscore prefix
        enum CodingKeys: String, CodingKey {
            case windowOpacity, backgroundBlur, sidebarInheritsBackground, reduceMotion
        }
    }
}
```

- [ ] **Step 4: Run, expect pass**

- [ ] **Step 5: Write failing store tests**

Create `Tests/SettingsTests/SettingsStoreTests.swift`:

```swift
import XCTest
@testable import nusto

final class SettingsStoreTests: XCTestCase {
    var tempDir: URL!

    override func setUp() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-settings-test-\(UUID())")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testStore_returnsDefaults_whenFileMissing() {
        let store = SettingsStore(directory: tempDir)
        let s = store.load()
        XCTAssertEqual(s, SettingsModel.defaults)
    }

    func testStore_savesAndLoadsRoundTrip() throws {
        let store = SettingsStore(directory: tempDir)
        var s = SettingsModel.defaults
        s.appearance.windowOpacity = 0.42
        try store.save(s)
        let loaded = store.load()
        XCTAssertEqual(loaded.appearance.windowOpacity, 0.42, accuracy: 0.001)
    }

    func testStore_createsDirectoryIfMissing() throws {
        let nestedDir = tempDir.appendingPathComponent("nested/deep")
        let store = SettingsStore(directory: nestedDir)
        try store.save(SettingsModel.defaults)
        XCTAssertTrue(FileManager.default.fileExists(atPath: nestedDir.appendingPathComponent("settings.json").path))
    }
}
```

- [ ] **Step 6: Implement SettingsStore**

Create `Sources/Settings/SettingsStore.swift`:

```swift
import Foundation

final class SettingsStore {
    private let fileURL: URL

    init(directory: URL) {
        self.fileURL = directory.appendingPathComponent("settings.json")
    }

    convenience init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.init(directory: home.appendingPathComponent(".config/nusto"))
    }

    func load() -> SettingsModel {
        guard let data = try? Data(contentsOf: fileURL) else {
            return SettingsModel.defaults
        }
        return (try? JSONDecoder().decode(SettingsModel.self, from: data)) ?? SettingsModel.defaults
    }

    func save(_ model: SettingsModel) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(model)
        try data.write(to: fileURL, options: .atomic)
    }
}
```

- [ ] **Step 7: Run all settings tests**

Expected: all pass.

- [ ] **Step 8: Commit**

```bash
git add Sources/Settings/ Tests/SettingsTests/
git commit -m "feat(settings): SettingsModel + SettingsStore (load/save JSON)"
```

---

### Task 10: WorkspacePersistence (save/restore on app launch)

**Files:**
- Create: `Sources/Workspace/WorkspacePersistence.swift`
- Create: `Tests/WorkspaceTests/WorkspacePersistenceTests.swift`

- [ ] **Step 1: Write failing tests**

Create `Tests/WorkspaceTests/WorkspacePersistenceTests.swift`:

```swift
import XCTest
@testable import nusto

@MainActor
final class WorkspacePersistenceTests: XCTestCase {
    var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-ws-\(UUID())")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testPersistence_savesAndLoadsWorkspaceList() throws {
        let store = WorkspacePersistence(directory: tempDir)
        let original = [Workspace(name: "A"), Workspace(name: "B")]
        try store.save(workspaces: original, activeId: original[1].id)

        let loaded = try store.load()
        XCTAssertEqual(loaded.workspaces.count, 2)
        XCTAssertEqual(loaded.workspaces.map(\.name), ["A", "B"])
        XCTAssertEqual(loaded.activeId, original[1].id)
    }

    func testPersistence_returnsEmpty_whenFileMissing() throws {
        let store = WorkspacePersistence(directory: tempDir)
        let loaded = try store.load()
        XCTAssertTrue(loaded.workspaces.isEmpty)
        XCTAssertNil(loaded.activeId)
    }

    func testPersistence_handlesCorruptFile() throws {
        let store = WorkspacePersistence(directory: tempDir)
        try Data("not-json".utf8).write(to: tempDir.appendingPathComponent("workspaces.json"))
        XCTAssertThrowsError(try store.load())
    }
}
```

- [ ] **Step 2: Run, expect fail**

- [ ] **Step 3: Implement WorkspacePersistence**

Create `Sources/Workspace/WorkspacePersistence.swift`:

```swift
import Foundation

struct WorkspacePersistenceFile: Codable {
    var workspaces: [Workspace]
    var activeId: UUID?
}

final class WorkspacePersistence {
    private let fileURL: URL

    init(directory: URL) {
        self.fileURL = directory.appendingPathComponent("workspaces.json")
    }

    convenience init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.init(directory: home.appendingPathComponent(".config/nusto"))
    }

    func save(workspaces: [Workspace], activeId: UUID?) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let payload = WorkspacePersistenceFile(workspaces: workspaces, activeId: activeId)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(payload)
        try data.write(to: fileURL, options: .atomic)
    }

    func load() throws -> WorkspacePersistenceFile {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return WorkspacePersistenceFile(workspaces: [], activeId: nil)
        }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(WorkspacePersistenceFile.self, from: data)
    }
}
```

- [ ] **Step 4: Wire into AppModel**

Modify `Sources/App/AppModel.swift`:

```swift
@MainActor
final class AppModel: ObservableObject {
    let workspaces: WorkspaceController
    let settings: SettingsModel
    private let persistence = WorkspacePersistence()
    private let settingsStore = SettingsStore()

    init() {
        let restored = (try? persistence.load()) ?? .init(workspaces: [], activeId: nil)
        self.workspaces = WorkspaceController(initial: restored.workspaces)
        if let active = restored.activeId { self.workspaces.activate(id: active) }
        self.settings = settingsStore.load()
    }

    func saveState() {
        try? persistence.save(workspaces: workspaces.workspaces, activeId: workspaces.activeId)
        try? settingsStore.save(settings)
    }
}
```

- [ ] **Step 5: Run all tests, expect pass**

- [ ] **Step 6: Commit**

```bash
git add Sources/Workspace/WorkspacePersistence.swift \
        Sources/App/AppModel.swift \
        Tests/WorkspaceTests/WorkspacePersistenceTests.swift
git commit -m "feat(workspace): persist workspaces.json + restore on launch"
```

---

### Task 11: Port GhosttyTerminalView from cmux

**Files:**
- Create: `Sources/Terminal/GhosttyTerminalView.swift`
- Create: `Sources/Terminal/TerminalProcess.swift`
- Create: `Sources/Terminal/TerminalPane.swift`

- [ ] **Step 1: Read cmux's GhosttyTerminalView**

```bash
less /Users/quying/work/github/cmux/Sources/GhosttyTerminalView.swift
```

This is a complex AppKit view (~1000 lines) hosting a libghostty surface. The full port is substantial; focus on these core APIs:
- `init(config:)` — creates surface
- `start(executable:args:cwd:env:)` — launches PTY
- `func sendInput(_ data: Data)` — sends keystrokes
- `func resize(rows:cols:)` — handles geometry change
- A delegate pattern for output / process exit notifications

- [ ] **Step 2: Copy file with adaptation**

Copy cmux's source as a starting point:

```bash
cp /Users/quying/work/github/cmux/Sources/GhosttyTerminalView.swift \
   Sources/Terminal/GhosttyTerminalView.swift
```

Edit the copied file:
- Replace `import` statements that pull cmux-specific modules with stand-alone alternatives (or note them as future imports)
- Strip out cmux-specific features:
  - Notification routing logic (we'll add our own in Plan 4)
  - cmux debug log calls (`cmuxDebugLog`)
  - Drag-and-drop handlers (port later if needed)
  - SurfaceSearchOverlay (Find UI; defer to later plan)
- Update license header: keep cmux's AGPL-3.0+ header, add `// Adapted for nusto from manaflow-ai/cmux`
- Rename references from cmux-specific types (e.g., `CMUXDebugLog`) to TODO comments referencing later plans

This is a significant adaptation pass. Allocate 1-2 days. Use Xcode quick-fix when types are missing.

- [ ] **Step 3: Implement TerminalProcess wrapper**

Create `Sources/Terminal/TerminalProcess.swift`:

```swift
import Foundation

/// Lightweight PTY launcher that spawns a child process whose stdin/stdout/stderr
/// are routed into a libghostty surface. Mostly a thin wrapper that delegates
/// the heavy lifting to GhosttyTerminalView's surface APIs.
final class TerminalProcess {
    let executable: String
    let args: [String]
    let cwd: URL?
    let env: [String: String]

    init(executable: String, args: [String] = [], cwd: URL? = nil, env: [String: String] = [:]) {
        self.executable = executable
        self.args = args
        self.cwd = cwd
        self.env = env
    }

    /// Default shell process for a fresh terminal pane.
    static var defaultShell: TerminalProcess {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        return TerminalProcess(executable: shell, args: ["-l"])
    }
}
```

- [ ] **Step 4: Implement TerminalPane SwiftUI wrapper**

Create `Sources/Terminal/TerminalPane.swift`:

```swift
import SwiftUI
import AppKit

struct TerminalPane: NSViewRepresentable {
    let pane: Pane
    let process: TerminalProcess

    func makeNSView(context: Context) -> GhosttyTerminalView {
        let view = GhosttyTerminalView()
        view.start(
            executable: process.executable,
            args: process.args,
            cwd: process.cwd,
            env: process.env
        )
        return view
    }

    func updateNSView(_ nsView: GhosttyTerminalView, context: Context) {
        // No state-driven updates yet; Plan 4 will hook stream observers.
    }
}
```

- [ ] **Step 5: Wire a single pane into ContentView (smoke test)**

Modify `Sources/App/ContentView.swift`:

```swift
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var appModel: AppModel

    var body: some View {
        if let workspace = appModel.workspaces.workspaces.first {
            paneTreeView(for: workspace.paneTree.root)
                .frame(minWidth: 800, minHeight: 500)
        }
    }

    @ViewBuilder
    private func paneTreeView(for node: PaneNode) -> some View {
        switch node {
        case .leaf(let pane):
            TerminalPane(pane: pane, process: .defaultShell)
        case .split:
            // Plan 1 doesn't render splits visually yet; only single panes.
            Color.black
        }
    }
}
```

- [ ] **Step 6: Build, run, manually verify**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto build
open ./build/Debug/nusto.app  # or ⌘R in Xcode
```

Expected: a window opens with a working zsh shell. Type `claude --version` (assuming claude is installed) and verify output renders.

- [ ] **Step 7: Commit**

```bash
git add Sources/Terminal/ Sources/App/ContentView.swift
git commit -m "feat(terminal): port GhosttyTerminalView from cmux + SwiftUI wrapper"
```

---

### Task 12: Render PaneTree (split layout)

**Files:**
- Modify: `Sources/App/ContentView.swift`
- Create: `Sources/Pane/PaneTreeView.swift`

- [ ] **Step 1: Implement PaneTreeView**

Create `Sources/Pane/PaneTreeView.swift`:

```swift
import SwiftUI

struct PaneTreeView: View {
    let root: PaneNode
    let focusedPaneId: UUID?
    let onPaneFocus: (UUID) -> Void

    var body: some View {
        renderNode(root)
    }

    @ViewBuilder
    private func renderNode(_ node: PaneNode) -> some View {
        switch node {
        case .leaf(let pane):
            TerminalPane(pane: pane, process: .defaultShell)
                .border(focusedPaneId == pane.id
                        ? Color.cyan.opacity(0.55)
                        : Color.clear, width: 1)
                .onTapGesture { onPaneFocus(pane.id) }

        case .split(.vertical, let ratio, let l, let r):
            HStack(spacing: 1) {
                renderNode(l)
                    .frame(maxWidth: .infinity)
                Color.gray.opacity(0.2).frame(width: 1)
                renderNode(r)
                    .frame(maxWidth: .infinity)
            }

        case .split(.horizontal, let ratio, let top, let bottom):
            VStack(spacing: 1) {
                renderNode(top)
                    .frame(maxHeight: .infinity)
                Color.gray.opacity(0.2).frame(height: 1)
                renderNode(bottom)
                    .frame(maxHeight: .infinity)
            }
        }
    }
}
```

(Note: ratio-based sizing is simplified for v1; Plan 2 will add divider-drag for resizing.)

- [ ] **Step 2: Wire into ContentView**

```swift
struct ContentView: View {
    @EnvironmentObject var appModel: AppModel

    var body: some View {
        if let workspace = appModel.workspaces.workspaces.first {
            PaneTreeView(
                root: workspace.paneTree.root,
                focusedPaneId: workspace.paneTree.focusedPaneId,
                onPaneFocus: { paneId in
                    // Will wire to controller in Task 13
                }
            )
            .frame(minWidth: 800, minHeight: 500)
        }
    }
}
```

- [ ] **Step 3: Build + manually verify single pane still works**

Run app. Verify single pane terminal still renders. Layout will gain split rendering when shortcut wiring lands in Task 13.

- [ ] **Step 4: Commit**

```bash
git add Sources/Pane/PaneTreeView.swift Sources/App/ContentView.swift
git commit -m "feat(pane): PaneTreeView renders split layouts (no resize yet)"
```

---

### Task 13: Shortcuts (split, close, switch workspace)

**Files:**
- Create: `Sources/Shortcuts/ShortcutDefinitions.swift`
- Create: `Sources/Shortcuts/ShortcutHandler.swift`
- Modify: `Sources/App/AppDelegate.swift`
- Modify: `Sources/App/AppModel.swift`

- [ ] **Step 1: Define shortcuts**

Create `Sources/Shortcuts/ShortcutDefinitions.swift`:

```swift
import AppKit

enum ShortcutAction {
    case newWorkspace                      // ⌘N
    case newPaneInWorkspace                 // ⌘T
    case splitRight                         // ⌘D
    case splitDown                          // ⌘⇧D
    case closePane                          // ⌘W
    case closeWorkspace                     // ⌘⇧W
    case switchWorkspace(index: Int)        // ⌘1...⌘9
    case toggleSidebarPin                   // ⌘B
    case openPalette                        // ⌘K (Plan 4 wires the actual UI)
    case toggleAtlasFullMode                // ⌘⇧M (Plan 5)
    case toggleContextDrawer                // ⌘⇧C (Plan 4)
    case openSettings                       // ⌘,
    case clearScrollback                    // ⌘⇧K (remapped from cmux's ⌘K)
    case newWindow                          // ⌘⇧N
}

struct ShortcutBinding {
    let key: String
    let modifiers: NSEvent.ModifierFlags
    let action: ShortcutAction
}

enum ShortcutDefinitions {
    static let all: [ShortcutBinding] = [
        .init(key: "n", modifiers: [.command], action: .newWorkspace),
        .init(key: "t", modifiers: [.command], action: .newPaneInWorkspace),
        .init(key: "d", modifiers: [.command], action: .splitRight),
        .init(key: "d", modifiers: [.command, .shift], action: .splitDown),
        .init(key: "w", modifiers: [.command], action: .closePane),
        .init(key: "w", modifiers: [.command, .shift], action: .closeWorkspace),
        .init(key: "b", modifiers: [.command], action: .toggleSidebarPin),
        .init(key: "k", modifiers: [.command], action: .openPalette),
        .init(key: "k", modifiers: [.command, .shift], action: .clearScrollback),
        .init(key: "m", modifiers: [.command, .shift], action: .toggleAtlasFullMode),
        .init(key: "c", modifiers: [.command, .shift], action: .toggleContextDrawer),
        .init(key: ",", modifiers: [.command], action: .openSettings),
        .init(key: "n", modifiers: [.command, .shift], action: .newWindow),
    ] + (1...9).map {
        .init(key: "\($0)", modifiers: [.command], action: .switchWorkspace(index: $0 - 1))
    }
}
```

- [ ] **Step 2: Implement handler**

Create `Sources/Shortcuts/ShortcutHandler.swift`:

```swift
import AppKit

@MainActor
final class ShortcutHandler {
    let appModel: AppModel
    weak var windowController: MainWindowController?

    init(appModel: AppModel) {
        self.appModel = appModel
    }

    func handle(_ action: ShortcutAction) {
        switch action {
        case .newWorkspace:
            appModel.workspaces.create(name: "Workspace \(appModel.workspaces.workspaces.count + 1)")

        case .newPaneInWorkspace:
            // For Plan 1, treat as splitRight on focused pane.
            handle(.splitRight)

        case .splitRight:
            guard let ws = appModel.workspaces.activeWorkspaceBinding,
                  let focused = ws.wrappedValue.paneTree.focusedPaneId
            else { return }
            ws.wrappedValue.paneTree.splitRight(of: focused, with: Pane(kind: .terminal))

        case .splitDown:
            guard let ws = appModel.workspaces.activeWorkspaceBinding,
                  let focused = ws.wrappedValue.paneTree.focusedPaneId
            else { return }
            ws.wrappedValue.paneTree.splitDown(of: focused, with: Pane(kind: .terminal))

        case .closePane:
            guard let ws = appModel.workspaces.activeWorkspaceBinding,
                  let focused = ws.wrappedValue.paneTree.focusedPaneId
            else { return }
            ws.wrappedValue.paneTree.close(paneId: focused)

        case .closeWorkspace:
            if let id = appModel.workspaces.activeId {
                appModel.workspaces.close(id: id)
            }

        case .switchWorkspace(let idx):
            let list = appModel.workspaces.workspaces
            guard idx < list.count else { return }
            appModel.workspaces.activate(id: list[idx].id)

        case .toggleSidebarPin, .openPalette, .toggleAtlasFullMode,
             .toggleContextDrawer, .clearScrollback:
            // Plan 1: no-ops. Wired by later plans.
            break

        case .openSettings:
            NSApp.sendAction(#selector(NSApplication.showSettingsWindow(_:)), to: nil, from: nil)

        case .newWindow:
            // Multi-window comes in Task 14; no-op for now.
            break
        }
    }
}

// Need a helper on WorkspaceController to mutate the active workspace
extension WorkspaceController {
    var activeWorkspaceBinding: Binding<Workspace>? {
        guard let activeId, let idx = workspaces.firstIndex(where: { $0.id == activeId })
        else { return nil }
        return Binding(
            get: { self.workspaces[idx] },
            set: { self.workspaces[idx] = $0 }
        )
    }
}
```

NOTE: Mutating struct workspaces through `Binding` requires `@Published` to fire correctly. If Combine doesn't propagate, use the `WorkspaceController` mutator methods (add `splitFocused`, `closeFocused`) as a refactor.

- [ ] **Step 3: Wire into AppDelegate**

Modify `Sources/App/AppDelegate.swift`:

```swift
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appModel = AppModel()
    private(set) lazy var shortcutHandler = ShortcutHandler(appModel: appModel)
    private var keyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        installKeyMonitor()
    }

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            for binding in ShortcutDefinitions.all where event.matches(binding) {
                self.shortcutHandler.handle(binding.action)
                return nil
            }
            return event
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        appModel.saveState()
    }
}

private extension NSEvent {
    func matches(_ binding: ShortcutBinding) -> Bool {
        let mods = modifierFlags.intersection(.deviceIndependentFlagsMask)
        return characters?.lowercased() == binding.key.lowercased() && mods == binding.modifiers
    }
}
```

- [ ] **Step 4: Manual verify**

Run app. Try:
- ⌘N → new workspace appears in workspaces list (no UI yet, but verify via debugger or print)
- ⌘D → pane splits in the active workspace (PaneTreeView re-renders)
- ⌘W → pane closes
- ⌘1, ⌘2 → switches between workspaces

For visible verification add a temporary print/debug overlay in `ContentView` showing the current workspace name and pane count.

- [ ] **Step 5: Commit**

```bash
git add Sources/Shortcuts/ Sources/App/AppDelegate.swift Sources/App/AppModel.swift
git commit -m "feat(shortcuts): wire ⌘N/⌘D/⌘W/⌘1-9 to workspace + pane actions"
```

---

### Task 14: Multi-window support

**Files:**
- Create: `Sources/Window/MainWindowController.swift`
- Modify: `Sources/App/AppDelegate.swift`
- Modify: `Sources/App/NustoApp.swift`

- [ ] **Step 1: Implement MainWindowController**

Create `Sources/Window/MainWindowController.swift`:

```swift
import AppKit
import SwiftUI

@MainActor
final class MainWindowController: NSWindowController {
    let id: UUID
    private let appModel: AppModel

    init(appModel: AppModel) {
        self.id = UUID()
        self.appModel = appModel

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.title = "nusto"
        window.center()
        window.contentView = NSHostingView(rootView:
            ContentView()
                .environmentObject(appModel)
        )

        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
```

- [ ] **Step 2: Manage window list in AppDelegate**

Update `AppDelegate.swift`:

```swift
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appModel = AppModel()
    private(set) lazy var shortcutHandler = ShortcutHandler(appModel: appModel)
    private var windowControllers: [MainWindowController] = []
    private var keyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        installKeyMonitor()
        spawnWindow()
    }

    func spawnWindow() {
        let controller = MainWindowController(appModel: appModel)
        controller.showWindow(nil)
        windowControllers.append(controller)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
```

- [ ] **Step 3: Replace SwiftUI WindowGroup**

Modify `Sources/App/NustoApp.swift`:

```swift
import SwiftUI

@main
struct NustoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        // Use Settings scene as the only SwiftUI scene; main windows
        // are managed by AppDelegate as NSWindowControllers.
        Settings {
            // Plan 2 will fill this with proper Settings UI.
            Text("Settings · placeholder")
                .frame(width: 600, height: 400)
        }
    }
}
```

- [ ] **Step 4: Wire newWindow shortcut**

In `ShortcutHandler.swift`, replace the `.newWindow` placeholder:

```swift
case .newWindow:
    if let appDelegate = NSApp.delegate as? AppDelegate {
        appDelegate.spawnWindow()
    }
```

- [ ] **Step 5: Manual verify**

Run app. Press ⌘⇧N — a second window should open, also showing the workspace. Each window shares the same `appModel` so they show the same workspace data (per spec §9.1).

- [ ] **Step 6: Commit**

```bash
git add Sources/Window/MainWindowController.swift Sources/App/AppDelegate.swift Sources/App/NustoApp.swift Sources/Shortcuts/ShortcutHandler.swift
git commit -m "feat(window): multi-window support via MainWindowController + ⌘⇧N"
```

---

### Task 15: Smoke test — run claude in a pane

**Files:** none modified

- [ ] **Step 1: Build release**

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Release build
```

- [ ] **Step 2: Launch and run claude**

```bash
open ./build/Release/nusto.app
```

In the running window:
1. Verify default zsh shell is running.
2. Type `claude --version` and press Enter. Expected: claude prints its version.
3. Press ⌘D to split right. Expected: a new pane appears.
4. In the new pane type `claude` to launch interactive mode. Expected: Claude Code starts.
5. Press ⌘N. Expected: a new workspace is created (no visual UI yet — just verify focus moves).
6. Press ⌘1, ⌘2 to switch workspaces. Expected: pane content swaps.
7. Press ⌘⇧N. Expected: a second window opens.

If any step fails, debug with `xcrun log stream --predicate 'process CONTAINS "nusto"'`.

- [ ] **Step 3: Document smoke procedure**

Create `docs/smoke-test.md`:

```markdown
# Plan 1 Smoke Test

After implementing Plan 1, verify with these steps. (No automated UI tests in v1; add when XCUITest runs in CI.)

1. Launch nusto.app
2. Default pane runs zsh; type `echo hello` — expect output
3. ⌘D — pane splits right
4. ⌘W — pane closes
5. Type `claude` — Claude Code starts (requires claude CLI installed)
6. ⌘N — new workspace
7. ⌘1, ⌘2 — workspace switch
8. ⌘⇧N — new window
```

- [ ] **Step 4: Commit**

```bash
git add docs/smoke-test.md
git commit -m "docs: add Plan 1 smoke test procedure"
```

---

## Plan 1 Self-Review

**Spec coverage check:**

| Spec section | Plan 1 task |
|---|---|
| §3.1 reuse map (ghostty submodule, GhosttyKit, Workspace, Pane, multi-window) | Tasks 1-2, 11, 14 |
| §3.2 new layers (only relevant: SettingsStore, Workspace persistence) | Tasks 9, 10 |
| §6.1 keyboard shortcuts | Task 13 |
| §7.3 settings file path `~/.config/nusto/settings.json` | Task 9 |

**Out of Plan 1 scope** (covered by later plans):
- AestheticEngineKit (Plan 2)
- Sidebar UI / pin / rename (Plan 2)
- Background opacity / blur (Plan 2)
- Quota Bar (Plan 3)
- Context Inventory (Plan 4)
- Memory Atlas (Plan 5)
- Find / scrollback / paste / image-drag (deferred)

**Placeholder scan:** No "TBD" or vague steps. The cmux port (Task 11) is bounded — instructions say "copy specific file, strip these specific features." That's a real workable instruction.

**Type consistency:** `Workspace`, `Pane`, `PaneTree`, `WorkspaceController`, `AppModel`, `SettingsModel`, `SettingsStore`, `WorkspacePersistence`, `MainWindowController`, `ShortcutAction`, `ShortcutHandler` — checked across tasks; no rename inconsistencies.

**Risks (carried into Plan 2-5):**
- GhosttyTerminalView port is the single biggest risk. If cmux's source is too entangled with cmux internals to extract cleanly, fall back to vendoring more of cmux (e.g., debug log stub) and removing later.
- ⌘K vs cmux's clear-scrollback — already handled in Task 13 by remapping clear-scrollback to ⌘⇧K.
