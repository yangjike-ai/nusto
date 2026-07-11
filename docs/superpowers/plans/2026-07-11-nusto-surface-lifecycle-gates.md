# Nusto Surface Lifecycle Gates Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build a repeatable Gate 0 harness, spike Ghostty occlusion without changing session ownership, and record one explicit surface-backend decision.

**Architecture:** A pure visibility planner converts workspace/tab visibility into pane intents; a MainActor coordinator applies those intents through the existing strong terminal registry. The spike adds only the public Ghostty occlusion wrapper and signposts. Evidence, not code optimism, chooses the existing backend or sends the project back to a separate Ghostty-fork design.

**Tech Stack:** Swift 5.10, AppKit, GhosttyKit C API, OSLog/OSSignposter, XCTest, `xcodebuild`, `xctrace`, `vmmap`, `ps`

## Global Constraints

- Ordinary switching never disposes a terminal surface or changes its grid size.
- Cold-five realizes each workspace's active tab; warm-ten visits all ten tabs and retains all sessions.
- Both selection-to-first-correct-frame and selection-to-first-accepted-input p95 are at most 150 ms.
- Gate 1 must preserve one-second Remote freshness from an occluded high-output pane.
- Gate 2 always records `existing-occlusion`, `ghostty-fork`, or `rejected`.
- After creating, deleting, or moving any Swift/test file, run `./scripts/regenerate-xcodeproj.sh` before the first `xcodebuild`; stage only that task's files plus `nusto.xcodeproj/project.pbxproj`.

---

## File structure

- Create `Sources/App/Diagnostics/PerformanceSignposts.swift`: switch-begin/input signposts and evidence identifiers.
- Create `Sources/App/Diagnostics/PerformanceFixture.swift`: `DEBUG || PERFORMANCE_HARNESS` fixture plus isolated persistence configuration.
- Create `Sources/App/Diagnostics/PerformanceRemoteHarness.swift`: five-session fake-WebSocket workload requiring no account.
- Create `Sources/Terminal/SurfaceVisibilityCoordinator.swift`: pure intent planner plus MainActor application boundary.
- Create `Tests/AppTests/PerformanceFixtureTests.swift`: fixture shape and Release-unreachability contract.
- Create `Tests/TerminalTests/SurfaceVisibilityCoordinatorTests.swift`: visibility intent and failure tests.
- Modify `Sources/App/AppDelegate.swift`: construct AppModel and language settings from isolated harness stores.
- Modify `Sources/App/AppModel.swift`: accept an initial fixture state without changing save ownership.
- Modify `Sources/App/ContentView.swift`: reconcile visibility and emit switch signposts without unmounting workspaces.
- Modify `Sources/Terminal/TerminalSurface.swift`: wrap `ghostty_surface_set_occlusion`.
- Modify `Sources/Terminal/GhosttyTerminalView.swift`: expose occlusion/refresh through a narrow protocol.
- Modify `project.yml`: add optimized unsigned `Profile` configuration for measurement.
- Create `scripts/perf/nusto_surface_gate.sh`: build, launch, sample, and emit JSON evidence.
- Create `scripts/perf/validate_nusto_program_evidence.sh`: schema/build/hard-gate validator.
- Create `docs/superpowers/evidence/2026-07-11-nusto-gate-0.json`: frozen Gate 0 inputs and targets.
- Create `docs/superpowers/evidence/2026-07-11-nusto-surface-gates.json`: Gate 1 measurements and Gate 2 decision.

### Task 1: Deterministic performance fixture

**Files:**
- Create: `Sources/App/Diagnostics/PerformanceFixture.swift`
- Modify: `Sources/App/AppDelegate.swift`
- Modify: `Sources/App/AppModel.swift`
- Modify: `project.yml`
- Test: `Tests/AppTests/PerformanceFixtureTests.swift`

**Interfaces:**
- Produces: `PerformanceFixture.make(root: URL) -> WorkspacePersistenceFile`
- Produces: `PerformanceHarnessConfiguration.resolve(environment:) -> PerformanceHarnessConfiguration?`

- [ ] **Step 1: Write the failing fixture test**

