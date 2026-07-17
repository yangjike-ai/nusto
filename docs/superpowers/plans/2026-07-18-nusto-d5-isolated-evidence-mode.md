# Nusto D5 Isolated App Evidence Mode Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build and run a separately compiled, fail-closed Nusto app harness that records the five remaining D5 evidence scenarios without accessing the installed app or real Updates directory.

**Architecture:** A `D5_EVIDENCE_HARNESS` compilation condition exposes a strict configuration and headless AppDelegate route. Scenario roles use the production update coordinator/store/controller/recovery/sweeper/installer inside marker-bound roots under `.build/d5-evidence`; a shell driver builds a unique-bundle app, coordinates roles, validates results, and writes evidence only after the whole matrix passes.

**Tech Stack:** Swift 5.10, AppKit lifecycle, XCTest, POSIX no-follow filesystem APIs, zsh, `xcodebuild`, `jq`, SHA-256.

---

## File map

- Create `Sources/App/Diagnostics/D5EvidenceConfiguration.swift`: compile-gated environment, root, marker, scenario, and role validation.
- Create `Sources/App/Diagnostics/D5EvidenceResult.swift`: closed result schema and atomic publication.
- Create `Sources/App/Diagnostics/D5EvidenceHarness.swift`: scenario dispatcher and production-component fixtures.
- Modify `Sources/App/Diagnostics/PerformanceFixture.swift`: construct an isolated bootstrap before normal defaults.
- Modify `Sources/App/AppDelegate.swift`: headless evidence route before services, UI, prompts, or maintenance.
- Modify `Sources/App/AppModel.swift`: inject the already-constructed update controller.
- Modify `Sources/Update/UpdateController.swift`: allow an explicit isolated Updates root in `LiveUpdateEnvironment`.
- Modify `Sources/Update/UpdateInstaller.swift`: inject the open executable and record the real helper without changing defaults.
- Modify `Resources/Info.plist`: embed the build-supplied evidence allowed root.
- Create `scripts/perf/nusto_d5_update_evidence.sh`: build, launch, gate, validate, measure, and publish evidence.
- Create `scripts/perf/tests/nusto_d5_update_evidence_test.sh`: driver and evidence-schema fixtures.
- Create `Tests/AppTests/D5EvidenceConfigurationTests.swift`: activation and path-closure tests.
- Create `Tests/AppTests/D5EvidenceBootstrapTests.swift`: no-normal-bootstrap tests.
- Create `Tests/UpdateTests/D5EvidenceHarnessTests.swift`: scenario and result tests.
- Modify `scripts/perf/validate_nusto_program_evidence.sh` and its fixture test: require completed D5 evidence.
- Modify `docs/superpowers/evidence/2026-07-11-nusto-update-cleanup.json` only after the clean implementation commit is measured.

### Task 1: Strict compile-time configuration and root authority

**Files:**
- Create: `Sources/App/Diagnostics/D5EvidenceConfiguration.swift`
- Modify: `Resources/Info.plist`
- Test: `Tests/AppTests/D5EvidenceConfigurationTests.swift`

- [ ] **Step 1: Write conditioned failing tests**

Add `#if D5_EVIDENCE_HARNESS` tests for the closed enums and complete tuple. The positive fixture must use a canonical root `<allowed>/runs/<run-id>`, a no-follow regular `.nusto-d5-evidence-root` whose UTF-8 body is the canonical UUID, the current uid, the evidence bundle ID, and an output below the same root. Table-drive missing fields, invalid UUID casing, unknown scenario/role, symlinked marker/root, wrong owner, path escape, output escape, wrong bundle ID, and marker mismatch.

```swift
#if D5_EVIDENCE_HARNESS
func testD5EvidenceConfigurationRequiresCompleteMarkerBoundTuple() throws {
    let fixture = try D5ConfigurationFixture.make()
    let config = try XCTUnwrap(D5EvidenceConfiguration.resolve(
        environment: fixture.environment,
        bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
        allowedRoot: fixture.allowedRoot
    ))
    XCTAssertEqual(config.runRoot, fixture.runRoot)
    XCTAssertEqual(config.updatesRoot, fixture.runRoot.appendingPathComponent("Updates"))
}

func testD5EvidenceConfigurationRejectsEveryAmbiguousBoundary() throws {
    for mutation in D5ConfigurationFixture.invalidMutations {
        let fixture = try D5ConfigurationFixture.make()
        XCTAssertThrowsError(try D5EvidenceConfiguration.resolve(
            environment: mutation(fixture.environment),
            bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
            allowedRoot: fixture.allowedRoot
        ))
    }
}
#endif
```

