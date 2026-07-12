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

    func testTwoGenerationRetiredSourceGraphFinalizesAllCarriedEvidence() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await makeTwoGenerationRetiredFixture(root: root)
        let secondRetiredManifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: fixture.secondRetired.appendingPathComponent("manifest.json"))
        )
        XCTAssertTrue(secondRetiredManifest.retiredLockRecords.contains {
            fixture.firstRetired.lastPathComponent == $0.relativeName
        })

        let report = try await fixture.recovery.recoverAtStartup(
            currentVersion: "3.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(fixture.owner)),
            now: Date(timeIntervalSince1970: 1_700_000_122)
        )
        XCTAssertEqual(report.disposition, .recovered)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.artifact.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.firstRetired.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.secondRetired.path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".transaction-lock").path
        ))
    }

    func testMultiSourceCompactionCrashResumesFromPersistedDeletedOutcome() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fault = RecoverySourceCompactionFault()
        let fixture = try await makeTwoGenerationRetiredFixture(
            root: root,
            observe: fault.observe
        )

        let interrupted = try await fixture.recovery.recoverAtStartup(
            currentVersion: "3.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(fixture.owner)),
            now: Date(timeIntervalSince1970: 1_700_000_125)
        )

        XCTAssertEqual(interrupted.disposition, .skippedAmbiguous)
        XCTAssertTrue(fault.didThrow)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.artifact.path))
        let interruptedFinalizations = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        ).records()
        XCTAssertEqual(interruptedFinalizations.count, 1)
        XCTAssertEqual(interruptedFinalizations.first?.state, .deleted)
        XCTAssertGreaterThan(interruptedFinalizations.first?.sources.count ?? 0, 1)

        let retry = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: fixture.owner,
            identityChecker: RecoveryProcessChecker(statuses: [:])
        )
        let recovered = try await retry.recoverAtStartup(
            currentVersion: "3.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(fixture.owner)),
            now: Date(timeIntervalSince1970: 1_700_000_126)
        )

        XCTAssertEqual(recovered.disposition, .recovered)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.firstRetired.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.secondRetired.path))
        XCTAssertTrue(try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        ).records().isEmpty)
    }

    func testArtifactIntentFaultBeforeAtomicPublicationLeavesNoExecutableRecord() async throws {
        try await assertAtomicRecoveryPublication(.artifact, point: .before)
    }

    func testArtifactIntentFaultAfterAtomicPublicationPersistsCompleteSourceSet() async throws {
        try await assertAtomicRecoveryPublication(.artifact, point: .after)
    }

    func testRetiredIntentFaultBeforeAtomicPublicationLeavesNoExecutableRecord() async throws {
        try await assertAtomicRecoveryPublication(.retiredLock, point: .before)
    }

    func testRetiredIntentFaultAfterAtomicPublicationPersistsCompleteSourceSet() async throws {
        try await assertAtomicRecoveryPublication(.retiredLock, point: .after)
    }

    private func assertAtomicRecoveryPublication(
        _ kind: RecoveryPublicationKind,
        point: RecoveryPublicationPoint
    ) async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fault = RecoveryPublicationFault(kind: kind, point: point)
        let fixture = try await makeTwoGenerationRetiredFixture(
            root: root,
            observe: fault.observe
        )
        let canonicalManifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: root.appendingPathComponent(
                ".transaction-lock/manifest.json"
            ))
        )
        let artifactRecord = try XCTUnwrap(canonicalManifest.quarantineRecords.first)
        let retiredRecord = try XCTUnwrap(canonicalManifest.retiredLockRecords.first(where: {
            $0.relativeName == fixture.firstRetired.lastPathComponent
        }))
        let expectedSources = try expectedRecoverySources(
            kind,
            artifactRecord: artifactRecord,
            retiredRecord: retiredRecord,
            retiredURLs: [fixture.firstRetired, fixture.secondRetired]
        )

        let interrupted = try await fixture.recovery.recoverAtStartup(
            currentVersion: "3.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(fixture.owner)),
            now: Date(timeIntervalSince1970: 1_700_000_134)
        )

        XCTAssertEqual(interrupted.disposition, .skippedAmbiguous, kind.rawValue)
        XCTAssertTrue(fault.didThrow, kind.rawValue)
        guard fault.didThrow else { return }
        let persisted = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        ).records()
        switch point {
        case .before:
            XCTAssertTrue(persisted.isEmpty, kind.rawValue)
        case .after:
            let record = try XCTUnwrap(persisted.first)
            XCTAssertEqual(persisted.count, 1, kind.rawValue)
            XCTAssertEqual(record.state, .prepared, kind.rawValue)
            XCTAssertEqual(record.sources, expectedSources, kind.rawValue)
            XCTAssertGreaterThan(record.sources.count, 1, kind.rawValue)
        }
        switch kind {
        case .artifact:
            guard case .quarantine = try fixture.store.locatePersistedArtifact(artifactRecord) else {
                return XCTFail("artifact must remain in exact quarantine")
            }
        case .retiredLock:
            XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.firstRetired.path))
        }

        let retry = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: fixture.owner,
            identityChecker: RecoveryProcessChecker(statuses: [:])
        )
        let recovered = try await retry.recoverAtStartup(
            currentVersion: "3.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(fixture.owner)),
            now: Date(timeIntervalSince1970: 1_700_000_135)
        )
        XCTAssertEqual(recovered.disposition, .recovered, kind.rawValue)
    }

    private func expectedRecoverySources(
        _ kind: RecoveryPublicationKind,
        artifactRecord: UpdateArtifactQuarantineRecord,
        retiredRecord: UpdateRetiredLockRecord,
        retiredURLs: [URL]
    ) throws -> [UpdateFinalizationSource] {
        var sources: [UpdateFinalizationSource] = switch kind {
        case .artifact:
            [.manifestQuarantine(
                lockRelativeName: ".transaction-lock",
                recordKey: artifactRecord.originalRelativeName
            )]
        case .retiredLock:
            [.manifestRetiredLock(
                lockRelativeName: ".transaction-lock",
                recordKey: retiredRecord.relativeName
            )]
        }
        for retiredURL in retiredURLs {
            let manifest = try JSONDecoder().decode(
                UpdateTransactionManifest.self,
                from: Data(contentsOf: retiredURL.appendingPathComponent("manifest.json"))
            )
            switch kind {
            case .artifact where manifest.quarantineRecords.contains(artifactRecord):
                sources.append(.manifestQuarantine(
                    lockRelativeName: retiredURL.lastPathComponent,
                    recordKey: artifactRecord.originalRelativeName
                ))
            case .retiredLock where manifest.retiredLockRecords.contains(retiredRecord):
                sources.append(.manifestRetiredLock(
                    lockRelativeName: retiredURL.lastPathComponent,
                    recordKey: retiredRecord.relativeName
                ))
            default:
                break
            }
        }
        return sources.sorted { sourceLockName($0) < sourceLockName($1) }
    }

    private func sourceLockName(_ source: UpdateFinalizationSource) -> String {
        switch source {
        case .manifestQuarantine(let lockRelativeName, _),
             .manifestRetiredLock(let lockRelativeName, _):
            lockRelativeName
        case .candidateJournalOwned, .lockRetirementJournal, .legacyJournal, .canonicalLock:
            ""
        }
    }

    func testCanonicalOnlySourceCompactionCrashUsesExactPersistedContinuationProof() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staleOwner = UpdateProcessIdentity(pid: 841, startSeconds: 101, startMicroseconds: 102)
        let fixture = try await makeTransaction(root: root, owner: staleOwner, phase: .finished)
        let current = UpdateProcessIdentity(pid: 842, startSeconds: 103, startMicroseconds: 104)
        let fault = RecoverySourceCompactionFault()
        let interruptedCoordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [staleOwner.pid: .absent]),
            observe: fault.observe
        )

        let interrupted = try await interruptedCoordinator.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_127)
        )

        XCTAssertEqual(interrupted.disposition, .skippedAmbiguous)
        XCTAssertTrue(fault.didThrow)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.artifact.path))
        let persisted = try XCTUnwrap(UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        ).records().first)
        XCTAssertEqual(persisted.state, .deleted)
        XCTAssertNotNil(persisted.proof.canonicalRecoveryTransactionID)
        XCTAssertNotNil(persisted.proof.canonicalRecoveryLockIdentity)

        let retry = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [:])
        )
        let recovered = try await retry.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_128)
        )

        XCTAssertEqual(recovered.disposition, .recovered)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".transaction-lock").path
        ))
    }

    func testUnrelatedResumedFinalizationCannotAuthorizeEmptyCanonicalCleanup() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staleOwner = UpdateProcessIdentity(pid: 843, startSeconds: 105, startMicroseconds: 106)
        let fixture = try await makeTransaction(root: root, owner: staleOwner, phase: .finished)
        let canonical = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        let manifestURL = canonical.appendingPathComponent("manifest.json")
        var manifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: manifestURL)
        )
        manifest.quarantineRecords = []
        try JSONEncoder().encode(manifest).write(to: manifestURL, options: .atomic)
        try FileManager.default.removeItem(at: fixture.artifact)
        let candidateName = ".transaction-candidate-\(UUID().uuidString)"
        let candidate = root.appendingPathComponent(candidateName, isDirectory: true)
        try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: false)
        let identity = try filesystemIdentity(at: candidate)
        let owned = try UpdatePendingCandidateRecord(
            owned: candidateName,
            device: identity.device,
            inode: identity.inode
        )
        try JSONEncoder().encode(UpdateCandidateJournal(records: [owned])).write(
            to: root.appendingPathComponent(".transaction-candidates.json")
        )
        _ = try UpdatePersistentFinalizationStore(root: root, validateGate: { true }).prepare(
            kind: .ownedCandidate,
            parent: .updatesRoot,
            relativeName: candidateName,
            identity: identity,
            source: .candidateJournalOwned(recordKey: candidateName),
            proof: proof()
        )
        let manifestBefore = try Data(contentsOf: manifestURL)
        let current = UpdateProcessIdentity(pid: 844, startSeconds: 107, startMicroseconds: 108)
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [staleOwner.pid: .absent])
        )

        let report = try await recovery.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_129)
        )

        XCTAssertEqual(report.disposition, .skippedAmbiguous)
        XCTAssertFalse(FileManager.default.fileExists(atPath: candidate.path))
        XCTAssertEqual(try Data(contentsOf: manifestURL), manifestBefore)
        XCTAssertTrue(FileManager.default.fileExists(atPath: canonical.path))
    }

    func testRetiredManifestExtraSourcesOutsideCanonicalGraphAreRejectedWithoutMutation() async throws {
        for extra in RetiredGraphExtra.allCases {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let firstOwner = UpdateProcessIdentity(pid: 834, startSeconds: 87, startMicroseconds: 88)
            let first = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: firstOwner,
                identityChecker: RecoveryProcessChecker(statuses: [firstOwner.pid: .live(firstOwner)])
            )
            guard case .new(let firstLease) = try await first.acquire(
                version: "1.0.0",
                sha: "one"
            ) else { return XCTFail("expected first lease") }
            let store = try UpdateArtifactStore(root: root)
            let artifact = try store.allocate(transactionID: await firstLease.transactionID)
            _ = try await firstLease.registerOwnedArtifacts([artifact], using: store)
            try Data("carried".utf8).write(to: artifact.appendingPathComponent("payload"))
            try await firstLease.finish()

            let secondOwner = UpdateProcessIdentity(pid: 835, startSeconds: 89, startMicroseconds: 90)
            let second = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: secondOwner,
                identityChecker: RecoveryProcessChecker(statuses: [firstOwner.pid: .absent])
            )
            guard case .reclaimStale(let secondLease, _, let retired) = try await second.acquire(
                version: "2.0.0",
                sha: "two"
            ) else { return XCTFail("expected second lease") }
            try await secondLease.finish()
            let retiredManifestURL = retired.appendingPathComponent("manifest.json")
            var retiredManifest = try JSONDecoder().decode(
                UpdateTransactionManifest.self,
                from: Data(contentsOf: retiredManifestURL)
            )
            switch extra {
            case .quarantine:
                let extraRoot = try store.allocate(transactionID: UUID())
                try Data("extra".utf8).write(to: extraRoot.appendingPathComponent("payload"))
                let identity = try filesystemIdentity(at: extraRoot)
                retiredManifest.quarantineRecords.append(try UpdateArtifactQuarantineRecord(
                    originalRelativeName: extraRoot.lastPathComponent,
                    quarantineRelativeName: UUID().uuidString,
                    device: identity.device,
                    inode: identity.inode
                ))
            case .retired:
                let extraName = ".transaction-candidate-\(UUID().uuidString)"
                let extraLock = root.appendingPathComponent(extraName, isDirectory: true)
                try FileManager.default.createDirectory(
                    at: extraLock,
                    withIntermediateDirectories: false
                )
                let identity = try filesystemIdentity(at: extraLock)
                retiredManifest.retiredLockRecords.append(try UpdateRetiredLockRecord(
                    relativeName: extraName,
                    device: identity.device,
                    inode: identity.inode
                ))
            case .selfReference:
                let identity = try filesystemIdentity(at: retired)
                retiredManifest.retiredLockRecords.append(try UpdateRetiredLockRecord(
                    relativeName: retired.lastPathComponent,
                    device: identity.device,
                    inode: identity.inode
                ))
            }
            try JSONEncoder().encode(retiredManifest).write(
                to: retiredManifestURL,
                options: .atomic
            )
            let before = try exactTreeSnapshot(root)

            let report = try await second.recoverAtStartup(
                currentVersion: "2.0.0",
                artifactStore: store,
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(secondOwner)),
                now: Date(timeIntervalSince1970: 1_700_000_123)
            )

            XCTAssertEqual(report.disposition, .skippedAmbiguous, "\(extra)")
            XCTAssertEqual(try exactTreeSnapshot(root), before, "\(extra)")
        }
    }

    func testRetiredManifestCycleIsRejectedBeforeAnySourceMutation() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let firstOwner = UpdateProcessIdentity(pid: 836, startSeconds: 91, startMicroseconds: 92)
        let first = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: firstOwner,
            identityChecker: RecoveryProcessChecker(statuses: [firstOwner.pid: .live(firstOwner)])
        )
        guard case .new(let firstLease) = try await first.acquire(version: "1.0.0", sha: "one") else {
            return XCTFail("expected first lease")
        }
        let store = try UpdateArtifactStore(root: root)
        let artifact = try store.allocate(transactionID: await firstLease.transactionID)
        _ = try await firstLease.registerOwnedArtifacts([artifact], using: store)
        try await firstLease.finish()
        let secondOwner = UpdateProcessIdentity(pid: 837, startSeconds: 93, startMicroseconds: 94)
        let second = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: secondOwner,
            identityChecker: RecoveryProcessChecker(statuses: [firstOwner.pid: .absent])
        )
        guard case .reclaimStale(let secondLease, _, let firstRetiredURL) = try await second.acquire(
            version: "2.0.0",
            sha: "two"
        ) else { return XCTFail("expected second lease") }
        try await secondLease.finish()

        let canonicalURL = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        let canonicalManifestURL = canonicalURL.appendingPathComponent("manifest.json")
        var canonicalManifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: canonicalManifestURL)
        )
        let firstRecord = try XCTUnwrap(canonicalManifest.retiredLockRecords.first)
        let secondName = ".transaction-candidate-\(UUID().uuidString)"
        let secondRetiredURL = root.appendingPathComponent(secondName, isDirectory: true)
        try FileManager.default.createDirectory(at: secondRetiredURL, withIntermediateDirectories: false)
        let secondIdentity = try filesystemIdentity(at: secondRetiredURL)
        let secondRecord = try UpdateRetiredLockRecord(
            relativeName: secondName,
            device: secondIdentity.device,
            inode: secondIdentity.inode
        )
        canonicalManifest.retiredLockRecords.append(secondRecord)
        try JSONEncoder().encode(canonicalManifest).write(to: canonicalManifestURL, options: .atomic)

        let firstManifestURL = firstRetiredURL.appendingPathComponent("manifest.json")
        var firstManifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: firstManifestURL)
        )
        firstManifest.retiredLockRecords = [secondRecord]
        try JSONEncoder().encode(firstManifest).write(to: firstManifestURL, options: .atomic)
        var secondManifest = firstManifest
        secondManifest.retiredLockRecords = [firstRecord]
        try JSONEncoder().encode(secondManifest).write(
            to: secondRetiredURL.appendingPathComponent("manifest.json")
        )
        let before = try exactTreeSnapshot(root)

        let report = try await second.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(secondOwner)),
            now: Date(timeIntervalSince1970: 1_700_000_124)
        )

        XCTAssertEqual(report.disposition, .skippedAmbiguous)
        XCTAssertEqual(try exactTreeSnapshot(root), before)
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

    func testMalformedCanonicalEntryRetainsOwnedCandidateJournalByteForByte() async throws {
        for canonicalKind in MalformedCanonicalKind.allCases {
            let root = try temporaryDirectory()
            let outside = try temporaryDirectory()
            defer {
                try? FileManager.default.removeItem(at: root)
                try? FileManager.default.removeItem(at: outside)
            }
            let store = try UpdateArtifactStore(root: root)
            let current = UpdateProcessIdentity(pid: 829, startSeconds: 77, startMicroseconds: 78)
            let recovery = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: current,
                identityChecker: RecoveryProcessChecker(statuses: [:])
            )
            let candidateName = ".transaction-candidate-\(UUID().uuidString)"
            let candidate = root.appendingPathComponent(candidateName, isDirectory: true)
            try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: false)
            try Data("candidate".utf8).write(to: candidate.appendingPathComponent("payload"))
            let identity = try filesystemIdentity(at: candidate)
            let owned = try UpdatePendingCandidateRecord(
                owned: candidateName,
                device: identity.device,
                inode: identity.inode
            )
            try JSONEncoder().encode(UpdateCandidateJournal(records: [owned])).write(
                to: root.appendingPathComponent(".transaction-candidates.json")
            )
            _ = try UpdatePersistentFinalizationStore(
                root: root,
                validateGate: { true }
            ).prepare(
                kind: .ownedCandidate,
                parent: .updatesRoot,
                relativeName: candidateName,
                identity: identity,
                source: .candidateJournalOwned(recordKey: candidateName),
                proof: proof()
            )
            let canonical = root.appendingPathComponent(".transaction-lock")
            switch canonicalKind {
            case .regular:
                try Data("malformed-lock".utf8).write(to: canonical)
            case .symlink:
                try Data("outside".utf8).write(to: outside.appendingPathComponent("marker"))
                try FileManager.default.createSymbolicLink(at: canonical, withDestinationURL: outside)
            }
            let rootBefore = try exactTreeSnapshot(root)
            let outsideBefore = try exactTreeSnapshot(outside)

            let report = try await recovery.recoverAtStartup(
                currentVersion: "2.0.0",
                artifactStore: store,
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
                now: Date(timeIntervalSince1970: 1_700_000_120)
            )

            XCTAssertEqual(report.disposition, .skippedAmbiguous, "\(canonicalKind)")
            XCTAssertEqual(try exactTreeSnapshot(root), rootBefore, "\(canonicalKind)")
            XCTAssertEqual(try exactTreeSnapshot(outside), outsideBefore, "\(canonicalKind)")
        }
    }

    func testUnreadableCanonicalDirectoryCannotFallThroughToOrphanRecovery() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try UpdateArtifactStore(root: root)
        let current = UpdateProcessIdentity(pid: 830, startSeconds: 79, startMicroseconds: 80)
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [:])
        )
        let candidateName = ".transaction-candidate-\(UUID().uuidString)"
        let candidate = root.appendingPathComponent(candidateName, isDirectory: true)
        try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: false)
        let payload = Data("candidate".utf8)
        try payload.write(to: candidate.appendingPathComponent("payload"))
        let identity = try filesystemIdentity(at: candidate)
        let owned = try UpdatePendingCandidateRecord(
            owned: candidateName,
            device: identity.device,
            inode: identity.inode
        )
        let journalData = try JSONEncoder().encode(UpdateCandidateJournal(records: [owned]))
        let journalURL = root.appendingPathComponent(".transaction-candidates.json")
        try journalData.write(to: journalURL)
        _ = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        ).prepare(
            kind: .ownedCandidate,
            parent: .updatesRoot,
            relativeName: candidateName,
            identity: identity,
            source: .candidateJournalOwned(recordKey: candidateName),
            proof: proof()
        )
        let canonical = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        try FileManager.default.createDirectory(at: canonical, withIntermediateDirectories: false)
        guard chmod(canonical.path, 0) == 0 else { throw RecoveryFixtureError.unexpectedAcquisition }
        defer { _ = chmod(canonical.path, S_IRWXU) }

        let report = try await recovery.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_121)
        )

        XCTAssertEqual(report.disposition, .skippedAmbiguous)
        XCTAssertEqual(try Data(contentsOf: candidate.appendingPathComponent("payload")), payload)
        XCTAssertEqual(try Data(contentsOf: journalURL), journalData)
    }

    func testD4RetiredWholeLockRecordIsProvenAndFinalizedFromFixedJournal() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = UpdateProcessIdentity(pid: 814, startSeconds: 47, startMicroseconds: 48)
        let fixture = try await makeD4RetirementFixture(root: root, owner: helper)
        let retiredURL = root.appendingPathComponent(fixture.destination, isDirectory: true)
        try FileManager.default.moveItem(at: fixture.canonical, to: retiredURL)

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

    func testD4RetirementJournalSourceSideCrashIsRecoveredFromCanonicalLock() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = UpdateProcessIdentity(pid: 827, startSeconds: 73, startMicroseconds: 74)
        let fixture = try await makeD4RetirementFixture(root: root, owner: helper)

        let current = UpdateProcessIdentity(pid: 828, startSeconds: 75, startMicroseconds: 76)
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .absent])
        )

        let report = try await recovery.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_119)
        )

        XCTAssertEqual(report.disposition, .recovered)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.canonical.path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(fixture.destination).path
        ))
        let remainingRetirements = try await recovery.pendingLockRetirementRecords()
        XCTAssertTrue(remainingRetirements.isEmpty)
    }

    func testD4SourceCompactionCrashResumesPreparedLockFinalization() async throws {
        for point in D4SourceCompactionFaultPoint.allCases {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let helper = UpdateProcessIdentity(pid: 831, startSeconds: 81, startMicroseconds: 82)
            let fixture = try await makeD4RetirementFixture(root: root, owner: helper)
            let current = UpdateProcessIdentity(pid: 832, startSeconds: 83, startMicroseconds: 84)
            let fault = D4SourceCompactionFault(point: point)
            let interruptedCoordinator = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: current,
                identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .absent]),
                observe: fault.observe
            )

            let interrupted = try await interruptedCoordinator.recoverAtStartup(
                currentVersion: "2.0.0",
                artifactStore: fixture.store,
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
                now: Date(timeIntervalSince1970: 1_700_000_129)
            )

            XCTAssertEqual(interrupted.disposition, .skippedAmbiguous, point.rawValue)
            XCTAssertTrue(fault.didThrow, point.rawValue)
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: fixture.canonical.path),
                point.rawValue
            )
            let persisted = try XCTUnwrap(UpdatePersistentFinalizationStore(
                root: root,
                validateGate: { true }
            ).records().first)
            XCTAssertEqual(persisted.state, .prepared, point.rawValue)

            let retry = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: current,
                identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .absent])
            )
            let recovered = try await retry.recoverAtStartup(
                currentVersion: "2.0.0",
                artifactStore: fixture.store,
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
                now: Date(timeIntervalSince1970: 1_700_000_130)
            )

            XCTAssertEqual(recovered.disposition, .recovered, point.rawValue)
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: fixture.canonical.path),
                point.rawValue
            )
            let remainingRetirements = try await retry.pendingLockRetirementRecords()
            XCTAssertTrue(remainingRetirements.isEmpty, point.rawValue)
            XCTAssertTrue(try UpdatePersistentFinalizationStore(
                root: root,
                validateGate: { true }
            ).records().isEmpty, point.rawValue)
        }
    }

    func testD4CanonicalDeleteBeforeOutcomeRetryCompletesMetadata() async throws {
        try await assertD4PostDeleteRetry(.afterRemoval, location: .canonical)
    }

    func testD4RetiredDeleteBeforeOutcomeRetryCompletesMetadata() async throws {
        try await assertD4PostDeleteRetry(.afterRemoval, location: .retired)
    }

    func testD4CanonicalDeletedOutcomeBeforeJournalCompactionRetries() async throws {
        try await assertD4PostDeleteRetry(.afterDeletedOutcome, location: .canonical)
    }

    func testD4RetiredDeletedOutcomeBeforeJournalCompactionRetries() async throws {
        try await assertD4PostDeleteRetry(.afterDeletedOutcome, location: .retired)
    }

    func testD4CanonicalJournalCompactedBeforeOutcomeRemovalRetries() async throws {
        try await assertD4PostDeleteRetry(.afterJournalCompaction, location: .canonical)
    }

    func testD4RetiredJournalCompactedBeforeOutcomeRemovalRetries() async throws {
        try await assertD4PostDeleteRetry(.afterJournalCompaction, location: .retired)
    }

    func testD4MissingCanonicalRejectsChangedRetirementTokenWithoutMutation() async throws {
        try await assertD4MissingTargetRejectsChangedRetirementToken(location: .canonical)
    }

    func testD4MissingRetiredRejectsChangedRetirementTokenWithoutMutation() async throws {
        try await assertD4MissingTargetRejectsChangedRetirementToken(location: .retired)
    }

    func testD4ExistingCanonicalRejectsChangedRetirementTokenWithoutMutation() async throws {
        try await assertD4ExistingTargetRejectsChangedRetirementToken(location: .canonical)
    }

    func testD4ExistingRetiredRejectsChangedRetirementTokenWithoutMutation() async throws {
        try await assertD4ExistingTargetRejectsChangedRetirementToken(location: .retired)
    }

    private func assertD4MissingTargetRejectsChangedRetirementToken(
        location: D4LockLocation
    ) async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = UpdateProcessIdentity(pid: 858, startSeconds: 127, startMicroseconds: 128)
        let fixture = try await makeD4RetirementFixture(root: root, owner: helper)
        let target: URL
        switch location {
        case .canonical:
            target = fixture.canonical
        case .retired:
            target = root.appendingPathComponent(fixture.destination, isDirectory: true)
            try FileManager.default.moveItem(at: fixture.canonical, to: target)
        }
        let manifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: target.appendingPathComponent("manifest.json"))
        )
        let finalization = semanticRecord(
            kind: .installedRetiredLock,
            parent: .updatesRoot,
            relativeName: target.lastPathComponent,
            identity: try filesystemIdentity(at: target),
            sources: [.lockRetirementJournal(recordKey: fixture.destination)],
            proof: try completeD4Proof(manifest: manifest),
            state: .deleted
        )
        try JSONEncoder().encode(
            UpdateFinalizationJournal(records: [finalization])
        ).write(to: root.appendingPathComponent(".update-finalization.json"))
        _ = try replaceD4RetirementJournalToken(root: root, token: UUID())
        try FileManager.default.removeItem(at: target)
        let before = try exactTreeSnapshot(root)
        let current = UpdateProcessIdentity(pid: 859, startSeconds: 129, startMicroseconds: 130)
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .absent])
        )

        let report = try await recovery.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_144)
        )

        XCTAssertEqual(report.disposition, .skippedAmbiguous, "\(location)")
        XCTAssertEqual(report.finalizedObjects, 0, "\(location)")
        XCTAssertEqual(try exactTreeSnapshot(root), before, "\(location)")
    }

    private func assertD4ExistingTargetRejectsChangedRetirementToken(
        location: D4LockLocation
    ) async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = UpdateProcessIdentity(pid: 860, startSeconds: 131, startMicroseconds: 132)
        let fixture = try await makeD4RetirementFixture(root: root, owner: helper)
        let target: URL
        switch location {
        case .canonical:
            target = fixture.canonical
        case .retired:
            target = root.appendingPathComponent(fixture.destination, isDirectory: true)
            try FileManager.default.moveItem(at: fixture.canonical, to: target)
        }
        let manifestURL = target.appendingPathComponent("manifest.json")
        var manifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: manifestURL)
        )
        let finalization = semanticRecord(
            kind: .installedRetiredLock,
            parent: .updatesRoot,
            relativeName: target.lastPathComponent,
            identity: try filesystemIdentity(at: target),
            sources: [.lockRetirementJournal(recordKey: fixture.destination)],
            proof: try completeD4Proof(manifest: manifest)
        )
        try JSONEncoder().encode(
            UpdateFinalizationJournal(records: [finalization])
        ).write(to: root.appendingPathComponent(".update-finalization.json"))
        let changedToken = UUID()
        manifest.installHandoffToken = changedToken
        try JSONEncoder().encode(manifest).write(to: manifestURL, options: .atomic)
        _ = try replaceD4RetirementJournalToken(root: root, token: changedToken)
        let before = try exactTreeSnapshot(root)
        let current = UpdateProcessIdentity(pid: 861, startSeconds: 133, startMicroseconds: 134)
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .absent])
        )

        let report = try await recovery.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_145)
        )

        XCTAssertEqual(report.disposition, .skippedAmbiguous, "\(location)")
        XCTAssertEqual(report.finalizedObjects, 0, "\(location)")
        XCTAssertEqual(try exactTreeSnapshot(root), before, "\(location)")
    }

    func testD4MalformedDestinationDoesNotLeakCanonicalLockDescriptor() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = UpdateProcessIdentity(pid: 856, startSeconds: 123, startMicroseconds: 124)
        let fixture = try await makeD4RetirementFixture(root: root, owner: helper)
        try Data("not a directory".utf8).write(
            to: root.appendingPathComponent(fixture.destination)
        )
        let current = UpdateProcessIdentity(pid: 857, startSeconds: 125, startMicroseconds: 126)
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .absent])
        )
        let beforeTree = try exactTreeSnapshot(root)
        let beforeDescriptors = try matchingOpenDescriptorCount(for: fixture.canonical)

        for attempt in 0..<5 {
            let report = try await recovery.recoverAtStartup(
                currentVersion: "2.0.0",
                artifactStore: fixture.store,
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
                now: Date(timeIntervalSince1970: 1_700_000_143 + Double(attempt))
            )
            XCTAssertEqual(report.disposition, .skippedAmbiguous)
        }

        XCTAssertEqual(try exactTreeSnapshot(root), beforeTree)
        XCTAssertEqual(
            try matchingOpenDescriptorCount(for: fixture.canonical),
            beforeDescriptors
        )
    }

    private func assertD4PostDeleteRetry(
        _ window: D4PostDeleteWindow,
        location: D4LockLocation
    ) async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = UpdateProcessIdentity(pid: 850, startSeconds: 111, startMicroseconds: 112)
        let fixture = try await makeD4RetirementFixture(root: root, owner: helper)
        let target: URL
        switch location {
        case .canonical:
            target = fixture.canonical
        case .retired:
            target = root.appendingPathComponent(fixture.destination, isDirectory: true)
            try FileManager.default.moveItem(at: fixture.canonical, to: target)
        }
        let current = UpdateProcessIdentity(pid: 851, startSeconds: 113, startMicroseconds: 114)
        let fault = D4PostDeleteFault(window: window)
        let interrupted = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .absent]),
            observe: fault.observe
        )

        let report = try await interrupted.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_136)
        )

        XCTAssertEqual(report.disposition, .skippedAmbiguous, "\(window)-\(location)")
        XCTAssertTrue(fault.didThrow, "\(window)-\(location)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        let finalizations = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        ).records()
        XCTAssertEqual(finalizations.count, 1)
        XCTAssertEqual(
            finalizations.first?.state,
            window == .afterRemoval ? .prepared : .deleted
        )
        let candidateJournal = try JSONDecoder().decode(
            UpdateCandidateJournal.self,
            from: Data(contentsOf: root.appendingPathComponent(".transaction-candidates.json"))
        )
        XCTAssertEqual(
            candidateJournal.lockRetirementRecords.count,
            window == .afterJournalCompaction ? 0 : 1
        )

        let retry = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .absent])
        )
        let recovered = try await retry.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_137)
        )

        XCTAssertEqual(recovered.disposition, .recovered, "\(window)-\(location)")
        XCTAssertTrue(try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        ).records().isEmpty)
        let compacted = try JSONDecoder().decode(
            UpdateCandidateJournal.self,
            from: Data(contentsOf: root.appendingPathComponent(".transaction-candidates.json"))
        )
        XCTAssertTrue(compacted.lockRetirementRecords.isEmpty)
    }

    func testD4LegacyPreparedProofFaultBeforeUpgradeRetries() async throws {
        try await assertD4LegacyPreparedProofUpgradeFault(.before)
    }

    func testD4LegacyPreparedProofFaultAfterUpgradeRetries() async throws {
        try await assertD4LegacyPreparedProofUpgradeFault(.after)
    }

    private func assertD4LegacyPreparedProofUpgradeFault(
        _ point: D4ProofUpgradeFaultPoint
    ) async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = UpdateProcessIdentity(pid: 852, startSeconds: 115, startMicroseconds: 116)
        let fixture = try await makeD4RetirementFixture(root: root, owner: helper)
        let manifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: fixture.canonical.appendingPathComponent("manifest.json"))
        )
        let legacyProof = UpdateActiveOperationProof(
            currentInstance: UpdateProcessIdentity(
                pid: 853,
                startSeconds: 117,
                startMicroseconds: 118
            ),
            checkedAt: Date(timeIntervalSince1970: 1_700_000_138),
            completedInstallTransactionID: manifest.transactionID,
            completedInstallTargetVersion: manifest.targetVersion
        )
        let finalizer = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        )
        let prepared = semanticRecord(
            kind: .installedRetiredLock,
            parent: .updatesRoot,
            relativeName: ".transaction-lock",
            identity: try filesystemIdentity(at: fixture.canonical),
            sources: [.lockRetirementJournal(recordKey: fixture.destination)],
            proof: legacyProof,
            state: .prepared
        )
        try JSONEncoder().encode(
            UpdateFinalizationJournal(records: [prepared])
        ).write(
            to: root.appendingPathComponent(".update-finalization.json")
        )
        let current = UpdateProcessIdentity(pid: 853, startSeconds: 117, startMicroseconds: 118)
        let fault = D4ProofUpgradeFault(point: point)
        let interrupted = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .absent]),
            observe: fault.observe
        )

        let report = try await interrupted.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_139)
        )

        XCTAssertEqual(report.disposition, .skippedAmbiguous)
        XCTAssertTrue(fault.didThrow)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.canonical.path))
        let interruptedRecord = try XCTUnwrap(finalizer.records().first)
        XCTAssertEqual(interruptedRecord.id, prepared.id)
        XCTAssertEqual(interruptedRecord.state, .prepared)
        XCTAssertEqual(
            interruptedRecord.proof.completedInstallCurrentArtifactRecord == nil,
            point == .before
        )
        XCTAssertEqual(
            interruptedRecord.proof.completedInstallHandoffToken == nil,
            point == .before
        )

        let retry = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .absent])
        )
        let recovered = try await retry.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_140)
        )
        XCTAssertEqual(recovered.disposition, .recovered)
        XCTAssertTrue(try finalizer.records().isEmpty)
    }

    func testD4LegacyPreparedMissingTargetRetainsUnverifiableMetadata() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = UpdateProcessIdentity(pid: 854, startSeconds: 119, startMicroseconds: 120)
        let fixture = try await makeD4RetirementFixture(root: root, owner: helper)
        let manifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: fixture.canonical.appendingPathComponent("manifest.json"))
        )
        let finalizer = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        )
        let prepared = semanticRecord(
            kind: .installedRetiredLock,
            parent: .updatesRoot,
            relativeName: ".transaction-lock",
            identity: try filesystemIdentity(at: fixture.canonical),
            sources: [.lockRetirementJournal(recordKey: fixture.destination)],
            proof: UpdateActiveOperationProof(
                currentInstance: UpdateProcessIdentity(
                    pid: 855,
                    startSeconds: 121,
                    startMicroseconds: 122
                ),
                checkedAt: Date(timeIntervalSince1970: 1_700_000_141),
                completedInstallTransactionID: manifest.transactionID,
                completedInstallTargetVersion: manifest.targetVersion
            ),
            state: .prepared
        )
        try JSONEncoder().encode(
            UpdateFinalizationJournal(records: [prepared])
        ).write(
            to: root.appendingPathComponent(".update-finalization.json")
        )
        try FileManager.default.removeItem(at: fixture.canonical)
        let before = try exactTreeSnapshot(root)
        let current = UpdateProcessIdentity(pid: 855, startSeconds: 121, startMicroseconds: 122)
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .absent])
        )

        let report = try await recovery.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_142)
        )

        XCTAssertEqual(report.disposition, .skippedAmbiguous)
        XCTAssertEqual(report.finalizedObjects, 0)
        XCTAssertEqual(try exactTreeSnapshot(root), before)
        XCTAssertEqual(try finalizer.records(), [prepared])
        let journal = try JSONDecoder().decode(
            UpdateCandidateJournal.self,
            from: Data(contentsOf: root.appendingPathComponent(".transaction-candidates.json"))
        )
        XCTAssertEqual(journal.lockRetirementRecords.count, 1)
    }

    func testD4PreparedRetryRevalidatesLiveHelper() async throws {
        try await assertD4PreparedRetry(.liveHelper)
    }

    func testD4PreparedRetryRevalidatesUnknownHelper() async throws {
        try await assertD4PreparedRetry(.unknownHelper)
    }

    func testD4PreparedRetryRevalidatesLowerCurrentVersion() async throws {
        try await assertD4PreparedRetry(.lowerCurrentVersion)
    }

    func testD4PreparedRetryRevalidatesReappearedArtifact() async throws {
        try await assertD4PreparedRetry(.artifactReappeared)
    }

    func testD4PreparedRetryRevalidatesChangedHandoffToken() async throws {
        try await assertD4PreparedRetry(.handoffTokenChanged)
    }

    func testD4PreparedRetryRejectsZeroStagingIdentity() async throws {
        try await assertD4PreparedRetry(.zeroStagingIdentity)
    }

    func testD4PreparedRetryRejectsZeroStagedAppIdentity() async throws {
        try await assertD4PreparedRetry(.zeroStagedAppIdentity)
    }

    func testD4PreparedRetryRejectsZeroInstallerScriptIdentity() async throws {
        try await assertD4PreparedRetry(.zeroInstallerScriptIdentity)
    }

    private func assertD4PreparedRetry(_ retryCase: D4PreparedRetryCase) async throws {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let helper = UpdateProcessIdentity(pid: 833, startSeconds: 85, startMicroseconds: 86)
            let fixture = try await makeD4RetirementFixture(root: root, owner: helper)
            let current = UpdateProcessIdentity(pid: 834, startSeconds: 87, startMicroseconds: 88)
            let fault = D4SourceCompactionFault(point: .before)
            let interruptedCoordinator = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: current,
                identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .absent]),
                observe: fault.observe
            )
            let interrupted = try await interruptedCoordinator.recoverAtStartup(
                currentVersion: "2.0.0",
                artifactStore: fixture.store,
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
                now: Date(timeIntervalSince1970: 1_700_000_131)
            )
            XCTAssertEqual(interrupted.disposition, .skippedAmbiguous, retryCase.rawValue)
            XCTAssertTrue(fault.didThrow, retryCase.rawValue)
            XCTAssertEqual(try UpdatePersistentFinalizationStore(
                root: root,
                validateGate: { true }
            ).records().first?.state, .prepared, retryCase.rawValue)

            let manifestURL = fixture.canonical.appendingPathComponent("manifest.json")
            var manifest = try JSONDecoder().decode(
                UpdateTransactionManifest.self,
                from: Data(contentsOf: manifestURL)
            )
            switch retryCase {
            case .liveHelper, .unknownHelper, .lowerCurrentVersion:
                break
            case .artifactReappeared:
                try FileManager.default.createDirectory(
                    at: root.appendingPathComponent(
                        manifest.transactionID.uuidString,
                        isDirectory: true
                    ),
                    withIntermediateDirectories: false
                )
            case .handoffTokenChanged:
                manifest.installHandoffToken = UUID()
                try JSONEncoder().encode(manifest).write(to: manifestURL, options: .atomic)
            case .zeroStagingIdentity:
                manifest.stagingRootIdentity = UpdateFilesystemIdentity(device: 0, inode: 0)
                try JSONEncoder().encode(manifest).write(to: manifestURL, options: .atomic)
            case .zeroStagedAppIdentity:
                manifest.stagedAppIdentity = UpdateFilesystemIdentity(device: 0, inode: 0)
                try JSONEncoder().encode(manifest).write(to: manifestURL, options: .atomic)
            case .zeroInstallerScriptIdentity:
                manifest.installerScriptIdentity = UpdateFilesystemIdentity(device: 0, inode: 0)
                try JSONEncoder().encode(manifest).write(to: manifestURL, options: .atomic)
            }
            let helperStatus: UpdateProcessStatus = switch retryCase {
            case .liveHelper: .live(helper)
            case .unknownHelper: .unknown
            default: .absent
            }
            let currentVersion = switch retryCase {
            case .lowerCurrentVersion: "1.0.0"
            default: "2.0.0"
            }
            let expected: UpdateStartupRecoveryDisposition = switch retryCase {
            case .liveHelper, .unknownHelper: .needsInstallRecovery
            default: .skippedAmbiguous
            }
            let before = try exactTreeSnapshot(root)
            let retry = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: current,
                identityChecker: RecoveryProcessChecker(statuses: [helper.pid: helperStatus])
            )

            let report = try await retry.recoverAtStartup(
                currentVersion: currentVersion,
                artifactStore: fixture.store,
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
                now: Date(timeIntervalSince1970: 1_700_000_132)
            )

            XCTAssertEqual(report.disposition, expected, retryCase.rawValue)
            XCTAssertEqual(try exactTreeSnapshot(root), before, retryCase.rawValue)
    }

    func testD4RetirementJournalSourceSideAmbiguityIsPreservedByteForByte() async throws {
        let helper = UpdateProcessIdentity(pid: 829, startSeconds: 77, startMicroseconds: 78)
        let cases: [(String, UpdateProcessStatus, String, Bool, UpdateStartupRecoveryDisposition)] = [
            ("live helper", .live(helper), "2.0.0", false, .needsInstallRecovery),
            ("unknown helper", .unknown, "2.0.0", false, .needsInstallRecovery),
            ("lower current version", .absent, "1.0.0", false, .skippedAmbiguous),
            ("incomplete handoff proof", .absent, "2.0.0", true, .skippedAmbiguous),
        ]

        for (name, helperStatus, currentVersion, omitProof, expectedDisposition) in cases {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let fixture = try await makeD4RetirementFixture(
                root: root,
                owner: helper,
                omitInstallerProof: omitProof
            )

            let current = UpdateProcessIdentity(pid: 830, startSeconds: 79, startMicroseconds: 80)
            let recovery = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: current,
                identityChecker: RecoveryProcessChecker(
                    statuses: [helper.pid: helperStatus]
                )
            )
            let before = try exactTreeSnapshot(root)

            let report = try await recovery.recoverAtStartup(
                currentVersion: currentVersion,
                artifactStore: fixture.store,
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
                now: Date(timeIntervalSince1970: 1_700_000_120)
            )

            XCTAssertEqual(report.disposition, expectedDisposition, name)
            XCTAssertEqual(try exactTreeSnapshot(root), before, name)
        }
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

    func testCarriedInstallRejectsZeroStagingIdentityWithoutMutation() async throws {
        try await assertCarriedInstallRejectsZeroIdentity(.stagingRoot)
    }

    func testCarriedInstallRejectsZeroStagedAppIdentityWithoutMutation() async throws {
        try await assertCarriedInstallRejectsZeroIdentity(.stagedApp)
    }

    func testCarriedInstallRejectsZeroInstallerScriptIdentityWithoutMutation() async throws {
        try await assertCarriedInstallRejectsZeroIdentity(.installerScript)
    }

    private func assertCarriedInstallRejectsZeroIdentity(
        _ field: D4RequiredIdentityField
    ) async throws {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let helper = UpdateProcessIdentity(pid: 835, startSeconds: 89, startMicroseconds: 90)
            let coordinator = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: helper,
                identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .live(helper)])
            )
            guard case .new(let lease) = try await coordinator.acquire(
                version: "2.0.0",
                sha: "abc"
            ) else { return XCTFail("expected lease") }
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
            switch field {
            case .stagingRoot:
                manifest.stagingRootIdentity = UpdateFilesystemIdentity(device: 0, inode: 0)
            case .stagedApp:
                manifest.stagedAppIdentity = UpdateFilesystemIdentity(device: 0, inode: 0)
            case .installerScript:
                manifest.installerScriptIdentity = UpdateFilesystemIdentity(device: 0, inode: 0)
            }
            manifest.installUpdatesRootIdentity = store.rootIdentity
            manifest.installCanonicalLockIdentity = try filesystemIdentity(at: canonical)
            manifest.installLockRetirementDestination = ".transaction-retired-\(UUID().uuidString)"
            manifest.hasCarriedQuarantineRecords = true
            try JSONEncoder().encode(manifest).write(to: manifestURL, options: .atomic)
            try FileManager.default.removeItem(at: currentRoot)
            let before = try exactTreeSnapshot(root)
            let current = UpdateProcessIdentity(pid: 836, startSeconds: 91, startMicroseconds: 92)
            let recovery = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: current,
                identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .absent])
            )

            let report = try await recovery.recoverAtStartup(
                currentVersion: "2.0.0",
                artifactStore: store,
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
                now: Date(timeIntervalSince1970: 1_700_000_133)
            )

            XCTAssertEqual(report.disposition, .needsInstallRecovery, field.rawValue)
            XCTAssertEqual(try exactTreeSnapshot(root), before, field.rawValue)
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

    func testLegacyRenameRejectsRootParentAndTrashNamespaceReplacementBeforeMutation() throws {
        for target in LegacyNamespaceTarget.allCases {
            let root = try temporaryDirectory()
            let outside = try temporaryDirectory()
            defer {
                try? FileManager.default.removeItem(at: root)
                try? FileManager.default.removeItem(at: outside)
            }
            _ = try UpdateArtifactStore(root: root)
            let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
            let staging = root.appendingPathComponent("Staging", isDirectory: true)
            try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: false)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            let parentKind: LegacyUpdateSweepRecord.Parent = target == .staging
                ? .staging : .downloads
            let originalName = target == .staging ? "7.8.9" : UUID().uuidString
            let parent = parentKind == .staging ? staging : downloads
            let artifact = parent.appendingPathComponent(originalName, isDirectory: true)
            try FileManager.default.createDirectory(at: artifact, withIntermediateDirectories: false)
            try Data("keep".utf8).write(to: artifact.appendingPathComponent("payload"))
            let record = LegacyUpdateSweepRecord(
                id: UUID(),
                parent: parentKind,
                originalName: originalName,
                quarantineName: UUID().uuidString,
                identity: try filesystemIdentity(at: artifact),
                isDirectory: true,
                moved: false
            )
            let journalData = try JSONEncoder().encode(
                LegacyUpdateSweepJournal(complete: false, records: [record])
            )
            try journalData.write(to: root.appendingPathComponent(".legacy-update-sweep.json"))
            let replacement = LegacyNamespaceReplacement(
                target: target,
                root: root,
                outside: outside
            )
            let sweeper = try LegacyUpdateArtifactSweeper(
                root: root,
                proof: proof(),
                now: Date(timeIntervalSince1970: 1_700_300_000),
                validateGate: replacement.validateGate
            )

            XCTAssertThrowsError(try sweeper.run(), "\(target)")
            XCTAssertTrue(replacement.didReplace, "\(target)")
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: replacement.displacedParent(parentKind.rawValue)
                    .appendingPathComponent(originalName)
                    .appendingPathComponent("payload").path
            ), "\(target)")
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: replacement.displacedTrash
                    .appendingPathComponent(record.quarantineName).path
            ), "\(target)")
            XCTAssertEqual(
                try Data(contentsOf: replacement.displacedJournal),
                journalData,
                "\(target)"
            )
            if target == .root {
                XCTAssertFalse(FileManager.default.fileExists(
                    atPath: root.appendingPathComponent(".legacy-update-sweep.json").path
                ))
            }
        }
    }

    func testLegacyIntentPublicationRejectsDownloadsRebind() throws {
        try assertLegacyJournalMutationRejectsRebind(.intent, target: .downloads)
    }

    func testLegacyIntentPublicationRejectsStagingRebind() throws {
        try assertLegacyJournalMutationRejectsRebind(.intent, target: .staging)
    }

    func testLegacyIntentPublicationRejectsTrashRebind() throws {
        try assertLegacyJournalMutationRejectsRebind(.intent, target: .trash)
    }

    func testLegacyMovedPublicationRejectsDownloadsRebind() throws {
        try assertLegacyJournalMutationRejectsRebind(.moved, target: .downloads)
    }

    func testLegacyMovedPublicationRejectsStagingRebind() throws {
        try assertLegacyJournalMutationRejectsRebind(.moved, target: .staging)
    }

    func testLegacyMovedPublicationRejectsTrashRebind() throws {
        try assertLegacyJournalMutationRejectsRebind(.moved, target: .trash)
    }

    func testLegacySourceRemovalRejectsDownloadsRebind() throws {
        try assertLegacyJournalMutationRejectsRebind(.sourceRemoval, target: .downloads)
    }

    func testLegacySourceRemovalRejectsStagingRebind() throws {
        try assertLegacyJournalMutationRejectsRebind(.sourceRemoval, target: .staging)
    }

    func testLegacySourceRemovalRejectsTrashRebind() throws {
        try assertLegacyJournalMutationRejectsRebind(.sourceRemoval, target: .trash)
    }

    func testLegacyCompleteMarkerRejectsDownloadsRebind() throws {
        try assertLegacyJournalMutationRejectsRebind(.complete, target: .downloads)
    }

    func testLegacyCompleteMarkerRejectsStagingRebind() throws {
        try assertLegacyJournalMutationRejectsRebind(.complete, target: .staging)
    }

    func testLegacyCompleteMarkerRejectsTrashRebind() throws {
        try assertLegacyJournalMutationRejectsRebind(.complete, target: .trash)
    }

    func testLegacyCompleteMarkerRejectsInitiallyMissingDownloadsAppearance() throws {
        try assertLegacyJournalMutationRejectsRebind(
            .complete,
            target: .missingDownloads
        )
    }

    func testLegacyCompleteMarkerRejectsInitiallyMissingStagingAppearance() throws {
        try assertLegacyJournalMutationRejectsRebind(
            .complete,
            target: .missingStaging
        )
    }

    private func assertLegacyJournalMutationRejectsRebind(
        _ mutation: LegacyJournalMutationKind,
        target: LegacyJournalRebindTarget
    ) throws {
        let root = try temporaryDirectory()
        let outside = try temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        _ = try UpdateArtifactStore(root: root)
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let staging = root.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        if target == .missingDownloads {
            try FileManager.default.removeItem(at: downloads)
        } else if target == .missingStaging {
            try FileManager.default.removeItem(at: staging)
        }
        let parentKind: LegacyUpdateSweepRecord.Parent = target == .staging
            ? .staging : .downloads
        let parent = parentKind == .staging ? staging : downloads
        let originalName = parentKind == .staging ? "7.8.9" : UUID().uuidString
        let original = parent.appendingPathComponent(originalName, isDirectory: true)
        let quarantineName = UUID().uuidString
        let quarantine = root.appendingPathComponent(
            ".Trash/\(quarantineName)",
            isDirectory: true
        )
        var expectedJournal: Data?
        switch mutation {
        case .intent:
            try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
                ofItemAtPath: original.path
            )
        case .moved, .sourceRemoval:
            let moved = mutation == .sourceRemoval
            let targetURL = moved ? quarantine : original
            try FileManager.default.createDirectory(
                at: targetURL,
                withIntermediateDirectories: false
            )
            let record = LegacyUpdateSweepRecord(
                id: UUID(),
                parent: parentKind,
                originalName: originalName,
                quarantineName: quarantineName,
                identity: try filesystemIdentity(at: targetURL),
                isDirectory: true,
                moved: moved
            )
            expectedJournal = try JSONEncoder().encode(
                LegacyUpdateSweepJournal(complete: false, records: [record])
            )
        case .complete:
            expectedJournal = try JSONEncoder().encode(
                LegacyUpdateSweepJournal(complete: false, records: [])
            )
        }
        let journalURL = root.appendingPathComponent(".legacy-update-sweep.json")
        if let expectedJournal { try expectedJournal.write(to: journalURL) }
        let replacement = LegacyJournalNamespaceReplacement(
            mutation: mutation,
            target: target,
            root: root,
            outside: outside
        )
        let sweeper = try LegacyUpdateArtifactSweeper(
            root: root,
            proof: proof(),
            now: Date(timeIntervalSince1970: 1_700_200_000),
            validateGate: { true },
            observe: replacement.observe
        )

        XCTAssertThrowsError(try sweeper.run(), "\(mutation)-\(target)")
        XCTAssertTrue(replacement.didReplace, "\(mutation)-\(target)")
        if let expectedJournal {
            XCTAssertEqual(
                try Data(contentsOf: journalURL),
                expectedJournal,
                "\(mutation)-\(target)"
            )
        } else {
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: journalURL.path),
                "\(mutation)-\(target)"
            )
        }
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".legacy-update-sweep.json.tmp").path
        ))
    }

    func testLegacyJournalRejectsUnknownFieldsBeforeArtifactOperations() throws {
        for location in LegacyUnknownFieldLocation.allCases {
            try assertLegacyJournalRejected(label: "unknown-\(location)") { root in
                let journal = try makeValidLegacyJournal(root: root)
                let encoded = try JSONEncoder().encode(journal)
                guard var object = try JSONSerialization.jsonObject(with: encoded)
                        as? [String: Any],
                      var records = object["records"] as? [[String: Any]],
                      var record = records.first else {
                    throw RecoveryFixtureError.unexpectedAcquisition
                }
                switch location {
                case .journal:
                    object["unknown"] = true
                case .record:
                    record["unknown"] = true
                    records[0] = record
                    object["records"] = records
                case .identity:
                    guard var identity = record["identity"] as? [String: Any] else {
                        throw RecoveryFixtureError.unexpectedAcquisition
                    }
                    identity["unknown"] = true
                    record["identity"] = identity
                    records[0] = record
                    object["records"] = records
                }
                return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            }
        }
    }

    func testLegacyJournalRejectsPersistedValueMatrixBeforeArtifactOperations() throws {
        for invalidCase in LegacyInvalidJournalCase.allCases {
            try assertLegacyJournalRejected(label: "\(invalidCase)") { root in
                try JSONEncoder().encode(
                    makeInvalidLegacyJournal(root: root, invalidCase: invalidCase)
                )
            }
        }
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
            .canonicalRecoveryIdentity,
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

    func testFinalizationJournalRejectsPersistedSemanticMismatchMatrixWithoutMutation() throws {
        let candidate = ".transaction-candidate-\(UUID().uuidString)"
        let otherCandidate = ".transaction-candidate-\(UUID().uuidString)"
        let retired = ".transaction-retired-\(UUID().uuidString)"
        let quarantine = UUID().uuidString
        let original = UUID().uuidString
        let legacyID = UUID().uuidString
        let validProof = proof()
        let validIdentity = UpdateFilesystemIdentity(device: 11, inode: 12)
        let invalidProofs = [
            UpdateActiveOperationProof(
                currentInstance: UpdateProcessIdentity(
                    pid: 0,
                    startSeconds: 13,
                    startMicroseconds: 14
                ),
                checkedAt: validProof.checkedAt
            ),
            UpdateActiveOperationProof(
                currentInstance: UpdateProcessIdentity(
                    pid: 702,
                    startSeconds: 0,
                    startMicroseconds: 14
                ),
                checkedAt: validProof.checkedAt
            ),
            UpdateActiveOperationProof(
                currentInstance: UpdateProcessIdentity(
                    pid: 702,
                    startSeconds: 13,
                    startMicroseconds: 1_000_000
                ),
                checkedAt: validProof.checkedAt
            ),
            UpdateActiveOperationProof(
                currentInstance: validProof.currentInstance,
                checkedAt: validProof.checkedAt,
                completedInstallTransactionID: UUID()
            ),
            UpdateActiveOperationProof(
                currentInstance: validProof.currentInstance,
                checkedAt: validProof.checkedAt,
                completedInstallTargetVersion: "2.0.0"
            ),
            UpdateActiveOperationProof(
                currentInstance: validProof.currentInstance,
                checkedAt: validProof.checkedAt,
                completedInstallTransactionID: UUID(),
                completedInstallTargetVersion: "latest"
            ),
            UpdateActiveOperationProof(
                currentInstance: validProof.currentInstance,
                checkedAt: validProof.checkedAt,
                canonicalRecoveryTransactionID: UUID()
            ),
            UpdateActiveOperationProof(
                currentInstance: validProof.currentInstance,
                checkedAt: validProof.checkedAt,
                canonicalRecoveryLockIdentity: UpdateFilesystemIdentity(device: 11, inode: 12)
            ),
            UpdateActiveOperationProof(
                currentInstance: validProof.currentInstance,
                checkedAt: validProof.checkedAt,
                canonicalRecoveryTransactionID: UUID(),
                canonicalRecoveryLockIdentity: UpdateFilesystemIdentity(device: 0, inode: 12)
            ),
        ]
        var cases: [(String, UpdateFinalizationRecord)] = [
            ("candidate-key", semanticRecord(
                kind: .ownedCandidate, parent: .updatesRoot, relativeName: candidate,
                identity: validIdentity,
                sources: [.candidateJournalOwned(recordKey: otherCandidate)], proof: validProof
            )),
            ("candidate-prefix", semanticRecord(
                kind: .ownedCandidate, parent: .updatesRoot, relativeName: "candidate",
                identity: validIdentity,
                sources: [.candidateJournalOwned(recordKey: "candidate")], proof: validProof
            )),
            ("candidate-kind", semanticRecord(
                kind: .retiredLock, parent: .updatesRoot, relativeName: candidate,
                identity: validIdentity,
                sources: [.candidateJournalOwned(recordKey: candidate)], proof: validProof
            )),
            ("candidate-parent", semanticRecord(
                kind: .ownedCandidate, parent: .trash, relativeName: candidate,
                identity: validIdentity,
                sources: [.candidateJournalOwned(recordKey: candidate)], proof: validProof
            )),
            ("retirement-key", semanticRecord(
                kind: .installedRetiredLock, parent: .updatesRoot, relativeName: retired,
                identity: validIdentity,
                sources: [.lockRetirementJournal(recordKey: candidate)], proof: validProof
            )),
            ("retirement-mapping", semanticRecord(
                kind: .installedRetiredLock, parent: .updatesRoot, relativeName: otherCandidate,
                identity: validIdentity,
                sources: [.lockRetirementJournal(recordKey: retired)], proof: validProof
            )),
            ("retirement-kind", semanticRecord(
                kind: .retiredLock, parent: .updatesRoot, relativeName: retired,
                identity: validIdentity,
                sources: [.lockRetirementJournal(recordKey: retired)], proof: validProof
            )),
            ("manifest-quarantine-lock", semanticRecord(
                kind: .artifactQuarantine, parent: .trash, relativeName: quarantine,
                identity: validIdentity,
                sources: [.manifestQuarantine(lockRelativeName: "lock", recordKey: original)],
                proof: validProof
            )),
            ("manifest-quarantine-key", semanticRecord(
                kind: .artifactQuarantine, parent: .trash, relativeName: quarantine,
                identity: validIdentity,
                sources: [.manifestQuarantine(
                    lockRelativeName: ".transaction-lock", recordKey: "original"
                )], proof: validProof
            )),
            ("manifest-quarantine-kind", semanticRecord(
                kind: .ownedCandidate, parent: .trash, relativeName: quarantine,
                identity: validIdentity,
                sources: [.manifestQuarantine(
                    lockRelativeName: ".transaction-lock", recordKey: original
                )], proof: validProof
            )),
            ("manifest-quarantine-parent", semanticRecord(
                kind: .artifactQuarantine, parent: .updatesRoot, relativeName: quarantine,
                identity: validIdentity,
                sources: [.manifestQuarantine(
                    lockRelativeName: ".transaction-lock", recordKey: original
                )], proof: validProof
            )),
            ("manifest-retired-lock", semanticRecord(
                kind: .retiredLock, parent: .updatesRoot, relativeName: candidate,
                identity: validIdentity,
                sources: [.manifestRetiredLock(
                    lockRelativeName: "lock", recordKey: candidate
                )], proof: validProof
            )),
            ("manifest-retired-key", semanticRecord(
                kind: .retiredLock, parent: .updatesRoot, relativeName: candidate,
                identity: validIdentity,
                sources: [.manifestRetiredLock(
                    lockRelativeName: ".transaction-lock", recordKey: otherCandidate
                )], proof: validProof
            )),
            ("manifest-retired-kind", semanticRecord(
                kind: .ownedCandidate, parent: .updatesRoot, relativeName: candidate,
                identity: validIdentity,
                sources: [.manifestRetiredLock(
                    lockRelativeName: ".transaction-lock", recordKey: candidate
                )], proof: validProof
            )),
            ("manifest-retired-candidate-only", semanticRecord(
                kind: .retiredLock, parent: .updatesRoot, relativeName: candidate,
                identity: validIdentity,
                sources: [.manifestRetiredLock(
                    lockRelativeName: otherCandidate, recordKey: candidate
                )], proof: validProof
            )),
            ("manifest-retired-self-source", semanticRecord(
                kind: .retiredLock, parent: .updatesRoot, relativeName: candidate,
                identity: validIdentity,
                sources: [
                    .manifestRetiredLock(
                        lockRelativeName: ".transaction-lock", recordKey: candidate
                    ),
                    .manifestRetiredLock(
                        lockRelativeName: candidate, recordKey: candidate
                    ),
                ], proof: validProof
            )),
            ("legacy-key", semanticRecord(
                kind: .legacyQuarantine, parent: .trash, relativeName: quarantine,
                identity: validIdentity,
                sources: [.legacyJournal(recordKey: "legacy")], proof: validProof
            )),
            ("legacy-relative", semanticRecord(
                kind: .legacyQuarantine, parent: .trash, relativeName: candidate,
                identity: validIdentity,
                sources: [.legacyJournal(recordKey: legacyID)], proof: validProof
            )),
            ("legacy-kind", semanticRecord(
                kind: .artifactQuarantine, parent: .trash, relativeName: quarantine,
                identity: validIdentity,
                sources: [.legacyJournal(recordKey: legacyID)], proof: validProof
            )),
            ("legacy-parent", semanticRecord(
                kind: .legacyQuarantine, parent: .updatesRoot, relativeName: quarantine,
                identity: validIdentity,
                sources: [.legacyJournal(recordKey: legacyID)], proof: validProof
            )),
            ("canonical-arbitrary-child", semanticRecord(
                kind: .retiredLock, parent: .updatesRoot, relativeName: candidate,
                identity: validIdentity,
                sources: [.canonicalLock(lockRelativeName: candidate)], proof: validProof
            )),
            ("canonical-mismatch", semanticRecord(
                kind: .retiredLock, parent: .updatesRoot,
                relativeName: ".transaction-lock", identity: validIdentity,
                sources: [.canonicalLock(lockRelativeName: candidate)], proof: validProof
            )),
            ("canonical-kind", semanticRecord(
                kind: .ownedCandidate, parent: .updatesRoot,
                relativeName: ".transaction-lock", identity: validIdentity,
                sources: [.canonicalLock(lockRelativeName: ".transaction-lock")], proof: validProof
            )),
            ("canonical-parent", semanticRecord(
                kind: .retiredLock, parent: .trash,
                relativeName: ".transaction-lock", identity: validIdentity,
                sources: [.canonicalLock(lockRelativeName: ".transaction-lock")], proof: validProof
            )),
            ("mixed-source-families", semanticRecord(
                kind: .ownedCandidate, parent: .updatesRoot, relativeName: candidate,
                identity: validIdentity,
                sources: [
                    .candidateJournalOwned(recordKey: candidate),
                    .canonicalLock(lockRelativeName: ".transaction-lock"),
                ], proof: validProof
            )),
            ("mixed-manifest-keys", semanticRecord(
                kind: .artifactQuarantine, parent: .trash, relativeName: quarantine,
                identity: validIdentity,
                sources: [
                    .manifestQuarantine(
                        lockRelativeName: ".transaction-lock", recordKey: original
                    ),
                    .manifestQuarantine(
                        lockRelativeName: candidate, recordKey: UUID().uuidString
                    ),
                ], proof: validProof
            )),
            ("zero-device", semanticRecord(
                kind: .ownedCandidate, parent: .updatesRoot, relativeName: candidate,
                identity: UpdateFilesystemIdentity(device: 0, inode: 12),
                sources: [.candidateJournalOwned(recordKey: candidate)], proof: validProof
            )),
            ("zero-inode", semanticRecord(
                kind: .ownedCandidate, parent: .updatesRoot, relativeName: candidate,
                identity: UpdateFilesystemIdentity(device: 11, inode: 0),
                sources: [.candidateJournalOwned(recordKey: candidate)], proof: validProof
            )),
        ]
        cases.append(contentsOf: invalidProofs.enumerated().map { index, invalidProof in
            ("proof-\(index)", semanticRecord(
                kind: .ownedCandidate, parent: .updatesRoot, relativeName: candidate,
                identity: validIdentity,
                sources: [.candidateJournalOwned(recordKey: candidate)], proof: invalidProof
            ))
        })

        for (label, record) in cases {
            try assertMalformedFinalizationRecord(record, label: label)
        }
    }

    func testPreparedFinalizationRejectsOrphanCompletedArtifactProof() throws {
        try assertInvalidCompletedArtifactProof(.orphan, state: .prepared)
    }

    func testDeletedFinalizationRejectsOrphanCompletedArtifactProof() throws {
        try assertInvalidCompletedArtifactProof(.orphan, state: .deleted)
    }

    func testPreparedFinalizationRejectsMismatchedCompletedArtifactTransaction() throws {
        try assertInvalidCompletedArtifactProof(.mismatchedTransaction, state: .prepared)
    }

    func testDeletedFinalizationRejectsMismatchedCompletedArtifactTransaction() throws {
        try assertInvalidCompletedArtifactProof(.mismatchedTransaction, state: .deleted)
    }

    func testFinalizationJournalRejectsOrphanCompletedInstallHandoffToken() throws {
        let candidate = ".transaction-candidate-\(UUID().uuidString)"
        let record = semanticRecord(
            kind: .ownedCandidate,
            parent: .updatesRoot,
            relativeName: candidate,
            identity: UpdateFilesystemIdentity(device: 55, inode: 56),
            sources: [.candidateJournalOwned(recordKey: candidate)],
            proof: UpdateActiveOperationProof(
                currentInstance: proof().currentInstance,
                checkedAt: proof().checkedAt,
                completedInstallHandoffToken: UUID()
            )
        )

        try assertMalformedFinalizationRecord(record, label: "orphan-handoff-token")
    }

    private func assertInvalidCompletedArtifactProof(
        _ invalidCase: InvalidCompletedArtifactProofCase,
        state: UpdateFinalizationState
    ) throws {
        let transactionID = UUID()
        let original = invalidCase == .orphan ? transactionID : UUID()
        let retired = ".transaction-retired-\(UUID().uuidString)"
        let record = semanticRecord(
            kind: .installedRetiredLock,
            parent: .updatesRoot,
            relativeName: ".transaction-lock",
            identity: UpdateFilesystemIdentity(device: 51, inode: 52),
            sources: [.lockRetirementJournal(recordKey: retired)],
            proof: UpdateActiveOperationProof(
                currentInstance: proof().currentInstance,
                checkedAt: proof().checkedAt,
                completedInstallTransactionID: invalidCase == .orphan ? nil : transactionID,
                completedInstallTargetVersion: invalidCase == .orphan ? nil : "2.0.0",
                completedInstallCurrentArtifactRecord: try UpdateArtifactQuarantineRecord(
                    originalRelativeName: original.uuidString,
                    quarantineRelativeName: UUID().uuidString,
                    device: 53,
                    inode: 54
                )
            ),
            state: state
        )
        try assertMalformedFinalizationRecord(
            record,
            label: "\(invalidCase)-\(state)"
        )
    }

    func testPrepareRejectsPreparedProofMismatchWithoutJournalMutation() throws {
        try assertPrepareProofMismatch(state: .prepared, expand: false)
    }

    func testPrepareRejectsDeletedProofMismatchWithoutJournalMutation() throws {
        try assertPrepareProofMismatch(state: .deleted, expand: false)
    }

    func testPrepareRejectsProofMismatchDuringSourceExpansion() throws {
        try assertPrepareProofMismatch(state: .prepared, expand: true)
    }

    func testPrepareRejectsDeletedSourceExpansionWithoutJournalMutation() throws {
        let fixture = try makeFinalizationPrepareFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let initial = try fixture.store.prepare(
            kind: .artifactQuarantine,
            parent: .trash,
            relativeName: fixture.relativeName,
            identity: fixture.identity,
            source: fixture.sources[0],
            proof: fixture.proof
        )
        _ = try fixture.store.finalize(recordID: initial.id)
        let before = try Data(contentsOf: fixture.journalURL)

        XCTAssertThrowsError(try fixture.store.prepare(
            kind: .artifactQuarantine,
            parent: .trash,
            relativeName: fixture.relativeName,
            identity: fixture.identity,
            sources: fixture.sources,
            proof: fixture.proof
        ))
        XCTAssertEqual(try Data(contentsOf: fixture.journalURL), before)
    }

    func testPrepareRejectsNewInstalledRetirementWithoutCompleteProof() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let target = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        let transactionID = UUID()
        let store = try UpdatePersistentFinalizationStore(root: root, validateGate: { true })

        XCTAssertThrowsError(try store.prepare(
            kind: .installedRetiredLock,
            parent: .updatesRoot,
            relativeName: ".transaction-lock",
            identity: try filesystemIdentity(at: target),
            source: .lockRetirementJournal(
                recordKey: ".transaction-retired-\(UUID().uuidString)"
            ),
            proof: UpdateActiveOperationProof(
                currentInstance: proof().currentInstance,
                checkedAt: proof().checkedAt,
                completedInstallTransactionID: transactionID,
                completedInstallTargetVersion: "2.0.0"
            )
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".update-finalization.json").path
        ))
    }

    func testPrepareRejectsInstalledRetirementWithoutHandoffToken() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let target = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        let transactionID = UUID()
        let store = try UpdatePersistentFinalizationStore(root: root, validateGate: { true })

        XCTAssertThrowsError(try store.prepare(
            kind: .installedRetiredLock,
            parent: .updatesRoot,
            relativeName: ".transaction-lock",
            identity: try filesystemIdentity(at: target),
            source: .lockRetirementJournal(
                recordKey: ".transaction-retired-\(UUID().uuidString)"
            ),
            proof: UpdateActiveOperationProof(
                currentInstance: proof().currentInstance,
                checkedAt: proof().checkedAt,
                completedInstallTransactionID: transactionID,
                completedInstallTargetVersion: "2.0.0",
                completedInstallCurrentArtifactRecord: try UpdateArtifactQuarantineRecord(
                    originalRelativeName: transactionID.uuidString,
                    quarantineRelativeName: UUID().uuidString,
                    device: 57,
                    inode: 58
                )
            )
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".update-finalization.json").path
        ))
    }

    func testPrepareAcceptsStrictCompleteInstalledRetirementProof() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let target = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        let transactionID = UUID()
        let token = UUID()
        let store = try UpdatePersistentFinalizationStore(root: root, validateGate: { true })
        let proof = UpdateActiveOperationProof(
            currentInstance: self.proof().currentInstance,
            checkedAt: self.proof().checkedAt,
            completedInstallTransactionID: transactionID,
            completedInstallTargetVersion: "2.0.0",
            completedInstallHandoffToken: token,
            completedInstallCurrentArtifactRecord: try UpdateArtifactQuarantineRecord(
                originalRelativeName: transactionID.uuidString,
                quarantineRelativeName: UUID().uuidString,
                device: 59,
                inode: 60
            )
        )

        let prepared = try store.prepare(
            kind: .installedRetiredLock,
            parent: .updatesRoot,
            relativeName: ".transaction-lock",
            identity: try filesystemIdentity(at: target),
            source: .lockRetirementJournal(
                recordKey: ".transaction-retired-\(UUID().uuidString)"
            ),
            proof: proof
        )

        XCTAssertEqual(prepared.proof.completedInstallHandoffToken, token)
        XCTAssertEqual(try store.records(), [prepared])
    }

    func testPrepareSameProofExactRetryIsByteIdempotent() throws {
        let fixture = try makeFinalizationPrepareFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let initial = try fixture.store.prepare(
            kind: .artifactQuarantine,
            parent: .trash,
            relativeName: fixture.relativeName,
            identity: fixture.identity,
            sources: fixture.sources,
            proof: fixture.proof
        )
        let before = try Data(contentsOf: fixture.journalURL)

        let retried = try fixture.store.prepare(
            kind: .artifactQuarantine,
            parent: .trash,
            relativeName: fixture.relativeName,
            identity: fixture.identity,
            sources: fixture.sources,
            proof: fixture.proof
        )

        XCTAssertEqual(retried, initial)
        XCTAssertEqual(try Data(contentsOf: fixture.journalURL), before)
    }

    func testPrepareSameProofPreparedSourceExpansionUsesSingleCAS() throws {
        let fixture = try makeFinalizationPrepareFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let initial = try fixture.store.prepare(
            kind: .artifactQuarantine,
            parent: .trash,
            relativeName: fixture.relativeName,
            identity: fixture.identity,
            source: fixture.sources[0],
            proof: fixture.proof
        )

        let expanded = try fixture.store.prepare(
            kind: .artifactQuarantine,
            parent: .trash,
            relativeName: fixture.relativeName,
            identity: fixture.identity,
            sources: fixture.sources,
            proof: fixture.proof
        )

        XCTAssertEqual(expanded.id, initial.id)
        XCTAssertEqual(expanded.state, .prepared)
        XCTAssertEqual(expanded.sources, fixture.sources)
        XCTAssertEqual(try fixture.store.records(), [expanded])
    }

    private func assertPrepareProofMismatch(
        state: UpdateFinalizationState,
        expand: Bool
    ) throws {
        let fixture = try makeFinalizationPrepareFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let initial = try fixture.store.prepare(
            kind: .artifactQuarantine,
            parent: .trash,
            relativeName: fixture.relativeName,
            identity: fixture.identity,
            source: fixture.sources[0],
            proof: fixture.proof
        )
        if state == .deleted { _ = try fixture.store.finalize(recordID: initial.id) }
        let before = try Data(contentsOf: fixture.journalURL)
        let differentProof = UpdateActiveOperationProof(
            currentInstance: fixture.proof.currentInstance,
            checkedAt: fixture.proof.checkedAt.addingTimeInterval(1)
        )

        XCTAssertThrowsError(try fixture.store.prepare(
            kind: .artifactQuarantine,
            parent: .trash,
            relativeName: fixture.relativeName,
            identity: fixture.identity,
            sources: expand ? fixture.sources : [fixture.sources[0]],
            proof: differentProof
        ))
        XCTAssertEqual(try Data(contentsOf: fixture.journalURL), before)
    }

    private func makeFinalizationPrepareFixture() throws -> FinalizationPrepareFixture {
        let root = try temporaryDirectory()
        _ = try UpdateArtifactStore(root: root)
        let relativeName = UUID().uuidString
        let target = root.appendingPathComponent(".Trash/\(relativeName)", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        let original = UUID().uuidString
        let sources: [UpdateFinalizationSource] = [
            .manifestQuarantine(
                lockRelativeName: ".transaction-candidate-\(UUID().uuidString)",
                recordKey: original
            ),
            .manifestQuarantine(
                lockRelativeName: ".transaction-lock",
                recordKey: original
            ),
        ]
        return FinalizationPrepareFixture(
            root: root,
            store: try UpdatePersistentFinalizationStore(root: root, validateGate: { true }),
            relativeName: relativeName,
            identity: try filesystemIdentity(at: target),
            sources: sources,
            proof: proof(),
            journalURL: root.appendingPathComponent(".update-finalization.json")
        )
    }

    func testFinalizationJournalRejectsPersistedRetiredSourceCycleWithoutMutation() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let first = ".transaction-candidate-\(UUID().uuidString)"
        let second = ".transaction-candidate-\(UUID().uuidString)"
        let records = [
            semanticRecord(
                kind: .retiredLock,
                parent: .updatesRoot,
                relativeName: first,
                identity: UpdateFilesystemIdentity(device: 21, inode: 22),
                sources: [
                    .manifestRetiredLock(
                        lockRelativeName: ".transaction-lock", recordKey: first
                    ),
                    .manifestRetiredLock(lockRelativeName: second, recordKey: first),
                ],
                proof: proof()
            ),
            semanticRecord(
                kind: .retiredLock,
                parent: .updatesRoot,
                relativeName: second,
                identity: UpdateFilesystemIdentity(device: 23, inode: 24),
                sources: [
                    .manifestRetiredLock(
                        lockRelativeName: ".transaction-lock", recordKey: second
                    ),
                    .manifestRetiredLock(lockRelativeName: first, recordKey: second),
                ],
                proof: proof()
            ),
        ]
        let journalURL = root.appendingPathComponent(".update-finalization.json")
        let data = try JSONEncoder().encode(UpdateFinalizationJournal(records: records))
        try data.write(to: journalURL)
        let before = try exactTreeSnapshot(root)
        let store = try UpdatePersistentFinalizationStore(root: root, validateGate: { true })

        XCTAssertThrowsError(try store.records())
        XCTAssertEqual(try Data(contentsOf: journalURL), data)
        XCTAssertEqual(try exactTreeSnapshot(root), before)
    }

    func testFinalizationJournalAcceptsCanonicalPlusCandidateRetiredSources() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let target = ".transaction-candidate-\(UUID().uuidString)"
        let source = ".transaction-candidate-\(UUID().uuidString)"
        let record = semanticRecord(
            kind: .retiredLock,
            parent: .updatesRoot,
            relativeName: target,
            identity: UpdateFilesystemIdentity(device: 31, inode: 32),
            sources: [
                .manifestRetiredLock(lockRelativeName: ".transaction-lock", recordKey: target),
                .manifestRetiredLock(lockRelativeName: source, recordKey: target),
            ],
            proof: proof()
        )
        try JSONEncoder().encode(UpdateFinalizationJournal(records: [record])).write(
            to: root.appendingPathComponent(".update-finalization.json")
        )

        XCTAssertEqual(
            try UpdatePersistentFinalizationStore(root: root, validateGate: { true }).records(),
            [record]
        )
    }

    func testRecoveryRejectsPreparedAndDeletedSemanticRecordsBeforeMutationOrCompaction() async throws {
        for state in [UpdateFinalizationState.prepared, .deleted] {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let store = try UpdateArtifactStore(root: root)
            let childName = ".transaction-candidate-\(UUID().uuidString)"
            let child = root.appendingPathComponent(childName, isDirectory: true)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
            try Data("keep".utf8).write(to: child.appendingPathComponent("keep"))
            let record = semanticRecord(
                kind: .retiredLock,
                parent: .updatesRoot,
                relativeName: childName,
                identity: try filesystemIdentity(at: child),
                sources: [.canonicalLock(lockRelativeName: childName)],
                proof: proof(),
                state: state
            )
            let journalURL = root.appendingPathComponent(".update-finalization.json")
            let journalData = try JSONEncoder().encode(
                UpdateFinalizationJournal(records: [record])
            )
            try journalData.write(to: journalURL)
            let current = UpdateProcessIdentity(pid: 826, startSeconds: 71, startMicroseconds: 72)
            let coordinator = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: current,
                identityChecker: RecoveryProcessChecker(statuses: [:])
            )
            let before = try exactTreeSnapshot(root)

            let report = try await coordinator.recoverAtStartup(
                currentVersion: "2.0.0",
                artifactStore: store,
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current))
            )

            XCTAssertEqual(report.disposition, .skippedAmbiguous, "\(state)")
            XCTAssertEqual(try Data(contentsOf: journalURL), journalData, "\(state)")
            XCTAssertEqual(try exactTreeSnapshot(root), before, "\(state)")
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

    private func assertLegacyJournalRejected(
        label: String,
        makeData: (URL) throws -> Data
    ) throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let data = try makeData(root)
        let journalURL = root.appendingPathComponent(".legacy-update-sweep.json")
        try data.write(to: journalURL)
        let gateChecks = LockedCounter()
        let sweeper = try LegacyUpdateArtifactSweeper(
            root: root,
            proof: proof(),
            now: Date(timeIntervalSince1970: 1_700_300_000),
            validateGate: {
                gateChecks.increment()
                return true
            }
        )
        let before = try exactTreeSnapshot(root)

        XCTAssertThrowsError(try sweeper.run(), label)
        XCTAssertEqual(gateChecks.value, 0, label)
        XCTAssertEqual(try Data(contentsOf: journalURL), data, label)
        XCTAssertEqual(try exactTreeSnapshot(root), before, label)
    }

    private func makeValidLegacyJournal(root: URL) throws -> LegacyUpdateSweepJournal {
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(
            at: downloads,
            withIntermediateDirectories: true
        )
        let name = UUID().uuidString
        let artifact = downloads.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: artifact, withIntermediateDirectories: false)
        try Data("payload".utf8).write(to: artifact.appendingPathComponent("payload"))
        return LegacyUpdateSweepJournal(
            complete: false,
            records: [LegacyUpdateSweepRecord(
                id: UUID(),
                parent: .downloads,
                originalName: name,
                quarantineName: UUID().uuidString,
                identity: try filesystemIdentity(at: artifact),
                isDirectory: true,
                moved: false
            )]
        )
    }

    private func makeInvalidLegacyJournal(
        root: URL,
        invalidCase: LegacyInvalidJournalCase
    ) throws -> LegacyUpdateSweepJournal {
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let staging = root.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        func directory(_ parent: URL, _ name: String) throws -> (String, UpdateFilesystemIdentity) {
            let url = parent.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try Data("payload".utf8).write(to: url.appendingPathComponent("payload"))
            return (name, try filesystemIdentity(at: url))
        }
        func record(
            id: UUID = UUID(),
            parent: LegacyUpdateSweepRecord.Parent = .downloads,
            name: String,
            quarantine: String = UUID().uuidString,
            identity: UpdateFilesystemIdentity,
            isDirectory: Bool = true
        ) -> LegacyUpdateSweepRecord {
            LegacyUpdateSweepRecord(
                id: id,
                parent: parent,
                originalName: name,
                quarantineName: quarantine,
                identity: identity,
                isDirectory: isDirectory,
                moved: false
            )
        }

        switch invalidCase {
        case .slash:
            let name = "nested/\(UUID().uuidString)"
            let (_, identity) = try directory(downloads, name)
            return LegacyUpdateSweepJournal(
                complete: false,
                records: [record(name: name, identity: identity)]
            )
        case .dotDot:
            return LegacyUpdateSweepJournal(
                complete: false,
                records: [record(name: "..", identity: try filesystemIdentity(at: root))]
            )
        case .nul:
            let (name, identity) = try directory(downloads, UUID().uuidString)
            return LegacyUpdateSweepJournal(
                complete: false,
                records: [record(name: "\(name)\0suffix", identity: identity)]
            )
        case .unicodeNumber:
            let (name, identity) = try directory(staging, "٢.٣.٤")
            return LegacyUpdateSweepJournal(
                complete: false,
                records: [record(parent: .staging, name: name, identity: identity)]
            )
        case .wrongType:
            let (name, identity) = try directory(staging, "2.3.4")
            return LegacyUpdateSweepJournal(
                complete: false,
                records: [record(
                    parent: .staging,
                    name: name,
                    identity: identity,
                    isDirectory: false
                )]
            )
        case .parentMismatch:
            let (name, identity) = try directory(downloads, "2.3.4")
            return LegacyUpdateSweepJournal(
                complete: false,
                records: [record(name: name, identity: identity)]
            )
        case .invalidQuarantine:
            let (name, identity) = try directory(downloads, UUID().uuidString)
            return LegacyUpdateSweepJournal(
                complete: false,
                records: [record(name: name, quarantine: "quarantine", identity: identity)]
            )
        case .nestedQuarantine:
            let (name, identity) = try directory(downloads, UUID().uuidString)
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(".Trash/nested", isDirectory: true),
                withIntermediateDirectories: true
            )
            return LegacyUpdateSweepJournal(
                complete: false,
                records: [record(
                    name: name,
                    quarantine: "nested/\(UUID().uuidString)",
                    identity: identity
                )]
            )
        case .zeroDevice, .zeroInode:
            let (name, _) = try directory(downloads, UUID().uuidString)
            let identity = UpdateFilesystemIdentity(
                device: invalidCase == .zeroDevice ? 0 : 1,
                inode: invalidCase == .zeroInode ? 0 : 1
            )
            return LegacyUpdateSweepJournal(
                complete: true,
                records: [record(name: name, identity: identity)]
            )
        case .duplicateID, .duplicateOriginal, .duplicateQuarantine, .duplicateIdentity:
            let (firstName, firstIdentity) = try directory(downloads, UUID().uuidString)
            let (secondName, secondIdentity) = try directory(downloads, UUID().uuidString)
            let sharedID = UUID()
            let sharedQuarantine = UUID().uuidString
            let first = record(
                id: invalidCase == .duplicateID ? sharedID : UUID(),
                name: firstName,
                quarantine: invalidCase == .duplicateQuarantine
                    ? sharedQuarantine : UUID().uuidString,
                identity: firstIdentity
            )
            let second = record(
                id: invalidCase == .duplicateID ? sharedID : UUID(),
                name: invalidCase == .duplicateOriginal ? firstName : secondName,
                quarantine: invalidCase == .duplicateQuarantine
                    ? sharedQuarantine : UUID().uuidString,
                identity: invalidCase == .duplicateIdentity
                    ? firstIdentity : secondIdentity
            )
            return LegacyUpdateSweepJournal(complete: false, records: [first, second])
        case .completeWithRecords:
            var journal = try makeValidLegacyJournal(root: root)
            journal.complete = true
            return journal
        }
    }

    private func semanticRecord(
        kind: UpdateFinalizationObjectKind,
        parent: UpdateFinalizationParent,
        relativeName: String,
        identity: UpdateFilesystemIdentity,
        sources: [UpdateFinalizationSource],
        proof: UpdateActiveOperationProof,
        state: UpdateFinalizationState = .prepared
    ) -> UpdateFinalizationRecord {
        UpdateFinalizationRecord(
            id: UUID(),
            kind: kind,
            parent: parent,
            relativeName: relativeName,
            identity: identity,
            sources: sources,
            proof: proof,
            state: state
        )
    }

    private func assertMalformedFinalizationRecord(
        _ record: UpdateFinalizationRecord,
        label: String
    ) throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let journalURL = root.appendingPathComponent(".update-finalization.json")
        let data = try JSONEncoder().encode(UpdateFinalizationJournal(records: [record]))
        try data.write(to: journalURL)
        let before = try exactTreeSnapshot(root)
        let store = try UpdatePersistentFinalizationStore(root: root, validateGate: { true })

        XCTAssertThrowsError(try store.records(), label) { error in
            guard case UpdatePersistentFinalizationError.malformedJournal = error else {
                return XCTFail("\(label): unexpected error \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: journalURL), data, label)
        XCTAssertEqual(try exactTreeSnapshot(root), before, label)
    }

    private func assertUnknownFinalizationFieldRejected(
        source: UpdateFinalizationSource,
        location: FinalizationUnknownFieldLocation,
        label: String
    ) throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let fixture: (
            kind: UpdateFinalizationObjectKind,
            parent: UpdateFinalizationParent,
            relativeName: String
        )
        switch source {
        case .manifestQuarantine:
            fixture = (.artifactQuarantine, .trash, UUID().uuidString)
        case .manifestRetiredLock(_, let recordKey):
            fixture = (.retiredLock, .updatesRoot, recordKey)
        case .candidateJournalOwned(let recordKey):
            fixture = (.ownedCandidate, .updatesRoot, recordKey)
        case .lockRetirementJournal(let recordKey):
            fixture = (.installedRetiredLock, .updatesRoot, recordKey)
        case .legacyJournal:
            fixture = (.legacyQuarantine, .trash, UUID().uuidString)
        case .canonicalLock:
            fixture = (.retiredLock, .updatesRoot, ".transaction-lock")
        }
        let parent = fixture.parent == .trash
            ? root.appendingPathComponent(".Trash", isDirectory: true)
            : root
        let target = parent.appendingPathComponent(fixture.relativeName, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        try Data("payload".utf8).write(to: target.appendingPathComponent("payload"))
        let record = UpdateFinalizationRecord(
            id: UUID(),
            kind: fixture.kind,
            parent: fixture.parent,
            relativeName: fixture.relativeName,
            identity: try filesystemIdentity(at: target),
            sources: [source],
            proof: UpdateActiveOperationProof(
                currentInstance: proof().currentInstance,
                checkedAt: proof().checkedAt,
                canonicalRecoveryTransactionID: UUID(),
                canonicalRecoveryLockIdentity: UpdateFilesystemIdentity(device: 41, inode: 42)
            ),
            state: .prepared
        )
        let encoded = try JSONEncoder().encode(
            UpdateFinalizationJournal(records: [record])
        )
        let journalURL = root.appendingPathComponent(".update-finalization.json")
        try encoded.write(to: journalURL)
        let store = try UpdatePersistentFinalizationStore(root: root, validateGate: { true })
        XCTAssertEqual(try store.records(), [record], "\(label): invalid base fixture")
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
        case .canonicalRecoveryIdentity:
            guard var proof = encodedRecord["proof"] as? [String: Any],
                  var identity = proof["canonicalRecoveryLockIdentity"] as? [String: Any] else {
                throw RecoveryFixtureError.unexpectedAcquisition
            }
            identity["unknown"] = true
            proof["canonicalRecoveryLockIdentity"] = identity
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
        try mutated.write(to: journalURL)
        let before = try exactTreeSnapshot(root)

        XCTAssertThrowsError(try store.records(), label) { error in
            guard case UpdatePersistentFinalizationError.malformedJournal = error else {
                return XCTFail("\(label): unexpected error \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: journalURL), mutated, label)
        XCTAssertEqual(try exactTreeSnapshot(root), before, label)
    }

    private func makeTwoGenerationRetiredFixture(
        root: URL,
        observe: @escaping @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void = { _ in }
    ) async throws -> TwoGenerationRetiredFixture {
        let firstOwner = UpdateProcessIdentity(pid: 838, startSeconds: 95, startMicroseconds: 96)
        let first = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: firstOwner,
            identityChecker: RecoveryProcessChecker(statuses: [firstOwner.pid: .live(firstOwner)])
        )
        guard case .new(let firstLease) = try await first.acquire(
            version: "1.0.0",
            sha: "one"
        ) else { throw RecoveryFixtureError.unexpectedAcquisition }
        let store = try UpdateArtifactStore(root: root)
        let artifact = try store.allocate(transactionID: await firstLease.transactionID)
        _ = try await firstLease.registerOwnedArtifacts([artifact], using: store)
        try Data("carried".utf8).write(to: artifact.appendingPathComponent("payload"))
        try await firstLease.finish()

        let secondOwner = UpdateProcessIdentity(pid: 839, startSeconds: 97, startMicroseconds: 98)
        let second = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: secondOwner,
            identityChecker: RecoveryProcessChecker(statuses: [firstOwner.pid: .absent])
        )
        guard case .reclaimStale(let secondLease, _, let firstRetired) = try await second.acquire(
            version: "2.0.0",
            sha: "two"
        ) else { throw RecoveryFixtureError.unexpectedAcquisition }
        try await secondLease.finish()

        let owner = UpdateProcessIdentity(pid: 840, startSeconds: 99, startMicroseconds: 100)
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: RecoveryProcessChecker(statuses: [secondOwner.pid: .absent]),
            observe: observe
        )
        guard case .reclaimStale(let thirdLease, _, let secondRetired) = try await recovery.acquire(
            version: "3.0.0",
            sha: "three"
        ) else { throw RecoveryFixtureError.unexpectedAcquisition }
        try await thirdLease.finish()
        return TwoGenerationRetiredFixture(
            store: store,
            recovery: recovery,
            owner: owner,
            artifact: artifact,
            firstRetired: firstRetired,
            secondRetired: secondRetired
        )
    }

    private func makeD4RetirementFixture(
        root: URL,
        owner: UpdateProcessIdentity,
        omitInstallerProof: Bool = false
    ) async throws -> (store: UpdateArtifactStore, canonical: URL, destination: String) {
        let transaction = try await makeTransaction(
            root: root,
            owner: owner,
            phase: .downloading
        )
        let canonical = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        let manifestURL = canonical.appendingPathComponent("manifest.json")
        var manifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: manifestURL)
        )
        let token = UUID()
        let destination = ".transaction-retired-\(UUID().uuidString)"
        let lockIdentity = try filesystemIdentity(at: canonical)
        let artifactIdentity = try filesystemIdentity(at: transaction.artifact)
        manifest.phase = .installing
        manifest.owner = owner
        manifest.installHandoffToken = token
        manifest.transactionRootIdentity = artifactIdentity
        manifest.stagingRootIdentity = UpdateFilesystemIdentity(device: 101, inode: 102)
        manifest.stagedAppIdentity = UpdateFilesystemIdentity(device: 103, inode: 104)
        manifest.installerScriptIdentity = omitInstallerProof
            ? nil
            : UpdateFilesystemIdentity(device: 105, inode: 106)
        manifest.installUpdatesRootIdentity = transaction.store.rootIdentity
        manifest.installCanonicalLockIdentity = lockIdentity
        manifest.installLockRetirementDestination = destination
        manifest.hasCarriedQuarantineRecords = false
        try JSONEncoder().encode(manifest).write(to: manifestURL, options: .atomic)
        try FileManager.default.removeItem(at: transaction.artifact)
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
        return (transaction.store, canonical, destination)
    }

    private func completeD4Proof(
        manifest: UpdateTransactionManifest
    ) throws -> UpdateActiveOperationProof {
        UpdateActiveOperationProof(
            currentInstance: UpdateProcessIdentity(
                pid: 862,
                startSeconds: 135,
                startMicroseconds: 136
            ),
            checkedAt: Date(timeIntervalSince1970: 1_700_000_146),
            completedInstallTransactionID: manifest.transactionID,
            completedInstallTargetVersion: manifest.targetVersion,
            completedInstallHandoffToken: try XCTUnwrap(manifest.installHandoffToken),
            completedInstallCurrentArtifactRecord: try XCTUnwrap(
                manifest.quarantineRecords.first
            )
        )
    }

    @discardableResult
    private func replaceD4RetirementJournalToken(
        root: URL,
        token: UUID
    ) throws -> UpdateLockRetirementRecord {
        let journalURL = root.appendingPathComponent(".transaction-candidates.json")
        let journal = try JSONDecoder().decode(
            UpdateCandidateJournal.self,
            from: Data(contentsOf: journalURL)
        )
        let existing = try XCTUnwrap(journal.lockRetirementRecords.first)
        let replacement = try UpdateLockRetirementRecord(
            destinationRelativeName: existing.destinationRelativeName,
            device: existing.device,
            inode: existing.inode,
            transactionID: existing.transactionID,
            token: token
        )
        try JSONEncoder().encode(UpdateCandidateJournal(
            records: journal.records,
            lockRetirementRecords: [replacement]
        )).write(to: journalURL, options: .atomic)
        return replacement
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

    private func matchingOpenDescriptorCount(for directory: URL) throws -> Int {
        var expected = stat()
        guard directory.path.withCString({ Darwin.lstat($0, &expected) }) == 0 else {
            throw POSIXError(.EIO)
        }
        return try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").reduce(0) {
            count, name in
            guard let descriptor = Int32(name) else { return count }
            var info = stat()
            guard Darwin.fstat(descriptor, &info) == 0 else { return count }
            return count + (info.st_dev == expected.st_dev && info.st_ino == expected.st_ino ? 1 : 0)
        }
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
    case canonicalRecoveryIdentity
    case sourcePayload

    var description: String {
        switch self {
        case .journal: "journal"
        case .record: "record"
        case .identity: "identity"
        case .proof: "proof"
        case .currentInstance: "currentInstance"
        case .canonicalRecoveryIdentity: "canonicalRecoveryIdentity"
        case .sourcePayload: "sourcePayload"
        }
    }
}

