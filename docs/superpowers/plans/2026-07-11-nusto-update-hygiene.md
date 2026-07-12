# Nusto Update Artifact Hygiene Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stop update download/staging/script accumulation without ever deleting an active or ambiguously-owned update.

**Architecture:** One durable transaction manifest and atomically-created lock directory own each update from download through helper installation. Ownership uses PID plus process start identity, supports parent-to-helper handoff, and survives crashes. Cleanup is manifest-driven, canonical-path bounded, and fail-safe; a ready update remains protected until installed, superseded, or explicitly cancelled.

**Tech Stack:** Swift Codable, Darwin `proc_pidinfo`, atomic filesystem rename/mkdir, zsh helper, XCTest with temporary directories

## Global Constraints

- Every deletion resolves below `~/Library/Application Support/Nusto/Updates`.
- A malformed manifest, path escape, live owner, second instance, or identity lookup failure means skip.
- Ready artifacts are not stale merely because the download task ended.
- Cleanup failure is nonfatal and retried on a later startup only when an exact ownership record was successfully published before the failure.
- Allocation can succeed before ownership-registration publication fails or crashes. That narrow window leaves an unrecoverable fail-safe residual: without a published device/inode record, D5 must not scan, guess, quarantine, or delete the UUID root. This residual is not retryable, is not evidence of a successful install, and is excluded from the successful-install zero-residual target.
- Successful installation leaves no archive, staging parent, manifest, lock directory, or installer script.
- D1 only proves ownership and quarantines an exact top-level filesystem object. It never deletes or mutates artifact contents. Final deletion belongs to D5 and requires coordinator-backed proof that no active owner or update operation can reference the quarantine; ambiguity means skip.
- After creating, deleting, or moving any Swift/test file, run `./scripts/regenerate-xcodeproj.sh` before the first `xcodebuild`; stage only that task's files plus `nusto.xcodeproj/project.pbxproj`.

---

## File structure

- Create `Sources/Update/UpdateTransaction.swift`: manifest, phase, paths, owner identity.
- Create `Sources/Update/UpdateProcessIdentity.swift`: PID/start-time lookup abstraction.
- Create `Sources/Update/UpdateTransactionCoordinator.swift`: acquire, reclaim, atomic phase update, helper handoff.
- Create `Sources/Update/UpdateArtifactStore.swift`: allocate, validate, and quarantine owned paths without mutating their contents.
- Modify `Sources/Update/UpdateController.swift`: environment dependencies and transaction lifecycle.
- Modify `Sources/Update/UpdateDownloadAndVerification.swift`: explicit destination/staging paths.
- Modify `Sources/Update/UpdateInstaller.swift`: return helper PID, handoff, bounded cleanup before relaunch.
- Create `Tests/UpdateTests/UpdateTransactionCoordinatorTests.swift`.
- Create `Tests/UpdateTests/UpdateArtifactStoreTests.swift`.
- Extend controller/downloader/installer tests.
- Create `docs/superpowers/evidence/2026-07-11-nusto-update-cleanup.json`.

### Task 1: Manifest, owner identity, and non-destructive quarantine boundary

**Files:**
- Create: `Sources/Update/UpdateTransaction.swift`
- Create: `Sources/Update/UpdateProcessIdentity.swift`
- Create: `Sources/Update/UpdateArtifactStore.swift`
- Test: `Tests/UpdateTests/UpdateArtifactStoreTests.swift`

**Interfaces:**
- Produces: `UpdateTransactionManifest` and `UpdateTransactionPhase`.
- Produces: `UpdateArtifactStore.contains(_:)`, `allocate(transactionID:)`, `prepareQuarantineOwnedArtifacts(_:)`, `quarantineOwnedArtifacts(_ records:)`, and `locatePersistedArtifact(_:)`.
- Produces: Codable/Equatable/Sendable `UpdateArtifactQuarantineRecord` values containing canonical single-component original/quarantine UUID names plus device/inode identity.
- Produces: `UpdateArtifactQuarantineResult.nothingToQuarantine` or `.quarantined(records)`; quarantine is explicitly nonterminal and remains recoverable after restart from the persisted records without directory scanning.

