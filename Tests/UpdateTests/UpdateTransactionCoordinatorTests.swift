import Darwin
import Foundation
import XCTest
@testable import Nusto

final class UpdateTransactionCoordinatorTests: XCTestCase {
    func testCandidateJournalBackwardCompatibilityAndStrictLockRetirementRecord() throws {
        let legacy = Data("{\"records\":[]}".utf8)
        let decoded = try JSONDecoder().decode(UpdateCandidateJournal.self, from: legacy)
        XCTAssertEqual(decoded.records, [])
        XCTAssertEqual(decoded.lockRetirementRecords, [])

        let transactionID = UUID()
        let token = UUID()
        let destination = ".transaction-retired-\(UUID().uuidString)"
        let record = try UpdateLockRetirementRecord(
            destinationRelativeName: destination,
            device: 12,
            inode: 34,
            transactionID: transactionID,
            token: token
        )
        let roundTrip = try JSONDecoder().decode(
            UpdateCandidateJournal.self,
            from: JSONEncoder().encode(UpdateCandidateJournal(
                records: [],
                lockRetirementRecords: [record]
            ))
        )
        XCTAssertEqual(roundTrip.lockRetirementRecords, [record])
        XCTAssertThrowsError(try UpdateLockRetirementRecord(
            destinationRelativeName: "../escape",
            device: 12,
            inode: 34,
            transactionID: transactionID,
            token: token
        ))
    }

    func testInstallingLockRetirementPublishesExactJournalBeforeWholeLockRename() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await makeRetirementFixture(root: root)

        let retiredURL = try await fixture.coordinator.retireInstallingLock(
            transactionID: fixture.transactionID,
            token: fixture.token,
            helperPID: fixture.helper.pid
        )