- [ ] **Step 2: Run RED**

Run:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug \
  -destination 'platform=macOS' \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) D5_EVIDENCE_HARNESS' \
  -only-testing:nustoTests/D5EvidenceConfigurationTests test
```

Expected: compile failure because `D5EvidenceConfiguration` does not exist.

- [ ] **Step 3: Implement the minimal strict type**

Use a compile-gated type with closed values and no default-root fallback:

```swift
#if D5_EVIDENCE_HARNESS
struct D5EvidenceConfiguration: Sendable {
    static let requiredBundleIdentifier = "com.nusto.app.d5-evidence"
    enum Scenario: String, Codable, CaseIterable {
        case dualInstance, interruptedDownload, interruptedStaging, legacySweep, successfulInstall
    }
    enum Role: String, Codable {
        case owner, contender, terminator, recovery, sweep, install
    }

    let runID: UUID
    let runRoot: URL
    let updatesRoot: URL
    let workspaceRoot: URL
    let settingsRoot: URL
    let scenario: Scenario
    let role: Role
    let outputURL: URL
    let startGateURL: URL?
    let continueGateURL: URL?

    static func resolve(
        environment: [String: String],
        bundleIdentifier: String?,
        allowedRoot: URL
    ) throws -> Self? {
        guard environment["NUSTO_D5_EVIDENCE_MODE"] != nil else { return nil }
        guard environment["NUSTO_D5_EVIDENCE_MODE"] == "1",
              bundleIdentifier == requiredBundleIdentifier else {
            throw D5EvidenceConfigurationError.invalidActivation
        }
        return try resolveCompleteTuple(environment, allowedRoot: allowedRoot)
    }

    private static func resolveCompleteTuple(
        _ environment: [String: String],
        allowedRoot: URL
    ) throws -> Self
}
#endif
```

`resolveCompleteTuple` must require every documented environment key; accept only
the canonical uppercase UUID string; require exact known scenario/role values;
derive `runRoot`, `Updates`, `Workspace`, and `Settings` from
`<allowed-root>/runs/<run-id>`; and validate the root, marker, ownership, symlink,
and contained-output invariants before constructing `Self`. It must never accept a
caller-supplied persistence/update subpath or fall back to a user directory.

Add `NustoD5EvidenceAllowedRoot` with value `$(NUSTO_D5_EVIDENCE_ALLOWED_ROOT)` to `Resources/Info.plist`. Do not add a normal project setting; the runner supplies it only to the conditioned build.

- [ ] **Step 4: Run GREEN and ordinary-build inertness**

Run the conditioned test command, then:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug \
  -destination 'platform=macOS' build
nm -gjU "$HOME/Library/Developer/Xcode/DerivedData"/nusto-*/Build/Products/Debug/Nusto.app/Contents/MacOS/Nusto \
  | rg 'D5EvidenceConfiguration' && exit 1 || true
```

Expected: conditioned tests pass; ordinary Debug builds; the compile-gated symbol is absent.

- [ ] **Step 5: Commit**

```bash
git add Sources/App/Diagnostics/D5EvidenceConfiguration.swift Resources/Info.plist \
  Tests/AppTests/D5EvidenceConfigurationTests.swift
git commit -m "test: add isolated D5 evidence authority"
```

### Task 2: Isolated App bootstrap and headless route

**Files:**
- Modify: `Sources/App/Diagnostics/PerformanceFixture.swift`
- Modify: `Sources/App/AppDelegate.swift`
- Modify: `Sources/App/AppModel.swift`
- Modify: `Sources/Update/UpdateController.swift`
- Test: `Tests/AppTests/D5EvidenceBootstrapTests.swift`