```swift
final class PerformanceFixtureTests: XCTestCase {
    func testWarmTenFixtureHasFiveWorkspacesAndTenTerminalTabs() {
        let state = PerformanceFixture.make(root: URL(fileURLWithPath: "/tmp/nusto-perf"))
        XCTAssertEqual(state.workspaces.count, 5)
        XCTAssertEqual(state.workspaces.flatMap(\.tabs).count, 10)
        XCTAssertTrue(state.workspaces.flatMap(\.tabs).flatMap { $0.paneTree.allPanes }.allSatisfy { $0.kind == .terminal })
        XCTAssertEqual(state.activeId, state.workspaces.first?.id)
    }

    func testHarnessSaveCannotChangeUserWorkspaceFile() throws {
        let userRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: userRoot, withIntermediateDirectories: true)
        let userFile = userRoot.appendingPathComponent("workspaces.json")
        try Data("user-state".utf8).write(to: userFile)
        let before = try Data(contentsOf: userFile)
        let harnessRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let config = PerformanceHarnessConfiguration(isolatedRoot: harnessRoot)
        let fixture = PerformanceFixture.make(root: harnessRoot)
        try config.workspacePersistence.save(workspaces: fixture.workspaces, activeId: fixture.activeId)
        XCTAssertEqual(try Data(contentsOf: userFile), before)
    }
}
```

- [ ] **Step 2: Run the focused test and confirm the missing type**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/PerformanceFixtureTests test`

Expected: FAIL because `PerformanceFixture` does not exist.

- [ ] **Step 3: Add the isolated harness fixture**

```swift
enum PerformanceFixture {
    static func make(root: URL) -> WorkspacePersistenceFile {
        var workspaces = (0..<5).map { index in
            var workspace = Workspace(name: "Perf \(index + 1)", cwd: root)
            let first = WorkspaceTab(name: "task-a", paneTree: PaneTree(.leaf(Pane(kind: .terminal, cwd: root.path))))
            let second = WorkspaceTab(name: "task-b", paneTree: PaneTree(.leaf(Pane(kind: .terminal, cwd: root.path))))
            workspace.tabs = [first, second]
            workspace.activeTabId = first.id
            return workspace
        }
        return WorkspacePersistenceFile(workspaces: workspaces, activeId: workspaces.first?.id)
    }
}

struct PerformanceHarnessConfiguration {
    let isolatedRoot: URL
    var workspacePersistence: WorkspacePersistence { WorkspacePersistence(directory: isolatedRoot) }
    var settingsStore: SettingsStore { SettingsStore(directory: isolatedRoot) }

    static func resolve(environment: [String: String]) -> Self? {
        #if DEBUG || PERFORMANCE_HARNESS
        guard environment["NUSTO_PERF_FIXTURE"] == "warm-ten",
              let root = environment["NUSTO_PERF_ROOT"] else { return nil }
        return Self(isolatedRoot: URL(fileURLWithPath: root, isDirectory: true))
        #else
        return nil
        #endif
    }
}
```

`AppDelegate.init` resolves the configuration before constructing `AppModel`, injects both isolated stores and fixture state, and uses the same isolated SettingsStore for language lookup. Normal builds preserve the current default stores. Add `Profile: release` to XcodeGen configurations; Profile keeps Release optimization but does not enter scripts guarded by `CONFIGURATION == Release`. Run `./scripts/regenerate-xcodeproj.sh` before the focused test.

- [ ] **Step 4: Run fixture and persistence tests**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/PerformanceFixtureTests -only-testing:nustoTests/WorkspacePersistenceMigrationTests test`

Expected: PASS.

- [ ] **Step 5: Commit the fixture**

```bash
git add Sources/App/Diagnostics/PerformanceFixture.swift Sources/App/AppDelegate.swift Sources/App/AppModel.swift Tests/AppTests/PerformanceFixtureTests.swift project.yml nusto.xcodeproj/project.pbxproj
git commit -m "test: add deterministic terminal performance fixture"
```

### Task 2: Visibility intents and Ghostty occlusion wrapper

**Files:**
- Create: `Sources/Terminal/SurfaceVisibilityCoordinator.swift`
- Modify: `Sources/Terminal/TerminalSurface.swift`
- Modify: `Sources/Terminal/GhosttyTerminalView.swift`
- Test: `Tests/TerminalTests/SurfaceVisibilityCoordinatorTests.swift`

**Interfaces:**
- Produces: `SurfaceVisibilityPlanning.intents(workspaces:activeWorkspaceId:) -> [UUID: Bool]`, where `true` means occluded.
- Produces: `TerminalVisibilityControlling.setOccluded(_:)` and `refreshAfterBecomingVisible()`.
- Produces: `SurfaceVisibilityCoordinator.registered(paneId:)` with retained desired/last-applied state.

- [ ] **Step 1: Write planner tests before touching Ghostty**