        XCTAssertEqual(retiredURL.lastPathComponent, fixture.destination)
        XCTAssertFalse(FileManager.default.fileExists(atPath: canonicalLock(in: root).path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: retiredURL.appendingPathComponent("manifest.json").path
        ))
        let records = try await fixture.coordinator.pendingLockRetirementRecords()
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records[0].destinationRelativeName, fixture.destination)
        XCTAssertEqual(records[0].transactionID, fixture.transactionID)
        XCTAssertEqual(records[0].token, fixture.token)

        let nextOwner = UpdateProcessIdentity(pid: 503, startSeconds: 7, startMicroseconds: 8)
        let next = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: nextOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [:])
        )
        guard case .new = try await next.acquire(version: "3.0.0", sha: "def") else {
            return XCTFail("retired canonical lock must not permanently block acquisition")
        }
    }

    func testInstallingLockRetirementFaultBeforeRenameKeepsCanonicalCompleteAndRetries() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fault = LockRetirementFault(stage: .beforeRename)
        let fixture = try await makeRetirementFixture(root: root, observe: fault.observe)
        fault.arm()

        await XCTAssertThrowsErrorAsync {
            _ = try await fixture.coordinator.retireInstallingLock(
                transactionID: fixture.transactionID,
                token: fixture.token,
                helperPID: fixture.helper.pid
            )
        }

        XCTAssertTrue(FileManager.default.fileExists(
            atPath: canonicalLock(in: root).appendingPathComponent("manifest.json").path
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(fixture.destination).path
        ))
        let records = try await fixture.coordinator.pendingLockRetirementRecords()
        XCTAssertEqual(records.count, 1)

        let retry = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: fixture.owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [
                fixture.helper.pid: .live(fixture.helper),
            ])
        )
        _ = try await retry.retireInstallingLock(
            transactionID: fixture.transactionID,
            token: fixture.token,
            helperPID: fixture.helper.pid
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: canonicalLock(in: root).path))
    }

    func testInstallingLockRetirementFaultAfterRenameKeepsExactRecordAndRetries() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fault = LockRetirementFault(stage: .afterRename)
        let fixture = try await makeRetirementFixture(root: root, observe: fault.observe)
        fault.arm()

        await XCTAssertThrowsErrorAsync {
            _ = try await fixture.coordinator.retireInstallingLock(
                transactionID: fixture.transactionID,
                token: fixture.token,
                helperPID: fixture.helper.pid
            )
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: canonicalLock(in: root).path))
        let retiredURL = root.appendingPathComponent(fixture.destination, isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: retiredURL.appendingPathComponent("manifest.json").path
        ))
        let records = try await fixture.coordinator.pendingLockRetirementRecords()
        XCTAssertEqual(records.count, 1)

        let retry = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: fixture.owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [
                fixture.helper.pid: .live(fixture.helper),
            ])
        )
        let retriedURL = try await retry.retireInstallingLock(
            transactionID: fixture.transactionID,
            token: fixture.token,
            helperPID: fixture.helper.pid
        )
        XCTAssertEqual(retriedURL, retiredURL)
    }

    func testInstallingLockRetirementDoesNotTreatCanonicalSymlinkAsMissing() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fault = LockRetirementFault(stage: .afterRename)
        let fixture = try await makeRetirementFixture(root: root, observe: fault.observe)
        fault.arm()

        await XCTAssertThrowsErrorAsync {
            _ = try await fixture.coordinator.retireInstallingLock(
                transactionID: fixture.transactionID,
                token: fixture.token,
                helperPID: fixture.helper.pid
            )
        }

        let retiredURL = root.appendingPathComponent(fixture.destination, isDirectory: true)
        try FileManager.default.createSymbolicLink(
            at: canonicalLock(in: root),
            withDestinationURL: retiredURL
        )
        let retry = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: fixture.owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [
                fixture.helper.pid: .live(fixture.helper),
            ])
        )

        await XCTAssertThrowsErrorAsync {
            _ = try await retry.retireInstallingLock(
                transactionID: fixture.transactionID,
                token: fixture.token,
                helperPID: fixture.helper.pid
            )
        }
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(
                atPath: canonicalLock(in: root).path
            ),
            retiredURL.path
        )
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: retiredURL.appendingPathComponent("manifest.json").path
        ))
    }

    func testInstallingLockRetirementRejectsPersistedCarriedQuarantineDecision() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await makeRetirementFixture(root: root)
        var manifest = try loadManifest(from: root)
        manifest.quarantineRecords.insert(try UpdateArtifactQuarantineRecord(
            originalRelativeName: UUID().uuidString,
            quarantineRelativeName: UUID().uuidString,
            device: 91,
            inode: 92
        ), at: 0)
        for persistedDecision in [true, false] {
            manifest.hasCarriedQuarantineRecords = persistedDecision
            try JSONEncoder().encode(manifest).write(
                to: canonicalLock(in: root).appendingPathComponent("manifest.json")
            )
            await XCTAssertThrowsErrorAsync {
                _ = try await fixture.coordinator.retireInstallingLock(
                    transactionID: fixture.transactionID,
                    token: fixture.token,
                    helperPID: fixture.helper.pid
                )
            }
        }

        XCTAssertTrue(FileManager.default.fileExists(
            atPath: canonicalLock(in: root).appendingPathComponent("manifest.json").path
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(fixture.destination).path
        ))
        let pending = try await fixture.coordinator.pendingLockRetirementRecords()
        XCTAssertEqual(pending, [])
    }

    func testReadyScriptCleanupRejectsManifestMutationBeforeUnlink() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let injection = ReadyScriptCleanupManifestMutation(
            root: root,
            stage: .beforeUnlink
        )
        let fixture = try await makeReadyScriptCleanupFixture(
            root: root,
            observe: injection.observe
        )

        await XCTAssertThrowsErrorAsync {
            try await fixture.lease.removeInstallerScriptIfStillReady(
                identity: fixture.scriptIdentity
            )
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.scriptURL.path))
    }

    func testReadyScriptCleanupDetectsManifestMutationAfterUnlink() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let injection = ReadyScriptCleanupManifestMutation(
            root: root,
            stage: .afterUnlink
        )
        let fixture = try await makeReadyScriptCleanupFixture(
            root: root,
            observe: injection.observe
        )

        await XCTAssertThrowsErrorAsync {
            try await fixture.lease.removeInstallerScriptIfStillReady(
                identity: fixture.scriptIdentity
            )
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.scriptURL.path))
    }

    private func makeRetirementFixture(
        root: URL,
        observe: @escaping @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void = { _ in }
    ) async throws -> LockRetirementFixture {
        let owner = UpdateProcessIdentity(pid: 501, startSeconds: 1, startMicroseconds: 2)
        let helper = UpdateProcessIdentity(pid: 502, startSeconds: 3, startMicroseconds: 4)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [
                owner.pid: .live(owner),
                helper.pid: .live(helper),
            ]),
            observe: observe
        )
        guard case .new(let lease) = try await coordinator.acquire(version: "2.0.0", sha: "abc") else {
            throw InjectedCoordinatorFailure()
        }
        let store = try UpdateArtifactStore(root: root)
        let transactionRoot = try store.allocate(transactionID: await lease.transactionID)
        let registered = try await lease.registerOwnedArtifacts([transactionRoot], using: store)
        let record = try XCTUnwrap(registered.first)
        try await lease.transition(to: .ready)
        let context = try await lease.readyInstallContext()
        let transactionID = await lease.transactionID
        let token = UUID()
        let destination = ".transaction-retired-\(UUID().uuidString)"
        try await lease.handoffForInstall(
            to: helper,
            token: token,
            transactionRootIdentity: UpdateFilesystemIdentity(
                device: record.device,
                inode: record.inode
            ),
            stagingRootIdentity: UpdateFilesystemIdentity(device: 10, inode: 11),
            stagedAppIdentity: UpdateFilesystemIdentity(device: 12, inode: 13),
            installerScriptIdentity: UpdateFilesystemIdentity(device: 14, inode: 15),
            updatesRootIdentity: coordinator.rootIdentity,
            canonicalLockIdentity: context.canonicalLockIdentity,
            lockRetirementDestination: destination
        )
        return LockRetirementFixture(
            coordinator: coordinator,
            owner: owner,
            helper: helper,
            transactionID: transactionID,
            token: token,
            destination: destination
        )
    }

    private func makeReadyScriptCleanupFixture(
        root: URL,
        observe: @escaping @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void
    ) async throws -> ReadyScriptCleanupFixture {
        let owner = UpdateProcessIdentity(pid: 504, startSeconds: 9, startMicroseconds: 10)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [
                owner.pid: .live(owner),
            ]),
            observe: observe
        )
        guard case .new(let lease) = try await coordinator.acquire(
            version: "2.0.0",
            sha: "abc"
        ) else {
            throw InjectedCoordinatorFailure()
        }
        let store = try UpdateArtifactStore(root: root)
        let transactionRoot = try store.allocate(transactionID: await lease.transactionID)
        let scriptURL = transactionRoot.appendingPathComponent("install.zsh")
        XCTAssertTrue(FileManager.default.createFile(
            atPath: scriptURL.path,
            contents: Data("#!/bin/zsh\n".utf8)
        ))
        _ = try await lease.registerOwnedArtifacts([transactionRoot], using: store)
        try await lease.transition(to: .ready)
        let identity = try fileIdentity(scriptURL)
        return ReadyScriptCleanupFixture(
            coordinator: coordinator,
            lease: lease,
            scriptURL: scriptURL,
            scriptIdentity: UpdateFilesystemIdentity(
                device: identity.device,
                inode: identity.inode
            )
        )
    }

    func testPersistentGateFileCanBeReacquiredAfterPreviousCoordinatorReleasesIt() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = root.appendingPathComponent(".transaction-gate")
        XCTAssertTrue(FileManager.default.createFile(atPath: gate.path, contents: Data()))
        let owner = UpdateProcessIdentity(pid: 100, startSeconds: 1, startMicroseconds: 1)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [100: .live(owner)])
        )

        guard case .new = try await coordinator.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("an unlocked persistent gate must be reusable after a crash or close")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: gate.path))
    }

    func testSymlinkOrDirectoryGateFailsSafe() throws {
        for kind in ["symlink", "directory"] {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let gate = root.appendingPathComponent(".transaction-gate")
            if kind == "symlink" {
                try FileManager.default.createSymbolicLink(at: gate, withDestinationURL: root)
            } else {
                try FileManager.default.createDirectory(at: gate, withIntermediateDirectories: false)
            }
            let owner = UpdateProcessIdentity(pid: 99, startSeconds: 1, startMicroseconds: 1)

            XCTAssertThrowsError(try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: owner,
                identityChecker: StubUpdateProcessIdentityChecker(statuses: [:])
            ))
        }
    }

    func testFreshAcquisitionPublishesCompleteCanonicalManifest() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = UpdateProcessIdentity(pid: 101, startSeconds: 1, startMicroseconds: 2)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [101: .live(owner)])
        )

        guard case .new(let lease) = try await coordinator.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected a fresh lease")
        }

        let manifest = try loadManifest(from: root)
        let transactionID = await lease.transactionID
        XCTAssertEqual(manifest.transactionID, transactionID)
        XCTAssertEqual(manifest.owner, owner)
        XCTAssertEqual(manifest.phase, .downloading)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: canonicalLock(in: root).appendingPathComponent("manifest.json.tmp").path
        ))
    }

    func testSuccessfulFreshAndTakeoverCloseCandidateDescriptors() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let closed = ClosedCandidateDescriptors()
        let staleOwner = UpdateProcessIdentity(pid: 130, startSeconds: 59, startMicroseconds: 60)
        let first = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: staleOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [130: .live(staleOwner)]),
            observe: closed.observe
        )
        _ = try await first.acquire(version: "2.0.0", sha: "abc")
        let newOwner = UpdateProcessIdentity(pid: 131, startSeconds: 61, startMicroseconds: 62)
        let second = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: newOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [130: .absent]),
            observe: closed.observe
        )
        _ = try await second.acquire(version: "2.1.0", sha: "def")

        XCTAssertEqual(closed.results, [true, true])
    }

    func testExactLiveOwnerIsBusy() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = UpdateProcessIdentity(pid: 102, startSeconds: 3, startMicroseconds: 4)
        let checker = StubUpdateProcessIdentityChecker(statuses: [102: .live(owner)])
        let first = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: checker
        )
        _ = try await first.acquire(version: "2.0.0", sha: "abc")
        let second = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: UpdateProcessIdentity(pid: 103, startSeconds: 5, startMicroseconds: 6),
            identityChecker: checker
        )

        guard case .busy = try await second.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("exact live owner must remain authoritative")
        }
    }

    func testDeadInProgressOwnerIsReclaimed() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let deadOwner = UpdateProcessIdentity(pid: 104, startSeconds: 7, startMicroseconds: 8)
        let first = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: deadOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [104: .live(deadOwner)])
        )
        _ = try await first.acquire(version: "2.0.0", sha: "abc")
        let newOwner = UpdateProcessIdentity(pid: 105, startSeconds: 9, startMicroseconds: 10)
        let second = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: newOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [104: .absent])
        )

        guard case .reclaimStale(let lease, let stale, let quarantinedLock) = try await second.acquire(
            version: "2.1.0",
            sha: "def"
        ) else {
            return XCTFail("dead in-progress owner should be reclaimed")
        }
        XCTAssertEqual(stale.owner, deadOwner)
        let transactionID = await lease.transactionID
        let replacement = try loadManifest(from: root)
        XCTAssertEqual(replacement.transactionID, transactionID)
        XCTAssertTrue(FileManager.default.fileExists(atPath: quarantinedLock.path))
        let retired = try XCTUnwrap(replacement.retiredLockRecords.last)
        XCTAssertEqual(retired.relativeName, quarantinedLock.lastPathComponent)
        XCTAssertEqual(try fileIdentity(quarantinedLock), FileIdentity(record: retired))
    }

    func testManifestFileAndDirectorySyncPrecedeFirstQuarantineCallback() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let events = LockedCoordinatorEvents()
        let owner = UpdateProcessIdentity(pid: 106, startSeconds: 11, startMicroseconds: 12)
        let store = try UpdateArtifactStore(root: root, systemCalls: events.artifactStoreSystemCalls())
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [106: .live(owner)]),
            observe: events.observe
        )
        guard case .new(let lease) = try await coordinator.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected a fresh lease")
        }
        let artifact = try store.allocate(transactionID: await lease.transactionID)

        _ = try await lease.quarantineOwnedArtifacts([artifact], using: store)

        XCTAssertEqual(events.snapshot.suffix(3), [
            .manifestFileSynced,
            .manifestDirectorySynced,
            .beforeArtifactRename
        ])
    }

    func testRegistrationPersistsOwnershipWithoutMovingThenQuarantinesRegisteredArtifact() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let events = LockedCoordinatorEvents()
        let owner = UpdateProcessIdentity(pid: 134, startSeconds: 67, startMicroseconds: 68)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [134: .live(owner)]),
            observe: events.observe
        )
        guard case .new(let lease) = try await coordinator.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected lease")
        }
        let store = try UpdateArtifactStore(root: root)
        let artifact = try store.allocate(transactionID: await lease.transactionID)

        let records = try await lease.registerOwnedArtifacts([artifact], using: store)

        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(try loadManifest(from: root).quarantineRecords, records)
        XCTAssertTrue(FileManager.default.fileExists(atPath: artifact.path))
        XCTAssertEqual(events.snapshot.suffix(2), [.manifestFileSynced, .manifestDirectorySynced])
        let quarantineResult = try await lease.quarantineRegisteredArtifacts(using: store)
        XCTAssertEqual(quarantineResult, .quarantined(records))
        guard case .quarantine = try store.locatePersistedArtifact(try XCTUnwrap(records.first)) else {
            return XCTFail("registered commit must use the persisted destination")
        }
    }

    func testTakeoverPreservesInheritedRecordsAndAppendsNewRegistration() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staleOwner = UpdateProcessIdentity(pid: 135, startSeconds: 69, startMicroseconds: 70)
        let first = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: staleOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [135: .live(staleOwner)])
        )
        guard case .new(let firstLease) = try await first.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected lease")
        }
        let store = try UpdateArtifactStore(root: root)
        let inheritedArtifact = try store.allocate(transactionID: await firstLease.transactionID)
        let inherited = try await firstLease.registerOwnedArtifacts([inheritedArtifact], using: store)
        let newOwner = UpdateProcessIdentity(pid: 136, startSeconds: 71, startMicroseconds: 72)
        let second = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: newOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [135: .absent])
        )
        guard case .reclaimStale(let secondLease, _, _) = try await second.acquire(
            version: "2.1.0",
            sha: "def"
        ) else {
            return XCTFail("expected takeover")
        }
        let newArtifact = try store.allocate(transactionID: UUID())
        let added = try await secondLease.registerOwnedArtifacts([newArtifact], using: store)

        XCTAssertEqual(try loadManifest(from: root).quarantineRecords, inherited + added)
        XCTAssertTrue(FileManager.default.fileExists(atPath: inheritedArtifact.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: newArtifact.path))
    }

    func testRepeatedRegistrationIsIdempotentAndConflictingRecordsFailSafe() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = UpdateProcessIdentity(pid: 137, startSeconds: 73, startMicroseconds: 74)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [137: .live(owner)])
        )
        guard case .new(let lease) = try await coordinator.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected lease")
        }
        let store = try UpdateArtifactStore(root: root)
        let artifact = try store.allocate(transactionID: await lease.transactionID)
        let first = try await lease.registerOwnedArtifacts([artifact], using: store)
        let repeated = try await lease.registerOwnedArtifacts([artifact], using: store)
        XCTAssertEqual(repeated, first)
        XCTAssertEqual(try loadManifest(from: root).quarantineRecords, first)

        var manifest = try loadManifest(from: root)
        let record = try XCTUnwrap(first.first)
        manifest.quarantineRecords.append(try UpdateArtifactQuarantineRecord(
            originalRelativeName: record.originalRelativeName,
            quarantineRelativeName: UUID().uuidString,
            device: record.device,
            inode: record.inode
        ))
        try JSONEncoder().encode(manifest).write(
            to: canonicalLock(in: root).appendingPathComponent("manifest.json")
        )

        await XCTAssertThrowsErrorAsync {
            _ = try await lease.quarantineRegisteredArtifacts(using: store)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: artifact.path))
    }

    func testStaleTakeoverCarriesForwardPersistedQuarantineRecords() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staleOwner = UpdateProcessIdentity(pid: 107, startSeconds: 13, startMicroseconds: 14)
        let first = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: staleOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [107: .live(staleOwner)])
        )
        guard case .new(let staleLease) = try await first.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected initial lease")
        }
        let store = try UpdateArtifactStore(root: root)
        let artifact = try store.allocate(transactionID: await staleLease.transactionID)
        guard case .quarantined(let expectedRecords) = try await staleLease.quarantineOwnedArtifacts(
            [artifact],
            using: store
        ) else {
            return XCTFail("expected quarantine records")
        }
        let newOwner = UpdateProcessIdentity(pid: 108, startSeconds: 15, startMicroseconds: 16)
        let second = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: newOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [107: .absent])
        )

        guard case .reclaimStale = try await second.acquire(version: "2.1.0", sha: "def") else {
            return XCTFail("expected stale takeover")
        }
        XCTAssertEqual(try loadManifest(from: root).quarantineRecords, expectedRecords)
    }

    func testCandidateFailureBeforePublicationLeavesNoCanonicalLock() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = UpdateProcessIdentity(pid: 109, startSeconds: 17, startMicroseconds: 18)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [109: .live(owner)]),
            observe: { event in
                if case .beforeCandidatePublication = event { throw InjectedCoordinatorFailure() }
            }
        )

        do {
            _ = try await coordinator.acquire(version: "2.0.0", sha: "abc")
            XCTFail("expected injected publication failure")
        } catch is InjectedCoordinatorFailure {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: canonicalLock(in: root).path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).contains {
            $0.hasPrefix(".transaction-candidate-")
        })
        let records = try await coordinator.pendingCandidateRecords()
        let record = try XCTUnwrap(records.first)
        let candidate = root.appendingPathComponent(record.candidateRelativeName)
        XCTAssertEqual(record.state, .owned)
        XCTAssertEqual(
            try fileIdentity(candidate),
            FileIdentity(device: try XCTUnwrap(record.device), inode: try XCTUnwrap(record.inode))
        )
    }

    func testLostFreshPublicationRetainsUnpublishedCandidateWithoutDeleting() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let injection = CandidateReplacementInjection(root: root)
        let owner = UpdateProcessIdentity(pid: 110, startSeconds: 19, startMicroseconds: 20)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [110: .live(owner)]),
            observe: injection.observe
        )

        guard case .busy = try await coordinator.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("injected canonical lock should make exclusive publication lose")
        }
        let replacement = try XCTUnwrap(injection.replacementURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: replacement.path))
        let records = try await coordinator.pendingCandidateRecords()
        let record = try XCTUnwrap(records.first)
        XCTAssertEqual(record.candidateRelativeName, replacement.lastPathComponent)
        XCTAssertEqual(
            try fileIdentity(replacement),
            FileIdentity(device: try XCTUnwrap(record.device), inode: try XCTUnwrap(record.inode))
        )
    }

    func testFinishPublishesTerminalStateAndAllowsJournaledReacquire() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let events = LockedCoordinatorEvents()
        let owner = UpdateProcessIdentity(pid: 111, startSeconds: 21, startMicroseconds: 22)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [111: .live(owner)]),
            observe: events.observe
        )
        guard case .new(let lease) = try await coordinator.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected lease")
        }

        try await lease.finish()
        XCTAssertEqual(try loadManifest(from: root).phase, .finished)
        await XCTAssertThrowsErrorAsync { try await lease.transition(to: .verifying) }
        XCTAssertEqual(events.snapshot.suffix(2), [
            .manifestFileSynced,
            .manifestDirectorySynced,
        ])
        XCTAssertTrue(FileManager.default.fileExists(atPath: canonicalLock(in: root).path))
        let newOwner = UpdateProcessIdentity(pid: 139, startSeconds: 77, startMicroseconds: 78)
        let restarted = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: newOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [111: .live(owner)])
        )
        guard case .reclaimStale(_, let finished, let retiredURL) = try await restarted.acquire(
            version: "2.1.0",
            sha: "def"
        ) else {
            return XCTFail("finished state must be reclaimable even while its former owner is live")
        }
        XCTAssertEqual(finished.phase, .finished)
        let record = try XCTUnwrap(try loadManifest(from: root).retiredLockRecords.last)
        XCTAssertEqual(retiredURL.lastPathComponent, record.relativeName)
        XCTAssertEqual(try fileIdentity(retiredURL), FileIdentity(record: record))
    }

    func testCrashAfterSwapLeavesDurableRetiredLockJournalAndCarriesItForward() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staleOwner = UpdateProcessIdentity(pid: 140, startSeconds: 79, startMicroseconds: 80)
        let seed = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: staleOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [140: .live(staleOwner)])
        )
        _ = try await seed.acquire(version: "2.0.0", sha: "abc")
        let interruptedOwner = UpdateProcessIdentity(pid: 141, startSeconds: 81, startMicroseconds: 82)
        let interrupted = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: interruptedOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [140: .absent]),
            observe: { event in
                if case .afterCanonicalSwap = event { throw InjectedCoordinatorFailure() }
            }
        )

        do {
            _ = try await interrupted.acquire(version: "2.1.0", sha: "def")
            XCTFail("expected simulated crash after swap")
        } catch is InjectedCoordinatorFailure {}
        let interruptedManifest = try loadManifest(from: root)
        let firstRecord = try XCTUnwrap(interruptedManifest.retiredLockRecords.last)
        let firstRetiredURL = root.appendingPathComponent(firstRecord.relativeName)
        XCTAssertEqual(try fileIdentity(firstRetiredURL), FileIdentity(record: firstRecord))

        let finalOwner = UpdateProcessIdentity(pid: 142, startSeconds: 83, startMicroseconds: 84)
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: finalOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [141: .absent])
        )
        guard case .reclaimStale = try await recovery.acquire(version: "2.2.0", sha: "ghi") else {
            return XCTFail("interrupted takeover must itself be reclaimable")
        }
        let carried = try loadManifest(from: root).retiredLockRecords
        XCTAssertEqual(carried.first, firstRecord)
        XCTAssertEqual(carried.count, 2)
    }

    func testUnknownOwnerIsAmbiguousAndPIDReuseIsStale() async throws {
        let unknownRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: unknownRoot) }
        let oldOwner = UpdateProcessIdentity(pid: 112, startSeconds: 23, startMicroseconds: 24)
        let first = try UpdateTransactionCoordinator(
            root: unknownRoot,
            ownerIdentity: oldOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [112: .live(oldOwner)])
        )
        _ = try await first.acquire(version: "2.0.0", sha: "abc")
        let unknown = try UpdateTransactionCoordinator(
            root: unknownRoot,
            ownerIdentity: UpdateProcessIdentity(pid: 113, startSeconds: 25, startMicroseconds: 26),
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [:])
        )
        guard case .ambiguous = try await unknown.acquire(version: "2.1.0", sha: "def") else {
            return XCTFail("unknown identity lookup must fail safe")
        }

        let reused = try UpdateTransactionCoordinator(
            root: unknownRoot,
            ownerIdentity: UpdateProcessIdentity(pid: 114, startSeconds: 27, startMicroseconds: 28),
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [
                112: .live(UpdateProcessIdentity(pid: 112, startSeconds: 999, startMicroseconds: 999))
            ])
        )
        guard case .reclaimStale = try await reused.acquire(version: "2.1.0", sha: "def") else {
            return XCTFail("same PID with a different start identity must be stale")
        }
    }

    func testReadyResumesAndInstallingRequiresRecoveryWithoutCleanup() async throws {
        let readyRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: readyRoot) }
        let readyOwner = UpdateProcessIdentity(pid: 115, startSeconds: 29, startMicroseconds: 30)
        let first = try UpdateTransactionCoordinator(
            root: readyRoot,
            ownerIdentity: readyOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [115: .live(readyOwner)])
        )
        guard case .new(let readyLease) = try await first.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected ready lease")
        }
        try await readyLease.transition(to: .ready)
        let oldReady = try loadManifest(from: readyRoot)
        let resumedOwner = UpdateProcessIdentity(pid: 116, startSeconds: 31, startMicroseconds: 32)
        let second = try UpdateTransactionCoordinator(
            root: readyRoot,
            ownerIdentity: resumedOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [115: .absent])
        )
        guard case .resumeReady(let resumedLease, let returnedReady) = try await second.acquire(
            version: "9.9.9",
            sha: "different"
        ) else {
            return XCTFail("dead ready transaction must resume")
        }
        XCTAssertEqual(returnedReady, oldReady)
        let resumedTransactionID = await resumedLease.transactionID
        XCTAssertEqual(resumedTransactionID, oldReady.transactionID)
        XCTAssertEqual(try loadManifest(from: readyRoot).phase, .ready)
        XCTAssertEqual(try loadManifest(from: readyRoot).retiredLockRecords.count, 1)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: readyRoot.path).contains {
            $0.hasPrefix(".transaction-candidate-")
        })

        let installingRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: installingRoot) }
        let installingOwner = UpdateProcessIdentity(pid: 117, startSeconds: 33, startMicroseconds: 34)
        let installingCoordinator = try UpdateTransactionCoordinator(
            root: installingRoot,
            ownerIdentity: installingOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [117: .live(installingOwner)])
        )
        guard case .new(let installingLease) = try await installingCoordinator.acquire(
            version: "2.0.0",
            sha: "abc"
        ) else {
            return XCTFail("expected installing lease")
        }
        try await installingLease.transition(to: .installing)
        let installingManifest = try loadManifest(from: installingRoot)
        let recovery = try UpdateTransactionCoordinator(
            root: installingRoot,
            ownerIdentity: resumedOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [117: .absent])
        )
        guard case .needsInstallRecovery(let returnedInstalling) = try await recovery.acquire(
            version: "2.1.0",
            sha: "def"
        ) else {
            return XCTFail("installing phase must not enter generic reclaim")
        }
        XCTAssertEqual(returnedInstalling, installingManifest)
        XCTAssertEqual(try loadManifest(from: installingRoot), installingManifest)
    }

    func testSimultaneousReclaimersProduceExactlyOneWinner() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staleOwner = UpdateProcessIdentity(pid: 118, startSeconds: 35, startMicroseconds: 36)
        let seed = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: staleOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [118: .live(staleOwner)])
        )
        _ = try await seed.acquire(version: "2.0.0", sha: "abc")
        let firstOwner = UpdateProcessIdentity(pid: 119, startSeconds: 37, startMicroseconds: 38)
        let secondOwner = UpdateProcessIdentity(pid: 120, startSeconds: 39, startMicroseconds: 40)
        let checker = StubUpdateProcessIdentityChecker(statuses: [
            118: .absent,
            119: .live(firstOwner),
            120: .live(secondOwner),
        ])
        let first = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: firstOwner,
            identityChecker: checker
        )
        let second = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: secondOwner,
            identityChecker: checker
        )

        async let firstResult = first.acquire(version: "2.1.0", sha: "def")
        async let secondResult = second.acquire(version: "2.1.0", sha: "def")
        let results = try await [firstResult, secondResult]
        let winnerCount = results.filter {
            if case .reclaimStale = $0 { return true }
            return false
        }.count
        XCTAssertEqual(winnerCount, 1)
        XCTAssertEqual(results.filter {
            switch $0 {
            case .busy, .ambiguous: return true
            default: return false
            }
        }.count, 1)
    }

    func testTransitionHandoffAndFinishRejectStaleLease() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = UpdateProcessIdentity(pid: 121, startSeconds: 41, startMicroseconds: 42)
        let first = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [121: .live(owner)])
        )
        guard case .new(let staleLease) = try await first.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected lease")
        }
        try await staleLease.transition(to: .verifying)
        let helper = UpdateProcessIdentity(pid: 122, startSeconds: 43, startMicroseconds: 44)
        try await staleLease.handoff(to: helper)
        XCTAssertEqual(try loadManifest(from: root).phase, .verifying)
        XCTAssertEqual(try loadManifest(from: root).owner, helper)

        let newOwner = UpdateProcessIdentity(pid: 123, startSeconds: 45, startMicroseconds: 46)
        let second = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: newOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [122: .absent])
        )
        guard case .reclaimStale = try await second.acquire(version: "2.1.0", sha: "def") else {
            return XCTFail("expected takeover")
        }
        await XCTAssertThrowsErrorAsync { try await staleLease.transition(to: .staging) }
        await XCTAssertThrowsErrorAsync { try await staleLease.handoff(to: owner) }
        await XCTAssertThrowsErrorAsync { try await staleLease.finish() }
    }

    func testReadyInstallHandoffAtomicallyPublishesHelperProofAndStalesAppLease() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = UpdateProcessIdentity(pid: 221, startSeconds: 141, startMicroseconds: 142)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [221: .live(owner)])
        )
        guard case .new(let lease) = try await coordinator.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected lease")
        }
        let store = try UpdateArtifactStore(root: root)
        let transactionRoot = try store.allocate(transactionID: await lease.transactionID)
        let records = try await lease.registerOwnedArtifacts([transactionRoot], using: store)
        let transactionRecord = try XCTUnwrap(records.first)
        try await lease.transition(to: .ready)
        let readyContext = try await lease.readyInstallContext()
        XCTAssertEqual(readyContext.manifest.phase, .ready)
        XCTAssertEqual(
            readyContext.canonicalManifestURL,
            root.appendingPathComponent(".transaction-lock/manifest.json")
        )
        XCTAssertNotEqual(readyContext.canonicalLockIdentity.inode, 0)
        XCTAssertFalse(readyContext.hasUnresolvedCandidateRecords)

        let oldGeneration = await lease.leaseGeneration
        let helper = UpdateProcessIdentity(pid: 222, startSeconds: 143, startMicroseconds: 144)
        let token = UUID()
        let transactionIdentity = UpdateFilesystemIdentity(
            device: transactionRecord.device,
            inode: transactionRecord.inode
        )
        let stagingIdentity = UpdateFilesystemIdentity(device: 143, inode: 144)
        let stagedIdentity = UpdateFilesystemIdentity(device: 145, inode: 146)
        let scriptIdentity = UpdateFilesystemIdentity(device: 147, inode: 148)
        try await lease.handoffForInstall(
            to: helper,
            token: token,
            transactionRootIdentity: transactionIdentity,
            stagingRootIdentity: stagingIdentity,
            stagedAppIdentity: stagedIdentity,
            installerScriptIdentity: scriptIdentity,
            updatesRootIdentity: coordinator.rootIdentity,
            canonicalLockIdentity: readyContext.canonicalLockIdentity,
            lockRetirementDestination: ".transaction-retired-\(UUID().uuidString)"
        )

        let handedOff = try loadManifest(from: root)
        XCTAssertEqual(handedOff.phase, .installing)
        XCTAssertEqual(handedOff.owner, helper)
        XCTAssertEqual(handedOff.installHandoffToken, token)
        XCTAssertEqual(handedOff.transactionRootIdentity, transactionIdentity)
        XCTAssertEqual(handedOff.stagingRootIdentity, stagingIdentity)
        XCTAssertEqual(handedOff.stagedAppIdentity, stagedIdentity)
        XCTAssertEqual(handedOff.installerScriptIdentity, scriptIdentity)
        XCTAssertFalse(handedOff.hasCarriedQuarantineRecords)
        XCTAssertNotEqual(handedOff.leaseGeneration, oldGeneration)
        await XCTAssertThrowsErrorAsync { try await lease.transition(to: .ready) }
        await XCTAssertThrowsErrorAsync { try await lease.handoff(to: owner) }
    }

    func testInstallHandoffPersistsValidatedCarriedQuarantineDecision() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = UpdateProcessIdentity(pid: 223, startSeconds: 145, startMicroseconds: 146)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [223: .live(owner)])
        )
        guard case .new(let lease) = try await coordinator.acquire(
            version: "2.0.0",
            sha: "abc"
        ) else {
            return XCTFail("expected lease")
        }
        let store = try UpdateArtifactStore(root: root)
        let transactionRoot = try store.allocate(transactionID: await lease.transactionID)
        let records = try await lease.registerOwnedArtifacts([transactionRoot], using: store)
        let transactionRecord = try XCTUnwrap(records.first)
        var manifest = try loadManifest(from: root)
        let carried = try UpdateArtifactQuarantineRecord(
            originalRelativeName: UUID().uuidString,
            quarantineRelativeName: UUID().uuidString,
            device: transactionRecord.device,
            inode: transactionRecord.inode + 1
        )
        manifest.quarantineRecords.insert(carried, at: 0)
        try JSONEncoder().encode(manifest).write(
            to: canonicalLock(in: root).appendingPathComponent("manifest.json")
        )
        try await lease.transition(to: .ready)
        let context = try await lease.readyInstallContext()
        let transactionIdentity = UpdateFilesystemIdentity(
            device: transactionRecord.device,
            inode: transactionRecord.inode
        )

        try await lease.handoffForInstall(
            to: UpdateProcessIdentity(pid: 224, startSeconds: 147, startMicroseconds: 148),
            token: UUID(),
            transactionRootIdentity: transactionIdentity,
            stagingRootIdentity: UpdateFilesystemIdentity(device: 149, inode: 150),
            stagedAppIdentity: UpdateFilesystemIdentity(device: 151, inode: 152),
            installerScriptIdentity: UpdateFilesystemIdentity(device: 153, inode: 154),
            updatesRootIdentity: coordinator.rootIdentity,
            canonicalLockIdentity: context.canonicalLockIdentity,
            lockRetirementDestination: ".transaction-retired-\(UUID().uuidString)"
        )

        let handedOff = try loadManifest(from: root)
        XCTAssertTrue(handedOff.hasCarriedQuarantineRecords)
        XCTAssertEqual(handedOff.quarantineRecords, [carried, transactionRecord])
    }

    func testMalformedManifestAndMalformedPersistedRecordAreAmbiguous() async throws {
        let malformedRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: malformedRoot) }
        try FileManager.default.createDirectory(
            at: canonicalLock(in: malformedRoot),
            withIntermediateDirectories: false
        )
        try Data("{".utf8).write(
            to: canonicalLock(in: malformedRoot).appendingPathComponent("manifest.json")
        )
        let owner = UpdateProcessIdentity(pid: 124, startSeconds: 47, startMicroseconds: 48)
        let malformed = try UpdateTransactionCoordinator(
            root: malformedRoot,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [:])
        )
        guard case .ambiguous = try await malformed.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("malformed manifest must fail safe")
        }

        let recordRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: recordRoot) }
        let first = try UpdateTransactionCoordinator(
            root: recordRoot,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [124: .live(owner)])
        )
        _ = try await first.acquire(version: "2.0.0", sha: "abc")
        let manifestURL = canonicalLock(in: recordRoot).appendingPathComponent("manifest.json")
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any]
        )
        object["quarantineRecords"] = [[
            "originalRelativeName": "../escape",
            "quarantineRelativeName": UUID().uuidString,
            "device": 1,
            "inode": 2,
        ]]
        try JSONSerialization.data(withJSONObject: object).write(to: manifestURL)
        let restarted = try UpdateTransactionCoordinator(
            root: recordRoot,
            ownerIdentity: UpdateProcessIdentity(pid: 125, startSeconds: 49, startMicroseconds: 50),
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [124: .absent])
        )
        guard case .ambiguous = try await restarted.acquire(version: "2.1.0", sha: "def") else {
            return XCTFail("malformed persisted record must fail safe")
        }
    }

    func testRestartRecoversIntentPersistedBeforeArtifactMoveWithoutScanning() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = UpdateProcessIdentity(pid: 126, startSeconds: 51, startMicroseconds: 52)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [126: .live(owner)])
        )
        guard case .new(let lease) = try await coordinator.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected lease")
        }
        var calls = UpdateArtifactStoreSystemCalls.live
        calls.observe = { event in
            if case .beforeForwardRename = event { throw InjectedCoordinatorFailure() }
        }
        let interruptedStore = try UpdateArtifactStore(root: root, systemCalls: calls)
        let artifact = try interruptedStore.allocate(transactionID: await lease.transactionID)
        _ = try await lease.registerOwnedArtifacts([artifact], using: interruptedStore)

        await XCTAssertThrowsErrorAsync {
            _ = try await lease.quarantineRegisteredArtifacts(using: interruptedStore)
        }
        let records = try loadManifest(from: root).quarantineRecords
        XCTAssertEqual(records.count, 1)
        let restartedStore = try UpdateArtifactStore(root: root)
        guard case .original(let original) = try restartedStore.locatePersistedArtifact(
            try XCTUnwrap(records.first)
        ) else {
            return XCTFail("interrupted pre-move intent must still point to its exact original")
        }
        XCTAssertEqual(original, artifact)

        let newOwner = UpdateProcessIdentity(pid: 127, startSeconds: 53, startMicroseconds: 54)
        let restartedCoordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: newOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [126: .absent])
        )
        guard case .reclaimStale(let recoveryLease, _, _) = try await restartedCoordinator.acquire(
            version: "2.1.0",
            sha: "def"
        ) else {
            return XCTFail("expected restart takeover")
        }
        guard case .quarantined(let recovered) = try await recoveryLease.recoverPersistedQuarantine(
            using: restartedStore
        ) else {
            return XCTFail("expected exact persisted intent recovery")
        }
        XCTAssertEqual(recovered, records)
        guard case .quarantine = try restartedStore.locatePersistedArtifact(
            try XCTUnwrap(records.first)
        ) else {
            return XCTFail("recovery must commit the exact recorded destination")
        }
    }

    func testRestartRecoversMoveCompletedBeforeCoordinatorReturn() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = UpdateProcessIdentity(pid: 128, startSeconds: 55, startMicroseconds: 56)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [128: .live(owner)])
        )
        guard case .new(let lease) = try await coordinator.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected lease")
        }
        var calls = UpdateArtifactStoreSystemCalls.live
        calls.observe = { event in
            if case .afterForwardRename = event { throw InjectedCoordinatorFailure() }
        }
        let interruptedStore = try UpdateArtifactStore(root: root, systemCalls: calls)
        let artifact = try interruptedStore.allocate(transactionID: await lease.transactionID)
        _ = try await lease.registerOwnedArtifacts([artifact], using: interruptedStore)

        await XCTAssertThrowsErrorAsync {
            _ = try await lease.quarantineRegisteredArtifacts(using: interruptedStore)
        }
        let records = try loadManifest(from: root).quarantineRecords
        let restartedStore = try UpdateArtifactStore(root: root)
        guard case .quarantine = try restartedStore.locatePersistedArtifact(
            try XCTUnwrap(records.first)
        ) else {
            return XCTFail("move completed before interruption must remain at the recorded destination")
        }
        let newOwner = UpdateProcessIdentity(pid: 129, startSeconds: 57, startMicroseconds: 58)
        let restartedCoordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: newOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [128: .absent])
        )
        guard case .reclaimStale(let recoveryLease, _, _) = try await restartedCoordinator.acquire(
            version: "2.1.0",
            sha: "def"
        ) else {
            return XCTFail("expected restart takeover")
        }
        let recoveryResult = try await recoveryLease.recoverPersistedQuarantine(
            using: restartedStore
        )
        XCTAssertEqual(recoveryResult, .quarantined(records))
    }

    func testFailedCleanupQuarantinesExactTopDespiteSymlinkedStagingAndFinishesLease() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: outside) }
        let marker = outside.appendingPathComponent("must-survive")
        try Data("outside".utf8).write(to: marker)
        let owner = UpdateProcessIdentity(pid: 181, startSeconds: 152, startMicroseconds: 153)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [181: .live(owner)])
        )
        guard case .new(let lease) = try await coordinator.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected lease")
        }
        let store = try UpdateArtifactStore(root: root)
        let artifact = try store.allocate(transactionID: await lease.transactionID)
        let records = try await lease.registerOwnedArtifacts([artifact], using: store)
        try FileManager.default.createSymbolicLink(
            at: artifact.appendingPathComponent("Staging", isDirectory: true),
            withDestinationURL: outside
        )

        let result = try await lease.failAndQuarantineRegisteredArtifacts(using: store)

        XCTAssertEqual(result, .quarantined(records))
        XCTAssertEqual(try Data(contentsOf: marker), Data("outside".utf8))
        XCTAssertEqual(try loadManifest(from: root).phase, .finished)
        guard case .quarantine = try store.locatePersistedArtifact(try XCTUnwrap(records.first)) else {
            return XCTFail("exact top record was not quarantined")
        }
        await XCTAssertThrowsErrorAsync { try await lease.transition(to: .staging) }
    }

    func testFailedCleanupStillFinishesWhenExactQuarantineFails() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = UpdateProcessIdentity(pid: 182, startSeconds: 154, startMicroseconds: 155)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [182: .live(owner)])
        )
        guard case .new(let lease) = try await coordinator.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected lease")
        }
        var calls = UpdateArtifactStoreSystemCalls.live
        calls.observe = { event in
            if case .beforeForwardRename = event { throw InjectedCoordinatorFailure() }
        }
        let store = try UpdateArtifactStore(root: root, systemCalls: calls)
        let artifact = try store.allocate(transactionID: await lease.transactionID)
        let records = try await lease.registerOwnedArtifacts([artifact], using: store)

        await XCTAssertThrowsErrorAsync {
            _ = try await lease.failAndQuarantineRegisteredArtifacts(using: store)
        }

        XCTAssertEqual(try loadManifest(from: root).phase, .finished)
        guard case .original(let original) = try store.locatePersistedArtifact(
            try XCTUnwrap(records.first)
        ) else {
            return XCTFail("failed quarantine must retain the exact original record")
        }
        XCTAssertEqual(original, artifact)
        await XCTAssertThrowsErrorAsync { try await lease.finish() }
    }

    func testFailedCleanupClassifiesPostPublicationFaultAsTerminalPublished() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fault = PostTerminalManifestPublicationFailure()
        let owner = UpdateProcessIdentity(pid: 183, startSeconds: 156, startMicroseconds: 157)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [183: .live(owner)]),
            observe: fault.observe
        )
        guard case .new(let lease) = try await coordinator.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected lease")
        }
        let store = try UpdateArtifactStore(root: root)
        let artifact = try store.allocate(transactionID: await lease.transactionID)
        _ = try await lease.registerOwnedArtifacts([artifact], using: store)
        fault.arm()

        do {
            _ = try await lease.failAndQuarantineRegisteredArtifacts(using: store)
            XCTFail("expected injected post-publication failure")
        } catch is UpdateFailedCleanupError {}

        XCTAssertEqual(try loadManifest(from: root).phase, .finished)
        XCTAssertTrue(FileManager.default.fileExists(atPath: artifact.path))
        await XCTAssertThrowsErrorAsync { try await lease.transition(to: .staging) }
    }

    func testFailedCleanupDoesNotClassifyDisplacedTerminalLockAsCanonicalPublication() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fault = FailedCleanupCanonicalABAInjection(root: root)
        let owner = UpdateProcessIdentity(pid: 184, startSeconds: 158, startMicroseconds: 159)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [184: .live(owner)]),
            observe: fault.observe
        )
        guard case .new(let lease) = try await coordinator.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected lease")
        }
        let store = try UpdateArtifactStore(root: root)
        let artifact = try store.allocate(transactionID: await lease.transactionID)
        let records = try await lease.registerOwnedArtifacts([artifact], using: store)
        try await lease.transition(to: .ready)
        try fault.arm()

        do {
            _ = try await lease.failAndQuarantineRegisteredArtifacts(using: store)
            XCTFail("expected canonical ABA fault")
        } catch is UpdateFailedCleanupError {
            XCTFail("a terminal manifest on a displaced pinned fd is not canonically published")
        } catch is FailedCleanupCanonicalABAFailure {
        } catch {
            XCTFail("unexpected error: \(error)")
        }

        XCTAssertTrue(fault.didSwap)
        XCTAssertEqual(try loadManifest(from: root).phase, .ready)
        guard case .original(let original) = try store.locatePersistedArtifact(
            try XCTUnwrap(records.first)
        ) else {
            return XCTFail("canonical ABA before quarantine must retain the original payload")
        }
        XCTAssertEqual(original, artifact)
    }

    func testFailedCleanupClassifiesMovedPayloadAsUnsafeDespiteCanonicalABA() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fault = FailedCleanupPostRenameCanonicalABAInjection(root: root)
        let owner = UpdateProcessIdentity(pid: 185, startSeconds: 160, startMicroseconds: 161)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [185: .live(owner)])
        )
        guard case .new(let lease) = try await coordinator.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected lease")
        }
        var systemCalls = UpdateArtifactStoreSystemCalls.live
        systemCalls.observe = fault.observe
        let store = try UpdateArtifactStore(root: root, systemCalls: systemCalls)
        let artifact = try store.allocate(transactionID: await lease.transactionID)
        let records = try await lease.registerOwnedArtifacts([artifact], using: store)
        try await lease.transition(to: .ready)
        try fault.arm()

        do {
            _ = try await lease.failAndQuarantineRegisteredArtifacts(using: store)
            XCTFail("expected post-rename fault")
        } catch is UpdateFailedCleanupError {
        } catch {
            XCTFail("a moved exact payload must be classified unsafe to retain: \(error)")
        }

        XCTAssertTrue(fault.didSwap)
        XCTAssertEqual(try loadManifest(from: root).phase, .ready)
        guard case .quarantine = try store.locatePersistedArtifact(try XCTUnwrap(records.first)) else {
            return XCTFail("exact record must locate the completed quarantine rename")
        }
    }

    func testPinnedCanonicalIdentityPreventsReplacementFromBeingSwapped() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staleOwner = UpdateProcessIdentity(pid: 132, startSeconds: 63, startMicroseconds: 64)
        let first = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: staleOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [132: .live(staleOwner)])
        )
        _ = try await first.acquire(version: "2.0.0", sha: "abc")
        let injection = CanonicalReplacementInjection(root: root)
        let second = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: UpdateProcessIdentity(pid: 133, startSeconds: 65, startMicroseconds: 66),
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [132: .absent]),
            observe: injection.observe
        )

        guard case .ambiguous = try await second.acquire(version: "2.1.0", sha: "def") else {
            return XCTFail("replacement of the pinned canonical inode must fail safe")
        }
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: canonicalLock(in: root).appendingPathComponent("replacement-sentinel").path
        ))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: injection.displacedLock.appendingPathComponent("manifest.json").path
        ))
    }

    func testCanonicalReplacementBeforeRegisteredCommitLeavesPayloadAtOriginal() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let injection = RegisteredCommitReplacementInjection(root: root)
        let owner = UpdateProcessIdentity(pid: 138, startSeconds: 75, startMicroseconds: 76)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [138: .live(owner)]),
            observe: injection.observe
        )
        guard case .new(let lease) = try await coordinator.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected lease")
        }
        let store = try UpdateArtifactStore(root: root)
        let artifact = try store.allocate(transactionID: await lease.transactionID)
        _ = try await lease.registerOwnedArtifacts([artifact], using: store)

        await XCTAssertThrowsErrorAsync {
            _ = try await lease.quarantineRegisteredArtifacts(using: store)
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: artifact.path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: canonicalLock(in: root).appendingPathComponent("replacement-sentinel").path
        ))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: injection.displacedLock.appendingPathComponent("manifest.json").path
        ))
    }

    func testConflictingQuarantineAndRetiredLockRecordsAreAmbiguousBeforeSwap() async throws {
        let quarantineRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: quarantineRoot) }
        let quarantineOwner = UpdateProcessIdentity(pid: 143, startSeconds: 85, startMicroseconds: 86)
        let quarantineSeed = try UpdateTransactionCoordinator(
            root: quarantineRoot,
            ownerIdentity: quarantineOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [143: .live(quarantineOwner)])
        )
        _ = try await quarantineSeed.acquire(version: "2.0.0", sha: "abc")
        var quarantineManifest = try loadManifest(from: quarantineRoot)
        let original = UUID().uuidString
        quarantineManifest.quarantineRecords = [
            try UpdateArtifactQuarantineRecord(
                originalRelativeName: original,
                quarantineRelativeName: UUID().uuidString,
                device: 1,
                inode: 2
            ),
            try UpdateArtifactQuarantineRecord(
                originalRelativeName: original,
                quarantineRelativeName: UUID().uuidString,
                device: 1,
                inode: 2
            ),
        ]
        try JSONEncoder().encode(quarantineManifest).write(
            to: canonicalLock(in: quarantineRoot).appendingPathComponent("manifest.json")
        )
        let quarantineTakeover = try UpdateTransactionCoordinator(
            root: quarantineRoot,
            ownerIdentity: UpdateProcessIdentity(pid: 144, startSeconds: 87, startMicroseconds: 88),
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [143: .absent])
        )
        guard case .ambiguous = try await quarantineTakeover.acquire(
            version: "2.1.0",
            sha: "def"
        ) else {
            return XCTFail("conflicting quarantine records must fail before swap")
        }
        XCTAssertEqual(try loadManifest(from: quarantineRoot), quarantineManifest)

        let retiredRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: retiredRoot) }
        let retiredOwner = UpdateProcessIdentity(pid: 145, startSeconds: 89, startMicroseconds: 90)
        let retiredSeed = try UpdateTransactionCoordinator(
            root: retiredRoot,
            ownerIdentity: retiredOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [145: .live(retiredOwner)])
        )
        _ = try await retiredSeed.acquire(version: "2.0.0", sha: "abc")
        var retiredManifest = try loadManifest(from: retiredRoot)
        retiredManifest.retiredLockRecords = [
            try UpdateRetiredLockRecord(
                relativeName: ".transaction-candidate-\(UUID().uuidString)",
                device: 3,
                inode: 4
            ),
            try UpdateRetiredLockRecord(
                relativeName: ".transaction-candidate-\(UUID().uuidString)",
                device: 3,
                inode: 4
            ),
        ]
        try JSONEncoder().encode(retiredManifest).write(
            to: canonicalLock(in: retiredRoot).appendingPathComponent("manifest.json")
        )
        let retiredTakeover = try UpdateTransactionCoordinator(
            root: retiredRoot,
            ownerIdentity: UpdateProcessIdentity(pid: 146, startSeconds: 91, startMicroseconds: 92),
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [145: .absent])
        )
        guard case .ambiguous = try await retiredTakeover.acquire(
            version: "2.1.0",
            sha: "def"
        ) else {
            return XCTFail("one retired identity with multiple names must fail before swap")
        }
        XCTAssertEqual(try loadManifest(from: retiredRoot), retiredManifest)
    }

    private func canonicalLock(in root: URL) -> URL {
        root.appendingPathComponent(".transaction-lock", isDirectory: true)
    }

    private func loadManifest(from root: URL) throws -> UpdateTransactionManifest {
        let data = try Data(contentsOf: canonicalLock(in: root).appendingPathComponent("manifest.json"))
        return try JSONDecoder().decode(UpdateTransactionManifest.self, from: data)
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-update-coordinator-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url.resolvingSymlinksInPath().standardizedFileURL
    }
    func testReadyTakeoverAndHandoffInvalidateEveryOldLeaseMutation() async throws {
        let readyRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: readyRoot) }
        let readyOwner = UpdateProcessIdentity(pid: 147, startSeconds: 93, startMicroseconds: 94)
        let first = try UpdateTransactionCoordinator(
            root: readyRoot,
            ownerIdentity: readyOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [147: .live(readyOwner)])
        )
        guard case .new(let oldReadyLease) = try await first.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected ready lease")
        }
        let readyStore = try UpdateArtifactStore(root: readyRoot)
        let readyArtifact = try readyStore.allocate(transactionID: await oldReadyLease.transactionID)
        try await oldReadyLease.transition(to: .ready)
        let resumedOwner = UpdateProcessIdentity(pid: 148, startSeconds: 95, startMicroseconds: 96)
        let second = try UpdateTransactionCoordinator(
            root: readyRoot,
            ownerIdentity: resumedOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [147: .absent])
        )
        guard case .resumeReady(let resumedLease, _) = try await second.acquire(
            version: "2.0.0",
            sha: "abc"
        ) else {
            return XCTFail("expected ready takeover")
        }
        let oldReadyGeneration = await oldReadyLease.leaseGeneration
        let resumedGeneration = await resumedLease.leaseGeneration
        XCTAssertNotEqual(oldReadyGeneration, resumedGeneration)
        await assertAllLeaseMutationsRejected(
            oldReadyLease,
            store: readyStore,
            artifact: readyArtifact,
            handoffOwner: resumedOwner
        )
        XCTAssertEqual(try loadManifest(from: readyRoot).phase, .ready)

        let handoffRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: handoffRoot) }
        let appOwner = UpdateProcessIdentity(pid: 149, startSeconds: 97, startMicroseconds: 98)
        let appCoordinator = try UpdateTransactionCoordinator(
            root: handoffRoot,
            ownerIdentity: appOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [149: .live(appOwner)])
        )
        guard case .new(let appLease) = try await appCoordinator.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected app lease")
        }
        let handoffStore = try UpdateArtifactStore(root: handoffRoot)
        let handoffArtifact = try handoffStore.allocate(transactionID: await appLease.transactionID)
        let helper = UpdateProcessIdentity(pid: 150, startSeconds: 99, startMicroseconds: 100)
        let oldGeneration = await appLease.leaseGeneration
        try await appLease.handoff(to: helper)
        XCTAssertNotEqual(try loadManifest(from: handoffRoot).leaseGeneration, oldGeneration)
        XCTAssertEqual(try loadManifest(from: handoffRoot).owner, helper)
        await assertAllLeaseMutationsRejected(
            appLease,
            store: handoffStore,
            artifact: handoffArtifact,
            handoffOwner: appOwner
        )
    }

    func testPublicationSyncsRootBeforeFreshSuccessAndAfterSwapEvent() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let freshEvents = PublicationEvents()
        let staleOwner = UpdateProcessIdentity(pid: 151, startSeconds: 101, startMicroseconds: 102)
        let first = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: staleOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [151: .live(staleOwner)]),
            observe: freshEvents.observe
        )
        _ = try await first.acquire(version: "2.0.0", sha: "abc")
        XCTAssertEqual(freshEvents.snapshot.suffix(3), [.manifestFile, .manifestDirectory, .rootDirectory])

        let takeoverEvents = PublicationEvents()
        let second = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: UpdateProcessIdentity(pid: 152, startSeconds: 103, startMicroseconds: 104),
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [151: .absent]),
            observe: takeoverEvents.observe
        )
        _ = try await second.acquire(version: "2.1.0", sha: "def")
        XCTAssertEqual(takeoverEvents.snapshot.suffix(4), [
            .manifestFile,
            .manifestDirectory,
            .rootDirectory,
            .afterSwap,
        ])
    }

    func testRootSyncFaultPreventsPostSwapSuccessEvent() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staleOwner = UpdateProcessIdentity(pid: 165, startSeconds: 120, startMicroseconds: 121)
        let first = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: staleOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [165: .live(staleOwner)])
        )
        _ = try await first.acquire(version: "2.0.0", sha: "abc")
        let events = PublicationEvents(throwOnRootSync: true)
        let second = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: UpdateProcessIdentity(pid: 166, startSeconds: 122, startMicroseconds: 123),
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [165: .absent]),
            observe: events.observe
        )

        do {
            _ = try await second.acquire(version: "2.1.0", sha: "def")
            XCTFail("root sync fault must prevent a successful acquisition result")
        } catch is InjectedCoordinatorFailure {}
        XCTAssertEqual(events.snapshot.suffix(3), [
            .manifestFile,
            .manifestDirectory,
            .rootDirectory,
        ])
        XCTAssertFalse(events.snapshot.contains(.afterSwap))
    }

    func testManifestPathEscapesAndNestedSymlinkAreAmbiguousForEveryRecoveryPhase() async throws {
        for (index, phase) in [UpdateTransactionPhase.ready, .installing, .staging].enumerated() {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let owner = UpdateProcessIdentity(
                pid: Int32(153 + index),
                startSeconds: UInt64(105 + index),
                startMicroseconds: UInt64(106 + index)
            )
            let seed = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: owner,
                identityChecker: StubUpdateProcessIdentityChecker(statuses: [owner.pid: .live(owner)])
            )
            guard case .new(let lease) = try await seed.acquire(version: "2.0.0", sha: "abc") else {
                return XCTFail("expected lease")
            }
            try await lease.transition(to: phase)
            let manifest = try loadManifest(from: root)
            let outside = root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            let forged = copyManifest(manifest, downloadRoot: outside)
            try JSONEncoder().encode(forged).write(
                to: canonicalLock(in: root).appendingPathComponent("manifest.json")
            )
            let recovery = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: UpdateProcessIdentity(pid: 160, startSeconds: 110, startMicroseconds: 111),
                identityChecker: StubUpdateProcessIdentityChecker(statuses: [owner.pid: .absent])
            )
            guard case .ambiguous = try await recovery.acquire(version: "2.1.0", sha: "def") else {
                return XCTFail("\(phase) outside-root path must be ambiguous")
            }
        }

        let symlinkRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: symlinkRoot) }
        let owner = UpdateProcessIdentity(pid: 161, startSeconds: 112, startMicroseconds: 113)
        let seed = try UpdateTransactionCoordinator(
            root: symlinkRoot,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [161: .live(owner)])
        )
        guard case .new(let lease) = try await seed.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected lease")
        }
        try await lease.transition(to: .ready)
        let manifest = try loadManifest(from: symlinkRoot)
        try FileManager.default.createDirectory(at: manifest.downloadRoot, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(
            at: manifest.stagingRoot,
            withDestinationURL: symlinkRoot
        )
        let recovery = try UpdateTransactionCoordinator(
            root: symlinkRoot,
            ownerIdentity: UpdateProcessIdentity(pid: 162, startSeconds: 114, startMicroseconds: 115),
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [161: .absent])
        )
        guard case .ambiguous = try await recovery.acquire(version: "2.1.0", sha: "def") else {
            return XCTFail("ready staging symlink must be ambiguous")
        }
    }

    func testGateReplacementAfterValidationSplitsNoSuccessfulOldDomain() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let replacement = GateReplacementInjection(root: root)
        let oldOwner = UpdateProcessIdentity(pid: 163, startSeconds: 116, startMicroseconds: 117)
        let oldCoordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: oldOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [163: .live(oldOwner)]),
            observe: replacement.observe
        )
        do {
            _ = try await oldCoordinator.acquire(version: "2.0.0", sha: "abc")
            XCTFail("old gate domain must not report success")
        } catch {}

        let newOwner = UpdateProcessIdentity(pid: 164, startSeconds: 118, startMicroseconds: 119)
        let newCoordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: newOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [164: .live(newOwner)])
        )
        guard case .new(let newLease) = try await newCoordinator.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("replacement gate domain should be the only successful publisher")
        }
        XCTAssertEqual(try loadManifest(from: root).owner, newOwner)

        try replaceGate(in: root, suffix: "second")
        await XCTAssertThrowsErrorAsync { try await newLease.transition(to: .verifying) }
        guard case .ambiguous = try await UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: oldOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [164: .absent])
        ).acquire(version: "2.1.0", sha: "def") else {
            return XCTFail("manifest bound to a different gate identity must be ambiguous")
        }
    }

    func testFinishedCanOnlyBePublishedThroughFinish() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = UpdateProcessIdentity(pid: 167, startSeconds: 124, startMicroseconds: 125)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [167: .live(owner)])
        )
        guard case .new(let lease) = try await coordinator.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected lease")
        }
        let generation = await lease.leaseGeneration

        await XCTAssertThrowsErrorAsync { try await lease.transition(to: .finished) }
        XCTAssertEqual(try loadManifest(from: root).phase, .downloading)
        XCTAssertEqual(try loadManifest(from: root).leaseGeneration, generation)
        try await lease.transition(to: .verifying)
        try await lease.finish()
        XCTAssertEqual(try loadManifest(from: root).phase, .finished)
        XCTAssertNotEqual(try loadManifest(from: root).leaseGeneration, generation)
        await XCTAssertThrowsErrorAsync { try await lease.transition(to: .staging) }
    }

    func testCandidateJournalCrashWindowsRemainExactAndNonDestructive() async throws {
        for stage in [
            CandidateFaultStage.afterIntent,
            .afterDirectory,
            .afterOwnership,
            .beforePublication,
        ] {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let fault = CandidateFaultInjection(stage: stage)
            let owner = UpdateProcessIdentity(pid: 168, startSeconds: 126, startMicroseconds: 127)
            let coordinator = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: owner,
                identityChecker: StubUpdateProcessIdentityChecker(statuses: [168: .live(owner)]),
                observe: fault.observe
            )
            do {
                _ = try await coordinator.acquire(version: "2.0.0", sha: "abc")
                XCTFail("expected \(stage) fault")
            } catch is InjectedCoordinatorFailure {}
            let pendingRecords = try await coordinator.pendingCandidateRecords()
            let record = try XCTUnwrap(pendingRecords.first)
            let candidate = root.appendingPathComponent(record.candidateRelativeName)
            switch stage {
            case .afterIntent:
                XCTAssertEqual(record.state, .intent)
                XCTAssertFalse(FileManager.default.fileExists(atPath: candidate.path))
            case .afterDirectory:
                XCTAssertEqual(record.state, .intent)
                XCTAssertTrue(FileManager.default.fileExists(atPath: candidate.path))
                XCTAssertNil(record.device)
                XCTAssertNil(record.inode)
            case .afterOwnership, .beforePublication:
                XCTAssertEqual(record.state, .owned)
                XCTAssertEqual(
                    try fileIdentity(candidate),
                    FileIdentity(device: try XCTUnwrap(record.device), inode: try XCTUnwrap(record.inode))
                )
            case .beforeRemoval:
                XCTFail("not part of this loop")
            }
        }
    }

    func testPublishedCandidateIsClearedOnlyAfterRootSyncAndExactResidualCannotMatchByName() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fault = CandidateFaultInjection(stage: .beforeRemoval)
        let owner = UpdateProcessIdentity(pid: 169, startSeconds: 128, startMicroseconds: 129)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [169: .live(owner)]),
            observe: fault.observe
        )
        do {
            _ = try await coordinator.acquire(version: "2.0.0", sha: "abc")
            XCTFail("expected fault after publication sync")
        } catch is InjectedCoordinatorFailure {}
        let pendingRecords = try await coordinator.pendingCandidateRecords()
        let record = try XCTUnwrap(pendingRecords.first)
        XCTAssertEqual(record.state, .owned)
        let recordedPath = root.appendingPathComponent(record.candidateRelativeName)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recordedPath.path))
        XCTAssertEqual(
            try fileIdentity(canonicalLock(in: root)),
            FileIdentity(device: try XCTUnwrap(record.device), inode: try XCTUnwrap(record.inode))
        )

        let cleanRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: cleanRoot) }
        let cleanOwner = UpdateProcessIdentity(pid: 170, startSeconds: 130, startMicroseconds: 131)
        let clean = try UpdateTransactionCoordinator(
            root: cleanRoot,
            ownerIdentity: cleanOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [170: .live(cleanOwner)])
        )
        _ = try await clean.acquire(version: "2.0.0", sha: "abc")
        let cleanPendingRecords = try await clean.pendingCandidateRecords()
        XCTAssertTrue(cleanPendingRecords.isEmpty)
    }

    func testMalformedOrConflictingCandidateJournalFailsSafeBeforeCreateOrSwap() async throws {
        let malformedRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: malformedRoot) }
        try Data("{\"records\":[{\"candidateRelativeName\":\"../escape\",\"state\":\"owned\",\"device\":1}]}".utf8)
            .write(to: malformedRoot.appendingPathComponent(".transaction-candidates.json"))
        let owner = UpdateProcessIdentity(pid: 171, startSeconds: 132, startMicroseconds: 133)
        let malformed = try UpdateTransactionCoordinator(
            root: malformedRoot,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [171: .live(owner)])
        )
        guard case .ambiguous = try await malformed.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("malformed journal must fail safe")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: canonicalLock(in: malformedRoot).path))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: malformedRoot.path).contains {
            $0.hasPrefix(".transaction-candidate-")
        })

        let conflictRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: conflictRoot) }
        let conflictOwner = UpdateProcessIdentity(pid: 172, startSeconds: 134, startMicroseconds: 135)
        let seed = try UpdateTransactionCoordinator(
            root: conflictRoot,
            ownerIdentity: conflictOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [172: .live(conflictOwner)])
        )
        _ = try await seed.acquire(version: "2.0.0", sha: "abc")
        let originalManifest = try loadManifest(from: conflictRoot)
        let firstRecord = try UpdatePendingCandidateRecord(
            owned: ".transaction-candidate-\(UUID().uuidString)",
            device: 7,
            inode: 8
        )
        let secondRecord = try UpdatePendingCandidateRecord(
            owned: ".transaction-candidate-\(UUID().uuidString)",
            device: 7,
            inode: 8
        )
        try JSONEncoder().encode(TestCandidateJournal(records: [firstRecord, secondRecord])).write(
            to: conflictRoot.appendingPathComponent(".transaction-candidates.json")
        )
        let takeover = try UpdateTransactionCoordinator(
            root: conflictRoot,
            ownerIdentity: UpdateProcessIdentity(pid: 173, startSeconds: 136, startMicroseconds: 137),
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [172: .absent])
        )
        guard case .ambiguous = try await takeover.acquire(version: "2.1.0", sha: "def") else {
            return XCTFail("conflicting journal must prevent swap")
        }
        XCTAssertEqual(try loadManifest(from: conflictRoot), originalManifest)
    }

    func testCandidateJournalSymlinkAndReplacementAreNotFollowedOrOverwritten() async throws {
        let symlinkRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: symlinkRoot) }
        let target = symlinkRoot.appendingPathComponent("journal-target")
        try Data("untouched".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(
            at: symlinkRoot.appendingPathComponent(".transaction-candidates.json"),
            withDestinationURL: target
        )
        let owner = UpdateProcessIdentity(pid: 176, startSeconds: 142, startMicroseconds: 143)
        let symlinked = try UpdateTransactionCoordinator(
            root: symlinkRoot,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [176: .live(owner)])
        )
        guard case .ambiguous = try await symlinked.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("symlinked candidate journal must fail safe")
        }
        XCTAssertEqual(try Data(contentsOf: target), Data("untouched".utf8))

        let replacementRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: replacementRoot) }
        let injected = try JournalPathReplacementInjection(root: replacementRoot)
        let replacementOwner = UpdateProcessIdentity(pid: 177, startSeconds: 144, startMicroseconds: 145)
        let coordinator = try UpdateTransactionCoordinator(
            root: replacementRoot,
            ownerIdentity: replacementOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [177: .live(replacementOwner)]),
            observe: injected.observe
        )
        do {
            _ = try await coordinator.acquire(version: "2.0.0", sha: "abc")
            XCTFail("journal replacement must abort before candidate creation")
        } catch {}
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: replacementRoot.path).contains {
            $0.hasPrefix(".transaction-candidate-")
        })
        let persisted = try JSONDecoder().decode(
            TestCandidateJournal.self,
            from: Data(contentsOf: replacementRoot.appendingPathComponent(".transaction-candidates.json"))
        )
        XCTAssertEqual(persisted.records, [injected.replacementRecord])
    }

    func testSameContentDifferentInodeCandidateJournalABAIsRejected() async throws {
        let absentRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: absentRoot) }
        let absentABA = SameContentJournalABAInjection(root: absentRoot)
        let absentOwner = UpdateProcessIdentity(pid: 178, startSeconds: 146, startMicroseconds: 147)
        let absentCoordinator = try UpdateTransactionCoordinator(
            root: absentRoot,
            ownerIdentity: absentOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [178: .live(absentOwner)]),
            observe: absentABA.observe
        )
        do {
            _ = try await absentCoordinator.acquire(version: "2.0.0", sha: "abc")
            XCTFail("absent-to-empty-journal ABA must abort")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: canonicalLock(in: absentRoot).path))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: absentRoot.path).contains {
            $0.hasPrefix(".transaction-candidate-")
        })
        XCTAssertEqual(
            try fileIdentity(absentRoot.appendingPathComponent(".transaction-candidates.json")),
            try XCTUnwrap(absentABA.replacementIdentity)
        )

        let existingRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: existingRoot) }
        let oldOwner = UpdateProcessIdentity(pid: 179, startSeconds: 148, startMicroseconds: 149)
        let seed = try UpdateTransactionCoordinator(
            root: existingRoot,
            ownerIdentity: oldOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [179: .live(oldOwner)])
        )
        _ = try await seed.acquire(version: "2.0.0", sha: "abc")
        let canonicalBefore = try loadManifest(from: existingRoot)
        let existingABA = SameContentJournalABAInjection(root: existingRoot)
        let takeover = try UpdateTransactionCoordinator(
            root: existingRoot,
            ownerIdentity: UpdateProcessIdentity(pid: 180, startSeconds: 150, startMicroseconds: 151),
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [179: .absent]),
            observe: existingABA.observe
        )
        do {
            _ = try await takeover.acquire(version: "2.1.0", sha: "def")
            XCTFail("same-records new-inode ABA must abort before swap")
        } catch {}
        XCTAssertEqual(try loadManifest(from: existingRoot), canonicalBefore)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: existingRoot.path).contains {
            $0.hasPrefix(".transaction-candidate-")
        })
        XCTAssertEqual(
            try fileIdentity(existingRoot.appendingPathComponent(".transaction-candidates.json")),
            try XCTUnwrap(existingABA.replacementIdentity)
        )
    }

    func testCandidateJournalSameInodeRewriteIsRejectedBeforeDownstreamMutation() async throws {
        for point in CandidateSameInodeRewrite.Point.allCases {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let owner = UpdateProcessIdentity(pid: 18_211, startSeconds: 211, startMicroseconds: 212)
            let injection = CandidateSameInodeRewrite(root: root, point: point)
            let coordinator = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: owner,
                identityChecker: StubUpdateProcessIdentityChecker(statuses: [owner.pid: .live(owner)]),
                observe: injection.observe
            )

            do {
                _ = try await coordinator.acquire(version: "2.0.0", sha: "abc")
                XCTFail("\(point) same-inode rewrite must abort")
            } catch {}

            XCTAssertTrue(injection.didRewrite, "\(point)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: canonicalLock(in: root).path), "\(point)")
            XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains {
                $0.hasPrefix(".transaction-candidate-")
            }, "\(point)")
        }
    }

    func testCandidateJournalFinalCaptureSwapIsPersistentlyQuarantined() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let firstOwner = UpdateProcessIdentity(
            pid: 18_221,
            startSeconds: 221,
            startMicroseconds: 222
        )
        let seed = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: firstOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [
                firstOwner.pid: .live(firstOwner),
            ])
        )
        guard case .new = try await seed.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected initial acquisition")
        }
        let originalJournal = root.appendingPathComponent(".transaction-candidates.json")
        let originalBytes = try Data(contentsOf: originalJournal)
        let injection = CandidateFinalCaptureMutation(root: root, kind: .swap)
        let nextOwner = UpdateProcessIdentity(
            pid: 18_222,
            startSeconds: 223,
            startMicroseconds: 224
        )
        let takeover = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: nextOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [
                firstOwner.pid: .absent,
            ]),
            observe: injection.observe
        )

        await XCTAssertThrowsErrorAsync {
            _ = try await takeover.acquire(version: "2.1.0", sha: "def")
        }

        XCTAssertTrue(injection.didMutate)
        XCTAssertEqual(try Data(contentsOf: injection.displacedURL), originalBytes)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".transaction-candidates.capture.json").path
        ))
        let quarantines = try FileManager.default.contentsOfDirectory(atPath: root.path)
            .filter { $0.hasPrefix(".transaction-candidates.quarantine-") }
        XCTAssertEqual(quarantines.count, 1)
        let quarantine = try XCTUnwrap(quarantines.first)
        XCTAssertEqual(
            try Data(contentsOf: root.appendingPathComponent(quarantine)),
            injection.sentinelBytes
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalJournal.path))
    }

    func testCandidateJournalFinalCaptureSameInodeRewriteIsPersistentlyQuarantined() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let firstOwner = UpdateProcessIdentity(
            pid: 18_223,
            startSeconds: 225,
            startMicroseconds: 226
        )
        let seed = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: firstOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [
                firstOwner.pid: .live(firstOwner),
            ])
        )
        guard case .new = try await seed.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected initial acquisition")
        }
        let journal = root.appendingPathComponent(".transaction-candidates.json")
        let originalIdentity = try fileIdentity(journal)
        let injection = CandidateFinalCaptureMutation(root: root, kind: .sameInodeRewrite)
        let nextOwner = UpdateProcessIdentity(
            pid: 18_224,
            startSeconds: 227,
            startMicroseconds: 228
        )
        let takeover = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: nextOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [
                firstOwner.pid: .absent,
            ]),
            observe: injection.observe
        )

        await XCTAssertThrowsErrorAsync {
            _ = try await takeover.acquire(version: "2.1.0", sha: "def")
        }

        XCTAssertTrue(injection.didMutate)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".transaction-candidates.capture.json").path
        ))
        let quarantines = try FileManager.default.contentsOfDirectory(atPath: root.path)
            .filter { $0.hasPrefix(".transaction-candidates.quarantine-") }
        XCTAssertEqual(quarantines.count, 1)
        let quarantine = try XCTUnwrap(quarantines.first)
        XCTAssertEqual(try fileIdentity(root.appendingPathComponent(quarantine)), originalIdentity)
        XCTAssertEqual(
            try Data(contentsOf: root.appendingPathComponent(quarantine)).last,
            UInt8(ascii: " ")
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
    }

    func testCandidateJournalSuccessfulPublicationLeavesNoCaptureArtifacts() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let firstOwner = UpdateProcessIdentity(
            pid: 18_225,
            startSeconds: 229,
            startMicroseconds: 230
        )
        let seed = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: firstOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [
                firstOwner.pid: .live(firstOwner),
            ])
        )
        guard case .new = try await seed.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected initial acquisition")
        }
        XCTAssertFalse(try hasCandidateCaptureArtifacts(in: root))

        let nextOwner = UpdateProcessIdentity(
            pid: 18_226,
            startSeconds: 231,
            startMicroseconds: 232
        )
        let takeover = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: nextOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [
                firstOwner.pid: .absent,
            ])
        )
        _ = try await takeover.acquire(version: "2.1.0", sha: "def")

        XCTAssertFalse(try hasCandidateCaptureArtifacts(in: root))
    }

    func testCandidateJournalPostCaptureCanonicalCreationIsNotOverwritten() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let firstOwner = UpdateProcessIdentity(
            pid: 18_227,
            startSeconds: 233,
            startMicroseconds: 234
        )
        let seed = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: firstOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [
                firstOwner.pid: .live(firstOwner),
            ])
        )
        guard case .new = try await seed.acquire(version: "2.0.0", sha: "abc") else {
            return XCTFail("expected initial acquisition")
        }
        let originalBytes = try Data(contentsOf: root.appendingPathComponent(
            ".transaction-candidates.json"
        ))
        let injection = CandidatePostCaptureCanonicalCreation(root: root)
        let nextOwner = UpdateProcessIdentity(
            pid: 18_228,
            startSeconds: 235,
            startMicroseconds: 236
        )
        let takeover = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: nextOwner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [
                firstOwner.pid: .absent,
            ]),
            observe: injection.observe
        )

        await XCTAssertThrowsErrorAsync {
            _ = try await takeover.acquire(version: "2.1.0", sha: "def")
        }

        XCTAssertTrue(injection.didCreate)
        XCTAssertEqual(
            try Data(contentsOf: root.appendingPathComponent(".transaction-candidates.json")),
            injection.sentinelBytes
        )
        let quarantine = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(atPath: root.path)
                .first { $0.hasPrefix(".transaction-candidates.quarantine-") }
        )
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(quarantine)), originalBytes)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".transaction-candidates.capture.json").path
        ))
    }

    func testCandidateJournalRejectsUnknownTopAndNestedKeysWithoutMutation() async throws {
        let candidateName = ".transaction-candidate-\(UUID().uuidString)"
        let retirementName = ".transaction-retired-\(UUID().uuidString)"
        let transactionID = UUID().uuidString
        let token = UUID().uuidString
        let cases: [(String, Data)] = [
            ("top", Data("{\"records\":[],\"unknown\":true}".utf8)),
            ("candidate", Data("""
            {"records":[{"candidateRelativeName":"\(candidateName)","state":"intent","unknown":true}]}
            """.utf8)),
            ("intent-null", Data("""
            {"records":[{"candidateRelativeName":"\(candidateName)","state":"intent","device":null}]}
            """.utf8)),
            ("owned-missing", Data("""
            {"records":[{"candidateRelativeName":"\(candidateName)","state":"owned","device":1}]}
            """.utf8)),
            ("duplicate-top", Data("""
            {"records":[],"records":[{"candidateRelativeName":"\(candidateName)","state":"intent"}]}
            """.utf8)),
            ("duplicate-top-escaped", Data("""
            {"records":[],"\\u0072ecords":[{"candidateRelativeName":"\(candidateName)","state":"intent"}]}
            """.utf8)),
            ("duplicate-nested", Data("""
            {"records":[{"candidateRelativeName":"\(candidateName)","state":"intent","state":"owned","device":1,"inode":2}]}
            """.utf8)),
            ("retirement", Data("""
            {"records":[],"lockRetirementRecords":[{"sourceRelativeName":".transaction-lock","destinationRelativeName":"\(retirementName)","device":1,"inode":2,"transactionID":"\(transactionID)","token":"\(token)","unknown":true}]}
            """.utf8)),
        ]

        for (label, bytes) in cases {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let owner = UpdateProcessIdentity(pid: 18_301, startSeconds: 401, startMicroseconds: 402)
            let coordinator = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: owner,
                identityChecker: StubUpdateProcessIdentityChecker(statuses: [:])
            )
            let journal = root.appendingPathComponent(".transaction-candidates.json")
            try bytes.write(to: journal)

            do {
                _ = try await coordinator.pendingCandidateRecords()
                XCTFail("\(label) unknown key must be rejected")
            } catch {}
            XCTAssertEqual(try Data(contentsOf: journal), bytes, label)
        }
    }

    func testCandidateJournalOverOneMiBFailsClosedWithoutMutation() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = UpdateProcessIdentity(pid: 18_302, startSeconds: 403, startMicroseconds: 404)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [:])
        )
        let journal = root.appendingPathComponent(".transaction-candidates.json")
        let oversized = Data(repeating: UInt8(ascii: " "), count: 1_048_577)
        try oversized.write(to: journal)

        await XCTAssertThrowsErrorAsync {
            _ = try await coordinator.pendingCandidateRecords()
        }

        XCTAssertEqual(try Data(contentsOf: journal), oversized)
        XCTAssertFalse(FileManager.default.fileExists(atPath: canonicalLock(in: root).path))
    }

    func testCandidateJournalFIFOIsRejectedWithoutBlockingForAWriter() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = UpdateProcessIdentity(pid: 18_303, startSeconds: 405, startMicroseconds: 406)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [:])
        )
        let journal = root.appendingPathComponent(".transaction-candidates.json")
        XCTAssertEqual(mkfifo(journal.path, S_IRUSR | S_IWUSR), 0)
        let completion = LockedCompletionFlag()
        let operation = Task {
            defer { completion.markCompleted() }
            do {
                _ = try await coordinator.pendingCandidateRecords()
            } catch {
                // Expected fail-closed result.
            }
        }

        try await Task.sleep(for: .milliseconds(100))
        let completedWithoutWriter = completion.isCompleted
        let writer = journal.path.withCString {
            open($0, O_WRONLY | O_NONBLOCK | O_CLOEXEC)
        }
        if writer >= 0 {
            var byte = UInt8(ascii: "{")
            _ = write(writer, &byte, 1)
            close(writer)
        }
        _ = await operation.value

        XCTAssertTrue(completedWithoutWriter, "candidate FIFO open must fail closed without waiting")
    }

    #if D5_EVIDENCE_HARNESS
    func testStrictCandidateJSONValidatorRejectsDepthAbove64BelowSizeLimit() throws {
        let depth = 65
        let bytes = Data((
            String(repeating: "[", count: depth)
                + "0"
                + String(repeating: "]", count: depth)
        ).utf8)
        XCTAssertLessThan(bytes.count, 1_048_576)
        XCTAssertThrowsError(
            try UpdateTransactionCoordinator.validateStrictJSONForEvidenceTest(bytes)
        )
    }

    func testStrictCandidateJSONValidatorRejectsTotalNodeBudgetBelowSizeLimit() throws {
        let bytes = Data((
            "[" + Array(repeating: "0", count: 100_001).joined(separator: ",") + "]"
        ).utf8)
        XCTAssertLessThan(bytes.count, 1_048_576)
        XCTAssertThrowsError(
            try UpdateTransactionCoordinator.validateStrictJSONForEvidenceTest(bytes)
        )
    }
    #endif

    func testLegacyManifestWithoutGateIdentityIsIntentionallyAmbiguous() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = UpdateProcessIdentity(pid: 174, startSeconds: 138, startMicroseconds: 139)
        let seed = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [174: .live(owner)])
        )
        _ = try await seed.acquire(version: "2.0.0", sha: "abc")
        let current = try loadManifest(from: root)
        let legacy = copyManifest(current, gateIdentity: nil)
        try JSONEncoder().encode(legacy).write(
            to: canonicalLock(in: root).appendingPathComponent("manifest.json")
        )
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: UpdateProcessIdentity(pid: 175, startSeconds: 140, startMicroseconds: 141),
            identityChecker: StubUpdateProcessIdentityChecker(statuses: [174: .absent])
        )
        guard case .ambiguous = try await recovery.acquire(version: "2.1.0", sha: "def") else {
            return XCTFail("legacy manifest has no safe gate migration evidence")
        }
    }
}