private enum LegacyUnknownFieldLocation: CaseIterable, CustomStringConvertible {
    case journal
    case record
    case identity

    var description: String {
        switch self {
        case .journal: "journal"
        case .record: "record"
        case .identity: "identity"
        }
    }
}

private enum LegacyInvalidJournalCase: CaseIterable {
    case slash
    case dotDot
    case nul
    case unicodeNumber
    case wrongType
    case parentMismatch
    case invalidQuarantine
    case nestedQuarantine
    case zeroDevice
    case zeroInode
    case duplicateID
    case duplicateOriginal
    case duplicateQuarantine
    case duplicateIdentity
    case completeWithRecords
}

private enum InvalidCompletedArtifactProofCase {
    case orphan
    case mismatchedTransaction
}

private struct FinalizationPrepareFixture {
    let root: URL
    let store: UpdatePersistentFinalizationStore
    let relativeName: String
    let identity: UpdateFilesystemIdentity
    let sources: [UpdateFinalizationSource]
    let proof: UpdateActiveOperationProof
    let journalURL: URL
}

private enum MalformedCanonicalKind: CaseIterable {
    case regular
    case symlink
}

private enum LegacyNamespaceTarget: CaseIterable {
    case root
    case downloads
    case staging
    case trash
}

private enum LegacyJournalRebindTarget {
    case downloads
    case staging
    case trash
    case missingDownloads
    case missingStaging
}

