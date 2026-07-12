import Darwin
import Foundation
import XCTest
@testable import Nusto

final class UpdateStartupRecoveryTests: XCTestCase {
    func testStartupRecoverySkipsLiveUnknownAndSecondInstanceByteForByte() async throws {
        for processStatus in [
            UpdateProcessStatus.live(UpdateProcessIdentity(
                pid: 801,
                startSeconds: 21,
                startMicroseconds: 22
            )),
            .unknown,
        ] {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let owner = UpdateProcessIdentity(pid: 801, startSeconds: 21, startMicroseconds: 22)
            let fixture = try await makeTransaction(
                root: root,
                owner: owner,
                phase: .downloading
            )
            let current = UpdateProcessIdentity(pid: 802, startSeconds: 23, startMicroseconds: 24)
            let recovery = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: current,
                identityChecker: RecoveryProcessChecker(statuses: [owner.pid: processStatus])
            )
            let before = try exactTreeSnapshot(root)

            let report = try await recovery.recoverAtStartup(
                currentVersion: "2.0.0",
                artifactStore: fixture.store,
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
                now: Date(timeIntervalSince1970: 1_700_000_100)
            )

            XCTAssertEqual(report.disposition, .skippedAmbiguous)
            XCTAssertEqual(try exactTreeSnapshot(root), before)
        }

        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = UpdateProcessIdentity(pid: 803, startSeconds: 25, startMicroseconds: 26)
        let fixture = try await makeTransaction(root: root, owner: owner, phase: .finished)
        let current = UpdateProcessIdentity(pid: 804, startSeconds: 27, startMicroseconds: 28)
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [:])
        )
        let before = try exactTreeSnapshot(root)

        let report = try await recovery.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .otherInstance),
            now: Date(timeIntervalSince1970: 1_700_000_101)
        )

        XCTAssertEqual(report.disposition, .skippedAmbiguous)
        XCTAssertEqual(try exactTreeSnapshot(root), before)
    }

    func testReadyNewerIsRetainedButStaleReadyAndDeadInProgressAreFinalized() async throws {
        let newerRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: newerRoot) }
        let newerOwner = UpdateProcessIdentity(pid: 805, startSeconds: 29, startMicroseconds: 30)
        let newerFixture = try await makeTransaction(
            root: newerRoot,
            owner: newerOwner,
            phase: .ready,
            version: "3.0.0"
        )
        let current = UpdateProcessIdentity(pid: 806, startSeconds: 31, startMicroseconds: 32)
        let newerRecovery = try UpdateTransactionCoordinator(
            root: newerRoot,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [newerOwner.pid: .absent])
        )
        let newerBefore = try exactTreeSnapshot(newerRoot)

        let newerReport = try await newerRecovery.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: newerFixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_102)
        )

        XCTAssertEqual(newerReport.disposition, .retainedNewerReady)
        XCTAssertEqual(try exactTreeSnapshot(newerRoot), newerBefore)

        for phase in [UpdateTransactionPhase.ready, .downloading, .verifying, .staging, .failed, .finished] {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let owner = UpdateProcessIdentity(pid: 807, startSeconds: 33, startMicroseconds: 34)
            let fixture = try await makeTransaction(
                root: root,
                owner: owner,
                phase: phase,
                version: "2.0.0"
            )
            let recovery = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: current,
                identityChecker: RecoveryProcessChecker(statuses: [owner.pid: .absent])
            )

            let report = try await recovery.recoverAtStartup(
                currentVersion: "2.0.0",
                artifactStore: fixture.store,
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
                now: Date(timeIntervalSince1970: 1_700_000_103)
            )

            XCTAssertEqual(report.disposition, .recovered)
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.artifact.path))
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: root.appendingPathComponent(".transaction-lock").path
            ))
            XCTAssertTrue(try UpdatePersistentFinalizationStore(
                root: root,
                validateGate: { true }
            ).records().isEmpty)
        }
    }

    func testInstallingWithoutProvenWholeLockRetirementIsAlwaysPreserved() async throws {
        for helperStatus in [UpdateProcessStatus.live(UpdateProcessIdentity(
            pid: 809,
            startSeconds: 37,
            startMicroseconds: 38
        )), .unknown, .absent] {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let owner = UpdateProcessIdentity(pid: 809, startSeconds: 37, startMicroseconds: 38)
            let fixture = try await makeTransaction(root: root, owner: owner, phase: .installing)
            let current = UpdateProcessIdentity(pid: 810, startSeconds: 39, startMicroseconds: 40)
            let recovery = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: current,
                identityChecker: RecoveryProcessChecker(statuses: [owner.pid: helperStatus])
            )
            let before = try exactTreeSnapshot(root)

            let report = try await recovery.recoverAtStartup(
                currentVersion: "2.0.0",
                artifactStore: fixture.store,
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
                now: Date(timeIntervalSince1970: 1_700_000_104)
            )

            XCTAssertEqual(report.disposition, .needsInstallRecovery)
            XCTAssertEqual(try exactTreeSnapshot(root), before)
        }
    }

    func testCarriedArtifactSourcesSurviveUntilArtifactAndRetiredLockAreFinalized() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staleOwner = UpdateProcessIdentity(pid: 811, startSeconds: 41, startMicroseconds: 42)
        let first = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: staleOwner,
            identityChecker: RecoveryProcessChecker(statuses: [staleOwner.pid: .live(staleOwner)])
        )
        guard case .new(let staleLease) = try await first.acquire(version: "1.0.0", sha: "abc") else {
            return XCTFail("expected first lease")
        }
        let store = try UpdateArtifactStore(root: root)
        let artifact = try store.allocate(transactionID: await staleLease.transactionID)
        let registered = try await staleLease.registerOwnedArtifacts([artifact], using: store)
        try Data("carried".utf8).write(to: artifact.appendingPathComponent("payload"))
        try await staleLease.finish()

        let current = UpdateProcessIdentity(pid: 812, startSeconds: 43, startMicroseconds: 44)
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [staleOwner.pid: .absent])
        )
        guard case .reclaimStale(let currentLease, _, let retiredURL) = try await recovery.acquire(
            version: "2.0.0",
            sha: "def"
        ) else {
            return XCTFail("expected stale reclaim")
        }
        try await currentLease.finish()
        XCTAssertTrue(FileManager.default.fileExists(atPath: retiredURL.path))

        let report = try await recovery.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_105)
        )

        XCTAssertEqual(report.disposition, .recovered)
        XCTAssertFalse(FileManager.default.fileExists(atPath: artifact.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: retiredURL.path))
        XCTAssertTrue(try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        ).records().isEmpty)
        XCTAssertEqual(registered.count, 1)
    }

    func testOwnedCandidateJournalRecordFinalizesWithoutScanningButIntentIsRetained() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try UpdateArtifactStore(root: root)
        let current = UpdateProcessIdentity(pid: 813, startSeconds: 45, startMicroseconds: 46)
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [:])
        )
        let ownedName = ".transaction-candidate-\(UUID().uuidString)"
        let intentName = ".transaction-candidate-\(UUID().uuidString)"
        let ownedURL = root.appendingPathComponent(ownedName, isDirectory: true)
        try FileManager.default.createDirectory(at: ownedURL, withIntermediateDirectories: false)
        try Data("candidate".utf8).write(to: ownedURL.appendingPathComponent("payload"))
        let identity = try filesystemIdentity(at: ownedURL)
        let owned = try UpdatePendingCandidateRecord(
            owned: ownedName,
            device: identity.device,
            inode: identity.inode
        )
        let intent = try UpdatePendingCandidateRecord(intent: intentName)
        try JSONEncoder().encode(UpdateCandidateJournal(records: [owned, intent])).write(
            to: root.appendingPathComponent(".transaction-candidates.json")
        )

        let report = try await recovery.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_106)
        )

        XCTAssertEqual(report.disposition, .recovered)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ownedURL.path))
        let remainingCandidates = try await recovery.pendingCandidateRecords()
        XCTAssertEqual(remainingCandidates, [intent])
    }

    func testD4RetiredWholeLockRecordIsProvenAndFinalizedFromFixedJournal() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = UpdateProcessIdentity(pid: 814, startSeconds: 47, startMicroseconds: 48)
        let fixture = try await makeTransaction(root: root, owner: helper, phase: .downloading)
        let canonical = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        let manifestURL = canonical.appendingPathComponent("manifest.json")
        var manifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: manifestURL)
        )
        let token = UUID()
        let destination = ".transaction-retired-\(UUID().uuidString)"
        let lockIdentity = try filesystemIdentity(at: canonical)
        let artifactIdentity = try filesystemIdentity(at: fixture.artifact)
        manifest.phase = .installing
        manifest.owner = helper
        manifest.installHandoffToken = token
        manifest.transactionRootIdentity = artifactIdentity
        manifest.installUpdatesRootIdentity = fixture.store.rootIdentity
        manifest.installCanonicalLockIdentity = lockIdentity
        manifest.installLockRetirementDestination = destination
        manifest.hasCarriedQuarantineRecords = false
        try JSONEncoder().encode(manifest).write(to: manifestURL, options: .atomic)
        try FileManager.default.removeItem(at: fixture.artifact)
        let retiredURL = root.appendingPathComponent(destination, isDirectory: true)
        try FileManager.default.moveItem(at: canonical, to: retiredURL)
        let retirement = try UpdateLockRetirementRecord(
            destinationRelativeName: destination,
            device: lockIdentity.device,
            inode: lockIdentity.inode,
            transactionID: manifest.transactionID,
            token: token
        )
        try JSONEncoder().encode(UpdateCandidateJournal(
            records: [],
            lockRetirementRecords: [retirement]
        )).write(to: root.appendingPathComponent(".transaction-candidates.json"))

        let current = UpdateProcessIdentity(pid: 815, startSeconds: 49, startMicroseconds: 50)
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .absent])
        )
        let report = try await recovery.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_107)
        )

        XCTAssertEqual(report.disposition, .recovered)
        XCTAssertFalse(FileManager.default.fileExists(atPath: retiredURL.path))
        let remainingRetirements = try await recovery.pendingLockRetirementRecords()
        XCTAssertTrue(remainingRetirements.isEmpty)
    }

    func testProvenCarriedInstallFinalizesCarriedArtifactsAndCanonicalLock() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = UpdateProcessIdentity(pid: 816, startSeconds: 51, startMicroseconds: 52)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: helper,
            identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .live(helper)])
        )
        guard case .new(let lease) = try await coordinator.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected lease")
        }
        let store = try UpdateArtifactStore(root: root)
        let currentRoot = try store.allocate(transactionID: await lease.transactionID)
        let carriedRoot = try store.allocate(transactionID: UUID())
        let records = try await lease.registerOwnedArtifacts(
            [currentRoot, carriedRoot],
            using: store
        )
        try Data("carried".utf8).write(to: carriedRoot.appendingPathComponent("payload"))
        let canonical = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        let manifestURL = canonical.appendingPathComponent("manifest.json")
        var manifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: manifestURL)
        )
        let lockIdentity = try filesystemIdentity(at: canonical)
        manifest.phase = .installing
        manifest.owner = helper
        manifest.installHandoffToken = UUID()
        manifest.transactionRootIdentity = UpdateFilesystemIdentity(
            device: records[0].device,
            inode: records[0].inode
        )
        manifest.stagingRootIdentity = UpdateFilesystemIdentity(device: 1, inode: 1)
        manifest.stagedAppIdentity = UpdateFilesystemIdentity(device: 1, inode: 2)
        manifest.installerScriptIdentity = UpdateFilesystemIdentity(device: 1, inode: 3)
        manifest.installUpdatesRootIdentity = store.rootIdentity
        manifest.installCanonicalLockIdentity = lockIdentity
        manifest.installLockRetirementDestination = ".transaction-retired-\(UUID().uuidString)"
        manifest.hasCarriedQuarantineRecords = true
        try JSONEncoder().encode(manifest).write(to: manifestURL, options: .atomic)
        try FileManager.default.removeItem(at: currentRoot)

        let current = UpdateProcessIdentity(pid: 817, startSeconds: 53, startMicroseconds: 54)
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .absent])
        )
        let report = try await recovery.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_108)
        )

        XCTAssertEqual(report.disposition, .recovered)
        XCTAssertFalse(FileManager.default.fileExists(atPath: carriedRoot.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: canonical.path))
    }

    func testLegacySweepAcceptsOnlyStrictOldDirectChildrenAndRunsOnce() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let staging = root.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        let validDownload = downloads.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let validVersion = staging.appendingPathComponent("2.3.4", isDirectory: true)
        let validScript = staging.appendingPathComponent("install-2.3.4.zsh")
        let boundary = staging.appendingPathComponent("1.0.0", isDirectory: true)
        let invalid = staging.appendingPathComponent("release-latest", isDirectory: true)
        let unicodeNumeric = staging.appendingPathComponent("٢.٣.٤", isDirectory: true)
        let safeNamedSymlink = staging.appendingPathComponent("9.9.9", isDirectory: true)
        try FileManager.default.createDirectory(at: validDownload, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: validVersion, withIntermediateDirectories: false)
        try Data("script".utf8).write(to: validScript)
        try FileManager.default.createDirectory(at: boundary, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: invalid, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(
            at: unicodeNumeric,
            withIntermediateDirectories: false
        )
        try FileManager.default.createSymbolicLink(
            at: safeNamedSymlink,
            withDestinationURL: invalid
        )
        let now = Date(timeIntervalSince1970: 1_700_100_000)
        let old = now.addingTimeInterval(-86_401)
        let exactBoundary = now.addingTimeInterval(-86_400)
        for url in [validDownload, validVersion, validScript, unicodeNumeric] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        try FileManager.default.setAttributes(
            [.modificationDate: exactBoundary],
            ofItemAtPath: boundary.path
        )
        let current = UpdateProcessIdentity(pid: 818, startSeconds: 55, startMicroseconds: 56)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [:])
        )

        let report = try await coordinator.sweepLegacyArtifactsAtStartup(
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: now
        )

        XCTAssertEqual(report.disposition, .completed)
        XCTAssertEqual(report.finalizedObjects, 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: validDownload.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: validVersion.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: validScript.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: boundary.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: invalid.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unicodeNumeric.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: safeNamedSymlink.path))
        let beforeSecondPass = try exactTreeSnapshot(root)
        let second = try await coordinator.sweepLegacyArtifactsAtStartup(
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: now.addingTimeInterval(200_000)
        )
        XCTAssertEqual(second.disposition, .alreadyCompleted)
        XCTAssertEqual(try exactTreeSnapshot(root), beforeSecondPass)
    }

    func testLegacySweepSecondInstanceSkipsByteForByteWithoutMarker() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: false)
        let candidate = downloads.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: false)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1)],
            ofItemAtPath: candidate.path
        )
        let current = UpdateProcessIdentity(pid: 819, startSeconds: 57, startMicroseconds: 58)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [:])
        )
        let before = try exactTreeSnapshot(root)

        let report = try await coordinator.sweepLegacyArtifactsAtStartup(
            instanceChecker: RecoveryInstanceChecker(status: .otherInstance),
            now: Date(timeIntervalSince1970: 1_700_100_000)
        )

        XCTAssertEqual(report.disposition, .skippedAmbiguous)
        XCTAssertEqual(try exactTreeSnapshot(root), before)
    }

    func testStartupMaintenanceSchedulingPolicySkipsTestsAndPerformanceHarness() {
        XCTAssertFalse(UpdateStartupMaintenanceScheduler.shouldSchedule(
            allowsLaunchMaintenance: true,
            environment: ["XCTestConfigurationFilePath": "/tmp/tests.xctestconfiguration"]
        ))
        XCTAssertFalse(UpdateStartupMaintenanceScheduler.shouldSchedule(
            allowsLaunchMaintenance: false,
            environment: [:]
        ))
        XCTAssertFalse(UpdateStartupMaintenanceScheduler.shouldSchedule(
            allowsLaunchMaintenance: true,
            environment: [
                "NUSTO_PERF_FIXTURE": "largeWorkspace",
                "NUSTO_PERF_ROOT": "/tmp/isolated",
            ]
        ))
        XCTAssertTrue(UpdateStartupMaintenanceScheduler.shouldSchedule(
            allowsLaunchMaintenance: true,
            environment: [:]
        ))
    }

    func testLegacySweepRetriesEveryPersistRenameDeleteAndMarkerCrashWindow() async throws {
        for stage in LegacySweepFault.Stage.allCases {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            _ = try UpdateArtifactStore(root: root)
            let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
            let staging = root.appendingPathComponent("Staging", isDirectory: true)
            try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: false)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            let valid = downloads.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let invalid = staging.appendingPathComponent("keep-invalid", isDirectory: true)
            try FileManager.default.createDirectory(at: valid, withIntermediateDirectories: false)
            try FileManager.default.createDirectory(at: invalid, withIntermediateDirectories: false)
            let now = Date(timeIntervalSince1970: 1_700_200_000)
            try FileManager.default.setAttributes(
                [.modificationDate: now.addingTimeInterval(-90_000)],
                ofItemAtPath: valid.path
            )
            let current = UpdateProcessIdentity(pid: 820, startSeconds: 59, startMicroseconds: 60)
            let coordinator = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: current,
                identityChecker: RecoveryProcessChecker(statuses: [:])
            )
            let fault = LegacySweepFault(stage: stage)

            let interrupted = try await coordinator.sweepLegacyArtifactsAtStartup(
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
                now: now,
                observe: fault.observe
            )
            XCTAssertEqual(interrupted.disposition, .skippedAmbiguous)
            XCTAssertTrue(FileManager.default.fileExists(atPath: invalid.path))

            let retry = try await coordinator.sweepLegacyArtifactsAtStartup(
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
                now: now
            )
            XCTAssertEqual(retry.disposition, .completed, "stage \(stage)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: valid.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: invalid.path))
            let marker = try JSONDecoder().decode(
                LegacyUpdateSweepJournal.self,
                from: Data(contentsOf: root.appendingPathComponent(".legacy-update-sweep.json"))
            )
            XCTAssertTrue(marker.complete)
            XCTAssertTrue(marker.records.isEmpty)
            XCTAssertTrue(try UpdatePersistentFinalizationStore(
                root: root,
                validateGate: { true }
            ).records().isEmpty)
        }
    }

    func testLegacySweepCompactsDeletedOutcomeAfterFinalSourceWasAlreadyRemoved() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let quarantineName = UUID().uuidString
        let target = root.appendingPathComponent(".Trash/\(quarantineName)", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        let finalizer = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        )
        let finalization = try finalizer.prepare(
            kind: .legacyQuarantine,
            parent: .trash,
            relativeName: quarantineName,
            identity: try filesystemIdentity(at: target),
            source: .legacyJournal(recordKey: UUID().uuidString),
            proof: proof()
        )
        _ = try finalizer.finalize(recordID: finalization.id)
        XCTAssertEqual(try finalizer.records().first?.state, .deleted)

        let current = UpdateProcessIdentity(pid: 825, startSeconds: 69, startMicroseconds: 70)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [:])
        )
        let report = try await coordinator.sweepLegacyArtifactsAtStartup(
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_200_007)
        )
        XCTAssertEqual(report.disposition, .completed)
        XCTAssertTrue(try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        ).records().isEmpty)
    }

    func testLegacyIntentRetryRejectsReplacementInodeWithoutDeletingIt() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: false)
        let name = UUID().uuidString
        let candidate = downloads.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: false)
        let now = Date(timeIntervalSince1970: 1_700_200_001)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-90_000)],
            ofItemAtPath: candidate.path
        )
        let current = UpdateProcessIdentity(pid: 821, startSeconds: 61, startMicroseconds: 62)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [:])
        )
        let fault = LegacySweepFault(stage: .intentPersisted)
        _ = try await coordinator.sweepLegacyArtifactsAtStartup(
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: now,
            observe: fault.observe
        )
        try FileManager.default.removeItem(at: candidate)
        try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: false)
        try Data("replacement".utf8).write(to: candidate.appendingPathComponent("keep"))

        let retry = try await coordinator.sweepLegacyArtifactsAtStartup(
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: now
        )

        XCTAssertEqual(retry.disposition, .skippedAmbiguous)
        XCTAssertEqual(
            try String(contentsOf: candidate.appendingPathComponent("keep"), encoding: .utf8),
            "replacement"
        )
    }

    func testMalformedAndSameContentABAFinalizationJournalFailSafe() throws {
        let malformedRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: malformedRoot) }
        try Data("not-json".utf8).write(
            to: malformedRoot.appendingPathComponent(".update-finalization.json")
        )
        let malformed = try UpdatePersistentFinalizationStore(
            root: malformedRoot,
            validateGate: { true }
        )
        XCTAssertThrowsError(try malformed.records())

        let abaRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: abaRoot) }
        let name = ".transaction-candidate-\(UUID().uuidString)"
        let target = abaRoot.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        let injection = FinalizationJournalABA(root: abaRoot)
        let store = try UpdatePersistentFinalizationStore(
            root: abaRoot,
            validateGate: { true },
            observe: injection.observe
        )
        XCTAssertThrowsError(try store.prepare(
            kind: .ownedCandidate,
            parent: .updatesRoot,
            relativeName: name,
            identity: try filesystemIdentity(at: target),
            source: .candidateJournalOwned(recordKey: name),
            proof: proof()
        ))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
        XCTAssertTrue(injection.didReplace)
    }

    func testFinalizationJournalRejectsUnknownFieldsAtEverySchemaLayerWithoutMutation() throws {
        let sources: [(String, UpdateFinalizationSource)] = [
            (
                "manifestQuarantine",
                .manifestQuarantine(
                    lockRelativeName: ".transaction-lock",
                    recordKey: UUID().uuidString
                )
            ),
            (
                "manifestRetiredLock",
                .manifestRetiredLock(
                    lockRelativeName: ".transaction-lock",
                    recordKey: ".transaction-candidate-\(UUID().uuidString)"
                )
            ),
            (
                "candidateJournalOwned",
                .candidateJournalOwned(
                    recordKey: ".transaction-candidate-\(UUID().uuidString)"
                )
            ),
            (
                "lockRetirementJournal",
                .lockRetirementJournal(
                    recordKey: ".transaction-retired-\(UUID().uuidString)"
                )
            ),
            ("legacyJournal", .legacyJournal(recordKey: UUID().uuidString)),
            (
                "canonicalLock",
                .canonicalLock(lockRelativeName: ".transaction-lock")
            ),
        ]
        let baseLocations: [FinalizationUnknownFieldLocation] = [
            .journal,
            .record,
            .identity,
            .proof,
            .currentInstance,
        ]
        for location in baseLocations {
            try assertUnknownFinalizationFieldRejected(
                source: sources[2].1,
                location: location,
                label: "\(location)"
            )
        }
        for (label, source) in sources {
            try assertUnknownFinalizationFieldRejected(
                source: source,
                location: .sourcePayload,
                label: label
            )
        }
    }

    func testSourceCompactionRejectsSameContentJournalABAAndRetriesFromDeletedOutcome() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try UpdateArtifactStore(root: root)
        let current = UpdateProcessIdentity(pid: 822, startSeconds: 63, startMicroseconds: 64)
        let injection = CandidateSourceCompactionABA(root: root)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [:]),
            observe: injection.observe
        )
        let name = ".transaction-candidate-\(UUID().uuidString)"
        let target = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        let identity = try filesystemIdentity(at: target)
        let owned = try UpdatePendingCandidateRecord(
            owned: name,
            device: identity.device,
            inode: identity.inode
        )
        try JSONEncoder().encode(UpdateCandidateJournal(records: [owned])).write(
            to: root.appendingPathComponent(".transaction-candidates.json")
        )
        injection.arm()

        let interrupted = try await coordinator.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_200_002)
        )

        XCTAssertEqual(interrupted.disposition, .skippedAmbiguous)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertTrue(injection.didReplace)
        let deletedOutcomes = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        ).records()
        XCTAssertEqual(deletedOutcomes.count, 1)
        XCTAssertEqual(deletedOutcomes[0].state, .deleted)

        let retry = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [:])
        )
        let report = try await retry.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_200_003)
        )
        XCTAssertEqual(report.disposition, .recovered)
        let remaining = try await retry.pendingCandidateRecords()
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertTrue(try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        ).records().isEmpty)
    }

    func testStartupCompactsDeletedOutcomeAfterFinalCandidateSourceWasAlreadyRemoved() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try UpdateArtifactStore(root: root)
        let current = UpdateProcessIdentity(pid: 823, startSeconds: 65, startMicroseconds: 66)
        let fault = CandidateSourceOutcomeCrash()
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [:]),
            observe: fault.observe
        )
        let name = ".transaction-candidate-\(UUID().uuidString)"
        let target = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        let identity = try filesystemIdentity(at: target)
        let owned = try UpdatePendingCandidateRecord(
            owned: name,
            device: identity.device,
            inode: identity.inode
        )
        try JSONEncoder().encode(UpdateCandidateJournal(records: [owned])).write(
            to: root.appendingPathComponent(".transaction-candidates.json")
        )
        fault.arm()

        let interrupted = try await coordinator.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_200_004)
        )

        XCTAssertEqual(interrupted.disposition, .skippedAmbiguous)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        let pendingCandidates = try await coordinator.pendingCandidateRecords()
        XCTAssertTrue(pendingCandidates.isEmpty)
        XCTAssertEqual(try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        ).records().first?.state, .deleted)

        let retry = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [:])
        )
        let report = try await retry.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_200_005)
        )
        XCTAssertEqual(report.disposition, .recovered)
        XCTAssertTrue(try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        ).records().isEmpty)
    }

    func testStartupRetriesPreparedCanonicalLockOutcomeAfterRemovalCrash() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try UpdateArtifactStore(root: root)
        let lock = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        let fault = FinalizationFault()
        let finalizer = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true },
            observe: fault.observe
        )
        let finalization = try finalizer.prepare(
            kind: .retiredLock,
            parent: .updatesRoot,
            relativeName: ".transaction-lock",
            identity: try filesystemIdentity(at: lock),
            source: .canonicalLock(lockRelativeName: ".transaction-lock"),
            proof: proof()
        )
        fault.arm()
        XCTAssertThrowsError(try finalizer.finalize(recordID: finalization.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: lock.path))
        XCTAssertEqual(try finalizer.records().first?.state, .prepared)

        let current = UpdateProcessIdentity(pid: 824, startSeconds: 67, startMicroseconds: 68)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [:])
        )
        let report = try await coordinator.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_200_006)
        )
        XCTAssertEqual(report.disposition, .recovered)
        XCTAssertTrue(try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        ).records().isEmpty)
    }

    func testPreparedFinalizationRecursivelyDeletesOnlyPinnedEntryAndPersistsDeletedOutcome() throws {
        let root = try temporaryDirectory()
        let outside = try temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }

        let trash = root.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
        let component = UUID().uuidString
        let target = trash.appendingPathComponent(component, isDirectory: true)
        try FileManager.default.createDirectory(
            at: target.appendingPathComponent("nested", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data("payload".utf8).write(to: target.appendingPathComponent("nested/file"))
        let outsideFile = outside.appendingPathComponent("keep")
        try Data("outside".utf8).write(to: outsideFile)
        try FileManager.default.createSymbolicLink(
            at: target.appendingPathComponent("outside-link"),
            withDestinationURL: outside
        )

        let identity = try filesystemIdentity(at: target)
        let proof = UpdateActiveOperationProof(
            currentInstance: UpdateProcessIdentity(
                pid: 701,
                startSeconds: 11,
                startMicroseconds: 12
            ),
            checkedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let store = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        )
        let record = try store.prepare(
            kind: .artifactQuarantine,
            parent: .trash,
            relativeName: component,
            identity: identity,
            source: .manifestQuarantine(
                lockRelativeName: ".transaction-lock",
                recordKey: component
            ),
            proof: proof
        )

        XCTAssertEqual(try store.finalize(recordID: record.id), .deleted)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertEqual(try Data(contentsOf: outsideFile), Data("outside".utf8))
        XCTAssertEqual(try store.records().first?.state, .deleted)
    }

    func testCrashAfterRemovalRetriesPreparedMissingObjectWithoutGuessing() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let component = ".transaction-candidate-\(UUID().uuidString)"
        let target = root.appendingPathComponent(component, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        try Data("payload".utf8).write(to: target.appendingPathComponent("file"))
        let identity = try filesystemIdentity(at: target)
        let fault = FinalizationFault()
        let store = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true },
            observe: fault.observe
        )
        let record = try store.prepare(
            kind: .retiredLock,
            parent: .updatesRoot,
            relativeName: component,
            identity: identity,
            source: .manifestRetiredLock(
                lockRelativeName: ".transaction-lock",
                recordKey: component
            ),
            proof: proof()
        )
        fault.arm()

        XCTAssertThrowsError(try store.finalize(recordID: record.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertEqual(try store.records().first?.state, .prepared)

        let retry = try UpdatePersistentFinalizationStore(root: root, validateGate: { true })
        XCTAssertEqual(try retry.finalize(recordID: record.id), .deleted)
        XCTAssertEqual(try retry.records().first?.state, .deleted)
    }

    func testPreparedFinalizationRejectsTopLevelAndChildABAWithoutDeletingReplacement() throws {
        let topRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: topRoot) }
        let topName = ".transaction-candidate-\(UUID().uuidString)"
        let top = topRoot.appendingPathComponent(topName, isDirectory: true)
        try FileManager.default.createDirectory(at: top, withIntermediateDirectories: false)
        let topIdentity = try filesystemIdentity(at: top)
        let topReplacement = FinalizationReplacement(
            root: topRoot,
            relativePath: topName,
            replacementContents: "replacement"
        )
        let topStore = try UpdatePersistentFinalizationStore(
            root: topRoot,
            validateGate: { true },
            observe: topReplacement.observe
        )
        let topRecord = try topStore.prepare(
            kind: .ownedCandidate,
            parent: .updatesRoot,
            relativeName: topName,
            identity: topIdentity,
            source: .candidateJournalOwned(recordKey: topName),
            proof: proof()
        )
        topReplacement.arm(path: topName)
        XCTAssertThrowsError(try topStore.finalize(recordID: topRecord.id))
        XCTAssertEqual(
            try String(contentsOf: top.appendingPathComponent("replacement"), encoding: .utf8),
            "replacement"
        )

        let childRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: childRoot) }
        let childName = ".transaction-candidate-\(UUID().uuidString)"
        let childTarget = childRoot.appendingPathComponent(childName, isDirectory: true)
        try FileManager.default.createDirectory(at: childTarget, withIntermediateDirectories: false)
        try Data("old".utf8).write(to: childTarget.appendingPathComponent("child"))
        let childReplacement = FinalizationReplacement(
            root: childTarget,
            relativePath: "child",
            replacementContents: "replacement"
        )
        let childStore = try UpdatePersistentFinalizationStore(
            root: childRoot,
            validateGate: { true },
            observe: childReplacement.observe
        )
        let childRecord = try childStore.prepare(
            kind: .ownedCandidate,
            parent: .updatesRoot,
            relativeName: childName,
            identity: try filesystemIdentity(at: childTarget),
            source: .candidateJournalOwned(recordKey: childName),
            proof: proof()
        )
        childReplacement.arm(path: "child")
        XCTAssertThrowsError(try childStore.finalize(recordID: childRecord.id))
        XCTAssertEqual(
            try String(contentsOf: childTarget.appendingPathComponent("child"), encoding: .utf8),
            "replacement"
        )
    }

    func testFinalizerStopsBeforeNestedMutationWhenPinnedTopMovesOutsideRoot() throws {
        let root = try temporaryDirectory()
        let outside = try temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let name = ".transaction-candidate-\(UUID().uuidString)"
        let target = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(
            at: target.appendingPathComponent("one/two", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data("first".utf8).write(to: target.appendingPathComponent("first"))
        try Data("second".utf8).write(to: target.appendingPathComponent("one/second"))
        try Data("third".utf8).write(to: target.appendingPathComponent("one/two/third"))
        let outsideSentinel = outside.appendingPathComponent("sentinel")
        try Data("outside".utf8).write(to: outsideSentinel)
        let expectedTarget = try exactTreeSnapshot(target)
        let relocation = FinalizationTopRelocation(
            root: root,
            outside: outside,
            topName: name
        )
        let store = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true },
            observe: relocation.observe
        )
        let source = UpdateFinalizationSource.candidateJournalOwned(recordKey: name)
        let record = try store.prepare(
            kind: .ownedCandidate,
            parent: .updatesRoot,
            relativeName: name,
            identity: try filesystemIdentity(at: target),
            source: source,
            proof: proof()
        )
        relocation.arm()

        XCTAssertThrowsError(try store.finalize(recordID: record.id))

        let moved = outside.appendingPathComponent(name, isDirectory: true)
        XCTAssertTrue(relocation.didMove)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertEqual(try exactTreeSnapshot(moved), expectedTarget)
        XCTAssertEqual(try Data(contentsOf: outsideSentinel), Data("outside".utf8))
        let persisted = try XCTUnwrap(try store.records().first)
        XCTAssertEqual(persisted.state, .prepared)
        XCTAssertEqual(persisted.sources, [source])
    }

    func testFinalizerStopsBeforeChildMutationWhenPinnedNestedAncestorMovesOutside() throws {
        let root = try temporaryDirectory()
        let outside = try temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let name = ".transaction-candidate-\(UUID().uuidString)"
        let target = root.appendingPathComponent(name, isDirectory: true)
        let nested = target.appendingPathComponent("one", isDirectory: true)
        try FileManager.default.createDirectory(
            at: nested.appendingPathComponent("two", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data("second".utf8).write(to: nested.appendingPathComponent("second"))
        try Data("third".utf8).write(to: nested.appendingPathComponent("two/third"))
        let expectedSecond = try Data(contentsOf: nested.appendingPathComponent("second"))
        let expectedThird = try Data(contentsOf: nested.appendingPathComponent("two/third"))
        let relocation = FinalizationNestedRelocation(
            source: nested,
            destination: outside.appendingPathComponent("one", isDirectory: true),
            triggerPrefix: "one/"
        )
        let store = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true },
            observe: relocation.observe
        )
        let source = UpdateFinalizationSource.candidateJournalOwned(recordKey: name)
        let record = try store.prepare(
            kind: .ownedCandidate,
            parent: .updatesRoot,
            relativeName: name,
            identity: try filesystemIdentity(at: target),
            source: source,
            proof: proof()
        )
        relocation.arm()

        XCTAssertThrowsError(try store.finalize(recordID: record.id))

        let moved = outside.appendingPathComponent("one", isDirectory: true)
        XCTAssertTrue(relocation.didMove)
        XCTAssertEqual(
            try Data(contentsOf: moved.appendingPathComponent("second")),
            expectedSecond
        )
        XCTAssertEqual(
            try Data(contentsOf: moved.appendingPathComponent("two/third")),
            expectedThird
        )
        let persisted = try XCTUnwrap(try store.records().first)
        XCTAssertEqual(persisted.state, .prepared)
        XCTAssertEqual(persisted.sources, [source])
    }

    func testEveryNamespaceMutationRevalidatesGateRootAndTopParent() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let name = ".transaction-candidate-\(UUID().uuidString)"
        let target = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(
            at: target.appendingPathComponent("nested", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data("one".utf8).write(to: target.appendingPathComponent("one"))
        try Data("two".utf8).write(to: target.appendingPathComponent("nested/two"))
        let validations = LockedCounter()
        let store = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: {
                validations.increment()
                return true
            }
        )
        let record = try store.prepare(
            kind: .ownedCandidate,
            parent: .updatesRoot,
            relativeName: name,
            identity: try filesystemIdentity(at: target),
            source: .candidateJournalOwned(recordKey: name),
            proof: proof()
        )

        _ = try store.finalize(recordID: record.id)

        // Four removals (two files, nested directory, top directory), with a
        // validation immediately before and after every namespace mutation.
        XCTAssertGreaterThanOrEqual(validations.value, 8)
    }

    private func proof() -> UpdateActiveOperationProof {
        UpdateActiveOperationProof(
            currentInstance: UpdateProcessIdentity(
                pid: 702,
                startSeconds: 13,
                startMicroseconds: 14
            ),
            checkedAt: Date(timeIntervalSince1970: 1_700_000_001)
        )
    }

    private func assertUnknownFinalizationFieldRejected(
        source: UpdateFinalizationSource,
        location: FinalizationUnknownFieldLocation,
        label: String
    ) throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let targetName = ".transaction-candidate-\(UUID().uuidString)"
        let target = root.appendingPathComponent(targetName, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        try Data("payload".utf8).write(to: target.appendingPathComponent("payload"))
        let record = UpdateFinalizationRecord(
            id: UUID(),
            kind: .ownedCandidate,
            parent: .updatesRoot,
            relativeName: targetName,
            identity: try filesystemIdentity(at: target),
            sources: [source],
            proof: proof(),
            state: .prepared
        )
        let encoded = try JSONEncoder().encode(
            UpdateFinalizationJournal(records: [record])
        )
        guard var journal = try JSONSerialization.jsonObject(with: encoded)
                as? [String: Any],
              var records = journal["records"] as? [[String: Any]],
              var encodedRecord = records.first else {
            throw RecoveryFixtureError.unexpectedAcquisition
        }
        switch location {
        case .journal:
            journal["unknown"] = true
        case .record:
            encodedRecord["unknown"] = true
        case .identity:
            guard var identity = encodedRecord["identity"] as? [String: Any] else {
                throw RecoveryFixtureError.unexpectedAcquisition
            }
            identity["unknown"] = true
            encodedRecord["identity"] = identity
        case .proof:
            guard var proof = encodedRecord["proof"] as? [String: Any] else {
                throw RecoveryFixtureError.unexpectedAcquisition
            }
            proof["unknown"] = true
            encodedRecord["proof"] = proof
        case .currentInstance:
            guard var proof = encodedRecord["proof"] as? [String: Any],
                  var current = proof["currentInstance"] as? [String: Any] else {
                throw RecoveryFixtureError.unexpectedAcquisition
            }
            current["unknown"] = true
            proof["currentInstance"] = current
            encodedRecord["proof"] = proof
        case .sourcePayload:
            guard var encodedSources = encodedRecord["sources"] as? [[String: Any]],
                  var encodedSource = encodedSources.first,
                  encodedSource.count == 1,
                  let caseName = encodedSource.keys.first,
                  var payload = encodedSource[caseName] as? [String: Any] else {
                throw RecoveryFixtureError.unexpectedAcquisition
            }
            payload["unknown"] = true
            encodedSource[caseName] = payload
            encodedSources[0] = encodedSource
            encodedRecord["sources"] = encodedSources
        }
        if location != .journal {
            records[0] = encodedRecord
            journal["records"] = records
        }
        let mutated = try JSONSerialization.data(withJSONObject: journal, options: [.sortedKeys])
        let journalURL = root.appendingPathComponent(".update-finalization.json")
        try mutated.write(to: journalURL)
        let before = try exactTreeSnapshot(root)
        let store = try UpdatePersistentFinalizationStore(root: root, validateGate: { true })

        XCTAssertThrowsError(try store.records(), label) { error in
            guard case UpdatePersistentFinalizationError.malformedJournal = error else {
                return XCTFail("\(label): unexpected error \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: journalURL), mutated, label)
        XCTAssertEqual(try exactTreeSnapshot(root), before, label)
    }

    private func makeTransaction(
        root: URL,
        owner: UpdateProcessIdentity,
        phase: UpdateTransactionPhase,
        version: String = "2.0.0"
    ) async throws -> (store: UpdateArtifactStore, artifact: URL) {
        let checker = RecoveryProcessChecker(statuses: [owner.pid: .live(owner)])
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: checker
        )
        guard case .new(let lease) = try await coordinator.acquire(
            version: version,
            sha: "abc"
        ) else {
            throw RecoveryFixtureError.unexpectedAcquisition
        }
        let store = try UpdateArtifactStore(root: root)
        let artifact = try store.allocate(transactionID: await lease.transactionID)
        _ = try await lease.registerOwnedArtifacts([artifact], using: store)
        try Data("payload".utf8).write(to: artifact.appendingPathComponent("payload"))
        if phase == .finished {
            try await lease.finish()
        } else if phase != .downloading {
            try await lease.transition(to: phase)
        }
        return (store, artifact)
    }

    private func exactTreeSnapshot(_ root: URL) throws -> [String: Data] {
        var snapshot: [String: Data] = [:]
        let rootPath = root.path
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else { return snapshot }
        for case let url as URL in enumerator {
            let relative = String(url.path.dropFirst(rootPath.count + 1))
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                snapshot[relative] = Data(
                    try FileManager.default.destinationOfSymbolicLink(atPath: url.path).utf8
                )
                enumerator.skipDescendants()
            } else if values.isDirectory == true {
                snapshot[relative] = Data("directory".utf8)
            } else {
                snapshot[relative] = try Data(contentsOf: url)
            }
        }
        return snapshot
    }

    private func filesystemIdentity(at url: URL) throws -> UpdateFilesystemIdentity {
        var info = stat()
        guard url.path.withCString({ Darwin.lstat($0, &info) }) == 0 else {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        return UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino)
        )
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-update-recovery-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url.resolvingSymlinksInPath().standardizedFileURL
    }
}