private final class LockedCompletionFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false

    var isCompleted: Bool { lock.withLock { completed } }

    func markCompleted() {
        lock.withLock { completed = true }
    }
}

private struct LockRetirementFixture {
    let coordinator: UpdateTransactionCoordinator
    let owner: UpdateProcessIdentity
    let helper: UpdateProcessIdentity
    let transactionID: UUID
    let token: UUID
    let destination: String
}

private enum LockRetirementFaultStage {
    case beforeRename
    case afterRename
}

private final class LockRetirementFault: @unchecked Sendable {
    private let lock = NSLock()
    private let stage: LockRetirementFaultStage
    private var armed = false

    init(stage: LockRetirementFaultStage) {
        self.stage = stage
    }

    func arm() {
        lock.withLock { armed = true }
    }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            let matches: Bool
            switch (stage, event) {
            case (.beforeRename, .beforeLockRetirementRename),
                 (.afterRename, .afterLockRetirementRename):
                matches = true
            default:
                matches = false
            }
            guard matches, lock.withLock({ armed }) else { return }
            throw InjectedCoordinatorFailure()
        }
    }
}

private struct InjectedCoordinatorFailure: Error {}

private final class PostTerminalManifestPublicationFailure: @unchecked Sendable {
    private let lock = NSLock()
    private var isArmed = false