```swift
@MainActor
final class SurfaceVisibilityCoordinatorTests: XCTestCase {
    func testOnlyActiveWorkspaceActiveTabIsUnoccluded() {
        let state = PerformanceFixture.make(root: URL(fileURLWithPath: "/tmp"))
        let intents = SurfaceVisibilityPlanning.intents(
            workspaces: state.workspaces,
            activeWorkspaceId: state.activeId
        )
        let visible = intents.filter { !$0.value }.map(\.key)
        XCTAssertEqual(Set(visible), Set(state.workspaces.first?.activeTab?.paneTree.allPaneIds ?? []))
        XCTAssertEqual(intents.count, 10)
    }
}
```

- [ ] **Step 2: Run and observe the missing planner failure**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/SurfaceVisibilityCoordinatorTests test`

Expected: FAIL because `SurfaceVisibilityPlanning` is missing.

- [ ] **Step 3: Implement the pure planner and narrow protocol**

```swift
enum SurfaceVisibilityPlanning {
    static func intents(workspaces: [Workspace], activeWorkspaceId: UUID?) -> [UUID: Bool] {
        var result: [UUID: Bool] = [:]
        for workspace in workspaces {
            for tab in workspace.tabs {
                let isVisible = workspace.id == activeWorkspaceId && tab.id == workspace.activeTabId
                for paneId in tab.paneTree.allPaneIds {
                    result[paneId] = !isVisible
                }
            }
        }
        return result
    }
}

@MainActor
protocol TerminalVisibilityControlling: AnyObject {
    func setOccluded(_ occluded: Bool) -> TerminalVisibilityResult
    func refreshAfterBecomingVisible() -> TerminalVisibilityResult
}

enum TerminalVisibilityResult: Equatable {
    case accepted
    case unavailable
    case failed(message: String)
}
```

`TerminalSurface.setOccluded(_:)` must do only:

```swift
func setOccluded(_ occluded: Bool) -> TerminalVisibilityResult {
    guard let handle else { return .unavailable }
    ghostty_surface_set_occlusion(handle, occluded)
    return .accepted
}
```

`.accepted` means the void Ghostty request was submitted, not that a frame was visually proven. A missing handle reports `.unavailable`; a future fork may return `.failed` without freeing the session.

- [ ] **Step 4: Apply intents without disposal**

```swift
@MainActor
final class SurfaceVisibilityCoordinator {
    typealias Resolve = @MainActor (UUID) -> (any TerminalVisibilityControlling)?
    private let resolve: Resolve
    private let onRecoveryFailure: @MainActor (UUID) -> Void
    private var desired: [UUID: Bool] = [:]
    private var lastApplied: [UUID: Bool] = [:]

    init(resolve: @escaping Resolve,
         onRecoveryFailure: @escaping @MainActor (UUID) -> Void = { _ in }) {
        self.resolve = resolve
        self.onRecoveryFailure = onRecoveryFailure
    }

    func reconcile(workspaces: [Workspace], activeWorkspaceId: UUID?) {
        desired = SurfaceVisibilityPlanning.intents(workspaces: workspaces, activeWorkspaceId: activeWorkspaceId)
        lastApplied = lastApplied.filter { desired[$0.key] != nil }
        for paneId in desired.keys { applyCurrentIntent(paneId: paneId) }
    }

    func registered(paneId: UUID) { applyCurrentIntent(paneId: paneId) }

    private func applyCurrentIntent(paneId: UUID) {
        guard let occluded = desired[paneId], lastApplied[paneId] != occluded,
              let view = resolve(paneId) else { return }
        let becameVisible = lastApplied[paneId] == true && !occluded
        guard view.setOccluded(occluded) == .accepted else {
            onRecoveryFailure(paneId)
            return
        }
        lastApplied[paneId] = occluded
        if becameVisible, view.refreshAfterBecomingVisible() != .accepted {
            onRecoveryFailure(paneId)
        }
    }
}
```

Tests cover reconcile-before-register, register-before-reconcile, first-visited tab, repeated-intent no-op, and closed-pane intent removal. Production uses `{ PaneTerminalRegistry.shared.view(for: $0) }`; tests use a fake dictionary, so no registry initializer is widened.

- [ ] **Step 5: Run terminal tests**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/SurfaceVisibilityCoordinatorTests -only-testing:nustoTests/PaneTerminalRegistryTests -only-testing:nustoTests/TerminalSurfaceTailLinesTests test`

Expected: PASS; registry count is unchanged by `reconcile`.