private enum RecoveryFixtureError: Error {
    case unexpectedAcquisition
}

private enum FinalizationUnknownFieldLocation: CustomStringConvertible {
    case journal
    case record
    case identity
    case proof
    case currentInstance
    case sourcePayload

    var description: String {
        switch self {
        case .journal: "journal"
        case .record: "record"
        case .identity: "identity"
        case .proof: "proof"
        case .currentInstance: "currentInstance"
        case .sourcePayload: "sourcePayload"
        }
    }
}

private final class RecoveryProcessChecker: UpdateProcessIdentityChecking, @unchecked Sendable {
    private let statuses: [Int32: UpdateProcessStatus]

    init(statuses: [Int32: UpdateProcessStatus]) { self.statuses = statuses }
    func status(for pid: Int32) -> UpdateProcessStatus { statuses[pid] ?? .unknown }
}

private struct RecoveryInstanceChecker: UpdateInstanceChecking {
    let status: UpdateInstanceStatus
    func status(current: UpdateProcessIdentity) -> UpdateInstanceStatus { status }
}

private struct InjectedFinalizationCrash: Error {}

private final class FinalizationFault: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false

    func arm() {
        lock.withLock { armed = true }
    }

    var observe: @Sendable (UpdateFinalizationEvent) throws -> Void {
        { [self] event in
            guard event == .afterObjectRemovalBeforeOutcome else { return }
            let shouldThrow = lock.withLock { () -> Bool in
                guard armed else { return false }
                armed = false
                return true
            }
            if shouldThrow { throw InjectedFinalizationCrash() }
        }
    }
}