private enum RetiredGraphExtra: CaseIterable {
    case quarantine
    case retired
    case selfReference
}

private struct TwoGenerationRetiredFixture {
    let store: UpdateArtifactStore
    let recovery: UpdateTransactionCoordinator
    let owner: UpdateProcessIdentity
    let artifact: URL
    let firstRetired: URL
    let secondRetired: URL
}

private struct InjectedRecoverySourceCompactionCrash: Error {}

private enum RecoveryPublicationKind: String {
    case artifact
    case retiredLock
}

private enum RecoveryPublicationPoint {
    case before
    case after
}

private final class RecoveryPublicationFault: @unchecked Sendable {
    private let lock = NSLock()
    private let kind: RecoveryPublicationKind
    private let point: RecoveryPublicationPoint
    private var thrown = false

    init(kind: RecoveryPublicationKind, point: RecoveryPublicationPoint) {
        self.kind = kind
        self.point = point
    }

    var didThrow: Bool { lock.withLock { thrown } }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            let prefix = switch kind {
            case .artifact: "artifact:"
            case .retiredLock: "retired:"
            }
            let matches = switch (point, event) {
            case (.before, .beforeRecoveryFinalizationPublication(let label, _)):
                label.hasPrefix(prefix)
            case (.after, .afterRecoveryFinalizationPublication(let label, _)):
                label.hasPrefix(prefix)
            default:
                false
            }
            guard matches else { return }
            let shouldThrow = lock.withLock { () -> Bool in
                guard !thrown else { return false }
                thrown = true
                return true
            }
            if shouldThrow { throw InjectedRecoverySourceCompactionCrash() }
        }
    }
}

