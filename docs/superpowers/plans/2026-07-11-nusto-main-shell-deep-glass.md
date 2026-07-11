# Nusto Main Shell Deep Glass Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the Deep Glass visual foundation and Focus + Overview main shell behind one developer-only process flag while preserving blur, navigation behavior, and terminal ownership.

**Architecture:** A process-immutable visual mode is injected into every root and selects exactly one structural tree. New semantic tokens and accessibility-derived glass policy leave legacy tokens untouched during dark development. Pure sidebar reducers assemble status/context snapshots; a narrow model publishes them to the new two-region sidebar. Surface visibility/focus wiring is added only after Gate 2 approves a backend.

**Tech Stack:** SwiftUI, AppKit, NSVisualEffectView/materials, private CGS blur request already in repo, Combine, XCTest, SF Symbols

## Global Constraints

- Deep Glass keeps desktop color transmission; Reduce Transparency intentionally uses an opaque fallback.
- CGS return status is request diagnostics, never proof that blur is visually present.
- The flag is not part of `SettingsModel`, is false in ordinary Release builds, and never mounts legacy and redesigned roots simultaneously.
- Workspace is a business/task group; every persisted tab name is shown unchanged.
- Sidebar task is the only strong fill; workspace is a context marker; focused pane is border-only; top tabs are neutral.
- Existing pin/overlay behavior, shortcuts, reorder/rename/close, five-second Pane undo, immediate Tab close, and browser cascade behavior remain.
- After creating, deleting, or moving any Swift/test file, run `./scripts/regenerate-xcodeproj.sh` before the first `xcodebuild`; stage only that task's files plus `nusto.xcodeproj/project.pbxproj`.

---

## File structure

- Create `Sources/App/NustoFeatureFlags.swift`: Debug-only hidden resolution and immutable visual mode.
- Modify `Sources/App/AppDelegate.swift`, `NustoApp.swift`, and `Window/MainWindowController.swift`: inject one mode into all roots/panels.
- Create `Sources/Aesthetic/DeepGlassTokens.swift`, `DeepGlassPolicy.swift`, `DeepGlassSurface.swift`, and `AccessibilityDisplayPreferences.swift`.
- Modify `Sources/Window/BackgroundView.swift` and `WindowBackgroundBlur.swift`.
- Create `Sources/Sidebar/SidebarSnapshot.swift`, `FocusOverviewLayout.swift`, `FocusOverviewSidebarModel.swift`, `FocusOverviewSidebar.swift`, and row views.
- Create `Sources/Pane/GitContextStore.swift`: shared async repository/worktree/branch cache used by footer and sidebar.
- Modify `Sources/Pane/GitInfo.swift` and `PaneFooterBar.swift` to consume the shared store.
- Create `Sources/Sidebar/PaneAttentionCoordinator.swift`.
- Modify `Sources/Sidebar/PaneAIRegistry.swift`, `Sources/App/AppModel.swift`, `GhosttyTerminalView.swift`, and `MainWindowController.swift` for real focus evidence.
- Modify `Sources/App/ContentView.swift`, `Sources/Sidebar/SidebarShell.swift`, and `Sources/Workspace/UI/WorkspaceTabBar.swift` to select the Deep Glass shell.
- Add focused tests under `Tests/AppTests`, `Tests/AestheticTests`, `Tests/SidebarTests`, and `Tests/PaneTests`.

### Task 1: Immutable developer-only visual mode

**Files:**
- Create: `Sources/App/NustoFeatureFlags.swift`
- Modify: `Sources/App/AppDelegate.swift`
- Modify: `Sources/App/NustoApp.swift`
- Modify: `Sources/Window/MainWindowController.swift`
- Test: `Tests/AppTests/NustoFeatureFlagsTests.swift`
- Test: `Tests/AppTests/MainWindowControllerTests.swift`