- [ ] **Step 1: Write failing bootstrap tests**

Conditioned tests must prove configuration resolution happens before normal defaults, all persistence/settings/update paths are below the run root, background services and automatic defaults are disabled, and the AppDelegate launch decision is `.d5Evidence` rather than `.normal`.

```swift
#if D5_EVIDENCE_HARNESS
func testEvidenceBootstrapInjectsOnlyIsolatedStoresAndUpdateRoot() throws {
    let fixture = try D5ConfigurationFixture.make()
    let bootstrap = try AppBootstrap.makeForD5Evidence(configuration: fixture.configuration)
    XCTAssertFalse(bootstrap.startsBackgroundServices)
    XCTAssertFalse(bootstrap.launchPolicy.allowsLaunchMaintenance)
    XCTAssertEqual(bootstrap.d5EvidenceConfiguration?.runRoot, fixture.configuration.runRoot)
    XCTAssertEqual(
        bootstrap.d5EvidenceConfiguration?.managedRoots,
        fixture.configuration.managedRoots
    )
}
#endif
```

Add `managedRoots = [updatesRoot, workspaceRoot, settingsRoot]` to the strict
configuration. Under `#if D5_EVIDENCE_HARNESS`, `AppBootstrap` stores the validated
configuration as `d5EvidenceConfiguration`; the harness uses the same value, so
the paths asserted by the test are the paths passed into the production stores.

- [ ] **Step 2: Run RED**

Run the conditioned `D5EvidenceBootstrapTests`. Expected: compile failure for `makeForD5Evidence` and update-controller injection.

- [ ] **Step 3: Add explicit injection seams**

Change `AppModel.init` to accept an optional already-created controller without eagerly constructing the live default:

```swift
init(
    persistence: WorkspacePersistence = WorkspacePersistence(),
    settingsStore: SettingsStore = SettingsStore(),
    startsBackgroundServices: Bool = AppModel.defaultStartsBackgroundServices,
    initialState: WorkspacePersistenceFile? = nil,
    automaticUserDefaults: UserDefaults = .standard,
    allowsAutomaticUserDefaultsWrites: Bool = true,
    updateController: UpdateController? = nil
) {
    let resolvedUpdateController = updateController ?? UpdateController()
    self.update = resolvedUpdateController
    self.heartbeat = HeartbeatController(updateSink: resolvedUpdateController)
}
```

After these two assignments, retain the existing initializer statements in their
current order. The change is only the new parameter and replacing the two eager
`UpdateController()` uses with `resolvedUpdateController`.

Give `LiveUpdateEnvironment` an explicit defaulted root:

```swift
init(
    bundle: Bundle = .main,
    updatesRoot: URL = UpdateDirectories.defaultUpdatesDirectory(),
    installer: UpdateInstalling = HelperScriptUpdateInstaller()
) {
    // Existing collaborators; construct store/coordinator only from updatesRoot.
}
```

Add `AppBootstrap.makeForD5Evidence(configuration:)` under the compile condition. It constructs isolated `WorkspacePersistence`, `SettingsStore`, suite-scoped `UserDefaults`, and `LiveUpdateEnvironment(updatesRoot:)`, with background services and all automatic writes disabled.

- [ ] **Step 4: Route AppDelegate before normal work**

Resolve the evidence mode in `AppDelegate.init` before `AppBootstrap.make` normal defaults. On the evidence route, `applicationWillFinishLaunching` returns before language/services registration; `applicationDidFinishLaunching` sets `.prohibited`, runs the harness task, writes its result, and terminates. Do not install menu, key monitor, window, prompts, hooks, or startup maintenance.

- [ ] **Step 5: Run GREEN and regression tests**

Run conditioned configuration/bootstrap tests plus `PerformanceFixtureTests`, `UpdateStartupRecoveryTests/testStartupMaintenanceSchedulingPolicySkipsTestsAndPerformanceHarness`, and an ordinary Debug build. Expected: all pass; normal behavior unchanged.

- [ ] **Step 6: Commit**