private enum D4SourceCompactionFaultPoint: String, CaseIterable {
    case before
    case after
}

private enum D4PostDeleteWindow {
    case afterRemoval
    case afterDeletedOutcome
    case afterJournalCompaction
}

private enum D4LockLocation {
    case canonical
    case retired
}

private enum D4ProofUpgradeFaultPoint {
    case before
    case after
}

private final class D4ProofUpgradeFault: @unchecked Sendable {
    private let lock = NSLock()
    private let point: D4ProofUpgradeFaultPoint
    private var thrown = false

    init(point: D4ProofUpgradeFaultPoint) { self.point = point }

    var didThrow: Bool { lock.withLock { thrown } }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            let matches = switch (point, event) {
            case (.before, .beforeD4PreparedProofUpgrade): true
            case (.after, .afterD4PreparedProofUpgrade): true
            default: false
            }
            guard matches else { return }
            let shouldThrow = lock.withLock { () -> Bool in
                guard !thrown else { return false }
                thrown = true
                return true
            }
            if shouldThrow { throw InjectedFinalizationCrash() }
        }
    }
}

private final class D4PostDeleteFault: @unchecked Sendable {
    private let lock = NSLock()
    private let window: D4PostDeleteWindow
    private var thrown = false

    init(window: D4PostDeleteWindow) { self.window = window }