**Interfaces:**
- Produces: `NustoFeatureFlags.resolve(defaults:) -> NustoFeatureFlags`.
- Produces: SwiftUI environment `\.nustoVisualMode` with `.legacy` or `.deepGlass`.
- Produces: `ContentShellStyle.legacy/deepGlass` and `ContentView.init(shellStyle:)`.
- Produces: injectable `VisualRootFactory` closures so tests observe which root factory executes.

- [ ] **Step 1: Write default/Debug injection tests**

```swift
final class NustoFeatureFlagsTests: XCTestCase {
    func testDefaultIsLegacy() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        XCTAssertEqual(NustoFeatureFlags.resolve(defaults: defaults).visualMode, .legacy)
    }

    func testHiddenDebugDefaultEnablesDeepGlass() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set(true, forKey: "nusto.developer.deepGlassUI")
        XCTAssertEqual(NustoFeatureFlags.resolve(defaults: defaults).visualMode, .deepGlass)
    }
}
```

- [ ] **Step 2: Run tests and confirm missing flag**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/NustoFeatureFlagsTests test`

Expected: FAIL because the feature flag does not exist.

- [ ] **Step 3: Implement Debug-only resolution**

```swift
enum NustoVisualMode: Equatable, Sendable { case legacy, deepGlass }
enum ContentShellStyle: Equatable { case legacy, deepGlass }

struct NustoFeatureFlags: Equatable, Sendable {
    let visualMode: NustoVisualMode

    static func resolve(defaults: UserDefaults = .standard) -> Self {
        #if DEBUG
        return Self(visualMode: defaults.bool(forKey: "nusto.developer.deepGlassUI") ? .deepGlass : .legacy)
        #else
        return Self(visualMode: .legacy)
        #endif
    }
}
```

Add `let shellStyle: ContentShellStyle` to `ContentView` with an explicit initializer. Resolve once in `AppDelegate`; pass the value to every `MainWindowController`, inject it into the Settings scene, and inject it into the separately-hosted Quota install panel. Popovers inherit the environment from their anchor.

- [ ] **Step 4: Enforce mutually exclusive roots**

```swift
@ViewBuilder
private var selectedRoot: some View {
    if visualMode == .deepGlass {
        ContentView(shellStyle: .deepGlass)
    } else {
        ContentView(shellStyle: .legacy)
    }
}
```

Never render both roots in a `ZStack` with opacity. Inject legacy/Deep Glass root factories in the routing test and assert only the selected closure executes; SwiftUI value initializer counts are not a mount oracle.

- [ ] **Step 5: Run App tests and commit**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/NustoFeatureFlagsTests -only-testing:nustoTests/MainWindowControllerTests test`

Expected: PASS.

```bash
git add Sources/App/NustoFeatureFlags.swift Sources/App/AppDelegate.swift Sources/App/NustoApp.swift Sources/App/ContentView.swift Sources/Window/MainWindowController.swift Tests/AppTests/NustoFeatureFlagsTests.swift Tests/AppTests/MainWindowControllerTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "feat: add dark Deep Glass visual mode"
```

### Task 2: Deep Glass policy, tokens, and accessibility

**Files:**
- Create: `Sources/Aesthetic/DeepGlassTokens.swift`
- Create: `Sources/Aesthetic/DeepGlassPolicy.swift`
- Create: `Sources/Aesthetic/DeepGlassSurface.swift`
- Create: `Sources/Aesthetic/AccessibilityDisplayPreferences.swift`
- Modify: `Sources/Window/BackgroundView.swift`
- Modify: `Sources/Window/WindowBackgroundBlur.swift`
- Modify: `Sources/Window/MainWindowController.swift`
- Test: `Tests/AestheticTests/DeepGlassPolicyTests.swift`
- Test: `Tests/AppTests/WindowBackgroundBlurTests.swift`

**Interfaces:**
- Produces: `DeepGlassPolicy.resolve(windowOpacity:backgroundBlur:userReduceMotion:accessibility:)`.
- Produces: `DeepGlassSurfaceRole.sidebar/inspector/popover/modal/panel`.
- Produces: `BlurRequestDiagnostic.deferredNoWindowNumber/submitted(statusCode:)`.