private final class FinalizationReplacement: @unchecked Sendable {
    private let lock = NSLock()
    private let root: URL
    private let replacementContents: String
    private var armedPath: String?

    init(root: URL, relativePath: String, replacementContents: String) {
        self.root = root
        self.replacementContents = replacementContents
        self.armedPath = nil
    }

    func arm(path: String) {
        lock.withLock { armedPath = path }
    }

    var observe: @Sendable (UpdateFinalizationEvent) throws -> Void {
        { [self] event in
            guard case .beforeEntryMutation(let relativePath) = event else { return }
            let shouldReplace = lock.withLock { () -> Bool in
                guard armedPath == relativePath else { return false }
                armedPath = nil
                return true
            }
            guard shouldReplace else { return }
            let url = root.appendingPathComponent(relativePath)
            try FileManager.default.removeItem(at: url)
            if root.lastPathComponent.hasPrefix(".transaction-candidate-") {
                try Data(replacementContents.utf8).write(to: url)
            } else {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                try Data(replacementContents.utf8).write(
                    to: url.appendingPathComponent("replacement")
                )
            }
        }
    }
}

private final class FinalizationTopRelocation: @unchecked Sendable {
    private let lock = NSLock()
    private let root: URL
    private let outside: URL
    private let topName: String
    private var armed = false
    private var moved = false