    func arm() {
        lock.withLock { isArmed = true }
    }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [weak self] event in
            guard case .manifestDirectorySynced = event,
                  self?.lock.withLock({ self?.isArmed == true }) == true else {
                return
            }
            throw InjectedCoordinatorFailure()
        }
    }
}

private struct FailedCleanupCanonicalABAFailure: Error {}

private final class FailedCleanupCanonicalABAInjection: @unchecked Sendable {
    private let root: URL
    private let lock = NSLock()
    private var armed = false
    private var swapped = false

    init(root: URL) {
        self.root = root
    }

    var didSwap: Bool {
        lock.withLock { swapped }
    }

    func arm() throws {
        let canonical = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        let readyCopy = root.appendingPathComponent("ready-lock-copy", isDirectory: true)
        try FileManager.default.copyItem(at: canonical, to: readyCopy)
        lock.withLock { armed = true }
    }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [weak self] event in
            guard case .manifestDirectorySynced = event else { return }
            try self?.swapCanonicalIfArmed()
        }
    }

    private func swapCanonicalIfArmed() throws {
        try lock.withLock {
            guard armed, !swapped else { return }
            swapped = true
            let canonical = root.appendingPathComponent(".transaction-lock", isDirectory: true)
            let displaced = root.appendingPathComponent("displaced-terminal-lock", isDirectory: true)
            let readyCopy = root.appendingPathComponent("ready-lock-copy", isDirectory: true)
            try FileManager.default.moveItem(at: canonical, to: displaced)
            try FileManager.default.moveItem(at: readyCopy, to: canonical)
            throw FailedCleanupCanonicalABAFailure()
        }
    }
}