- [ ] **Step 1: Write policy tests**

```swift
func testReduceTransparencyUsesOpaqueFallbackAndNoBlur() {
    let policy = DeepGlassPolicy.resolve(
        windowOpacity: 0.72,
        backgroundBlur: 24,
        userReduceMotion: false,
        accessibility: .init(reduceTransparency: true, increaseContrast: false, reduceMotion: false)
    )
    XCTAssertTrue(policy.usesOpaqueFallback)
    XCTAssertEqual(policy.requestedBlurRadius, 0)
}

func testEffectiveReduceMotionIsLogicalOR() {
    XCTAssertTrue(DeepGlassPolicy.resolve(windowOpacity: 0.72, backgroundBlur: 24,
                                          userReduceMotion: false,
                                          accessibility: .init(reduceTransparency: false,
                                                               increaseContrast: false,
                                                               reduceMotion: true)).reduceMotion)
}
```

- [ ] **Step 2: Run focused tests**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/DeepGlassPolicyTests -only-testing:nustoTests/WindowBackgroundBlurTests test`

Expected: FAIL because policy/diagnostic types are missing.

- [ ] **Step 3: Define semantic tokens and policy**

```swift
struct DeepGlassPolicy: Equatable {
    let tintOpacity: Double
    let requestedBlurRadius: Int
    let usesOpaqueFallback: Bool
    let strongSeparators: Bool
    let reduceMotion: Bool
}

struct AccessibilityDisplaySnapshot: Equatable, Sendable {
    let reduceTransparency: Bool
    let increaseContrast: Bool
    let reduceMotion: Bool
}

enum DeepGlassTokens {
    static let navigationFont = Font.system(size: 13, weight: .regular)
    static let secondaryTechnicalFont = Font.system(size: 11, design: .monospaced)
    static let cornerRadius: CGFloat = 10
    static let transitionDuration: Double = 0.18
}
```

Normal policy output preserves the live `BackgroundController` opacity and blur radius. Only Reduce Transparency forces opacity 1 and radius 0; Increase Contrast strengthens separators; effective motion is user OR system. Use semantic label/secondary/separator/system accent colors. Keep Claude/Codex colors only in agent identity. Do not edit legacy `Palette.swift` or `Typography.swift` in this task.

- [ ] **Step 4: Observe system accessibility and return request diagnostics**

`AccessibilityDisplayPreferences` reads and observes `NSWorkspace.accessibilityDisplayOptionsDidChangeNotification`. `WindowBackgroundBlur.apply` returns `.deferredNoWindowNumber` or `.submitted(statusCode:)`; tests may assert request construction/status forwarding but never name status zero as visual success.

- [ ] **Step 5: Run tests and commit**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' test`

Expected: PASS.

```bash
git add Sources/Aesthetic/DeepGlassTokens.swift Sources/Aesthetic/DeepGlassPolicy.swift Sources/Aesthetic/DeepGlassSurface.swift Sources/Aesthetic/AccessibilityDisplayPreferences.swift Sources/Window/BackgroundView.swift Sources/Window/WindowBackgroundBlur.swift Sources/Window/MainWindowController.swift Tests/AestheticTests/DeepGlassPolicyTests.swift Tests/AppTests/WindowBackgroundBlurTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "feat: add accessible Deep Glass foundation"
```

### Task 3: Pure Focus + Overview sidebar model

**Files:**
- Create: `Sources/Sidebar/SidebarSnapshot.swift`
- Create: `Sources/Sidebar/FocusOverviewLayout.swift`
- Create: `Sources/Sidebar/FocusOverviewSidebarModel.swift`
- Create: `Sources/Pane/GitContextStore.swift`
- Create: `Sources/Sidebar/TaskContextStore.swift`
- Modify: `Sources/Pane/GitInfo.swift`
- Modify: `Sources/Pane/PaneFooterBar.swift`
- Test: `Tests/SidebarTests/SidebarStatusReducerTests.swift`
- Test: `Tests/SidebarTests/FocusOverviewLayoutTests.swift`
- Test: `Tests/SidebarTests/TaskContextStoreTests.swift`