    init(root: URL, outside: URL, topName: String) {
        self.root = root
        self.outside = outside
        self.topName = topName
    }

    func arm() { lock.withLock { armed = true } }
    var didMove: Bool { lock.withLock { moved } }

    var observe: @Sendable (UpdateFinalizationEvent) throws -> Void {
        { [self] event in
            guard case .beforeEntryMutation(let relativePath) = event,
                  relativePath != topName else { return }
            let shouldMove = lock.withLock { () -> Bool in
                guard armed, !moved else { return false }
                moved = true
                return true
            }
            guard shouldMove else { return }
            try FileManager.default.moveItem(
                at: root.appendingPathComponent(topName, isDirectory: true),
                to: outside.appendingPathComponent(topName, isDirectory: true)
            )
        }
    }
}

private final class FinalizationNestedRelocation: @unchecked Sendable {
    private let lock = NSLock()
    private let source: URL
    private let destination: URL
    private let triggerPrefix: String
    private var armed = false
    private var moved = false

    init(source: URL, destination: URL, triggerPrefix: String) {
        self.source = source
        self.destination = destination
        self.triggerPrefix = triggerPrefix
    }

    func arm() { lock.withLock { armed = true } }
    var didMove: Bool { lock.withLock { moved } }

    var observe: @Sendable (UpdateFinalizationEvent) throws -> Void {
        { [self] event in
            guard case .beforeEntryMutation(let relativePath) = event,
                  relativePath.hasPrefix(triggerPrefix) else { return }
            let shouldMove = lock.withLock { () -> Bool in
                guard armed, !moved else { return false }
                moved = true
                return true
            }
            guard shouldMove else { return }
            try FileManager.default.moveItem(at: source, to: destination)
        }
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

private struct InjectedLegacySweepCrash: Error {}

private final class LegacySweepFault: @unchecked Sendable {
    enum Stage: CaseIterable {
        case intentPersisted
        case renameBeforeMoved
        case deleteBeforeSourceRemoval
        case recordsClearedBeforeMarker
    }

    private let lock = NSLock()
    private let stage: Stage
    private var fired = false

    init(stage: Stage) { self.stage = stage }

    var observe: @Sendable (LegacyUpdateSweepEvent) throws -> Void {
        { [self] event in
            let matches: Bool
            switch (stage, event) {
            case (.intentPersisted, .intentPersisted),
                 (.renameBeforeMoved, .renameCompletedBeforeMovedPublication),
                 (.deleteBeforeSourceRemoval, .deleteCompletedBeforeSourceRemoval),
                 (.recordsClearedBeforeMarker, .recordsClearedBeforeMarker):
                matches = true
            default:
                matches = false
            }
            guard matches else { return }
            let shouldThrow = lock.withLock { () -> Bool in
                guard !fired else { return false }
                fired = true
                return true
            }
            if shouldThrow { throw InjectedLegacySweepCrash() }
        }
    }
}

private final class FinalizationJournalABA: @unchecked Sendable {
    private let lock = NSLock()
    private let root: URL
    private var replaced = false

    init(root: URL) { self.root = root }

    var didReplace: Bool { lock.withLock { replaced } }

    var observe: @Sendable (UpdateFinalizationEvent) throws -> Void {
        { [self] event in
            guard event == .journalFileSynced else { return }
            let shouldReplace = lock.withLock { () -> Bool in
                guard !replaced else { return false }
                replaced = true
                return true
            }
            guard shouldReplace else { return }
            let fixed = root.appendingPathComponent(".update-finalization.json")
            try JSONEncoder().encode(UpdateFinalizationJournal(records: [])).write(to: fixed)
        }
    }
}

private final class CandidateSourceCompactionABA: @unchecked Sendable {
    private let lock = NSLock()
    private let root: URL
    private var armed = false
    private var replaced = false

    init(root: URL) { self.root = root }
    func arm() { lock.withLock { armed = true } }
    var didReplace: Bool { lock.withLock { replaced } }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            guard case .candidateJournalFileSynced = event else { return }
            let shouldReplace = lock.withLock { () -> Bool in
                guard armed, !replaced else { return false }
                replaced = true
                return true
            }
            guard shouldReplace else { return }
            let journal = root.appendingPathComponent(".transaction-candidates.json")
            let data = try Data(contentsOf: journal)
            try data.write(to: journal, options: .atomic)
        }
    }
}

private struct InjectedCandidateSourceOutcomeCrash: Error {}

private final class CandidateSourceOutcomeCrash: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false

    func arm() { lock.withLock { armed = true } }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            guard case .candidateJournalRootSynced = event else { return }
            let shouldThrow = lock.withLock { () -> Bool in
                guard armed else { return false }
                armed = false
                return true
            }
            if shouldThrow { throw InjectedCandidateSourceOutcomeCrash() }
        }
    }
}