```bash
git add Sources/App/Diagnostics/PerformanceFixture.swift Sources/App/AppDelegate.swift \
  Sources/App/AppModel.swift Sources/Update/UpdateController.swift \
  Tests/AppTests/D5EvidenceBootstrapTests.swift
git commit -m "feat: isolate D5 evidence app bootstrap"
```

### Task 3: Closed result protocol and atomic publication

**Files:**
- Create: `Sources/App/Diagnostics/D5EvidenceResult.swift`
- Create: `Sources/App/Diagnostics/D5EvidenceHarness.swift`
- Test: `Tests/UpdateTests/D5EvidenceHarnessTests.swift`

- [ ] **Step 1: Write result-protocol RED tests**

Test the closed status/disposition fields, PID/start identity, transaction ID, sentinel hashes, residual classes, exact configuration echo, and atomic output behavior. A crash before rename must leave no authoritative result; a second write to an existing output must fail.

```swift
#if D5_EVIDENCE_HARNESS
func testEvidenceResultPublishesExactlyOnceAtomically() throws {
    let fixture = try D5ConfigurationFixture.make()
    let result = D5EvidenceResult.successFixture(configuration: fixture.configuration)
    try D5EvidenceResultStore.publish(result, to: fixture.configuration.outputURL)
    XCTAssertEqual(try D5EvidenceResultStore.load(fixture.configuration.outputURL), result)
    XCTAssertThrowsError(try D5EvidenceResultStore.publish(result, to: fixture.configuration.outputURL))
}
#endif
```

- [ ] **Step 2: Run RED**

Run conditioned `D5EvidenceHarnessTests/testEvidenceResult*`. Expected: compile failure for the result/store types.

- [ ] **Step 3: Implement schema and store**

Define `D5EvidenceResult: Codable, Equatable` with schema version 1, scenario, role, run ID, app identity, status, optional transaction/disposition, sentinel SHA-256 map, residual classification, isolation assertions, and error string. Publish through a no-follow exclusive temporary regular file, `fsync`, `renameatx_np(..., RENAME_EXCL)`, and parent `fsync`; validate strict JSON keys on load.

- [ ] **Step 4: Add the closed dispatcher**

Create `D5EvidenceHarness.run(configuration:) async -> D5EvidenceResult`. Exhaustively switch on valid scenario/role pairs and return a failure result for a semantically invalid pair. No scenario may call the default Updates resolver.

- [ ] **Step 5: Run GREEN and commit**

Run conditioned result/dispatcher tests, `git diff --check`, then:

```bash
git add Sources/App/Diagnostics/D5EvidenceResult.swift \
  Sources/App/Diagnostics/D5EvidenceHarness.swift Tests/UpdateTests/D5EvidenceHarnessTests.swift
git commit -m "feat: add D5 evidence result protocol"
```

### Task 4: Dual-instance and interrupted-phase scenarios

**Files:**
- Modify: `Sources/App/Diagnostics/D5EvidenceHarness.swift`
- Modify: `Sources/App/Diagnostics/D5EvidenceResult.swift`
- Test: `Tests/UpdateTests/D5EvidenceHarnessTests.swift`

- [ ] **Step 1: Write dual-instance RED tests**

Use two real `UpdateTransactionCoordinator` instances and distinct real process identities rooted in the same fixture. Hold the owner after `.new`; assert the contender never reports ownership, both results name one transaction, and only one canonical manifest-owned root exists.

- [ ] **Step 2: Run RED, implement, and run GREEN**

Implement `.dualInstance/.owner` and `.contender` with exclusive gate files. The owner publishes PID/start/transaction before waiting; the contender records `.busy` or `.ambiguous` without allocating. Run the focused tests until both roles pass.

- [ ] **Step 3: Write interrupted download/staging RED tests**

Create a `D5EvidenceControllerEnvironment` using the production `UpdateController`, coordinator, and store. `D5BlockingDownloader` writes deterministic partial archive bytes and publishes the owner gate; `D5BlockingExtractor` creates deterministic partial `Staging/Nusto.app` content and publishes the staging gate. Tests must launch a child evidence process, verify its PID/start identity, terminate it, run a recovery role, and assert unrelated sentinels are unchanged.

- [ ] **Step 4: Implement exact terminator and recovery roles**