    var didThrow: Bool { lock.withLock { thrown } }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            let matches = switch (window, event) {
            case (.afterRemoval, .d4AfterObjectRemovalBeforeOutcome): true
            case (.afterDeletedOutcome, .d4AfterDeletedOutcomeBeforeJournalCompaction): true
            case (.afterJournalCompaction, .d4AfterJournalCompactionBeforeOutcomeRemoval): true
            default: false
            }
            guard matches else { return }
            let shouldThrow = lock.withLock { () -> Bool in
                guard !thrown else { return false }
                thrown = true
                return true
            }
            if shouldThrow { throw InjectedFinalizationCrash() }
        }
    }
}

private enum D4PreparedRetryCase: String, CaseIterable {
    case liveHelper
    case unknownHelper
    case lowerCurrentVersion
    case artifactReappeared
    case handoffTokenChanged
    case zeroStagingIdentity
    case zeroStagedAppIdentity
    case zeroInstallerScriptIdentity
}

private enum D4RequiredIdentityField: String, CaseIterable {
    case stagingRoot
    case stagedApp
    case installerScript
}

private final class D4SourceCompactionFault: @unchecked Sendable {
    private let lock = NSLock()
    private let point: D4SourceCompactionFaultPoint
    private var thrown = false

    init(point: D4SourceCompactionFaultPoint) { self.point = point }