private struct FailedCleanupPostRenameCanonicalABAFailure: Error {}

private final class FailedCleanupPostRenameCanonicalABAInjection: @unchecked Sendable {
    private let root: URL
    private let lock = NSLock()
    private var armed = false
    private var swapped = false

    init(root: URL) {
        self.root = root
    }

    var didSwap: Bool {
        lock.withLock { swapped }
    }

    func arm() throws {
        let canonical = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        let readyCopy = root.appendingPathComponent("ready-lock-copy", isDirectory: true)
        try FileManager.default.copyItem(at: canonical, to: readyCopy)
        lock.withLock { armed = true }
    }

    var observe: @Sendable (UpdateArtifactStoreSystemCalls.Event) throws -> Void {
        { [weak self] event in
            guard case .afterForwardRename = event else { return }
            try self?.swapCanonicalIfArmed()
        }
    }

    private func swapCanonicalIfArmed() throws {
        try lock.withLock {
            guard armed, !swapped else { return }
            swapped = true
            let canonical = root.appendingPathComponent(".transaction-lock", isDirectory: true)
            let displaced = root.appendingPathComponent("displaced-terminal-lock", isDirectory: true)
            let readyCopy = root.appendingPathComponent("ready-lock-copy", isDirectory: true)
            try FileManager.default.moveItem(at: canonical, to: displaced)
            try FileManager.default.moveItem(at: readyCopy, to: canonical)
            throw FailedCleanupPostRenameCanonicalABAFailure()
        }
    }
}