The `.terminator` role loads the owner result, requires `UpdateProcessIdentity.lookup(pid)` to equal the recorded identity, sends `SIGKILL`, waits for `.absent`, and records the termination. The `.recovery` role constructs production store/coordinator at the isolated root and calls `recoverAtStartup`; it records finalized objects and hashes without scanning unowned UUID roots.

- [ ] **Step 5: Run focused GREEN and commit**

Run all dual/interrupted harness tests, then the six-class Update shard. Commit:

```bash
git add Sources/App/Diagnostics/D5EvidenceHarness.swift \
  Sources/App/Diagnostics/D5EvidenceResult.swift Tests/UpdateTests/D5EvidenceHarnessTests.swift
git commit -m "test: exercise isolated D5 process recovery"
```

### Task 5: Legacy sweep scenario

**Files:**
- Modify: `Sources/App/Diagnostics/D5EvidenceHarness.swift`
- Test: `Tests/UpdateTests/D5EvidenceHarnessTests.swift`

- [ ] **Step 1: Write the strict legacy matrix RED test**

Seed direct old valid UUID Downloads, numeric-dot Staging, and `install-<safe-version>.zsh` entries plus young, malformed, nested, symlink, directory/script-kind, and ambiguous controls. Hash every control before the sweep.

- [ ] **Step 2: Run RED and implement `.legacySweep/.sweep`**

Use `sweepLegacyArtifactsAtStartup` with an exactly-current checker. Record accepted names, preserved names/hashes, one-time marker identity, finalized count, and ambiguous deletion count. Run twice; the second call must perform no work.

- [ ] **Step 3: Run GREEN and commit**

Run the focused legacy scenario plus existing legacy sweeper/startup tests. Commit:

```bash
git add Sources/App/Diagnostics/D5EvidenceHarness.swift Tests/UpdateTests/D5EvidenceHarnessTests.swift
git commit -m "test: add isolated D5 legacy evidence"
```

### Task 6: Successful temporary install and residual accounting

**Files:**
- Modify: `Sources/Update/UpdateInstaller.swift`
- Modify: `Sources/App/Diagnostics/D5EvidenceHarness.swift`
- Modify: `Sources/App/Diagnostics/D5EvidenceResult.swift`
- Test: `Tests/UpdateTests/UpdateInstallerTests.swift`
- Test: `Tests/UpdateTests/D5EvidenceHarnessTests.swift`

- [ ] **Step 1: Write installer-injection RED tests**

Assert the default script still embeds `/usr/bin/open` and `/bin/mv`, while an explicit evidence initializer embeds `/usr/bin/true` for relaunch and preserves the production retirement executable. Expected RED: initializer parameters do not exist.

- [ ] **Step 2: Add minimal executable injection**

Add defaulted `openExecutableURL` and `moveExecutableURL` properties to `HelperScriptUpdateInstaller`, passing them unchanged to `InstallScriptBuilder.script`. Do not add environment-variable behavior or change normal defaults.

- [ ] **Step 3: Write temporary-install RED test**

Copy the built evidence app to `Current/Nusto.app` and the controller fixture to staged `Nusto.app`, both below the run root. Drive the production controller to ready, use a real zsh launcher wrapped by a recording launcher, inject the temporary current URL, a dummy exact PID, `/usr/bin/true`, and a no-op app terminator. After releasing the dummy process, require the helper and internal retirement command to exit zero.

- [ ] **Step 4: Implement install role and exact residual scanner**

Implement `.successfulInstall/.install`, poll bounded helper completion, run production startup recovery, then classify bytes for archive, staging, script, canonical/retired/candidate locks, finalization/legacy journals, and quarantine. Reject any current/staged/script path outside the run root or any path under `/Applications` or user Application Support. Record total managed residual bytes; success requires zero.

- [ ] **Step 5: Run GREEN and commit**

Run `UpdateInstallerTests`, focused install harness tests, startup recovery, and the six-class Update shard. Commit:

```bash
git add Sources/Update/UpdateInstaller.swift Sources/App/Diagnostics/D5EvidenceHarness.swift \
  Sources/App/Diagnostics/D5EvidenceResult.swift Tests/UpdateTests/UpdateInstallerTests.swift \
  Tests/UpdateTests/D5EvidenceHarnessTests.swift
git commit -m "test: measure isolated update install residuals"
```