**Interfaces:**
- Produces immutable `WorkspaceOverview`, `TaskOverview`, `PaneOverview`.
- Produces: `FocusOverviewLayout.workspaceHeight(content:viewport:footer:taskMinimum:) -> CGFloat`.
- Produces: `GitContextStore.context(for:) async -> GitContext`.
- Produces: `SidebarActions` closures and narrow `FocusOverviewSidebarModel` snapshot publication.

- [ ] **Step 1: Write reducer/layout tests**

```swift
func testMultiPaneBusyTabCountsOnce() {
    let snapshot = SidebarStatusReducer.reduce(workspaces: [fixtureWorkspace], runtime: runtimeWithTwoBusyPanes)
    XCTAssertEqual(snapshot.workspaces[0].runningTaskCount, 1)
}

func testWorkspaceRegionCapsAtFortyFivePercent() {
    XCTAssertEqual(FocusOverviewLayout.workspaceHeight(content: 500, viewport: 600,
                                                        footer: 60, taskMinimum: 88), 243)
}
```

Also test precedence `error > attention > running > stale > none`, single tab always present, Remote error excluded, and short-window task minimum preserved.

- [ ] **Step 2: Run sidebar tests and confirm missing reducers**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/SidebarStatusReducerTests -only-testing:nustoTests/FocusOverviewLayoutTests -only-testing:nustoTests/TaskContextStoreTests test`

Expected: FAIL because the new model types are missing.

- [ ] **Step 3: Add explicit status model**

```swift
enum SidebarSignal: Int, Comparable, Sendable {
    case none, stale, running, attention, error
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct TaskOverview: Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
    let secondary: String
    let paneCount: Int
    let isSelected: Bool
    let signal: SidebarSignal
    let children: [PaneOverview]
}
```

`SidebarStatusReducer` accepts immutable workspaces plus runtime sets. It derives error only from runtime progress error or unsuccessful exit; stale only from failed/expired derived context; Remote status is absent from its inputs.

- [ ] **Step 4: Share Git context outside view bodies**

```swift
struct GitContext: Sendable {
    let repositoryRoot: URL?
    let repositoryLeaf: String?
    let gitCommonDirectory: URL?
    let branch: String?
    let isWorktree: Bool
    let lastSuccess: Date?
    let lastError: String?
    let expiresAt: Date?
}

actor GitContextStore {
    typealias Probe = @Sendable (URL) async -> GitContext
    struct Entry: Sendable {
        let context: GitContext
        let repositoryKey: URL?
        let lastSuccess: Date?
        let lastError: String?
        let expiresAt: Date?
    }
    private var cache: [URL: Entry] = [:]
    private let probe: Probe

    init(probe: @escaping Probe = GitProbe.context) { self.probe = probe }

    func context(for cwd: URL) async -> GitContext {
        let key = cwd.standardizedFileURL.resolvingSymlinksInPath()
        if let cached = cache[key], cached.expiresAt.map({ $0 > Date() }) != false { return cached.context }
        let value = await probe(key)
        cache[key] = Entry(context: value, repositoryKey: value.gitCommonDirectory,
                            lastSuccess: value.lastSuccess, lastError: value.lastError,
                            expiresAt: value.expiresAt)
        return value
    }

    func invalidate(repositoryKey: URL) {
        cache = cache.filter { $0.value.repositoryKey != repositoryKey }
    }
}
```

Define `enum GitProbe` in this file by extracting the existing `GitInfo.runGit` operations; do not carry the MainActor `GitInfo.Snapshot` across the actor. Maintain cwd→repository-key reverse mapping and one entry/watcher per canonical common directory, with single-flight refresh, last trusted value, last error, 120-second active expiry, bounded retry, and watcher teardown. `TaskContextStore` composes Git/browser/AI context. `FocusOverviewSidebarModel` subscribes directly to `WorkspaceController`, `PaneAIRegistry`, and `PaneRuntimeRegistry`, cancels obsolete metadata tasks by generation, applies `removeDuplicates`, and does not observe broad `AppModel.objectWillChange`; a test proves Remote/Update-only changes publish no sidebar snapshot.

- [ ] **Step 5: Run sidebar/Git tests and commit**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' test`