- [ ] **Step 6: Commit the spike code**

```bash
git add Sources/Terminal/SurfaceVisibilityCoordinator.swift Sources/Terminal/TerminalSurface.swift Sources/Terminal/GhosttyTerminalView.swift Tests/TerminalTests/SurfaceVisibilityCoordinatorTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "perf: add lossless terminal occlusion coordinator"
```

### Task 3: Switch signposts and Gate 0 evidence

**Files:**
- Create: `Sources/App/Diagnostics/PerformanceSignposts.swift`
- Create: `Sources/App/Diagnostics/PerformanceRemoteHarness.swift`
- Modify: `Sources/App/ContentView.swift`
- Create: `scripts/perf/nusto_surface_gate.sh`
- Create: `scripts/perf/validate_nusto_program_evidence.sh`
- Create: `docs/superpowers/evidence/2026-07-11-nusto-gate-0.json`

**Interfaces:**
- Produces `workspace_switch_begin` and `workspace_switch_usable_input`; actual first-correct-frame comes from an external composited-window probe.
- Produces evidence keys `hardware`, `os`, `build`, `warmTenRuns`, `approvedFootprintMB`, `remoteOnCPUPercent`.

- [ ] **Step 1: Add fixed signpost names**

```swift
import OSLog

enum PerformanceSignposts {
    static let log = OSLog(subsystem: "ai.nusto.app", category: "PerformanceGate")
    static let switchBegin = StaticString("workspace_switch_begin")
    static let usableInput = StaticString("workspace_switch_usable_input")
}
```

Begin at `WorkspaceController.activate`. End usable-input only when `TerminalSurface.sendKey` returns true for the target pane/generation. Ghostty has no frame-presented callback, so the harness writes a unique marker into every fixture tab and polls the main-window image until the target marker is actually composited; it never treats `refresh()` return as a frame. Missing Screen Recording permission stops the gate instead of substituting refresh-dispatch latency.

- [ ] **Step 2: Add the executable measurement script**

The script builds the optimized unsigned `Profile` configuration with `PERFORMANCE_HARNESS`, creates a fresh `NUSTO_PERF_ROOT`, launches the isolated fixture, visits all ten tabs, runs five rounds of 100 mixed switches, samples after every 60-second settle, and writes JSON. AppleScript sends each shortcut followed by Control-L, whose successful Ghostty return ends usable-input. `PerformanceRemoteHarness` uses a fake WebSocket, five live handles, screen-replace mode, and a one-second loop, so Gate 0 needs no account.

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Profile -derivedDataPath .build/perf CODE_SIGNING_ALLOWED=NO SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) PERFORMANCE_HARNESS' build
vmmap -summary "$PID"
ps -p "$PID" -o %cpu=,rss=
xcrun xctrace record --template 'Time Profiler' --attach "$PID" --time-limit 60s --output .build/perf/nusto-time-profile.trace
```

Expected: three warm-ten samples, five switching-round samples, and separate child-process memory in the JSON output.

Create the evidence validator with numeric checks and ancestry validation:

```bash
#!/bin/zsh
set -euo pipefail
gate0=docs/superpowers/evidence/2026-07-11-nusto-gate-0.json
surface=docs/superpowers/evidence/2026-07-11-nusto-surface-gates.json
remote=docs/superpowers/evidence/2026-07-11-nusto-remote-profile.json
localp=docs/superpowers/evidence/2026-07-11-nusto-local-pipelines-profile.json
update=docs/superpowers/evidence/2026-07-11-nusto-update-cleanup.json
for file in "$gate0" "$surface" "$remote" "$localp" "$update"; do
  test -f "$file"
  commit="$(jq -er '.buildCommit' "$file")"
  git merge-base --is-ancestor "$commit" HEAD
done
target="$(jq -er '.approvedFootprintMB' "$gate0")"
remote_cpu="$(jq -er '.remoteOnCPUPercent' "$gate0")"
jq -e --argjson target "$target" '
  (.surfaceBackend == "existing-occlusion" or .surfaceBackend == "ghostty-fork") and
  .functional == "pass" and .measuredFootprintMB <= $target and
  .idleCPUPercent <= 2 and .firstFrameP95MS <= 150 and
  .usableInputP95MS <= 150 and .remoteFreshnessP95MS <= 1000 and
  .switchSlopeMBPerRound <= 1' "$surface" >/dev/null