    var didThrow: Bool { lock.withLock { thrown } }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            let matches = switch (point, event) {
            case (.before, .beforeRecoverySourceCompaction): true
            case (.after, .recoverySourceCompacted): true
            default: false
            }
            guard matches else { return }
            let shouldThrow = lock.withLock { () -> Bool in
                guard !thrown else { return false }
                thrown = true
                return true
            }
            if shouldThrow { throw InjectedRecoverySourceCompactionCrash() }
        }
    }
}

private final class RecoverySourceCompactionFault: @unchecked Sendable {
    private let lock = NSLock()
    private var thrown = false

    var didThrow: Bool { lock.withLock { thrown } }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            guard case .recoverySourceCompacted = event else { return }
            let shouldThrow = lock.withLock { () -> Bool in
                guard !thrown else { return false }
                thrown = true
                return true
            }
            if shouldThrow { throw InjectedRecoverySourceCompactionCrash() }
        }
    }
}

private final class LegacyNamespaceReplacement: @unchecked Sendable {
    private let lock = NSLock()
    private let target: LegacyNamespaceTarget
    private let root: URL
    private let outside: URL
    private var gateChecks = 0
    private var replaced = false

    init(target: LegacyNamespaceTarget, root: URL, outside: URL) {
        self.target = target
        self.root = root
        self.outside = outside
    }