Expected: PASS; spy proves no Git process starts during SwiftUI body evaluation.

```bash
git add Sources/Sidebar/SidebarSnapshot.swift Sources/Sidebar/FocusOverviewLayout.swift Sources/Sidebar/FocusOverviewSidebarModel.swift Sources/Sidebar/TaskContextStore.swift Sources/Pane/GitContextStore.swift Sources/Pane/GitInfo.swift Sources/Pane/PaneFooterBar.swift Tests/SidebarTests/SidebarStatusReducerTests.swift Tests/SidebarTests/FocusOverviewLayoutTests.swift Tests/SidebarTests/TaskContextStoreTests.swift Tests/PaneTests/GitInfoTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "feat: build Focus Overview sidebar model"
```

### Task 4: Render the two-region sidebar and neutral main chrome

**Files:**
- Create: `Sources/Sidebar/FocusOverviewSidebar.swift`
- Create: `Sources/Sidebar/WorkspaceOverviewRow.swift`
- Create: `Sources/Sidebar/TaskOverviewRow.swift`
- Create: `Sources/Sidebar/PaneOverviewRow.swift`
- Modify: `Sources/Sidebar/SidebarShell.swift`
- Modify: `Sources/App/ContentView.swift`
- Modify: `Sources/App/AppModel.swift`
- Modify: `Sources/Workspace/UI/WorkspaceTabBar.swift`
- Test: `Tests/SidebarTests/SidebarSelectionTests.swift`
- Modify: `Tests/SidebarTests/SidebarControllerTests.swift`

**Interfaces:**
- Consumes: `FocusOverviewSidebarModel.snapshot`.
- Preserves existing WorkspaceController action methods.
- Produces: `SidebarActions { activateWorkspace, activateTab, focusPane, createTab }` for unit-testable routing.

- [ ] **Step 1: Write selection/action mapping tests**

Assert exactly one active task uses `.strong`, active workspace uses `.context`, focused pane uses `.borderOnly`, and top tabs use `.neutral`. Inject `SidebarActions` spies and assert workspace/task/pane/New Tab routes; do not rely on black-box SwiftUI click introspection.

- [ ] **Step 2: Run tests and confirm missing V2 views**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/SidebarSelectionTests -only-testing:nustoTests/SidebarControllerTests test`

Expected: FAIL.

- [ ] **Step 3: Render two independent scroll regions**

Use measured intrinsic workspace content capped by `FocusOverviewLayout`, a task region filling the remainder, and the fixed Settings/Atlas footer. Show pane children only for the selected multi-pane task. Keep 200–420 pt pinned width and existing floating width/hover behavior.

- [ ] **Step 4: Make top tabs neutral without removing behavior**

In the Deep Glass branch remove cyan spot/complex skirt rendering, use connected semantic material, and retain select/new/rename/close behavior. Keep legacy tab code untouched while the flag is dark.

Add a `MainShellObservationRoot` that observes `WorkspaceController` and `FocusOverviewSidebarModel` directly. Titlebar/status roots observe Remote/Update/Heartbeat controllers directly. Remove AppModel forwarding sinks for those child controllers once tests prove every consumer has a narrow owner; an unrelated Remote or Update change must not recompute/publish the sidebar or pane tree.

- [ ] **Step 5: Run Sidebar/Workspace tests and commit**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' test`

Expected: PASS.