jq -e --argjson cpu "$remote_cpu" '.freshnessP95MS <= 1000 and .meanCPUPercent <= $cpu and .mainThreadMaxStallMS <= 100' "$remote" >/dev/null
jq -e '.atlas.semanticTests == "pass" and .atlas.maxMainThreadStallMS <= 100 and .context.eventSequenceTests == "pass" and .quota.unrelatedEventLoads == 0' "$localp" >/dev/null
jq -e '.pathBoundaryTests == "pass" and .crashRecovery == "pass" and .readyPreservation == "pass" and .ambiguousOwnershipDeletes == 0' "$update" >/dev/null
```

Expected: exit 0 only when every independent track passes on an ancestor commit; `rejected`, stale, or missing evidence exits nonzero.

- [ ] **Step 3: Freeze Gate 0 targets in evidence**

The file must use this schema and contain measured numbers rather than estimates:

```json
{
  "schemaVersion": 1,
  "buildCommit": "measured commit SHA",
  "hardware": "Mac model and chip",
  "os": "macOS version",
  "build": "commit and configuration",
  "warmTenRunsMB": [0, 0, 0],
  "approvedFootprintMB": 350,
  "footprintDecision": "initial-target-retained",
  "remoteOnCPUPercent": 0,
  "vmmapClassifiedRuns": [],
  "graphicsOwnedMB": [],
  "nonGraphicsFloorMB": [],
  "recalibrationFormula": "none",
  "approvedBy": "release owner",
  "approvedAt": "ISO-8601 timestamp",
  "decisionEvidence": "vmmap and Instruments trace paths"
}
```

Replace every zero during the run. If 350 MB is recalibrated, change `footprintDecision` to `written-recalibration` and record the approved value before Gate 1 begins.

- [ ] **Step 4: Commit harness and Gate 0 evidence**

```bash
git add Sources/App/Diagnostics Sources/App/ContentView.swift scripts/perf/nusto_surface_gate.sh scripts/perf/validate_nusto_program_evidence.sh docs/superpowers/evidence/2026-07-11-nusto-gate-0.json nusto.xcodeproj/project.pbxproj
git commit -m "perf: record nusto Gate 0 baseline"
```

### Task 4: Run Gate 1 and record Gate 2

**Files:**
- Create: `docs/superpowers/evidence/2026-07-11-nusto-surface-gates.json`
- Test: existing terminal, Remote, and manual smoke matrices

**Interfaces:**
- Consumes: Gate 0 approved targets and signposts.
- Produces: `surfaceBackend` decision.

- [ ] **Step 1: Run automated regression tests**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/SurfaceVisibilityCoordinatorTests -only-testing:nustoTests/RemoteControllerTests -only-testing:nustoTests/RemoteScreenSnapshotterTests test
```

Expected: PASS with unchanged Remote message order and force-refresh behavior.

- [ ] **Step 2: Run the functional matrix**

For an occluded high-output terminal, record PID, foreground PID, TTY, grid, scrollback hash, selection, IME/preedit recovery, secure-input recovery, and a Remote snapshot timestamp. Expected: identities and content remain intact; Remote observes new output within one second.

- [ ] **Step 3: Run the performance matrix**

Run: `scripts/perf/nusto_surface_gate.sh gate1`

Expected: warm-ten footprint at or below the approved target, idle CPU at or below 2%, both p95 values at or below 150 ms, and switching slope at or below 1 MB per round.

- [ ] **Step 4: Record the decision without inventing a fork API**

```json
{
  "schemaVersion": 1,
  "buildCommit": "measured commit SHA",
  "surfaceBackend": "existing-occlusion",
  "functional": "pass",
  "approvedFootprintMB": 350,
  "measuredFootprintMB": 0,
  "idleCPUPercent": 0,
  "firstFrameP95MS": 0,
  "usableInputP95MS": 0,
  "remoteFreshnessP95MS": 0,
  "switchSlopeMBPerRound": 0,
  "evidence": []
}
```

Replace zeros with measurements. `validate_nusto_program_evidence.sh` compares them to the frozen target, 2%, 150 ms, one second, and 1 MB/round limits. Use `existing-occlusion` only when every field passes. On any failure, write `surfaceBackend: rejected`, commit the evidence, stop surface-coupled UI work, and return to a separate approved Ghostty-fork spec/plan that reruns this identical schema; no manual string edit may unlock cutover.

- [ ] **Step 5: Commit the surface decision**

```bash
git add docs/superpowers/evidence/2026-07-11-nusto-surface-gates.json
git commit -m "perf: record surface lifecycle decision"
```