private enum CandidateFaultStage {
    case afterIntent
    case afterDirectory
    case afterOwnership
    case beforePublication
    case beforeRemoval
}

private final class CandidateFaultInjection: @unchecked Sendable {
    private let stage: CandidateFaultStage

    init(stage: CandidateFaultStage) {
        self.stage = stage
    }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [stage] event in
            let shouldThrow: Bool
            switch (stage, event) {
            case (.afterIntent, .candidateIntentPersisted),
                 (.afterDirectory, .candidateDirectoryCreated),
                 (.afterOwnership, .candidateOwnershipPersisted),
                 (.beforePublication, .beforeCandidatePublication),
                 (.beforeRemoval, .beforeCandidateJournalRemoval):
                shouldThrow = true
            default:
                shouldThrow = false
            }
            if shouldThrow { throw InjectedCoordinatorFailure() }
        }
    }
}

private struct TestCandidateJournal: Codable {
    let records: [UpdatePendingCandidateRecord]
}

private struct ReadyScriptCleanupFixture {
    let coordinator: UpdateTransactionCoordinator
    let lease: UpdateTransactionLease
    let scriptURL: URL
    let scriptIdentity: UpdateFilesystemIdentity
}

private final class ReadyScriptCleanupManifestMutation: @unchecked Sendable {
    enum Stage {
        case beforeUnlink
        case afterUnlink
    }