```bash
git add Sources/Sidebar/FocusOverviewSidebar.swift Sources/Sidebar/WorkspaceOverviewRow.swift Sources/Sidebar/TaskOverviewRow.swift Sources/Sidebar/PaneOverviewRow.swift Sources/Sidebar/SidebarShell.swift Sources/App/ContentView.swift Sources/App/AppModel.swift Sources/Workspace/UI/WorkspaceTabBar.swift Tests/SidebarTests/SidebarSelectionTests.swift Tests/SidebarTests/SidebarControllerTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "feat: render Focus Overview Deep Glass shell"
```

### Task 5: Connect the approved surface backend

**Gate:** Start this task only after the surface evidence records `existing-occlusion` or `ghostty-fork`.

**Files:**
- Modify: `Sources/App/ContentView.swift`
- Modify: `Sources/App/AppModel.swift`
- Modify: `Sources/Terminal/SurfaceVisibilityCoordinator.swift`
- Create: `Sources/Terminal/TerminalRecoveryState.swift`
- Create: `Sources/Pane/TerminalRecoveryView.swift`
- Create: `Sources/Browser/BrowserVisibilityCoordinator.swift`
- Modify: `Sources/Browser/BrowserPane.swift`
- Modify: `Sources/Browser/BrowserRegistry.swift`
- Test: `Tests/TerminalTests/SurfaceVisibilityCoordinatorTests.swift`
- Test: `Tests/TerminalTests/TerminalRecoveryStateTests.swift`
- Test: `Tests/AppTests/BrowserVisibilityCoordinatorTests.swift`
- Test: `Tests/AppTests/AppModelTests.swift`

**Interfaces:**
- Consumes: the Gate 2-approved `TerminalVisibilityControlling` backend.
- Produces: one reconcile call after workspace/tab activation and terminal registration.

- [ ] **Step 1: Write integration tests before wiring UI**

Use a fake registry with all ten fixture pane IDs. Activate another workspace and then its second tab; assert the previously visible pane receives `setOccluded(true)`, only the target pane receives `setOccluded(false)` plus refresh, no registry entry is disposed, and an unregistered first-visit pane applies its retained intent on registration. Add lifecycle cases: Pane close retains terminal/browser during Undo quarantine then disposes on finalization; Tab/Workspace close disposes immediately after any streaming confirmation; restoring Undo preserves object identity.

- [ ] **Step 2: Run focused tests**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/SurfaceVisibilityCoordinatorTests -only-testing:nustoTests/AppModelTests test`

Expected: FAIL because activation is not yet connected to the coordinator.

- [ ] **Step 3: Wire reconciliation at stable state boundaries**

`AppModel` owns one terminal and one browser visibility coordinator. After `WorkspaceController` publishes the new `activeId/activeTabId`, dispatch one MainActor reconcile. `onTerminalReady` registers the view and immediately reconciles it. `.unavailable/.failed` creates pane-local `TerminalRecoveryState` with Retry and diagnostics while retaining the old session/view; Retry reapplies the intent. It never restarts, frees, or replaces the surface automatically. Browser visibility pauses only Nusto-owned KVO/timers/publications and resumes them on visibility; `WKWebView`, navigation, JavaScript, form, and WebContent state remain alive. Tests assert web-view object identity never changes. The Deep Glass shell must not create a second terminal/browser tree.

- [ ] **Step 4: Run terminal/workspace tests and commit**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' test`

Expected: PASS; surface registry count is stable across switches.

```bash
git add Sources/App/ContentView.swift Sources/App/AppModel.swift Sources/Terminal/SurfaceVisibilityCoordinator.swift Sources/Terminal/TerminalRecoveryState.swift Sources/Pane/TerminalRecoveryView.swift Sources/Browser/BrowserVisibilityCoordinator.swift Sources/Browser/BrowserPane.swift Sources/Browser/BrowserRegistry.swift Tests/TerminalTests/SurfaceVisibilityCoordinatorTests.swift Tests/TerminalTests/TerminalRecoveryStateTests.swift Tests/AppTests/BrowserVisibilityCoordinatorTests.swift Tests/AppTests/AppModelTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "feat: connect approved surface visibility backend"
```