### Task 7: Evidence driver, schema validator, and measured evidence

**Files:**
- Create: `scripts/perf/nusto_d5_update_evidence.sh`
- Create: `scripts/perf/tests/nusto_d5_update_evidence_test.sh`
- Modify: `scripts/perf/validate_nusto_program_evidence.sh`
- Modify: `scripts/perf/tests/validate_nusto_program_evidence_test.sh`
- Modify after measurement: `docs/superpowers/evidence/2026-07-11-nusto-update-cleanup.json`

- [ ] **Step 1: Write failing shell fixtures**

Fixtures must reject dirty tracked trees, wrong bundle ID, app outside the conditioned DerivedData root, missing/mismatched markers, PID reuse, missing role result, timeout, nonzero helper, residual bytes, sentinel drift, stale/non-ancestor build commit, and attempted cleanup without exact marker authority. A complete synthetic matrix must pass.

- [ ] **Step 2: Run RED**

Run:

```bash
scripts/perf/tests/nusto_d5_update_evidence_test.sh
scripts/perf/tests/validate_nusto_program_evidence_test.sh
```

Expected: first command fails because the driver is absent; validator fixture fails because completed D5 fields are not required/recognized.

- [ ] **Step 3: Implement the driver**

The script must use `set -euo pipefail`, a clean tracked `HEAD`, bounded polls, per-role stdout/stderr/results, and exact marker cleanup. Build with:

```bash
xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath .build/d5-evidence/DerivedData \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) D5_EVIDENCE_HARNESS' \
  PRODUCT_BUNDLE_IDENTIFIER=com.nusto.app.d5-evidence \
  NUSTO_D5_EVIDENCE_ALLOWED_ROOT="$PWD/.build/d5-evidence" build
```

Launch only the built executable with complete tuples. Aggregate strict role results and write a temporary evidence JSON. Do not replace the tracked evidence unless all five scenarios, isolation assertions, executable hash, residual zero, and cleanup audits pass.

- [ ] **Step 4: Strengthen the validator**

Require update evidence to contain an ancestor 40-character `buildCommit`, bundle ID `com.nusto.app.d5-evidence`, executable SHA-256, `dualInstanceTransactions == 1`, passed download/staging termination, passed legacy matrix, `successfulInstallResidualBytes == 0`, zero ambiguous deletes, and `manualEvidence.status == "pass"`.

- [ ] **Step 5: Run fixture GREEN and commit the implementation**

Run both shell fixture suites, conditioned harness tests, Startup recovery, the six-class Update shard, performance/scheduling, ordinary Debug build, conditioned build, `git diff --check`, warning scan, and process/mount/temp audits. Commit all harness/driver/validator code while evidence remains pending:

```bash
git add scripts/perf/nusto_d5_update_evidence.sh scripts/perf/tests/nusto_d5_update_evidence_test.sh \
  scripts/perf/validate_nusto_program_evidence.sh scripts/perf/tests/validate_nusto_program_evidence_test.sh
git commit -m "test: automate isolated D5 app evidence"
```

- [ ] **Step 6: Run the real isolated matrix from clean HEAD**

```bash
scripts/perf/nusto_d5_update_evidence.sh \
  docs/superpowers/evidence/2026-07-11-nusto-update-cleanup.json
```

Expected: five scenarios pass, residual bytes are zero, no evidence process/helper/mount/run root remains, and the evidence `buildCommit` equals the clean implementation HEAD.

- [ ] **Step 7: Review, independently verify, and commit evidence**

Run specification review then quality review over the complete implementation. Fix and re-review every finding. The primary agent then independently reruns the complete matrix and validators. Only after approval:

```bash
git add docs/superpowers/evidence/2026-07-11-nusto-update-cleanup.json
git commit -m "docs: record isolated D5 update evidence"
```

Update `.superpowers/sdd/progress.md` to check D5 with both commit IDs. Do not mark A3/B3 or the full program gate complete; their independent evidence remains out of scope.