    private let root: URL
    private let stage: Stage

    init(root: URL, stage: Stage) {
        self.root = root
        self.stage = stage
    }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            let shouldMutate: Bool
            switch (stage, event) {
            case (.beforeUnlink, .beforeInstallerScriptRemoval),
                 (.afterUnlink, .afterInstallerScriptRemoval):
                shouldMutate = true
            default:
                shouldMutate = false
            }
            guard shouldMutate else { return }
            let manifestURL = root
                .appendingPathComponent(".transaction-lock", isDirectory: true)
                .appendingPathComponent("manifest.json")
            var manifest = try JSONDecoder().decode(
                UpdateTransactionManifest.self,
                from: Data(contentsOf: manifestURL)
            )
            manifest.owner = UpdateProcessIdentity(
                pid: 9_999,
                startSeconds: 99,
                startMicroseconds: 100
            )
            try JSONEncoder().encode(manifest).write(to: manifestURL, options: .atomic)
        }
    }
}

private final class JournalPathReplacementInjection: @unchecked Sendable {
    private let lock = NSLock()
    private let root: URL
    private var didReplace = false
    let replacementRecord: UpdatePendingCandidateRecord

    init(root: URL) throws {
        self.root = root
        self.replacementRecord = try UpdatePendingCandidateRecord(
            intent: ".transaction-candidate-\(UUID().uuidString)"
        )
    }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            guard case .candidateJournalFileSynced = event else { return }
            let shouldReplace = lock.withLock {
                guard !didReplace else { return false }
                didReplace = true
                return true
            }
            guard shouldReplace else { return }
            try JSONEncoder().encode(
                TestCandidateJournal(records: [replacementRecord])
            ).write(to: root.appendingPathComponent(".transaction-candidates.json"))
        }
    }
}

private final class SameContentJournalABAInjection: @unchecked Sendable {
    private let lock = NSLock()
    private let root: URL
    private var didReplace = false
    private var storedReplacementIdentity: FileIdentity?

    init(root: URL) {
        self.root = root
    }

    var replacementIdentity: FileIdentity? {
        lock.withLock { storedReplacementIdentity }
    }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            guard case .candidateJournalFileSynced = event else { return }
            let shouldReplace = lock.withLock {
                guard !didReplace else { return false }
                didReplace = true
                return true
            }
            guard shouldReplace else { return }
            let journal = root.appendingPathComponent(".transaction-candidates.json")
            let emptyJournal = try JSONEncoder().encode(TestCandidateJournal(records: []))
            if FileManager.default.fileExists(atPath: journal.path) {
                try FileManager.default.moveItem(
                    at: journal,
                    to: root.appendingPathComponent(".transaction-candidates.aba-old")
                )
            }
            try emptyJournal.write(to: journal)
            let identity = try fileIdentity(journal)
            lock.withLock { storedReplacementIdentity = identity }
        }
    }
}

private final class CandidateSameInodeRewrite: @unchecked Sendable {
    enum Point: CaseIterable {
        case temporaryFileSynced
        case publishedRootSynced
    }

    private let lock = NSLock()
    private let root: URL
    private let point: Point
    private var rewritten = false

    init(root: URL, point: Point) {
        self.root = root
        self.point = point
    }