### Task 6: Window-scoped attention acknowledgement

**Gate:** Start this task only after the surface plan records an approved Gate 2 backend.

**Files:**
- Create: `Sources/Sidebar/PaneAttentionCoordinator.swift`
- Modify: `Sources/Sidebar/PaneAIRegistry.swift`
- Modify: `Sources/App/AppDelegate.swift`
- Modify: `Sources/App/AppModel.swift`
- Modify: `Sources/App/ContentView.swift`
- Modify: `Sources/Window/MainWindowController.swift`
- Modify: `Sources/Terminal/GhosttyTerminalView.swift`
- Modify: `Sources/Terminal/TerminalPane.swift`
- Test: `Tests/SidebarTests/PaneAttentionCoordinatorTests.swift`
- Modify: `Tests/AppTests/AppModelAttentionTests.swift`
- Modify: `Tests/AppTests/AttentionVisibilityTests.swift`

**Interfaces:**
- Produces: `LocalFocusEvidence(windowID:paneID:isMainWindowKey:isFirstResponderConfirmed:)`.
- Produces: `PaneAttentionCoordinator.acknowledge(paneID:source:)`.
- State owner: `PaneAIRegistry` remains the only attention store; the coordinator is policy/dispatch only.

- [ ] **Step 1: Write acknowledgement matrix tests**

```swift
func testOnlyConfirmedLocalFocusClearsAttention() {
    registry.markAttention(paneID)
    coordinator.acknowledge(paneID: paneID, source: .remote)
    XCTAssertTrue(registry.hasAttention(paneID))
    coordinator.acknowledge(paneID: paneID, source: .local(.init(
        windowID: windowID, paneID: paneID, isMainWindowKey: true, isFirstResponderConfirmed: true)))
    XCTAssertFalse(registry.hasAttention(paneID))
}
```

Cover programmatic selection, Settings window key, visible-unfocused completion, background notification, Remote view, and Remote input.

- [ ] **Step 2: Run focused tests**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/PaneAttentionCoordinatorTests -only-testing:nustoTests/AppModelAttentionTests test`

Expected: FAIL because current registry focus clears attention directly.

- [ ] **Step 3: Remove focus-clear side effect and wire real evidence**

`PaneAIRegistry.setFocusedPane` updates model focus only and exposes explicit `markAttention`/`clearAttention`. One process coordinator owned by AppModel records `[windowID: WindowFocusState]`. Each `MainWindowController` registers key/resign/close; Settings or panels clear the key-main state. `ContentView` injects window ID, and `TerminalPane` rebinds cached `GhosttyTerminalView.onFirstResponderChanged(paneID,windowID,confirmed)` on every mount. Only the key Nusto main window's confirmed responder clears the registry. The visibility coordinator uses the same entry after focus restore. Tests cover two main windows, Settings key, window close, programmatic selection, Remote view, and Remote input.

- [ ] **Step 4: Run attention/Remote tests and commit**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/PaneAttentionCoordinatorTests -only-testing:nustoTests/AppModelAttentionTests -only-testing:nustoTests/AttentionVisibilityTests -only-testing:nustoTests/RemoteInputRouterTests test`

Expected: PASS.

```bash
git add Sources/Sidebar/PaneAttentionCoordinator.swift Sources/Sidebar/PaneAIRegistry.swift Sources/App/AppDelegate.swift Sources/App/AppModel.swift Sources/App/ContentView.swift Sources/Window/MainWindowController.swift Sources/Terminal/GhosttyTerminalView.swift Sources/Terminal/TerminalPane.swift Tests/SidebarTests/PaneAttentionCoordinatorTests.swift Tests/AppTests/AppModelAttentionTests.swift Tests/AppTests/AttentionVisibilityTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "fix: acknowledge attention on actual local focus"
```