    var didReplace: Bool { lock.withLock { replaced } }

    var displacedTrash: URL {
        switch target {
        case .root:
            outside.appendingPathComponent("Updates/.Trash", isDirectory: true)
        case .trash:
            outside.appendingPathComponent(".Trash", isDirectory: true)
        case .downloads, .staging:
            root.appendingPathComponent(".Trash", isDirectory: true)
        }
    }

    var displacedJournal: URL {
        target == .root
            ? outside.appendingPathComponent("Updates/.legacy-update-sweep.json")
            : root.appendingPathComponent(".legacy-update-sweep.json")
    }

    func displacedParent(_ name: String) -> URL {
        switch target {
        case .root:
            return outside.appendingPathComponent("Updates/\(name)", isDirectory: true)
        case .downloads where name == "Downloads":
            return outside.appendingPathComponent("Downloads", isDirectory: true)
        case .staging where name == "Staging":
            return outside.appendingPathComponent("Staging", isDirectory: true)
        case .downloads, .staging, .trash:
            return root.appendingPathComponent(name, isDirectory: true)
        }
    }

    var validateGate: @Sendable () -> Bool {
        { [self] in
            let shouldReplace = lock.withLock { () -> Bool in
                gateChecks += 1
                return gateChecks == 2 && !replaced
            }
            guard shouldReplace else { return true }
            do {
                let manager = FileManager.default
                switch target {
                case .root:
                    try manager.moveItem(
                        at: root,
                        to: outside.appendingPathComponent("Updates", isDirectory: true)
                    )
                    try manager.createDirectory(at: root, withIntermediateDirectories: false)
                case .downloads:
                    try manager.moveItem(
                        at: root.appendingPathComponent("Downloads", isDirectory: true),
                        to: outside.appendingPathComponent("Downloads", isDirectory: true)
                    )
                    try manager.createDirectory(
                        at: root.appendingPathComponent("Downloads", isDirectory: true),
                        withIntermediateDirectories: false
                    )
                case .staging:
                    try manager.moveItem(
                        at: root.appendingPathComponent("Staging", isDirectory: true),
                        to: outside.appendingPathComponent("Staging", isDirectory: true)
                    )
                    try manager.createDirectory(
                        at: root.appendingPathComponent("Staging", isDirectory: true),
                        withIntermediateDirectories: false
                    )
                case .trash:
                    try manager.moveItem(
                        at: root.appendingPathComponent(".Trash", isDirectory: true),
                        to: outside.appendingPathComponent(".Trash", isDirectory: true)
                    )
                    try manager.createDirectory(
                        at: root.appendingPathComponent(".Trash", isDirectory: true),
                        withIntermediateDirectories: false
                    )
                }
                lock.withLock { replaced = true }
                return true
            } catch {
                return false
            }
        }
    }
}