- [ ] **Step 1: Write traversal and symlink escape tests**

```swift
func testRejectsParentTraversalAndSymlinkEscape() throws {
    let root = try temporaryDirectory()
    let store = try UpdateArtifactStore(root: root)
    XCTAssertFalse(store.contains(root.appendingPathComponent("../outside")))
    let link = root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.deletingLastPathComponent())
    XCTAssertFalse(store.contains(link.appendingPathComponent("outside")))
}
```

- [ ] **Step 2: Run focused test**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/UpdateArtifactStoreTests test`

Expected: FAIL because the artifact store is missing.

- [ ] **Step 3: Define the durable manifest**

```swift
enum UpdateTransactionPhase: String, Codable, Sendable {
    case downloading, verifying, staging, ready, installing, failed, finished
}

struct UpdateProcessIdentity: Codable, Equatable, Sendable {
    let pid: Int32
    let startSeconds: UInt64
    let startMicroseconds: UInt64
}

struct UpdateTransactionManifest: Codable, Equatable, Sendable {
    let transactionID: UUID
    var leaseGeneration: UUID
    var gateIdentity: UpdateGateIdentity?
    var owner: UpdateProcessIdentity
    let targetVersion: String
    let expectedSHA256: String
    var phase: UpdateTransactionPhase
    let downloadRoot: URL
    let archiveURL: URL
    let stagingRoot: URL
    let installerScriptURL: URL
    let startedAt: Date
    var updatedAt: Date
    var quarantineRecords: [UpdateArtifactQuarantineRecord]
    var retiredLockRecords: [UpdateRetiredLockRecord]
}
```

- [ ] **Step 4: Quarantine exact owned objects without content mutation**

The store owns only top-level transaction roots that it created with exclusive `mkdirat` and recorded with device/inode identity. It retains no-follow descriptors for the designated Updates root and `.Trash` and prevalidates every requested original URL. Quarantine is mandatory two-phase: `prepareQuarantineOwnedArtifacts` chooses unique canonical UUID destination components and returns records without moving anything; D2 atomically persists those records in the manifest before calling `quarantineOwnedArtifacts(records)`. Commit uses only the persisted destination and descriptor-relative `renameatx_np(..., RENAME_EXCL)`. A crash before rename, after rename but before return, or after incomplete rollback is recoverable by a new store using `locatePersistedArtifact` to verify each exact device/inode at either its recorded original or quarantine component; it never scans or guesses random directories. Invalid components, duplicate original/destination records, malformed decoding, and identity mismatch fail safe before any batch rename. D1 never traverses, truncates, unlinks, or otherwise mutates quarantined contents: regular files, hard links, directories, symlinks, and special entries remain byte-for-byte and entry-for-entry intact.

- [ ] **Step 5: Run tests and commit**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/UpdateArtifactStoreTests test`

Expected: PASS, including outside-hard-link preservation, persist-before-move restart, rename-before-return restart, incomplete-rollback recovery, and forged-record rejection.

```bash
git add Sources/Update/UpdateTransaction.swift Sources/Update/UpdateProcessIdentity.swift Sources/Update/UpdateArtifactStore.swift Tests/UpdateTests/UpdateArtifactStoreTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "feat: define safe update artifact ownership"
```

### Task 2: Atomic cross-instance coordinator

**Files:**
- Create: `Sources/Update/UpdateTransactionCoordinator.swift`
- Test: `Tests/UpdateTests/UpdateTransactionCoordinatorTests.swift`

**Interfaces:**
- Produces: `await acquire(version:sha:) throws -> UpdateAcquisition`.
- Produces async lease operations `transition(to:)`, `handoff(to:)`, and `finish()`.