    var didRewrite: Bool { lock.withLock { rewritten } }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            let matches: Bool
            switch (point, event) {
            case (.temporaryFileSynced, .candidateJournalFileSynced),
                 (.publishedRootSynced, .candidateJournalRootSynced):
                matches = true
            default:
                matches = false
            }
            guard matches else { return }
            let shouldRewrite = lock.withLock { () -> Bool in
                guard !rewritten else { return false }
                rewritten = true
                return true
            }
            guard shouldRewrite else { return }
            let name: String
            if point == .temporaryFileSynced {
                guard let temporary = try FileManager.default
                    .contentsOfDirectory(atPath: root.path)
                    .first(where: { $0.hasPrefix(".transaction-candidates.tmp-") }) else {
                    throw POSIXError(.ENOENT)
                }
                name = temporary
            } else {
                name = ".transaction-candidates.json"
            }
            let url = root.appendingPathComponent(name)
            var before = stat()
            guard url.path.withCString({ lstat($0, &before) }) == 0 else {
                throw POSIXError(.EIO)
            }
            let descriptor = url.path.withCString {
                open($0, O_WRONLY | O_APPEND | O_NOFOLLOW | O_CLOEXEC)
            }
            guard descriptor >= 0 else { throw POSIXError(.EIO) }
            defer { close(descriptor) }
            var space = UInt8(ascii: " ")
            guard write(descriptor, &space, 1) == 1,
                  fsync(descriptor) == 0 else { throw POSIXError(.EIO) }
            var after = stat()
            guard fstat(descriptor, &after) == 0,
                  before.st_dev == after.st_dev,
                  before.st_ino == after.st_ino else { throw POSIXError(.EIO) }
        }
    }
}

private final class CandidateFinalCaptureMutation: @unchecked Sendable {
    enum Kind { case swap, sameInodeRewrite }

    private let lock = NSLock()
    private let root: URL
    private let kind: Kind
    private var mutated = false
    let sentinelBytes = Data("candidate-final-capture-sentinel".utf8)

    init(root: URL, kind: Kind) {
        self.root = root
        self.kind = kind
    }

    var didMutate: Bool { lock.withLock { mutated } }
    var displacedURL: URL { root.appendingPathComponent("candidate-final-capture-displaced") }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            guard case .beforeCandidateJournalCanonicalCapture = event else { return }
            let shouldMutate = lock.withLock { () -> Bool in
                guard !mutated else { return false }
                mutated = true
                return true
            }
            guard shouldMutate else { return }
            let journal = root.appendingPathComponent(".transaction-candidates.json")
            switch kind {
            case .swap:
                try sentinelBytes.write(to: displacedURL)
                let result = journal.path.withCString { journalPath in
                    displacedURL.path.withCString { displacedPath in
                        Darwin.renamex_np(journalPath, displacedPath, UInt32(RENAME_SWAP))
                    }
                }
                guard result == 0 else { throw POSIXError(.EIO) }
            case .sameInodeRewrite:
                let descriptor = journal.path.withCString {
                    Darwin.open($0, O_WRONLY | O_APPEND | O_NOFOLLOW | O_CLOEXEC)
                }
                guard descriptor >= 0 else { throw POSIXError(.EIO) }
                defer { _ = Darwin.close(descriptor) }
                var space = UInt8(ascii: " ")
                guard Darwin.write(descriptor, &space, 1) == 1,
                      Darwin.fsync(descriptor) == 0 else {
                    throw POSIXError(.EIO)
                }
            }
        }
    }
}

private final class CandidatePostCaptureCanonicalCreation: @unchecked Sendable {
    private let lock = NSLock()
    private let root: URL
    private var created = false
    let sentinelBytes = Data("post-capture-canonical-sentinel".utf8)

    init(root: URL) { self.root = root }

    var didCreate: Bool { lock.withLock { created } }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            guard case .afterCandidateJournalCanonicalCapture = event else { return }
            let shouldCreate = lock.withLock { () -> Bool in
                guard !created else { return false }
                created = true
                return true
            }
            guard shouldCreate else { return }
            try sentinelBytes.write(
                to: root.appendingPathComponent(".transaction-candidates.json")
            )
        }
    }
}

private func assertAllLeaseMutationsRejected(
    _ lease: UpdateTransactionLease,
    store: UpdateArtifactStore,
    artifact: URL,
    handoffOwner: UpdateProcessIdentity,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    await XCTAssertThrowsErrorAsync({ try await lease.transition(to: .failed) }, file: file, line: line)
    await XCTAssertThrowsErrorAsync({ try await lease.handoff(to: handoffOwner) }, file: file, line: line)
    await XCTAssertThrowsErrorAsync({ try await lease.finish() }, file: file, line: line)
    await XCTAssertThrowsErrorAsync({
        _ = try await lease.registerOwnedArtifacts([artifact], using: store)
    }, file: file, line: line)
    await XCTAssertThrowsErrorAsync({
        _ = try await lease.quarantineRegisteredArtifacts(using: store)
    }, file: file, line: line)
    await XCTAssertThrowsErrorAsync({
        _ = try await lease.recoverPersistedQuarantine(using: store)
    }, file: file, line: line)
    await XCTAssertThrowsErrorAsync({
        _ = try await lease.quarantineOwnedArtifacts([artifact], using: store)
    }, file: file, line: line)
}

private func copyManifest(
    _ manifest: UpdateTransactionManifest,
    downloadRoot: URL
) -> UpdateTransactionManifest {
    UpdateTransactionManifest(
        transactionID: manifest.transactionID,
        leaseGeneration: manifest.leaseGeneration,
        gateIdentity: manifest.gateIdentity,
        owner: manifest.owner,
        targetVersion: manifest.targetVersion,
        expectedSHA256: manifest.expectedSHA256,
        phase: manifest.phase,
        downloadRoot: downloadRoot,
        archiveURL: manifest.archiveURL,
        stagingRoot: manifest.stagingRoot,
        installerScriptURL: manifest.installerScriptURL,
        startedAt: manifest.startedAt,
        updatedAt: manifest.updatedAt,
        quarantineRecords: manifest.quarantineRecords,
        retiredLockRecords: manifest.retiredLockRecords
    )
}

private func copyManifest(
    _ manifest: UpdateTransactionManifest,
    gateIdentity: UpdateGateIdentity?
) -> UpdateTransactionManifest {
    UpdateTransactionManifest(
        transactionID: manifest.transactionID,
        leaseGeneration: manifest.leaseGeneration,
        gateIdentity: gateIdentity,
        owner: manifest.owner,
        targetVersion: manifest.targetVersion,
        expectedSHA256: manifest.expectedSHA256,
        phase: manifest.phase,
        downloadRoot: manifest.downloadRoot,
        archiveURL: manifest.archiveURL,
        stagingRoot: manifest.stagingRoot,
        installerScriptURL: manifest.installerScriptURL,
        startedAt: manifest.startedAt,
        updatedAt: manifest.updatedAt,
        quarantineRecords: manifest.quarantineRecords,
        retiredLockRecords: manifest.retiredLockRecords
    )
}

private final class PublicationEvents: @unchecked Sendable {
    enum Event: Equatable {
        case manifestFile
        case manifestDirectory
        case rootDirectory
        case afterSwap
    }

    private let lock = NSLock()
    private var events: [Event] = []
    private let throwOnRootSync: Bool

    init(throwOnRootSync: Bool = false) {
        self.throwOnRootSync = throwOnRootSync
    }

    var snapshot: [Event] { lock.withLock { events } }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            let shouldThrow = lock.withLock {
                switch event {
                case .manifestFileSynced: events.append(.manifestFile)
                case .manifestDirectorySynced: events.append(.manifestDirectory)
                case .rootDirectorySynced: events.append(.rootDirectory)
                case .afterCanonicalSwap: events.append(.afterSwap)
                default: break
                }
                return throwOnRootSync && event.isRootDirectorySync
            }
            if shouldThrow { throw InjectedCoordinatorFailure() }
        }
    }
}

private extension UpdateTransactionCoordinatorEvent {
    var isRootDirectorySync: Bool {
        if case .rootDirectorySynced = self { return true }
        return false
    }
}

private final class GateReplacementInjection: @unchecked Sendable {
    private let lock = NSLock()
    private let root: URL
    private var didReplace = false

    init(root: URL) {
        self.root = root
    }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            guard case .afterGateValidation = event else { return }
            let shouldReplace = lock.withLock {
                guard !didReplace else { return false }
                didReplace = true
                return true
            }
            if shouldReplace { try replaceGate(in: root, suffix: "injected") }
        }
    }
}

private func replaceGate(in root: URL, suffix: String) throws {
    let gate = root.appendingPathComponent(".transaction-gate")
    try FileManager.default.moveItem(
        at: gate,
        to: root.appendingPathComponent(".transaction-gate.\(suffix)")
    )
    guard FileManager.default.createFile(atPath: gate.path, contents: Data()) else {
        throw InjectedCoordinatorFailure()
    }
}

private final class ClosedCandidateDescriptors: @unchecked Sendable {
    private let lock = NSLock()
    private var closed: [Bool] = []

    var results: [Bool] { lock.withLock { closed } }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            guard case .candidateDescriptorClosed(let descriptor) = event else { return }
            errno = 0
            let result = fcntl(descriptor, F_GETFD)
            lock.withLock { closed.append(result == -1 && errno == EBADF) }
        }
    }
}

private final class CanonicalReplacementInjection: @unchecked Sendable {
    private let root: URL
    let displacedLock: URL

    init(root: URL) {
        self.root = root
        self.displacedLock = root.appendingPathComponent("displaced-pinned-lock")
    }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            guard case .beforeCandidatePublication = event else { return }
            let canonical = root.appendingPathComponent(".transaction-lock")
            try FileManager.default.moveItem(at: canonical, to: displacedLock)
            try FileManager.default.createDirectory(at: canonical, withIntermediateDirectories: false)
            XCTAssertTrue(FileManager.default.createFile(
                atPath: canonical.appendingPathComponent("replacement-sentinel").path,
                contents: Data()
            ))
        }
    }
}

private final class RegisteredCommitReplacementInjection: @unchecked Sendable {
    private let root: URL
    let displacedLock: URL

    init(root: URL) {
        self.root = root
        self.displacedLock = root.appendingPathComponent("displaced-registered-lock")
    }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            guard case .beforeRegisteredQuarantineCommit(let canonical) = event else { return }
            try FileManager.default.moveItem(at: canonical, to: displacedLock)
            try FileManager.default.createDirectory(at: canonical, withIntermediateDirectories: false)
            guard FileManager.default.createFile(
                atPath: canonical.appendingPathComponent("replacement-sentinel").path,
                contents: Data()
            ) else {
                throw InjectedCoordinatorFailure()
            }
        }
    }
}

private final class CandidateReplacementInjection: @unchecked Sendable {
    private let lock = NSLock()
    private let root: URL
    private var storedReplacementURL: URL?

    init(root: URL) {
        self.root = root
    }

    var replacementURL: URL? { lock.withLock { storedReplacementURL } }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            switch event {
            case .beforeCandidatePublication(let candidate):
                try FileManager.default.createDirectory(
                    at: root.appendingPathComponent(".transaction-lock"),
                    withIntermediateDirectories: false
                )
                lock.withLock { storedReplacementURL = candidate }
            default:
                break
            }
        }
    }
}

private struct FileIdentity: Equatable {
    let device: UInt64
    let inode: UInt64

    init(device: UInt64, inode: UInt64) {
        self.device = device
        self.inode = inode
    }

    init(record: UpdateRetiredLockRecord) {
        device = record.device
        inode = record.inode
    }
}

private func fileIdentity(_ url: URL) throws -> FileIdentity {
    var info = stat()
    guard url.path.withCString({ Darwin.lstat($0, &info) }) == 0 else {
        throw CocoaError(.fileReadUnknown)
    }
    return FileIdentity(
        device: UInt64(bitPattern: Int64(info.st_dev)),
        inode: UInt64(info.st_ino)
    )
}

private func hasCandidateCaptureArtifacts(in root: URL) throws -> Bool {
    try FileManager.default.contentsOfDirectory(atPath: root.path).contains {
        $0 == ".transaction-candidates.capture.json"
            || $0.hasPrefix(".transaction-candidates.capture.tmp-")
            || $0.hasPrefix(".transaction-candidates.tmp-")
            || $0.hasPrefix(".transaction-candidates.quarantine-")
    }
}

private func XCTAssertThrowsErrorAsync(
    _ expression: () async throws -> Void,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        try await expression()
        XCTFail("expected error", file: file, line: line)
    } catch {}
}

private final class StubUpdateProcessIdentityChecker: UpdateProcessIdentityChecking, @unchecked Sendable {
    private let statuses: [Int32: UpdateProcessStatus]

    init(statuses: [Int32: UpdateProcessStatus]) {
        self.statuses = statuses
    }

    func status(for pid: Int32) -> UpdateProcessStatus {
        statuses[pid] ?? .unknown
    }
}

private final class LockedCoordinatorEvents: @unchecked Sendable {
    enum Event: Equatable {
        case manifestFileSynced
        case manifestDirectorySynced
        case beforeArtifactRename
    }

    private let lock = NSLock()
    private var events: [Event] = []

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            lock.withLock {
                switch event {
                case .manifestFileSynced: events.append(.manifestFileSynced)
                case .manifestDirectorySynced: events.append(.manifestDirectorySynced)
                default: break
                }
            }
        }
    }

    var snapshot: [Event] {
        lock.withLock { events }
    }

    func artifactStoreSystemCalls() -> UpdateArtifactStoreSystemCalls {
        var calls = UpdateArtifactStoreSystemCalls.live
        calls.observe = { [self] event in
            if case .beforeForwardRename = event {
                lock.withLock { events.append(.beforeArtifactRename) }
            }
        }
        return calls
    }
}