private final class LegacyJournalNamespaceReplacement: @unchecked Sendable {
    private let lock = NSLock()
    private let mutation: LegacyJournalMutationKind
    private let target: LegacyJournalRebindTarget
    private let root: URL
    private let outside: URL
    private var replaced = false

    init(
        mutation: LegacyJournalMutationKind,
        target: LegacyJournalRebindTarget,
        root: URL,
        outside: URL
    ) {
        self.mutation = mutation
        self.target = target
        self.root = root
        self.outside = outside
    }

    var didReplace: Bool { lock.withLock { replaced } }

    var observe: @Sendable (LegacyUpdateSweepEvent) throws -> Void {
        { [self] event in
            guard event == .beforeJournalMutation(mutation) else { return }
            let shouldReplace = lock.withLock { () -> Bool in
                guard !replaced else { return false }
                replaced = true
                return true
            }
            guard shouldReplace else { return }
            let name = switch target {
            case .downloads, .missingDownloads: "Downloads"
            case .staging, .missingStaging: "Staging"
            case .trash: ".Trash"
            }
            let source = root.appendingPathComponent(name, isDirectory: true)
            let destination = outside.appendingPathComponent(name, isDirectory: true)
            if FileManager.default.fileExists(atPath: source.path) {
                try FileManager.default.moveItem(at: source, to: destination)
            }
            try FileManager.default.createDirectory(
                at: source,
                withIntermediateDirectories: false
            )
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