- [ ] **Step 1: Write live-owner, stale-owner, and PID-reuse tests**

Two coordinators sharing one root must produce: first gets `.new`; second gets `.busy` while exact owner identity is live; dead `.ready` becomes `.resumeReady` without deleting its artifacts; dead in-progress becomes `.reclaimStale`; `.installing` becomes `.needsInstallRecovery`; PID reuse is stale; two simultaneous reclaimers yield exactly one winner. Also crash between candidate creation and publication must leave no malformed canonical lock.

- [ ] **Step 2: Run focused tests**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/UpdateTransactionCoordinatorTests test`

Expected: FAIL because the coordinator is missing.

- [ ] **Step 3: Implement lock-directory acquisition**

```swift
enum UpdateProcessStatus: Sendable {
    case live(UpdateProcessIdentity)
    case absent
    case unknown
}

enum UpdateAcquisition: Sendable {
    case new(UpdateTransactionLease)
    case resumeReady(UpdateTransactionLease, UpdateTransactionManifest)
    case reclaimStale(UpdateTransactionLease, UpdateTransactionManifest, quarantinedLock: URL)
    case needsInstallRecovery(UpdateTransactionManifest)
    case busy
    case ambiguous
}

actor UpdateTransactionLease {
    let transactionID: UUID
    let leaseGeneration: UUID
    private unowned let coordinator: UpdateTransactionCoordinator
    func transition(to phase: UpdateTransactionPhase) async throws { try await coordinator.transition(transactionID, leaseGeneration, to: phase) }
    func handoff(to owner: UpdateProcessIdentity) async throws { try await coordinator.handoff(transactionID, leaseGeneration, to: owner) }
    func finish() async throws { try await coordinator.finish(transactionID, leaseGeneration) }
}

protocol UpdateProcessIdentityChecking: Sendable {
    func status(for pid: Int32) -> UpdateProcessStatus
}

actor UpdateTransactionCoordinator {
    let root: URL
    let lockDirectory: URL
    let identityChecker: UpdateProcessIdentityChecking

    func acquire(version: String, sha: String) throws -> UpdateAcquisition {
        if !FileManager.default.fileExists(atPath: lockDirectory.path) {
            return .new(try publishCompleteCandidate(version: version, sha: sha))
        }
        guard let manifest = try? loadManifest() else { return .ambiguous }
        if manifest.phase != .finished {
            switch identityChecker.status(for: manifest.owner.pid) {
            case .live(let identity) where identity == manifest.owner: return .busy
            case .unknown: return .ambiguous
            case .live, .absent: break
            }
        }
        if manifest.phase == .installing { return .needsInstallRecovery(manifest) }
        let candidate = manifest.phase == .ready
            ? try makeTakeoverCandidate(manifest: manifest)
            : try makeNewCandidate(version: version, sha: sha)
        guard atomicSwap(candidate, lockDirectory) else { return .busy }
        let lease = try leaseForCanonicalLock()
        if manifest.phase == .ready { return .resumeReady(lease, manifest) }
        return .reclaimStale(lease, manifest, quarantinedLock: candidate)
    }
}
```

Fresh acquisition creates a complete sibling candidate and uses `renamex_np(..., RENAME_EXCL)` to publish it. Takeover creates a complete candidate then uses `renameatx_np(..., RENAME_SWAP)` so the canonical lock is never absent; after the swap, `candidate` names the old lock. Candidate construction is itself journaled at the fixed root-relative `.transaction-candidates.json`: append and sync strict `intent` before `mkdir`, then atomically upgrade to `owned(device,inode)` after a pinned no-follow open. Every load returns a snapshot of validated records plus the fixed journal device/inode (or nil for absence). Intent, owned, and removal writes chain the snapshot returned by the prior successful atomic publication; after tmp file sync and immediately before rename, both records and fixed-file identity/absence must still equal the expected snapshot. This blocks same-content/different-inode ABA, including absent-to-empty-journal replacement. The fixed journal and tmp are regular-file identity checked before/after reads and publication; duplicate names, duplicate owned identities, half states, symlinks, and path replacement fail safe. Both publication paths `fsync` the pinned Updates root before removing their exact pending record and before returning or emitting any post-swap event. Every failure retains the pending record; D5 consumes exact records without scanning and skips intent-only, missing, or identity-mismatched paths. Before takeover swap, the replacement manifest durably appends an `UpdateRetiredLockRecord` containing that strict candidate-relative component plus the pinned old lock device/inode, and carries forward every unresolved retired-lock record. Thus crashes before or after swap never require guessing a random name. D2 never unlinks or removes unpublished candidates or retired ready markers: it closes descriptors, retains the object, and leaves destructive identity-bound finalization to D5. `.resumeReady` rotates `leaseGeneration`, keeps the old manifest paths, and retains the swapped marker plus journal. `.reclaimStale` keeps the returned retired-lock URL and carries both retired-lock and artifact-quarantine ownership forward for D5 finalization. `.needsInstallRecovery` performs no generic cleanup.

- [ ] **Step 4: Persist phase transitions atomically**

Encode to `manifest.json.tmp`, `fsync` the file, rename over `manifest.json`, then `fsync` the lock directory. Every lease operation validates both `transactionID` and persisted `leaseGeneration`; ready takeover, handoff, and finish rotate the generation, and handoff does not expose the helper generation to the old app. Generic `transition(to:)` rejects `.finished`; only `finish()` atomically publishes terminal phase plus a rotated generation. The manifest also binds the gate device/inode. A legacy manifest without gate identity is intentionally `.ambiguous`: D2 was never released, so there is no safe migration evidence. Existing acquisition, manifest mutation, namespace publication, and payload quarantine validate that the pinned gate fd and canonical gate path still match that identity before and after mutation; gate replacement makes the old domain fail without reporting success. Before owner decisions or recovery returns, the coordinator validates exact canonical URL schema under `root/<transaction UUID>` and no-follow types for any existing transaction root and allowed direct children. Ownership registration is separable from quarantine commit: register/merge prepared `quarantineRecords` durably while payloads remain usable at their original paths, then commit only the exact registered records. After restart, consume those exact records to locate original/quarantine state and finish the move without scanning `.Trash`. A later acquire treats `.finished` as reclaimable even if the former owner process remains live, and retires the old lock through the same pre-journaled atomic swap.

- [ ] **Step 5: Run tests and commit**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/UpdateTransactionCoordinatorTests test`

Expected: PASS.

```bash
git add Sources/Update/UpdateTransactionCoordinator.swift Tests/UpdateTests/UpdateTransactionCoordinatorTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "feat: coordinate updates across app instances"
```

### Task 3: Controller-owned transaction lifecycle

**Files:**
- Modify: `Sources/Update/UpdateController.swift`
- Modify: `Sources/Update/UpdateDownloadAndVerification.swift`
- Test: `Tests/UpdateTests/UpdateControllerTests.swift`
- Test: `Tests/UpdateTests/UpdateDownloadAndVerificationTests.swift`

**Interfaces:**
- Changes: `UpdateDownloading.download(from:to:) async throws`.
- Changes: `UpdateArchiveExtracting.extractApp(from:version:stagingRoot:) throws -> URL`.

- [ ] **Step 1: Add two-controller and failure cleanup tests**

Use two controllers with a shared coordinator root. Assert only one downloader starts. For hash, bundle, signature, and extraction failures, assert transaction-owned download/staging paths are absent from their active original locations and are recorded in non-destructive quarantine after the controller settles.

- [ ] **Step 2: Run and observe failing ownership behavior**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/UpdateControllerTests -only-testing:nustoTests/UpdateDownloadAndVerificationTests test`

Expected: FAIL because destinations and cleanup are downloader-owned today.

- [ ] **Step 3: Extend the environment boundary**

Extend the existing `@MainActor protocol UpdateControllerEnvironment: AnyObject` with `transactionCoordinator` and `artifactStore`; retain `currentVersion`, `expectedBundleID`, `signingRequirement`, `downloader`, `hasher`, `extractor`, `bundleVerifier`, `signatureVerifier`, and `installer`. Update `LiveUpdateEnvironment` and test fakes. The controller awaits acquisition, asks the store for explicit paths, transitions phases, quarantines no-longer-active owned roots, and keeps the lease in `.ready`. `.resumeReady` reruns bundle/version/signature verification before reuse. Every pre-ready failure quarantines only manifest-owned paths and records the nonterminal result for D5; it does not treat quarantine as deletion.

The allocation-to-registration publication gap is an explicit fail-safe exception. If allocation succeeds but the exact top-level ownership record is not durably published, the controller terminally fails the lease without path-based cleanup. The UUID root may remain permanently unaddressable; D5 must not scan for or delete it, later cleanup cannot retry it, and it cannot be counted toward successful-install zero-residual evidence.

- [ ] **Step 4: Run controller suite and commit**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' test`

Expected: PASS.

```bash
git add Sources/Update/UpdateController.swift Sources/Update/UpdateDownloadAndVerification.swift Tests/UpdateTests/UpdateControllerTests.swift Tests/UpdateTests/UpdateDownloadAndVerificationTests.swift
git commit -m "fix: clean failed update transactions"
```

### Task 4: Safe helper handoff and post-install cleanup

**Files:**
- Modify: `Sources/Update/UpdateInstaller.swift`
- Test: `Tests/UpdateTests/UpdateInstallerTests.swift`

**Interfaces:**
- Changes: `UpdateInstallProcessLaunching.launch(scriptURL:) throws -> any LaunchedUpdateHelper`.
- Consumes: ready lease; transitions to installing owner before termination.

```swift
protocol LaunchedUpdateHelper: AnyObject {
    var identity: UpdateProcessIdentity { get }
    func terminate()
    func waitUntilExit()
}
```

- [ ] **Step 1: Lock launch-handoff-terminate order**

```swift
func testInstallerHandsOwnershipToHelperBeforeTerminating() throws {
    try installer.installAndRelaunch(ready: ready, lease: lease)
    XCTAssertEqual(events, [.helperLaunched, .ownershipHandedOff, .appTerminated])
}
```

- [ ] **Step 2: Run installer tests**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/UpdateInstallerTests test`

Expected: FAIL because launcher returns no process identity and helper does not clean artifacts.

- [ ] **Step 3: Change helper script order**

The generated script must: wait for parent; re-read a transaction token proving helper handoff; validate staged app; move current to backup; move staged app into place; call `open` while backup and lock still exist; on open failure restore backup and preserve manifest/lock; on success remove backup, archive, staging, and script; remove the lock directory last. This preserves rollback and prevents another updater entering before relaunch succeeds.

- [ ] **Step 4: Handoff before app termination**

The launcher calls `Process.run()`, then reads `process.processIdentifier` and start identity into a `LaunchedUpdateHelper`. Atomically transition the lease to `.installing` with that identity/token, then call `appTerminator`. If lookup or handoff fails, call `terminate()` and `waitUntilExit()`, keep the app running, and return `scriptLaunchFailed`; an unhanded helper rejects installation after the parent exits.

- [ ] **Step 5: Run tests and commit**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' -only-testing:nustoTests/UpdateInstallerTests -only-testing:nustoTests/UpdateControllerTests test`

Expected: PASS.

```bash
git add Sources/Update/UpdateInstaller.swift Tests/UpdateTests/UpdateInstallerTests.swift Tests/UpdateTests/UpdateControllerTests.swift nusto.xcodeproj/project.pbxproj
git commit -m "fix: hand update ownership to installer helper"
```

### Task 5: Startup recovery and evidence

**Files:**
- Modify: `Sources/App/AppDelegate.swift`
- Modify: `Sources/Update/UpdateTransactionCoordinator.swift`
- Create: `Sources/Update/LegacyUpdateArtifactSweeper.swift`
- Create: `docs/superpowers/evidence/2026-07-11-nusto-update-cleanup.json`

**Finalization boundary:** D5 is the only generic artifact-deletion stage. Before finalizing a quarantine, retired lock, or unpublished candidate, it must hold the cross-instance coordinator, verify the manifest owner by PID plus process-start identity, prove no in-progress marker or helper handoff references the object, and consume the corresponding persisted record to revalidate its strict canonical relative component plus device/inode. Retired locks are discovered only through `retiredLockRecords`; artifact quarantines only through `quarantineRecords`; unpublished candidates only through the coordinator's exact pending-candidate records. D5 always skips an intent-only candidate and any missing or identity-mismatched owned candidate. It must not scan `.Trash`, scan UUID roots, or guess candidate names. A UUID root created before ownership-registration publication succeeded has no consumable exact record: it is an unrecoverable fail-safe residual, not a D5 retry candidate, and must remain untouched. A malformed or missing manifest/journal/record, live/unknown owner, second instance, in-progress marker, identity mismatch, or any other ambiguity means fail-safe skip without deletion. The active-operation proof and finalization result are persisted so a later startup can retry record-addressable cleanup. The successful-install zero-residual evidence target is therefore owned by D5, not D1, and excludes registration-gap residuals because those are failed attempts rather than successful installations.

- [ ] **Step 1: Add startup recovery tests**

Test: live owner skips; malformed manifest skips; ready newer than current is retained and reverified before reuse; ready at or below current is quarantined then finalized only after the active-operation proof; dead in-progress owner is quarantined and finalized only when no in-progress marker remains; installing enters recovery; second running legacy Nusto instance makes legacy cleanup skip. Test that every ambiguous ownership/marker/identity case leaves quarantine contents unchanged. The one-time legacy sweeper runs only with no coordinator lock and exactly one Nusto instance, accepts only UUID-named direct children of Downloads, numeric-dot version children of Staging, and `install-<safe-version>.zsh`, requires modification age over 24 hours, rejects symlinks, atomically quarantines matches, and skips every ambiguous entry.

- [ ] **Step 2: Run full Update tests**

Run: `xcodebuild -project nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' test`

Expected: PASS.

- [ ] **Step 3: Run manual dual-instance and crash recovery**

Build with `-derivedDataPath .build`, run `open -na .build/Build/Products/Debug/Nusto.app` twice, trigger the same update, and verify one transaction. Kill the owner during download and during staging; relaunch and verify only manifest-owned in-root paths are quarantined. Seed legacy valid and ambiguous artifacts, confirm only valid old entries are quarantined and only unambiguously inactive quarantines are finalized. Complete one real install and confirm Downloads/Staging/script/lock do not accumulate.

- [ ] **Step 4: Record evidence**

```json
{
  "buildCommit": "measured commit SHA",
  "pathBoundaryTests": "pass",
  "dualInstanceTransactions": 1,
  "crashRecovery": "pass",
  "readyPreservation": "pass",
  "quarantinePayloadPreservation": "pass",
  "ambiguousFinalizationSkips": "pass",
  "successfulInstallResidualBytes": 0,
  "registrationGapResidualsExcludedFromSuccessfulInstallEvidence": true,
  "ambiguousOwnershipDeletes": 0
}
```

- [ ] **Step 5: Commit startup recovery**

```bash
git add Sources/App/AppDelegate.swift Sources/Update/UpdateTransactionCoordinator.swift Sources/Update/LegacyUpdateArtifactSweeper.swift docs/superpowers/evidence/2026-07-11-nusto-update-cleanup.json nusto.xcodeproj/project.pbxproj
git commit -m "fix: recover stale update artifacts safely"
```
