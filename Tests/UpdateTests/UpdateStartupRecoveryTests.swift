import Darwin
import Foundation
import XCTest
@testable import Nusto

@_silgen_name("fork")
private func nustoRecoveryTestFork() -> pid_t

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
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: root.appendingPathComponent(".transaction-candidates.json").path
            ))
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: root.appendingPathComponent(".update-finalization.json").path
            ))
        }
    }

    func testStrictEmptyFinalizationCleanupPreservesNonEmptyAndMalformedJournals() throws {
        let nonEmpty = try makeFinalizationPrepareFixture()
        defer { try? FileManager.default.removeItem(at: nonEmpty.root) }
        _ = try nonEmpty.store.prepare(
            kind: .artifactQuarantine,
            parent: .trash,
            relativeName: nonEmpty.relativeName,
            identity: nonEmpty.identity,
            sources: nonEmpty.sources,
            proof: nonEmpty.proof
        )
        let nonEmptyBytes = try Data(contentsOf: nonEmpty.journalURL)

        XCTAssertFalse(try nonEmpty.store.removeJournalIfStrictlyEmpty())
        XCTAssertEqual(try Data(contentsOf: nonEmpty.journalURL), nonEmptyBytes)

        let malformedRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: malformedRoot) }
        let malformedURL = malformedRoot.appendingPathComponent(".update-finalization.json")
        let malformedBytes = Data("not-a-finalization-journal".utf8)
        try malformedBytes.write(to: malformedURL)
        let malformedStore = try UpdatePersistentFinalizationStore(
            root: malformedRoot,
            validateGate: { true }
        )

        XCTAssertThrowsError(try malformedStore.removeJournalIfStrictlyEmpty())
        XCTAssertEqual(try Data(contentsOf: malformedURL), malformedBytes)
    }

    func testStartupRecoveryPreservesNonEmptyAndMalformedCandidateJournals() async throws {
        let liveRoot = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: liveRoot) }
        let liveOwner = UpdateProcessIdentity(pid: 9_201, startSeconds: 301, startMicroseconds: 302)
        let liveFixture = try await makeTransaction(
            root: liveRoot,
            owner: liveOwner,
            phase: .downloading
        )
        let liveJournalURL = liveRoot.appendingPathComponent(".transaction-candidates.json")
        let liveJournalBytes = try Data(contentsOf: liveJournalURL)
        let current = UpdateProcessIdentity(pid: 9_202, startSeconds: 303, startMicroseconds: 304)
        let liveRecovery = try UpdateTransactionCoordinator(
            root: liveRoot,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [liveOwner.pid: .live(liveOwner)])
        )

        let liveReport = try await liveRecovery.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: liveFixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current))
        )

        XCTAssertEqual(liveReport.disposition, .skippedAmbiguous)
        XCTAssertEqual(try Data(contentsOf: liveJournalURL), liveJournalBytes)

        for malformedName in [".transaction-candidates.json", ".update-finalization.json"] {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let store = try UpdateArtifactStore(root: root)
            let journalURL = root.appendingPathComponent(malformedName)
            let malformedBytes = Data("not-a-journal".utf8)
            try malformedBytes.write(to: journalURL)
            let recovery = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: current,
                identityChecker: RecoveryProcessChecker(statuses: [:])
            )

            let report = try await recovery.recoverAtStartup(
                currentVersion: "2.0.0",
                artifactStore: store,
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current))
            )

            XCTAssertEqual(report.disposition, .skippedAmbiguous, malformedName)
            XCTAssertEqual(try Data(contentsOf: journalURL), malformedBytes, malformedName)
        }
    }

    func testStartupRecoveryPreservesMalformedCandidateCaptureRecordsByteForByte() async throws {
        let nested = String(repeating: "[", count: 66)
            + "0"
            + String(repeating: "]", count: 66)
        let cases: [(String, Data)] = [
            ("unknown-key", Data("{\"schemaVersion\":1,\"operation\":\"remove\",\"expected\":null,\"temporary\":null,\"quarantineRelativeName\":\".transaction-candidates.quarantine-00000000-0000-0000-0000-000000000000\",\"unknown\":true}".utf8)),
            ("duplicate-key", Data("{\"schemaVersion\":1,\"schemaVersion\":1,\"operation\":\"remove\",\"expected\":null,\"temporary\":null,\"quarantineRelativeName\":\".transaction-candidates.quarantine-00000000-0000-0000-0000-000000000000\"}".utf8)),
            ("too-deep", Data(nested.utf8)),
            ("too-large", Data(repeating: UInt8(ascii: " "), count: 1_048_577)),
        ]

        for (label, bytes) in cases {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let capture = root.appendingPathComponent(".transaction-candidates.capture.json")
            try bytes.write(to: capture)
            let store = try UpdateArtifactStore(root: root)
            let current = UpdateProcessIdentity(
                pid: 9_231,
                startSeconds: 321,
                startMicroseconds: 322
            )
            let recovery = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: current,
                identityChecker: RecoveryProcessChecker(statuses: [:])
            )

            let report = try await recovery.recoverAtStartup(
                currentVersion: "2.0.0",
                artifactStore: store,
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current))
            )

            XCTAssertEqual(report.disposition, .skippedAmbiguous, label)
            XCTAssertEqual(try Data(contentsOf: capture), bytes, label)
        }
    }

    func testStartupRecoveryPreservesMalformedCandidateCaptureArtifactNamesByteForByte() async throws {
        let names = [
            ".transaction-candidates.json.tmp",
            ".transaction-candidates.capture.tmp-not-a-uuid",
            ".transaction-candidates.tmp-not-a-uuid",
            ".transaction-candidates.quarantine-not-a-uuid",
        ]

        for (index, name) in names.enumerated() {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let artifact = root.appendingPathComponent(name)
            let bytes = Data("capture-artifact-\(index)".utf8)
            try bytes.write(to: artifact)
            let store = try UpdateArtifactStore(root: root)
            let current = UpdateProcessIdentity(
                pid: 9_240 + Int32(index),
                startSeconds: 330 + UInt64(index),
                startMicroseconds: 331 + UInt64(index)
            )
            let recovery = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: current,
                identityChecker: RecoveryProcessChecker(statuses: [:])
            )

            let report = try await recovery.recoverAtStartup(
                currentVersion: "2.0.0",
                artifactStore: store,
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current))
            )

            XCTAssertEqual(report.disposition, .skippedAmbiguous, name)
            XCTAssertEqual(try Data(contentsOf: artifact), bytes, name)
        }
    }

    func testStartupRecoveryRejectsEmptyJournalIdentitySwapAndRetryConverges() async throws {
        for target in EmptyRecoveryJournalSwap.Target.allCases {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let staleOwner = UpdateProcessIdentity(
                pid: target == .finalization ? 9_203 : 9_205,
                startSeconds: 305,
                startMicroseconds: 306
            )
            let fixture = try await makeTransaction(
                root: root,
                owner: staleOwner,
                phase: .finished
            )
            let current = UpdateProcessIdentity(
                pid: target == .finalization ? 9_204 : 9_206,
                startSeconds: 307,
                startMicroseconds: 308
            )
            let swap = EmptyRecoveryJournalSwap(root: root, target: target)
            let recovery = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: current,
                identityChecker: RecoveryProcessChecker(statuses: [staleOwner.pid: .absent]),
                observe: swap.observe
            )

            let interrupted = try await recovery.recoverAtStartup(
                currentVersion: "2.0.0",
                artifactStore: fixture.store,
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current))
            )

            XCTAssertEqual(interrupted.disposition, .skippedAmbiguous, target.rawValue)
            XCTAssertTrue(swap.didReplace, target.rawValue)
            XCTAssertEqual(
                try Data(contentsOf: swap.journalURL),
                try XCTUnwrap(swap.replacementBytes),
                target.rawValue
            )

            let retry = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: current,
                identityChecker: RecoveryProcessChecker(statuses: [:])
            )
            let recovered = try await retry.recoverAtStartup(
                currentVersion: "2.0.0",
                artifactStore: fixture.store,
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current))
            )

            XCTAssertEqual(recovered.disposition, .recovered, target.rawValue)
            XCTAssertFalse(FileManager.default.fileExists(atPath: swap.journalURL.path), target.rawValue)
        }
    }

    func testStartupRecoveryRejectsEmptyCandidateSameInodeRewriteAndRetryConverges() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staleOwner = UpdateProcessIdentity(pid: 9_211, startSeconds: 313, startMicroseconds: 314)
        let fixture = try await makeTransaction(
            root: root,
            owner: staleOwner,
            phase: .finished
        )
        let current = UpdateProcessIdentity(pid: 9_212, startSeconds: 315, startMicroseconds: 316)
        let rewrite = EmptyCandidateJournalSameInodeRewrite(root: root)
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [staleOwner.pid: .absent]),
            observe: rewrite.observe
        )

        let interrupted = try await recovery.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current))
        )

        XCTAssertEqual(interrupted.disposition, .skippedAmbiguous)
        XCTAssertTrue(rewrite.didRewrite)
        XCTAssertEqual(try filesystemIdentity(at: rewrite.journalURL), rewrite.originalIdentity)
        XCTAssertTrue(FileManager.default.fileExists(atPath: rewrite.journalURL.path))

        let retry = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [:])
        )
        let recovered = try await retry.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current))
        )

        XCTAssertEqual(recovered.disposition, .recovered)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rewrite.journalURL.path))
    }

    func testStartupRecoveryFinalCandidateCaptureSwapPreservesWrongObject() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staleOwner = UpdateProcessIdentity(
            pid: 9_233,
            startSeconds: 323,
            startMicroseconds: 324
        )
        let fixture = try await makeTransaction(
            root: root,
            owner: staleOwner,
            phase: .finished
        )
        let current = UpdateProcessIdentity(
            pid: 9_234,
            startSeconds: 325,
            startMicroseconds: 326
        )
        let injection = EmptyCandidateFinalCaptureSwap(root: root)
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [staleOwner.pid: .absent]),
            observe: injection.observe
        )

        let interrupted = try await recovery.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current))
        )

        XCTAssertEqual(interrupted.disposition, .skippedAmbiguous)
        XCTAssertTrue(injection.didSwap)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".transaction-candidates.capture.json").path
        ))
        let quarantine = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(atPath: root.path)
                .first { $0.hasPrefix(".transaction-candidates.quarantine-") }
        )
        XCTAssertEqual(
            try Data(contentsOf: root.appendingPathComponent(quarantine)),
            injection.sentinelBytes
        )
        let retained = try exactTreeSnapshot(root)

        let retry = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [:])
        )
        let retryReport = try await retry.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current))
        )

        XCTAssertEqual(retryReport.disposition, .skippedAmbiguous)
        XCTAssertEqual(try exactTreeSnapshot(root), retained)
    }

    func testStartupRecoveryPostUnlinkFailureIsAmbiguousAndRetryConverges() async throws {
        for point in EmptyRecoveryJournalPostUnlinkFault.Point.allCases {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let staleOwner = UpdateProcessIdentity(
                pid: point == .finalization ? 9_207 : 9_209,
                startSeconds: 309,
                startMicroseconds: 310
            )
            let fixture = try await makeTransaction(
                root: root,
                owner: staleOwner,
                phase: .finished
            )
            let current = UpdateProcessIdentity(
                pid: point == .finalization ? 9_208 : 9_210,
                startSeconds: 311,
                startMicroseconds: 312
            )
            let fault = EmptyRecoveryJournalPostUnlinkFault(point: point)
            let recovery = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: current,
                identityChecker: RecoveryProcessChecker(statuses: [staleOwner.pid: .absent]),
                observe: fault.observe
            )

            let interrupted = try await recovery.recoverAtStartup(
                currentVersion: "2.0.0",
                artifactStore: fixture.store,
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current))
            )

            XCTAssertEqual(interrupted.disposition, .skippedAmbiguous, point.rawValue)
            XCTAssertTrue(fault.didThrow, point.rawValue)
            XCTAssertFalse(FileManager.default.fileExists(atPath: fault.journalURL(root: root).path))

            let retry = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: current,
                identityChecker: RecoveryProcessChecker(statuses: [:])
            )
            let recovered = try await retry.recoverAtStartup(
                currentVersion: "2.0.0",
                artifactStore: fixture.store,
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current))
            )

            XCTAssertEqual(recovered.disposition, .recovered, point.rawValue)
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: root.appendingPathComponent(".update-finalization.json").path
            ))
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: root.appendingPathComponent(".transaction-candidates.json").path
            ))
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

    func testStartupNormalWitnessRejectsOmittedCurrentRetiredManifestSourceBeforeResume() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await makeTwoGenerationRetiredFixture(root: root)
        let canonical = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        let manifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: canonical.appendingPathComponent("manifest.json"))
        )
        let artifactRecord = try XCTUnwrap(manifest.quarantineRecords.first)
        let retiredManifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: fixture.secondRetired.appendingPathComponent("manifest.json"))
        )
        XCTAssertTrue(retiredManifest.quarantineRecords.contains(artifactRecord))
        _ = try fixture.store.quarantineOwnedArtifacts([artifactRecord])
        let witness = UpdateCanonicalRecoveryWitness(
            id: manifest.transactionID,
            canonicalTransactionID: manifest.transactionID,
            canonicalLockIdentity: try filesystemIdentity(at: canonical)
        )
        let quarantine = root.appendingPathComponent(
            ".Trash/\(artifactRecord.quarantineRelativeName)", isDirectory: true
        )
        let prepared = semanticRecord(
            kind: .artifactQuarantine,
            parent: .trash,
            relativeName: artifactRecord.quarantineRelativeName,
            identity: try filesystemIdentity(at: quarantine),
            sources: [.manifestQuarantine(
                lockRelativeName: ".transaction-lock",
                recordKey: artifactRecord.originalRelativeName
            )],
            proof: recoveryProof(for: witness)
        )
        try JSONEncoder().encode(UpdateFinalizationJournal(
            records: [prepared], witnesses: [witness]
        )).write(to: root.appendingPathComponent(".update-finalization.json"))
        let before = try exactTreeSnapshot(root)

        let report = try await fixture.recovery.recoverAtStartup(
            currentVersion: "3.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(fixture.owner)),
            now: Date(timeIntervalSince1970: 1_700_000_160)
        )

        XCTAssertEqual(report.disposition, .skippedAmbiguous)
        XCTAssertEqual(try exactTreeSnapshot(root), before)
    }

    func testStartupResumesMissingRetiredPreparedDeleteWindow() async throws {
        try await assertMissingRetiredOutcomeResumes(.prepared)
    }

    func testStartupResumesMissingRetiredDeletedOutcomeWindow() async throws {
        try await assertMissingRetiredOutcomeResumes(.deleted)
    }

    func testStartupMissingRetiredWithoutExactOutcomeRemainsUnchanged() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await makeTwoGenerationRetiredFixture(root: root)
        let canonical = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        let manifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: canonical.appendingPathComponent("manifest.json"))
        )
        let witness = UpdateCanonicalRecoveryWitness(
            id: manifest.transactionID,
            canonicalTransactionID: manifest.transactionID,
            canonicalLockIdentity: try filesystemIdentity(at: canonical)
        )
        _ = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        ).ensureCanonicalWitness(witness)
        try FileManager.default.removeItem(at: fixture.firstRetired)
        let before = try exactTreeSnapshot(root)

        let report = try await fixture.recovery.recoverAtStartup(
            currentVersion: "3.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(fixture.owner)),
            now: Date(timeIntervalSince1970: 1_700_000_164)
        )

        XCTAssertEqual(report.disposition, .skippedAmbiguous)
        XCTAssertEqual(try exactTreeSnapshot(root), before)
    }

    func testStartupPreflightsWrongSecondOutcomeBeforeFirstMutation() async throws {
        try await assertSecondPersistedOutcomePreflight(
            secondState: .prepared,
            wrongIdentity: true,
            missingHistoricalSource: false,
            expectedDisposition: .skippedAmbiguous,
            expectUnchanged: true
        )
    }

    func testStartupPreflightsPreparedMissingHistoricalSourceBeforeFirstMutation() async throws {
        try await assertSecondPersistedOutcomePreflight(
            secondState: .prepared,
            wrongIdentity: false,
            missingHistoricalSource: true,
            expectedDisposition: .skippedAmbiguous,
            expectUnchanged: true
        )
    }

    func testStartupPreflightsReplacedSecondTargetBeforeFirstMutation() async throws {
        try await assertSecondPersistedOutcomePreflight(
            secondState: .prepared,
            wrongIdentity: false,
            missingHistoricalSource: false,
            targetFixture: .replaced,
            expectedDisposition: .skippedAmbiguous,
            expectUnchanged: true
        )
    }

    func testStartupPreflightsNestedMountedSecondTargetBeforeFirstMutation() async throws {
        try await assertSecondPersistedOutcomePreflight(
            secondState: .prepared,
            wrongIdentity: false,
            missingHistoricalSource: false,
            targetFixture: .nestedMount,
            expectedDisposition: .skippedAmbiguous,
            expectUnchanged: true
        )
    }

    func testStartupAllowsPreparedOutcomeWithMissingTarget() async throws {
        try await assertSecondPersistedOutcomePreflight(
            secondState: .prepared,
            wrongIdentity: false,
            missingHistoricalSource: false,
            targetFixture: .missing,
            expectedDisposition: .recovered,
            expectUnchanged: false
        )
    }

    func testStartupAllowsDeletedOutcomeWithMissingHistoricalSource() async throws {
        try await assertSecondPersistedOutcomePreflight(
            secondState: .deleted,
            wrongIdentity: false,
            missingHistoricalSource: true,
            expectedDisposition: .recovered,
            expectUnchanged: false
        )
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

    func testCanonicalWitnessSurvivesLastOutcomeRemovalBeforePromotion() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staleOwner = UpdateProcessIdentity(pid: 863, startSeconds: 137, startMicroseconds: 138)
        let fixture = try await makeTransaction(root: root, owner: staleOwner, phase: .finished)
        let canonical = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        let manifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: canonical.appendingPathComponent("manifest.json"))
        )
        let identity = try filesystemIdentity(at: canonical)
        let witness = UpdateCanonicalRecoveryWitness(
            id: manifest.transactionID,
            canonicalTransactionID: manifest.transactionID,
            canonicalLockIdentity: identity
        )
        let current = UpdateProcessIdentity(pid: 864, startSeconds: 139, startMicroseconds: 140)
        let fault = CanonicalWitnessPromotionFault()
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
            now: Date(timeIntervalSince1970: 1_700_000_147)
        )

        XCTAssertEqual(interrupted.disposition, .skippedAmbiguous)
        XCTAssertTrue(fault.didThrow)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.artifact.path))
        let canonicalExists = FileManager.default.fileExists(atPath: canonical.path)
        XCTAssertTrue(canonicalExists)
        guard fault.didThrow, canonicalExists else { return }
        let persisted = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        )
        XCTAssertTrue(try persisted.records().isEmpty)
        XCTAssertEqual(try persisted.canonicalWitnesses(), [witness])
        let compactedManifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: canonical.appendingPathComponent("manifest.json"))
        )
        XCTAssertTrue(compactedManifest.quarantineRecords.isEmpty)
        XCTAssertTrue(compactedManifest.retiredLockRecords.isEmpty)

        let retry = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [:])
        )
        let recovered = try await retry.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_148)
        )

        XCTAssertEqual(recovered.disposition, .recovered)
        XCTAssertFalse(FileManager.default.fileExists(atPath: canonical.path))
        XCTAssertTrue(try persisted.records().isEmpty)
        XCTAssertTrue(try persisted.canonicalWitnesses().isEmpty)
    }

    func testStartupWitnessWithMissingCanonicalPreservesOwnedCandidateJournalByteForByte() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let artifactStore = try UpdateArtifactStore(root: root)
        let canonical = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        try FileManager.default.createDirectory(at: canonical, withIntermediateDirectories: false)
        let transactionID = UUID()
        let witness = UpdateCanonicalRecoveryWitness(
            id: transactionID,
            canonicalTransactionID: transactionID,
            canonicalLockIdentity: try filesystemIdentity(at: canonical)
        )
        let finalizationStore = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        )
        _ = try finalizationStore.ensureCanonicalWitness(witness)
        let candidateName = ".transaction-candidate-\(UUID().uuidString)"
        let candidate = root.appendingPathComponent(candidateName, isDirectory: true)
        try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: false)
        try Data("owned".utf8).write(to: candidate.appendingPathComponent("payload"))
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1)],
            ofItemAtPath: candidate.path
        )
        let candidateIdentity = try filesystemIdentity(at: candidate)
        let owned = try UpdatePendingCandidateRecord(
            owned: candidateName,
            device: candidateIdentity.device,
            inode: candidateIdentity.inode
        )
        try JSONEncoder().encode(UpdateCandidateJournal(records: [owned])).write(
            to: root.appendingPathComponent(".transaction-candidates.json")
        )
        try FileManager.default.removeItem(at: canonical)
        let current = UpdateProcessIdentity(pid: 872, startSeconds: 155, startMicroseconds: 156)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [:])
        )
        let before = try exactTreeSnapshot(root)

        let report = try await coordinator.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: artifactStore,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_154)
        )

        XCTAssertEqual(report.disposition, .skippedAmbiguous)
        XCTAssertEqual(try exactTreeSnapshot(root), before)
        XCTAssertEqual(try finalizationStore.snapshot().witnesses, [witness])
    }

    func testStartupWitnessBlocksD4JournalBeforeMutationWithCanonicalPresentOrMissing() async throws {
        for keepCanonical in [true, false] {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let helper = UpdateProcessIdentity(pid: 873, startSeconds: 157, startMicroseconds: 158)
            let fixture = try await makeD4RetirementFixture(root: root, owner: helper)
            let manifest = try JSONDecoder().decode(
                UpdateTransactionManifest.self,
                from: Data(contentsOf: fixture.canonical.appendingPathComponent("manifest.json"))
            )
            let witness = UpdateCanonicalRecoveryWitness(
                id: manifest.transactionID,
                canonicalTransactionID: manifest.transactionID,
                canonicalLockIdentity: try filesystemIdentity(at: fixture.canonical)
            )
            let finalizationStore = try UpdatePersistentFinalizationStore(
                root: root,
                validateGate: { true }
            )
            _ = try finalizationStore.ensureCanonicalWitness(witness)
            if !keepCanonical {
                try FileManager.default.removeItem(at: fixture.canonical)
            }
            let current = UpdateProcessIdentity(pid: 874, startSeconds: 159, startMicroseconds: 160)
            let coordinator = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: current,
                identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .absent])
            )
            let before = try exactTreeSnapshot(root)

            let report = try await coordinator.recoverAtStartup(
                currentVersion: "2.0.0",
                artifactStore: fixture.store,
                instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
                now: Date(timeIntervalSince1970: 1_700_000_155)
            )

            XCTAssertEqual(report.disposition, .skippedAmbiguous, "keep=\(keepCanonical)")
            XCTAssertEqual(try exactTreeSnapshot(root), before, "keep=\(keepCanonical)")
        }
    }

    func testStartupInvalidWitnessPreparedCandidateStateSkipsBeforeGenericResume() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let artifactStore = try UpdateArtifactStore(root: root)
        let canonical = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        try FileManager.default.createDirectory(at: canonical, withIntermediateDirectories: false)
        let transactionID = UUID()
        let witness = UpdateCanonicalRecoveryWitness(
            id: transactionID,
            canonicalTransactionID: transactionID,
            canonicalLockIdentity: try filesystemIdentity(at: canonical)
        )
        let candidateName = ".transaction-candidate-\(UUID().uuidString)"
        let candidate = root.appendingPathComponent(candidateName, isDirectory: true)
        try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: false)
        try Data("prepared".utf8).write(to: candidate.appendingPathComponent("payload"))
        let identity = try filesystemIdentity(at: candidate)
        let prepared = semanticRecord(
            kind: .ownedCandidate,
            parent: .updatesRoot,
            relativeName: candidateName,
            identity: identity,
            sources: [.candidateJournalOwned(recordKey: candidateName)],
            proof: recoveryProof(for: witness)
        )
        try JSONEncoder().encode(UpdateFinalizationJournal(
            records: [prepared],
            witnesses: [witness]
        )).write(to: root.appendingPathComponent(".update-finalization.json"))
        let owned = try UpdatePendingCandidateRecord(
            owned: candidateName,
            device: identity.device,
            inode: identity.inode
        )
        try JSONEncoder().encode(UpdateCandidateJournal(records: [owned])).write(
            to: root.appendingPathComponent(".transaction-candidates.json")
        )
        let current = UpdateProcessIdentity(pid: 875, startSeconds: 161, startMicroseconds: 162)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [:])
        )
        let before = try exactTreeSnapshot(root)

        let report = try await coordinator.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: artifactStore,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_156)
        )

        XCTAssertEqual(report.disposition, .skippedAmbiguous)
        XCTAssertEqual(try exactTreeSnapshot(root), before)
    }

    func testStartupWitnessGuardPrecedesGenericResumeOfPreparedManifestOutcome() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = UpdateProcessIdentity(pid: 876, startSeconds: 163, startMicroseconds: 164)
        let fixture = try await makeTransaction(root: root, owner: owner, phase: .finished)
        let canonical = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        let manifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: canonical.appendingPathComponent("manifest.json"))
        )
        let sourceRecord = try XCTUnwrap(manifest.quarantineRecords.first)
        let witness = UpdateCanonicalRecoveryWitness(
            id: manifest.transactionID,
            canonicalTransactionID: manifest.transactionID,
            canonicalLockIdentity: try filesystemIdentity(at: canonical)
        )
        _ = try fixture.store.quarantineOwnedArtifacts([sourceRecord])
        let quarantine = root.appendingPathComponent(
            ".Trash/\(sourceRecord.quarantineRelativeName)",
            isDirectory: true
        )
        let retiredName = ".transaction-candidate-\(UUID().uuidString)"
        try FileManager.default.moveItem(
            at: canonical,
            to: root.appendingPathComponent(retiredName, isDirectory: true)
        )
        let prepared = semanticRecord(
            kind: .artifactQuarantine,
            parent: .trash,
            relativeName: sourceRecord.quarantineRelativeName,
            identity: try filesystemIdentity(at: quarantine),
            sources: [.manifestQuarantine(
                lockRelativeName: retiredName,
                recordKey: sourceRecord.originalRelativeName
            )],
            proof: recoveryProof(for: witness)
        )
        try JSONEncoder().encode(UpdateFinalizationJournal(
            records: [prepared],
            witnesses: [witness]
        )).write(to: root.appendingPathComponent(".update-finalization.json"))
        let current = UpdateProcessIdentity(pid: 877, startSeconds: 165, startMicroseconds: 166)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [owner.pid: .absent])
        )
        let before = try exactTreeSnapshot(root)

        let report = try await coordinator.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_157)
        )

        XCTAssertEqual(report.disposition, .skippedAmbiguous)
        XCTAssertEqual(try exactTreeSnapshot(root), before)
    }

    func testStartupCompletedWitnessMismatchSkipsBeforeCanonicalSourceResume() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = UpdateProcessIdentity(pid: 878, startSeconds: 167, startMicroseconds: 168)
        let fixture = try await makeTransaction(root: root, owner: owner, phase: .finished)
        let canonical = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        let manifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: canonical.appendingPathComponent("manifest.json"))
        )
        let sourceRecord = try XCTUnwrap(manifest.quarantineRecords.first)
        _ = try fixture.store.quarantineOwnedArtifacts([sourceRecord])
        let completed = UpdateCompletedInstallWitness(
            transactionID: manifest.transactionID,
            targetVersion: "9.9.9",
            handoffToken: UUID(),
            currentArtifactRecord: sourceRecord
        )
        let witness = UpdateCanonicalRecoveryWitness(
            id: manifest.transactionID,
            canonicalTransactionID: manifest.transactionID,
            canonicalLockIdentity: try filesystemIdentity(at: canonical),
            completedInstall: completed
        )
        let quarantine = root.appendingPathComponent(
            ".Trash/\(sourceRecord.quarantineRelativeName)", isDirectory: true
        )
        let prepared = semanticRecord(
            kind: .artifactQuarantine,
            parent: .trash,
            relativeName: sourceRecord.quarantineRelativeName,
            identity: try filesystemIdentity(at: quarantine),
            sources: [.manifestQuarantine(
                lockRelativeName: ".transaction-lock",
                recordKey: sourceRecord.originalRelativeName
            )],
            proof: recoveryProof(for: witness)
        )
        try JSONEncoder().encode(UpdateFinalizationJournal(
            records: [prepared], witnesses: [witness]
        )).write(to: root.appendingPathComponent(".update-finalization.json"))
        let current = UpdateProcessIdentity(pid: 879, startSeconds: 169, startMicroseconds: 170)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [owner.pid: .absent])
        )
        let before = try exactTreeSnapshot(root)

        let report = try await coordinator.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_158)
        )

        XCTAssertEqual(report.disposition, .skippedAmbiguous)
        XCTAssertEqual(try exactTreeSnapshot(root), before)
    }

    func testStartupCompletedWitnessRejectsRetiredSetBeforeCanonicalSourceResume() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = UpdateProcessIdentity(pid: 882, startSeconds: 175, startMicroseconds: 176)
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
        let lockIdentity = try filesystemIdentity(at: canonical)
        let handoffToken = UUID()
        manifest.phase = .installing
        manifest.installHandoffToken = handoffToken
        manifest.transactionRootIdentity = UpdateFilesystemIdentity(
            device: records[0].device,
            inode: records[0].inode
        )
        manifest.stagingRootIdentity = UpdateFilesystemIdentity(device: 313, inode: 314)
        manifest.stagedAppIdentity = UpdateFilesystemIdentity(device: 315, inode: 316)
        manifest.installerScriptIdentity = UpdateFilesystemIdentity(device: 317, inode: 318)
        manifest.installUpdatesRootIdentity = store.rootIdentity
        manifest.installCanonicalLockIdentity = lockIdentity
        manifest.installLockRetirementDestination = ".transaction-retired-\(UUID().uuidString)"
        manifest.hasCarriedQuarantineRecords = true
        let retiredName = ".transaction-candidate-\(UUID().uuidString)"
        let retired = root.appendingPathComponent(retiredName, isDirectory: true)
        try FileManager.default.createDirectory(at: retired, withIntermediateDirectories: false)
        let retiredIdentity = try filesystemIdentity(at: retired)
        manifest.retiredLockRecords = [try UpdateRetiredLockRecord(
            relativeName: retiredName,
            device: retiredIdentity.device,
            inode: retiredIdentity.inode
        )]
        try JSONEncoder().encode(manifest).write(to: manifestURL, options: .atomic)
        try FileManager.default.removeItem(at: currentRoot)
        _ = try store.quarantineOwnedArtifacts([records[1]])
        let witness = UpdateCanonicalRecoveryWitness(
            id: manifest.transactionID,
            canonicalTransactionID: manifest.transactionID,
            canonicalLockIdentity: lockIdentity,
            completedInstall: UpdateCompletedInstallWitness(
                transactionID: manifest.transactionID,
                targetVersion: manifest.targetVersion,
                handoffToken: handoffToken,
                currentArtifactRecord: records[0]
            )
        )
        let quarantine = root.appendingPathComponent(
            ".Trash/\(records[1].quarantineRelativeName)", isDirectory: true
        )
        let prepared = semanticRecord(
            kind: .artifactQuarantine,
            parent: .trash,
            relativeName: records[1].quarantineRelativeName,
            identity: try filesystemIdentity(at: quarantine),
            sources: [.manifestQuarantine(
                lockRelativeName: ".transaction-lock",
                recordKey: records[1].originalRelativeName
            )],
            proof: recoveryProof(for: witness)
        )
        try JSONEncoder().encode(UpdateFinalizationJournal(
            records: [prepared], witnesses: [witness]
        )).write(to: root.appendingPathComponent(".update-finalization.json"))
        let current = UpdateProcessIdentity(pid: 883, startSeconds: 177, startMicroseconds: 178)
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .absent])
        )
        let before = try exactTreeSnapshot(root)

        let report = try await recovery.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_161)
        )

        XCTAssertEqual(report.disposition, .skippedAmbiguous)
        XCTAssertEqual(try exactTreeSnapshot(root), before)
    }

    func testStartupNormalWitnessRejectsInvalidDynamicStateBeforeResumeMutation() async throws {
        typealias Mutation = (inout UpdateTransactionManifest) -> Void
        let noMutation: Mutation = { _ in }
        let cases: [(
            name: String,
            phase: UpdateTransactionPhase,
            version: String,
            status: (UpdateProcessIdentity) -> UpdateProcessStatus,
            mutate: Mutation
        )] = [
            ("ready-newer", .ready, "3.0.0", { _ in .absent }, noMutation),
            ("exact-live-owner", .ready, "2.0.0", { .live($0) }, noMutation),
            ("unknown-owner", .ready, "2.0.0", { _ in .unknown }, noMutation),
            ("handoff-token", .finished, "2.0.0", { .live($0) }, {
                $0.installHandoffToken = UUID()
            }),
            ("transaction-root", .finished, "2.0.0", { .live($0) }, {
                $0.transactionRootIdentity = UpdateFilesystemIdentity(device: 301, inode: 302)
            }),
            ("staging-root", .finished, "2.0.0", { .live($0) }, {
                $0.stagingRootIdentity = UpdateFilesystemIdentity(device: 303, inode: 304)
            }),
            ("staged-app", .finished, "2.0.0", { .live($0) }, {
                $0.stagedAppIdentity = UpdateFilesystemIdentity(device: 305, inode: 306)
            }),
            ("installer-script", .finished, "2.0.0", { .live($0) }, {
                $0.installerScriptIdentity = UpdateFilesystemIdentity(device: 307, inode: 308)
            }),
            ("updates-root", .finished, "2.0.0", { .live($0) }, {
                $0.installUpdatesRootIdentity = UpdateFilesystemIdentity(device: 309, inode: 310)
            }),
            ("canonical-lock", .finished, "2.0.0", { .live($0) }, {
                $0.installCanonicalLockIdentity = UpdateFilesystemIdentity(device: 311, inode: 312)
            }),
            ("retirement-destination", .finished, "2.0.0", { .live($0) }, {
                $0.installLockRetirementDestination = ".transaction-retired-\(UUID().uuidString)"
            }),
            ("carried-marker", .finished, "2.0.0", { .live($0) }, {
                $0.hasCarriedQuarantineRecords = true
            }),
        ]

        for testCase in cases {
            try await assertNormalWitnessStartupRecovery(
                name: testCase.name,
                phase: testCase.phase,
                version: testCase.version,
                ownerStatus: testCase.status,
                mutateManifest: testCase.mutate,
                expectedDisposition: .skippedAmbiguous,
                expectUnchangedTree: true
            )
        }
    }

    func testStartupNormalWitnessAllowsValidReadyAndFinishedPositiveControls() async throws {
        let cases: [(
            name: String,
            phase: UpdateTransactionPhase,
            status: (UpdateProcessIdentity) -> UpdateProcessStatus
        )] = [
            ("ready-absent", .ready, { _ in .absent }),
            ("ready-reused", .ready, {
                .live(UpdateProcessIdentity(
                    pid: $0.pid,
                    startSeconds: $0.startSeconds + 1,
                    startMicroseconds: $0.startMicroseconds
                ))
            }),
            ("finished-exact-live", .finished, { .live($0) }),
        ]

        for testCase in cases {
            try await assertNormalWitnessStartupRecovery(
                name: testCase.name,
                phase: testCase.phase,
                version: "2.0.0",
                ownerStatus: testCase.status,
                mutateManifest: { _ in },
                expectedDisposition: .recovered,
                expectUnchangedTree: false
            )
        }
    }

    func testStartupRejectsInvalidTargetVersionsBeforeWitnessOrSourceResume() async throws {
        let cases: [(
            name: String,
            version: String,
            phase: UpdateTransactionPhase,
            includeWitness: Bool
        )] = [
            ("witness-ready-latest", "latest", .ready, true),
            ("witness-finished-unicode", "٢.٣.٤", .finished, true),
            ("source-ready-latest", "latest", .ready, false),
            ("source-finished-empty-component", "1..2", .finished, false),
        ]

        for testCase in cases {
            try await assertNormalWitnessStartupRecovery(
                name: testCase.name,
                phase: testCase.phase,
                version: testCase.version,
                ownerStatus: { _ in .absent },
                mutateManifest: { _ in },
                includeWitness: testCase.includeWitness,
                expectedDisposition: .skippedAmbiguous,
                expectUnchangedTree: true
            )
        }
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

    func testCandidateJournalSourceCASRejectsLiveRootReplacement() async throws {
        let root = try temporaryDirectory()
        let outside = try temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let store = try UpdateArtifactStore(root: root)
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
        let replacement = RecoveryRootSourceCASReplacement(
            target: .candidateJournal,
            root: root,
            outside: outside
        )
        let current = UpdateProcessIdentity(pid: 867, startSeconds: 145, startMicroseconds: 146)
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [:]),
            observe: replacement.observe
        )

        let report = try await recovery.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_151)
        )

        XCTAssertEqual(report.disposition, .skippedAmbiguous)
        try assertRecoveryRootReplacementUnchanged(replacement)
    }

    func testOrdinaryManifestSourceCASRejectsLiveRootReplacement() async throws {
        let root = try temporaryDirectory()
        let outside = try temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let staleOwner = UpdateProcessIdentity(pid: 868, startSeconds: 147, startMicroseconds: 148)
        let fixture = try await makeTransaction(
            root: root,
            owner: staleOwner,
            phase: .finished
        )
        let replacement = RecoveryRootSourceCASReplacement(
            target: .ordinaryManifest,
            root: root,
            outside: outside
        )
        let current = UpdateProcessIdentity(pid: 869, startSeconds: 149, startMicroseconds: 150)
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [staleOwner.pid: .absent]),
            observe: replacement.observe
        )

        let report = try await recovery.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_152)
        )

        XCTAssertEqual(report.disposition, .skippedAmbiguous)
        try assertRecoveryRootReplacementUnchanged(replacement)
    }

    func testD4ManifestSourceCASRejectsLiveRootReplacement() async throws {
        let root = try temporaryDirectory()
        let outside = try temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let helper = UpdateProcessIdentity(pid: 870, startSeconds: 151, startMicroseconds: 152)
        let fixture = try await makeD4RetirementFixture(root: root, owner: helper)
        let replacement = RecoveryRootSourceCASReplacement(
            target: .d4Manifest,
            root: root,
            outside: outside
        )
        let current = UpdateProcessIdentity(pid: 871, startSeconds: 153, startMicroseconds: 154)
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .absent]),
            observe: replacement.observe
        )

        let report = try await recovery.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_153)
        )

        XCTAssertEqual(report.disposition, .skippedAmbiguous)
        try assertRecoveryRootReplacementUnchanged(replacement)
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
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".transaction-candidates.json").path
        ))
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

    func testCarriedInstallWitnessSurvivesCurrentRecordManifestSyncCrash() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let helper = UpdateProcessIdentity(pid: 865, startSeconds: 141, startMicroseconds: 142)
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
        let lockIdentity = try filesystemIdentity(at: canonical)
        let handoffToken = UUID()
        manifest.phase = .installing
        manifest.owner = helper
        manifest.installHandoffToken = handoffToken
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
        let completedInstall = UpdateCompletedInstallWitness(
            transactionID: manifest.transactionID,
            targetVersion: manifest.targetVersion,
            handoffToken: handoffToken,
            currentArtifactRecord: records[0]
        )
        let expectedWitness = UpdateCanonicalRecoveryWitness(
            id: manifest.transactionID,
            canonicalTransactionID: manifest.transactionID,
            canonicalLockIdentity: lockIdentity,
            completedInstall: completedInstall
        )
        let current = UpdateProcessIdentity(pid: 866, startSeconds: 143, startMicroseconds: 144)
        let fault = CarriedInstallManifestSyncFault()
        let interruptedCoordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .absent]),
            observe: fault.observe
        )

        let interrupted = try await interruptedCoordinator.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_149)
        )

        XCTAssertEqual(interrupted.disposition, .skippedAmbiguous)
        XCTAssertTrue(fault.didThrow)
        XCTAssertTrue(FileManager.default.fileExists(atPath: canonical.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: carriedRoot.path))
        let finalizationStore = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        )
        XCTAssertEqual(try finalizationStore.canonicalWitnesses(), [expectedWitness])
        let compactedManifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: manifestURL)
        )
        XCTAssertFalse(compactedManifest.quarantineRecords.contains(records[0]))

        let retry = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [helper.pid: .absent])
        )
        let recovered = try await retry.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_150)
        )

        XCTAssertEqual(recovered.disposition, .recovered)
        XCTAssertFalse(FileManager.default.fileExists(atPath: carriedRoot.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: canonical.path))
        XCTAssertTrue(try finalizationStore.canonicalWitnesses().isEmpty)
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

    func testFinalizationRestartDiscardsProvenFsyncedTemporarySuccessor() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let fixedURL = root.appendingPathComponent(".update-finalization.json")
        let fixedData = try JSONEncoder().encode(UpdateFinalizationJournal(records: []))
        try fixedData.write(to: fixedURL)
        let relativeName = ".transaction-candidate-\(UUID().uuidString)"
        let target = root.appendingPathComponent(relativeName, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        let identity = try filesystemIdentity(at: target)
        let operationProof = proof()
        let child = nustoRecoveryTestFork()
        guard child >= 0 else { throw POSIXError(.EAGAIN) }
        if child == 0 {
            do {
                let store = try UpdatePersistentFinalizationStore(
                    root: root,
                    validateGate: { true },
                    observe: { event in
                        if event == .journalFileSynced { Darwin._exit(86) }
                    }
                )
                _ = try store.prepare(
                    kind: .ownedCandidate,
                    parent: .updatesRoot,
                    relativeName: relativeName,
                    identity: identity,
                    source: .candidateJournalOwned(recordKey: relativeName),
                    proof: operationProof
                )
                Darwin._exit(87)
            } catch {
                Darwin._exit(88)
            }
        }
        var status: Int32 = 0
        XCTAssertEqual(Darwin.waitpid(child, &status, 0), child)
        XCTAssertEqual(status, 86 << 8)
        XCTAssertEqual(try Data(contentsOf: fixedURL), fixedData)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".update-finalization.json.tmp").path
        ))

        let retry = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        )
        let prepared = try retry.prepare(
            kind: .ownedCandidate,
            parent: .updatesRoot,
            relativeName: relativeName,
            identity: identity,
            source: .candidateJournalOwned(recordKey: relativeName),
            proof: operationProof
        )

        XCTAssertEqual(try retry.records(), [prepared])
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".update-finalization.json.tmp").path
        ))
    }

    func testLegacyRestartDiscardsProvenFsyncedTemporarySuccessor() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let staging = root.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        let original = downloads.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
        let now = Date(timeIntervalSince1970: 1_700_300_000)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-90_000)],
            ofItemAtPath: original.path
        )
        let fixedURL = root.appendingPathComponent(".legacy-update-sweep.json")
        let fixedData = try JSONEncoder().encode(
            LegacyUpdateSweepJournal(complete: false, records: [])
        )
        try fixedData.write(to: fixedURL)
        let operationProof = proof()
        let child = nustoRecoveryTestFork()
        guard child >= 0 else { throw POSIXError(.EAGAIN) }
        if child == 0 {
            do {
                let sweeper = try LegacyUpdateArtifactSweeper(
                    root: root,
                    proof: operationProof,
                    now: now,
                    validateGate: { true },
                    observe: { event in
                        if event == .journalFileSynced { Darwin._exit(89) }
                    }
                )
                _ = try sweeper.run()
                Darwin._exit(90)
            } catch {
                Darwin._exit(91)
            }
        }
        var status: Int32 = 0
        XCTAssertEqual(Darwin.waitpid(child, &status, 0), child)
        XCTAssertEqual(status, 89 << 8)
        XCTAssertEqual(try Data(contentsOf: fixedURL), fixedData)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".legacy-update-sweep.json.tmp").path
        ))

        let retry = try LegacyUpdateArtifactSweeper(
            root: root,
            proof: operationProof,
            now: now,
            validateGate: { true }
        )
        let report = try retry.run()

        XCTAssertEqual(report.disposition, .completed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".legacy-update-sweep.json.tmp").path
        ))
    }

    func testFinalizationReadOnlyDiscardsProvenTemporarySuccessor() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let fixedURL = root.appendingPathComponent(".update-finalization.json")
        let temporaryURL = root.appendingPathComponent(".update-finalization.json.tmp")
        let payload = UpdateFinalizationJournal(records: [])
        let seeded = try seedV2FixedAndSuccessor(
            fixedURL: fixedURL,
            payload: payload
        )
        try seeded.successor.write(to: temporaryURL)
        let store = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        )

        XCTAssertTrue(try store.records().isEmpty)
        XCTAssertEqual(try Data(contentsOf: fixedURL), seeded.fixed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporaryURL.path))
    }

    func testLegacyAlreadyCompleteDiscardsProvenTemporarySuccessor() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let fixedURL = root.appendingPathComponent(".legacy-update-sweep.json")
        let temporaryURL = root.appendingPathComponent(".legacy-update-sweep.json.tmp")
        let payload = LegacyUpdateSweepJournal(complete: true, records: [])
        let seeded = try seedV2FixedAndSuccessor(
            fixedURL: fixedURL,
            payload: payload
        )
        try seeded.successor.write(to: temporaryURL)
        let sweeper = try LegacyUpdateArtifactSweeper(
            root: root,
            proof: proof(),
            now: Date(timeIntervalSince1970: 1_700_300_100),
            validateGate: { true }
        )

        let report = try sweeper.run()

        XCTAssertEqual(report.disposition, .alreadyCompleted)
        XCTAssertEqual(try Data(contentsOf: fixedURL), seeded.fixed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporaryURL.path))
    }

    func testFinalizationRejectsSuccessorPastMaximumReadableGenerationBeforeTempCreate() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let fixedURL = root.appendingPathComponent(".update-finalization.json")
        let temporaryURL = root.appendingPathComponent(".update-finalization.json.tmp")
        let fixedData = try seedNearMaximumV2Fixed(
            fixedURL: fixedURL,
            payload: UpdateFinalizationJournal(records: [])
        )
        let relativeName = ".transaction-candidate-\(UUID().uuidString)"
        let target = root.appendingPathComponent(relativeName, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        let store = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        )

        XCTAssertThrowsError(try store.prepare(
            kind: .ownedCandidate,
            parent: .updatesRoot,
            relativeName: relativeName,
            identity: try filesystemIdentity(at: target),
            source: .candidateJournalOwned(recordKey: relativeName),
            proof: proof()
        ))
        XCTAssertEqual(try Data(contentsOf: fixedURL), fixedData)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporaryURL.path))
        XCTAssertTrue(try store.records().isEmpty)
        let loaded = try UpdateJournalProtocolV2.decodeEnvelope(
            UpdateFinalizationJournal.self,
            from: Data(contentsOf: fixedURL),
            validatePayloadSchema: { _ in }
        )
        XCTAssertEqual(loaded.generation, UInt64.max - 1)
    }

    func testFinalizationSnapshotReadsRecordsAndWitnessesTogether() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let store = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true }
        )

        let snapshot = try store.snapshot()

        XCTAssertTrue(snapshot.records.isEmpty)
        XCTAssertTrue(snapshot.witnesses.isEmpty)
    }

    func testLegacyRejectsSuccessorPastMaximumReadableGenerationBeforeTempCreate() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let staging = root.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        let original = downloads.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
        let now = Date(timeIntervalSince1970: 1_700_300_150)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-90_000)],
            ofItemAtPath: original.path
        )
        let fixedURL = root.appendingPathComponent(".legacy-update-sweep.json")
        let temporaryURL = root.appendingPathComponent(".legacy-update-sweep.json.tmp")
        let fixedData = try seedNearMaximumV2Fixed(
            fixedURL: fixedURL,
            payload: LegacyUpdateSweepJournal(complete: false, records: [])
        )
        let sweeper = try LegacyUpdateArtifactSweeper(
            root: root,
            proof: proof(),
            now: now,
            validateGate: { true }
        )

        XCTAssertThrowsError(try sweeper.run())
        XCTAssertEqual(try Data(contentsOf: fixedURL), fixedData)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporaryURL.path))
        let loaded = try UpdateJournalProtocolV2.decodeEnvelope(
            LegacyUpdateSweepJournal.self,
            from: Data(contentsOf: fixedURL),
            validatePayloadSchema: { _ in }
        )
        XCTAssertEqual(loaded.generation, UInt64.max - 1)
        XCTAssertEqual(loaded.payload, LegacyUpdateSweepJournal(complete: false, records: []))
    }

    func testFinalizationInvalidTemporarySuccessorsAreRetainedByteForByte() throws {
        for invalidCase in InvalidTemporaryJournalCase.allCases {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            _ = try UpdateArtifactStore(root: root)
            let fixedURL = root.appendingPathComponent(".update-finalization.json")
            let temporaryURL = root.appendingPathComponent(".update-finalization.json.tmp")
            let seeded = try seedV2FixedAndSuccessor(
                fixedURL: fixedURL,
                payload: UpdateFinalizationJournal(records: [])
            )
            try installInvalidTemporary(
                invalidCase,
                validSuccessor: seeded.successor,
                at: temporaryURL
            )
            let relativeName = ".transaction-candidate-\(UUID().uuidString)"
            let target = root.appendingPathComponent(relativeName, isDirectory: true)
            try FileManager.default.createDirectory(
                at: target,
                withIntermediateDirectories: false
            )
            let before = try exactTreeSnapshot(root)
            let store = try UpdatePersistentFinalizationStore(
                root: root,
                validateGate: { true }
            )

            XCTAssertThrowsError(try store.prepare(
                kind: .ownedCandidate,
                parent: .updatesRoot,
                relativeName: relativeName,
                identity: try filesystemIdentity(at: target),
                source: .candidateJournalOwned(recordKey: relativeName),
                proof: proof()
            ), "\(invalidCase)")
            XCTAssertEqual(try exactTreeSnapshot(root), before, "\(invalidCase)")
        }
    }

    func testLegacyInvalidTemporarySuccessorsAreRetainedByteForByte() throws {
        for invalidCase in InvalidTemporaryJournalCase.allCases {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            _ = try UpdateArtifactStore(root: root)
            let fixedURL = root.appendingPathComponent(".legacy-update-sweep.json")
            let temporaryURL = root.appendingPathComponent(".legacy-update-sweep.json.tmp")
            let seeded = try seedV2FixedAndSuccessor(
                fixedURL: fixedURL,
                payload: LegacyUpdateSweepJournal(complete: false, records: [])
            )
            try installInvalidTemporary(
                invalidCase,
                validSuccessor: seeded.successor,
                at: temporaryURL
            )
            let before = try exactTreeSnapshot(root)
            let sweeper = try LegacyUpdateArtifactSweeper(
                root: root,
                proof: proof(),
                now: Date(timeIntervalSince1970: 1_700_300_200),
                validateGate: { true }
            )

            XCTAssertThrowsError(try sweeper.run(), "\(invalidCase)")
            XCTAssertEqual(try exactTreeSnapshot(root), before, "\(invalidCase)")
        }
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
            let markerData = try Data(contentsOf: root.appendingPathComponent(
                ".legacy-update-sweep.json"
            ))
            let marker = UpdateJournalProtocolV2.isEnvelope(markerData)
                ? try JSONDecoder().decode(
                    UpdateJournalEnvelopeV2<LegacyUpdateSweepJournal>.self,
                    from: markerData
                ).payload
                : try JSONDecoder().decode(
                    LegacyUpdateSweepJournal.self,
                    from: markerData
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

    func testCanonicalWitnessIsNonExecutableAndByteIdempotent() throws {
        let fixture = try makeCanonicalWitnessFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let first = try fixture.store.ensureCanonicalWitness(fixture.witness)
        let journalURL = fixture.root.appendingPathComponent(".update-finalization.json")
        let beforeRetry = try Data(contentsOf: journalURL)
        let retried = try fixture.store.ensureCanonicalWitness(fixture.witness)

        XCTAssertEqual(first, fixture.witness)
        XCTAssertEqual(retried, fixture.witness)
        XCTAssertEqual(try Data(contentsOf: journalURL), beforeRetry)
        XCTAssertEqual(try fixture.store.canonicalWitnesses(), [fixture.witness])
        XCTAssertTrue(try fixture.store.records().isEmpty)
    }

    func testCanonicalWitnessCollisionFailsWithoutJournalMutation() throws {
        let fixture = try makeCanonicalWitnessFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try fixture.store.ensureCanonicalWitness(fixture.witness)
        let journalURL = fixture.root.appendingPathComponent(".update-finalization.json")
        let before = try Data(contentsOf: journalURL)
        let otherTransaction = UUID()
        let collision = UpdateCanonicalRecoveryWitness(
            id: otherTransaction,
            canonicalTransactionID: otherTransaction,
            canonicalLockIdentity: fixture.witness.canonicalLockIdentity
        )

        XCTAssertThrowsError(try fixture.store.ensureCanonicalWitness(collision))
        XCTAssertEqual(try Data(contentsOf: journalURL), before)
        XCTAssertEqual(try fixture.store.canonicalWitnesses(), [fixture.witness])
    }

    func testPrepareCanonicalLockRejectsExistingWitnessWithoutJournalMutation() throws {
        let fixture = try makeCanonicalWitnessFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try fixture.store.ensureCanonicalWitness(fixture.witness)
        let journalURL = fixture.root.appendingPathComponent(".update-finalization.json")
        let before = try Data(contentsOf: journalURL)
        let matchingProof = recoveryProof(for: fixture.witness)

        XCTAssertThrowsError(try fixture.store.prepare(
            kind: .retiredLock,
            parent: .updatesRoot,
            relativeName: ".transaction-lock",
            identity: fixture.witness.canonicalLockIdentity,
            source: .canonicalLock(lockRelativeName: ".transaction-lock"),
            proof: matchingProof
        ))
        XCTAssertEqual(try Data(contentsOf: journalURL), before)
        XCTAssertEqual(try fixture.store.snapshot().witnesses, [fixture.witness])
        XCTAssertTrue(try fixture.store.snapshot().records.isEmpty)
    }

    func testWitnessJournalRejectsExecutableAndMismatchedRecordFamiliesWithoutMutation() throws {
        let transactionID = UUID()
        let witness = UpdateCanonicalRecoveryWitness(
            id: transactionID,
            canonicalTransactionID: transactionID,
            canonicalLockIdentity: UpdateFilesystemIdentity(device: 201, inode: 202)
        )
        let matchingProof = recoveryProof(for: witness)
        let candidate = ".transaction-candidate-\(UUID().uuidString)"
        let installedTransaction = UUID()
        let installedArtifact = try UpdateArtifactQuarantineRecord(
            originalRelativeName: installedTransaction.uuidString,
            quarantineRelativeName: UUID().uuidString,
            device: 211,
            inode: 212
        )
        let cases: [(String, [UpdateFinalizationRecord])] = [
            ("canonical", [semanticRecord(
                kind: .retiredLock,
                parent: .updatesRoot,
                relativeName: ".transaction-lock",
                identity: witness.canonicalLockIdentity,
                sources: [.canonicalLock(lockRelativeName: ".transaction-lock")],
                proof: matchingProof
            )]),
            ("installed", [semanticRecord(
                kind: .installedRetiredLock,
                parent: .updatesRoot,
                relativeName: ".transaction-lock",
                identity: UpdateFilesystemIdentity(device: 213, inode: 214),
                sources: [.lockRetirementJournal(
                    recordKey: ".transaction-retired-\(UUID().uuidString)"
                )],
                proof: UpdateActiveOperationProof(
                    currentInstance: matchingProof.currentInstance,
                    checkedAt: matchingProof.checkedAt,
                    completedInstallTransactionID: installedTransaction,
                    completedInstallTargetVersion: "2.0.0",
                    completedInstallHandoffToken: UUID(),
                    completedInstallCurrentArtifactRecord: installedArtifact,
                    canonicalRecoveryTransactionID: transactionID,
                    canonicalRecoveryLockIdentity: witness.canonicalLockIdentity
                )
            )]),
            ("owned", [semanticRecord(
                kind: .ownedCandidate,
                parent: .updatesRoot,
                relativeName: candidate,
                identity: UpdateFilesystemIdentity(device: 215, inode: 216),
                sources: [.candidateJournalOwned(recordKey: candidate)],
                proof: matchingProof
            )]),
            ("legacy", [semanticRecord(
                kind: .legacyQuarantine,
                parent: .trash,
                relativeName: UUID().uuidString,
                identity: UpdateFilesystemIdentity(device: 217, inode: 218),
                sources: [.legacyJournal(recordKey: UUID().uuidString)],
                proof: matchingProof
            )]),
            ("mismatched-artifact", [semanticRecord(
                kind: .artifactQuarantine,
                parent: .trash,
                relativeName: UUID().uuidString,
                identity: UpdateFilesystemIdentity(device: 219, inode: 220),
                sources: [.manifestQuarantine(
                    lockRelativeName: ".transaction-lock",
                    recordKey: UUID().uuidString
                )],
                proof: UpdateActiveOperationProof(
                    currentInstance: matchingProof.currentInstance,
                    checkedAt: matchingProof.checkedAt,
                    canonicalRecoveryTransactionID: UUID(),
                    canonicalRecoveryLockIdentity: UpdateFilesystemIdentity(
                        device: 221, inode: 222
                    )
                )
            )]),
            ("normal-with-completed-proof", [semanticRecord(
                kind: .artifactQuarantine,
                parent: .trash,
                relativeName: UUID().uuidString,
                identity: UpdateFilesystemIdentity(device: 243, inode: 244),
                sources: [.manifestQuarantine(
                    lockRelativeName: ".transaction-lock",
                    recordKey: UUID().uuidString
                )],
                proof: UpdateActiveOperationProof(
                    currentInstance: matchingProof.currentInstance,
                    checkedAt: matchingProof.checkedAt,
                    completedInstallTransactionID: installedTransaction,
                    completedInstallTargetVersion: "2.0.0",
                    completedInstallHandoffToken: UUID(),
                    completedInstallCurrentArtifactRecord: installedArtifact,
                    canonicalRecoveryTransactionID: transactionID,
                    canonicalRecoveryLockIdentity: witness.canonicalLockIdentity
                )
            )]),
            ("second-canonical-object", [
                matchingWitnessArtifactRecord(witness: witness, device: 223, inode: 224),
                semanticRecord(
                    kind: .retiredLock,
                    parent: .updatesRoot,
                    relativeName: candidate,
                    identity: UpdateFilesystemIdentity(device: 225, inode: 226),
                    sources: [.manifestRetiredLock(
                        lockRelativeName: ".transaction-lock",
                        recordKey: candidate
                    )],
                    proof: UpdateActiveOperationProof(
                        currentInstance: matchingProof.currentInstance,
                        checkedAt: matchingProof.checkedAt,
                        canonicalRecoveryTransactionID: UUID(),
                        canonicalRecoveryLockIdentity: witness.canonicalLockIdentity
                    )
                )
            ]),
        ]
        for (label, records) in cases {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            _ = try UpdateArtifactStore(root: root)
            let journalURL = root.appendingPathComponent(".update-finalization.json")
            try JSONEncoder().encode(UpdateFinalizationJournal(
                records: records,
                witnesses: [witness]
            )).write(to: journalURL)
            let before = try exactTreeSnapshot(root)
            let store = try UpdatePersistentFinalizationStore(
                root: root,
                validateGate: { true }
            )

            XCTAssertThrowsError(try store.snapshot(), label)
            XCTAssertThrowsError(try store.records(), label)
            XCTAssertEqual(try exactTreeSnapshot(root), before, label)
        }
    }

    func testWitnessJournalAllowsOnlyMatchingManifestOutcomes() throws {
        for completed in [false, true] {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            _ = try UpdateArtifactStore(root: root)
            let transactionID = UUID()
            let completedProof: UpdateCompletedInstallWitness? = completed
                ? UpdateCompletedInstallWitness(
                    transactionID: transactionID,
                    targetVersion: "2.0.0",
                    handoffToken: UUID(),
                    currentArtifactRecord: try UpdateArtifactQuarantineRecord(
                        originalRelativeName: transactionID.uuidString,
                        quarantineRelativeName: UUID().uuidString,
                        device: 227,
                        inode: 228
                    )
                ) : nil
            let witness = UpdateCanonicalRecoveryWitness(
                id: transactionID,
                canonicalTransactionID: transactionID,
                canonicalLockIdentity: UpdateFilesystemIdentity(device: 229, inode: 230),
                completedInstall: completedProof
            )
            let retiredName = ".transaction-candidate-\(UUID().uuidString)"
            let records = [
                matchingWitnessArtifactRecord(witness: witness, device: 231, inode: 232),
                semanticRecord(
                    kind: .retiredLock,
                    parent: .updatesRoot,
                    relativeName: retiredName,
                    identity: UpdateFilesystemIdentity(device: 233, inode: 234),
                    sources: [.manifestRetiredLock(
                        lockRelativeName: ".transaction-lock",
                        recordKey: retiredName
                    )],
                    proof: recoveryProof(for: witness)
                ),
            ]
            try JSONEncoder().encode(UpdateFinalizationJournal(
                records: records,
                witnesses: [witness]
            )).write(to: root.appendingPathComponent(".update-finalization.json"))
            let store = try UpdatePersistentFinalizationStore(
                root: root,
                validateGate: { true }
            )

            let snapshot = try store.snapshot()

            XCTAssertEqual(snapshot.records, records)
            XCTAssertEqual(snapshot.witnesses, [witness])
        }
    }

    func testWitnessJournalRejectsManifestOutcomeWithoutCanonicalSourceAnchor() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let transactionID = UUID()
        let witness = UpdateCanonicalRecoveryWitness(
            id: transactionID,
            canonicalTransactionID: transactionID,
            canonicalLockIdentity: UpdateFilesystemIdentity(device: 245, inode: 246)
        )
        let candidate = ".transaction-candidate-\(UUID().uuidString)"
        let record = semanticRecord(
            kind: .artifactQuarantine,
            parent: .trash,
            relativeName: UUID().uuidString,
            identity: UpdateFilesystemIdentity(device: 247, inode: 248),
            sources: [.manifestQuarantine(
                lockRelativeName: candidate,
                recordKey: UUID().uuidString
            )],
            proof: recoveryProof(for: witness)
        )
        let journalURL = root.appendingPathComponent(".update-finalization.json")
        try JSONEncoder().encode(UpdateFinalizationJournal(
            records: [record],
            witnesses: [witness]
        )).write(to: journalURL)
        let before = try exactTreeSnapshot(root)
        let store = try UpdatePersistentFinalizationStore(root: root, validateGate: { true })

        XCTAssertThrowsError(try store.snapshot())
        XCTAssertThrowsError(try store.records())
        XCTAssertEqual(try exactTreeSnapshot(root), before)
    }

    func testCompletedWitnessRejectsEveryMismatchedManifestProofField() throws {
        let transactionID = UUID()
        let completed = UpdateCompletedInstallWitness(
            transactionID: transactionID,
            targetVersion: "2.0.0",
            handoffToken: UUID(),
            currentArtifactRecord: try UpdateArtifactQuarantineRecord(
                originalRelativeName: transactionID.uuidString,
                quarantineRelativeName: UUID().uuidString,
                device: 235,
                inode: 236
            )
        )
        let witness = UpdateCanonicalRecoveryWitness(
            id: transactionID,
            canonicalTransactionID: transactionID,
            canonicalLockIdentity: UpdateFilesystemIdentity(device: 237, inode: 238),
            completedInstall: completed
        )
        let validProof = recoveryProof(for: witness)
        let mismatches = [
            UpdateActiveOperationProof(
                currentInstance: validProof.currentInstance,
                checkedAt: validProof.checkedAt,
                completedInstallTransactionID: UUID(),
                completedInstallTargetVersion: completed.targetVersion,
                completedInstallHandoffToken: completed.handoffToken,
                completedInstallCurrentArtifactRecord: completed.currentArtifactRecord,
                canonicalRecoveryTransactionID: transactionID,
                canonicalRecoveryLockIdentity: witness.canonicalLockIdentity
            ),
            UpdateActiveOperationProof(
                currentInstance: validProof.currentInstance,
                checkedAt: validProof.checkedAt,
                completedInstallTransactionID: transactionID,
                completedInstallTargetVersion: "2.0.1",
                completedInstallHandoffToken: completed.handoffToken,
                completedInstallCurrentArtifactRecord: completed.currentArtifactRecord,
                canonicalRecoveryTransactionID: transactionID,
                canonicalRecoveryLockIdentity: witness.canonicalLockIdentity
            ),
            UpdateActiveOperationProof(
                currentInstance: validProof.currentInstance,
                checkedAt: validProof.checkedAt,
                completedInstallTransactionID: transactionID,
                completedInstallTargetVersion: completed.targetVersion,
                completedInstallHandoffToken: UUID(),
                completedInstallCurrentArtifactRecord: completed.currentArtifactRecord,
                canonicalRecoveryTransactionID: transactionID,
                canonicalRecoveryLockIdentity: witness.canonicalLockIdentity
            ),
            UpdateActiveOperationProof(
                currentInstance: validProof.currentInstance,
                checkedAt: validProof.checkedAt,
                completedInstallTransactionID: transactionID,
                completedInstallTargetVersion: completed.targetVersion,
                completedInstallHandoffToken: completed.handoffToken,
                completedInstallCurrentArtifactRecord: try UpdateArtifactQuarantineRecord(
                    originalRelativeName: transactionID.uuidString,
                    quarantineRelativeName: UUID().uuidString,
                    device: 239,
                    inode: 240
                ),
                canonicalRecoveryTransactionID: transactionID,
                canonicalRecoveryLockIdentity: witness.canonicalLockIdentity
            ),
        ]
        for proof in mismatches {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            _ = try UpdateArtifactStore(root: root)
            let record = matchingWitnessArtifactRecord(
                witness: witness,
                device: 241,
                inode: 242,
                proof: proof
            )
            try JSONEncoder().encode(UpdateFinalizationJournal(
                records: [record],
                witnesses: [witness]
            )).write(to: root.appendingPathComponent(".update-finalization.json"))
            let before = try exactTreeSnapshot(root)
            let store = try UpdatePersistentFinalizationStore(
                root: root,
                validateGate: { true }
            )

            XCTAssertThrowsError(try store.snapshot())
            XCTAssertEqual(try exactTreeSnapshot(root), before)
        }
    }

    func testCanonicalWitnessStrictSchemaRejectsNestedUnknownField() throws {
        let fixture = try makeCanonicalWitnessFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let journalURL = fixture.root.appendingPathComponent(".update-finalization.json")
        let encoded = try JSONEncoder().encode(UpdateFinalizationJournal(
            records: [],
            witnesses: [fixture.witness]
        ))
        guard var journal = try JSONSerialization.jsonObject(with: encoded)
                as? [String: Any],
              var witnesses = journal["witnesses"] as? [[String: Any]],
              var witness = witnesses.first else {
            throw RecoveryFixtureError.unexpectedAcquisition
        }
        witness["unknown"] = true
        witnesses[0] = witness
        journal["witnesses"] = witnesses
        let malformed = try JSONSerialization.data(withJSONObject: journal, options: [.sortedKeys])
        try malformed.write(to: journalURL)
        let before = try exactTreeSnapshot(fixture.root)

        XCTAssertThrowsError(try fixture.store.canonicalWitnesses())
        XCTAssertEqual(try Data(contentsOf: journalURL), malformed)
        XCTAssertEqual(try exactTreeSnapshot(fixture.root), before)
    }

    func testCanonicalWitnessAcceptsOnlyCompleteMatchingInstallProof() throws {
        let fixture = try makeCanonicalWitnessFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let transactionID = fixture.witness.canonicalTransactionID
        let token = UUID()
        let currentArtifact = try UpdateArtifactQuarantineRecord(
            originalRelativeName: transactionID.uuidString,
            quarantineRelativeName: UUID().uuidString,
            device: 71,
            inode: 72
        )
        let validCompleted = UpdateCompletedInstallWitness(
            transactionID: transactionID,
            targetVersion: "2.0.0",
            handoffToken: token,
            currentArtifactRecord: currentArtifact
        )
        let invalidCompleted = [
            UpdateCompletedInstallWitness(
                transactionID: UUID(),
                targetVersion: "2.0.0",
                handoffToken: token,
                currentArtifactRecord: currentArtifact
            ),
            UpdateCompletedInstallWitness(
                transactionID: transactionID,
                targetVersion: "latest",
                handoffToken: token,
                currentArtifactRecord: currentArtifact
            ),
            UpdateCompletedInstallWitness(
                transactionID: transactionID,
                targetVersion: "2.0.0",
                handoffToken: token,
                currentArtifactRecord: try UpdateArtifactQuarantineRecord(
                    originalRelativeName: UUID().uuidString,
                    quarantineRelativeName: UUID().uuidString,
                    device: 73,
                    inode: 74
                )
            ),
            UpdateCompletedInstallWitness(
                transactionID: transactionID,
                targetVersion: "2.0.0",
                handoffToken: token,
                currentArtifactRecord: try UpdateArtifactQuarantineRecord(
                    originalRelativeName: transactionID.uuidString,
                    quarantineRelativeName: UUID().uuidString,
                    device: 0,
                    inode: 0
                )
            ),
        ]
        for completedInstall in invalidCompleted {
            let invalid = UpdateCanonicalRecoveryWitness(
                id: transactionID,
                canonicalTransactionID: transactionID,
                canonicalLockIdentity: fixture.witness.canonicalLockIdentity,
                completedInstall: completedInstall
            )
            XCTAssertThrowsError(try fixture.store.ensureCanonicalWitness(invalid))
            XCTAssertTrue(try fixture.store.canonicalWitnesses().isEmpty)
        }
        let valid = UpdateCanonicalRecoveryWitness(
            id: transactionID,
            canonicalTransactionID: transactionID,
            canonicalLockIdentity: fixture.witness.canonicalLockIdentity,
            completedInstall: validCompleted
        )

        XCTAssertEqual(try fixture.store.ensureCanonicalWitness(valid), valid)
        XCTAssertEqual(try fixture.store.canonicalWitnesses(), [valid])
    }

    func testCompletedInstallWitnessStrictSchemaRejectsPartialProof() throws {
        let fixture = try makeCanonicalWitnessFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let transactionID = fixture.witness.canonicalTransactionID
        let witness = UpdateCanonicalRecoveryWitness(
            id: transactionID,
            canonicalTransactionID: transactionID,
            canonicalLockIdentity: fixture.witness.canonicalLockIdentity,
            completedInstall: UpdateCompletedInstallWitness(
                transactionID: transactionID,
                targetVersion: "2.0.0",
                handoffToken: UUID(),
                currentArtifactRecord: try UpdateArtifactQuarantineRecord(
                    originalRelativeName: transactionID.uuidString,
                    quarantineRelativeName: UUID().uuidString,
                    device: 75,
                    inode: 76
                )
            )
        )
        let encoded = try JSONEncoder().encode(UpdateFinalizationJournal(
            records: [],
            witnesses: [witness]
        ))
        guard var journal = try JSONSerialization.jsonObject(with: encoded)
                as? [String: Any],
              var witnesses = journal["witnesses"] as? [[String: Any]],
              var encodedWitness = witnesses.first,
              var completedInstall = encodedWitness["completedInstall"]
                as? [String: Any] else {
            throw RecoveryFixtureError.unexpectedAcquisition
        }
        completedInstall.removeValue(forKey: "handoffToken")
        encodedWitness["completedInstall"] = completedInstall
        witnesses[0] = encodedWitness
        journal["witnesses"] = witnesses
        let malformed = try JSONSerialization.data(withJSONObject: journal, options: [.sortedKeys])
        let journalURL = fixture.root.appendingPathComponent(".update-finalization.json")
        try malformed.write(to: journalURL)

        XCTAssertThrowsError(try fixture.store.canonicalWitnesses())
        XCTAssertEqual(try Data(contentsOf: journalURL), malformed)
    }

    func testCompletedInstallWitnessPromotionRejectsIncompleteRecordProof() throws {
        let fixture = try makeCanonicalWitnessFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let transactionID = fixture.witness.canonicalTransactionID
        let witness = UpdateCanonicalRecoveryWitness(
            id: transactionID,
            canonicalTransactionID: transactionID,
            canonicalLockIdentity: fixture.witness.canonicalLockIdentity,
            completedInstall: UpdateCompletedInstallWitness(
                transactionID: transactionID,
                targetVersion: "2.0.0",
                handoffToken: UUID(),
                currentArtifactRecord: try UpdateArtifactQuarantineRecord(
                    originalRelativeName: transactionID.uuidString,
                    quarantineRelativeName: UUID().uuidString,
                    device: 77,
                    inode: 78
                )
            )
        )
        _ = try fixture.store.ensureCanonicalWitness(witness)
        let incomplete = semanticRecord(
            kind: .retiredLock,
            parent: .updatesRoot,
            relativeName: ".transaction-lock",
            identity: fixture.witness.canonicalLockIdentity,
            sources: [.canonicalLock(lockRelativeName: ".transaction-lock")],
            proof: UpdateActiveOperationProof(
                currentInstance: proof().currentInstance,
                checkedAt: proof().checkedAt,
                canonicalRecoveryTransactionID: transactionID,
                canonicalRecoveryLockIdentity: fixture.witness.canonicalLockIdentity
            )
        )
        let before = try Data(contentsOf: fixture.root.appendingPathComponent(
            ".update-finalization.json"
        ))

        XCTAssertThrowsError(try fixture.store.promoteCanonicalWitness(
            expected: witness,
            canonicalRecord: incomplete,
            validateReady: { true }
        ))
        XCTAssertEqual(
            try Data(contentsOf: fixture.root.appendingPathComponent(
                ".update-finalization.json"
            )),
            before
        )
    }

    func testCanonicalWitnessPromotionIsOneExactJournalCAS() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let lock = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        let transactionID = UUID()
        let identity = try filesystemIdentity(at: lock)
        let witness = UpdateCanonicalRecoveryWitness(
            id: transactionID,
            canonicalTransactionID: transactionID,
            canonicalLockIdentity: identity
        )
        let writes = LockedCounter()
        let store = try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: { true },
            observe: { event in
                if event == .journalFileSynced { writes.increment() }
            }
        )
        _ = try store.ensureCanonicalWitness(witness)
        let proof = UpdateActiveOperationProof(
            currentInstance: self.proof().currentInstance,
            checkedAt: self.proof().checkedAt,
            canonicalRecoveryTransactionID: transactionID,
            canonicalRecoveryLockIdentity: identity
        )
        let canonicalRecord = semanticRecord(
            kind: .retiredLock,
            parent: .updatesRoot,
            relativeName: ".transaction-lock",
            identity: identity,
            sources: [.canonicalLock(lockRelativeName: ".transaction-lock")],
            proof: proof
        )
        let beforePromotionWrites = writes.value

        let promoted = try store.promoteCanonicalWitness(
            expected: witness,
            canonicalRecord: canonicalRecord,
            validateReady: { true }
        )

        XCTAssertEqual(promoted, canonicalRecord)
        XCTAssertEqual(writes.value, beforePromotionWrites + 1)
        XCTAssertTrue(try store.canonicalWitnesses().isEmpty)
        XCTAssertEqual(try store.records(), [canonicalRecord])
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

    private func makeCanonicalWitnessFixture() throws -> CanonicalWitnessFixture {
        let root = try temporaryDirectory()
        _ = try UpdateArtifactStore(root: root)
        let lock = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        let transactionID = UUID()
        let witness = UpdateCanonicalRecoveryWitness(
            id: transactionID,
            canonicalTransactionID: transactionID,
            canonicalLockIdentity: try filesystemIdentity(at: lock)
        )
        return CanonicalWitnessFixture(
            root: root,
            store: try UpdatePersistentFinalizationStore(root: root, validateGate: { true }),
            witness: witness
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
        let interruptedNames = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertTrue(interruptedNames.contains(".transaction-candidates.capture.json"))
        XCTAssertEqual(
            interruptedNames.filter {
                $0.hasPrefix(".transaction-candidates.quarantine-")
            }.count,
            1
        )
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
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains {
            $0 == ".transaction-candidates.capture.json"
                || $0.hasPrefix(".transaction-candidates.capture.tmp-")
                || $0.hasPrefix(".transaction-candidates.tmp-")
                || $0.hasPrefix(".transaction-candidates.quarantine-")
        })
    }

    func testStartupRecoversCandidateCaptureAfterQuarantineCleanupCrash() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try UpdateArtifactStore(root: root)
        let current = UpdateProcessIdentity(pid: 824, startSeconds: 67, startMicroseconds: 68)
        let fault = CandidateCaptureCleanupCrash()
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
            now: Date(timeIntervalSince1970: 1_700_200_006)
        )

        XCTAssertEqual(interrupted.disposition, .skippedAmbiguous)
        let interruptedNames = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertTrue(interruptedNames.contains(".transaction-candidates.capture.json"))
        XCTAssertTrue(interruptedNames.contains(".transaction-candidates.json"))
        XCTAssertFalse(interruptedNames.contains {
            $0.hasPrefix(".transaction-candidates.tmp-")
                || $0.hasPrefix(".transaction-candidates.quarantine-")
        })

        let retry = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [:])
        )
        let report = try await retry.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_200_007)
        )

        XCTAssertEqual(report.disposition, .recovered)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains {
            $0 == ".transaction-candidates.capture.json"
                || $0.hasPrefix(".transaction-candidates.capture.tmp-")
                || $0.hasPrefix(".transaction-candidates.tmp-")
                || $0.hasPrefix(".transaction-candidates.quarantine-")
        })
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

    func testFinalizerRejectsTopLevelMountedFilesystemBeforeEnumeration() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let name = ".transaction-candidate-\(UUID().uuidString)"
        let target = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        let volume = try MountedSparseImageFixture.attach(at: target)
        defer {
            do { try volume.detachAndRemove() }
            catch { XCTFail("mounted fixture cleanup failed: \(error)") }
        }
        let sentinel = target.appendingPathComponent("sentinel")
        let sentinelData = Data("mounted-volume-sentinel".utf8)
        try sentinelData.write(to: sentinel)
        let store = try UpdatePersistentFinalizationStore(root: root, validateGate: { true })
        let record = try store.prepare(
            kind: .ownedCandidate,
            parent: .updatesRoot,
            relativeName: name,
            identity: try filesystemIdentity(at: target),
            source: .candidateJournalOwned(recordKey: name),
            proof: proof()
        )
        let journalURL = root.appendingPathComponent(".update-finalization.json")
        let journalBefore = try Data(contentsOf: journalURL)

        XCTAssertThrowsError(try store.finalize(recordID: record.id))

        let sentinelExists = FileManager.default.fileExists(atPath: sentinel.path)
        XCTAssertTrue(sentinelExists)
        if sentinelExists {
            XCTAssertEqual(try Data(contentsOf: sentinel), sentinelData)
        }
        XCTAssertEqual(try Data(contentsOf: journalURL), journalBefore)
        XCTAssertEqual(try store.records(), [record])
    }

    func testFinalizerRejectsNestedMountedFilesystemBeforeEnumeration() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try UpdateArtifactStore(root: root)
        let name = ".transaction-candidate-\(UUID().uuidString)"
        let target = root.appendingPathComponent(name, isDirectory: true)
        let mountedChild = target.appendingPathComponent("mounted", isDirectory: true)
        try FileManager.default.createDirectory(
            at: mountedChild,
            withIntermediateDirectories: true
        )
        let volume = try MountedSparseImageFixture.attach(at: mountedChild)
        defer {
            do { try volume.detachAndRemove() }
            catch { XCTFail("mounted fixture cleanup failed: \(error)") }
        }
        let sentinel = mountedChild.appendingPathComponent("sentinel")
        let sentinelData = Data("nested-mounted-volume-sentinel".utf8)
        try sentinelData.write(to: sentinel)
        let store = try UpdatePersistentFinalizationStore(root: root, validateGate: { true })
        let record = try store.prepare(
            kind: .ownedCandidate,
            parent: .updatesRoot,
            relativeName: name,
            identity: try filesystemIdentity(at: target),
            source: .candidateJournalOwned(recordKey: name),
            proof: proof()
        )
        let journalURL = root.appendingPathComponent(".update-finalization.json")
        let journalBefore = try Data(contentsOf: journalURL)

        XCTAssertThrowsError(try store.finalize(recordID: record.id))

        let sentinelExists = FileManager.default.fileExists(atPath: sentinel.path)
        XCTAssertTrue(sentinelExists)
        if sentinelExists {
            XCTAssertEqual(try Data(contentsOf: sentinel), sentinelData)
        }
        XCTAssertEqual(try Data(contentsOf: journalURL), journalBefore)
        XCTAssertEqual(try store.records(), [record])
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

    private func recoveryProof(
        for witness: UpdateCanonicalRecoveryWitness
    ) -> UpdateActiveOperationProof {
        let base = proof()
        return UpdateActiveOperationProof(
            currentInstance: base.currentInstance,
            checkedAt: base.checkedAt,
            completedInstallTransactionID: witness.completedInstall?.transactionID,
            completedInstallTargetVersion: witness.completedInstall?.targetVersion,
            completedInstallHandoffToken: witness.completedInstall?.handoffToken,
            completedInstallCurrentArtifactRecord: witness.completedInstall?
                .currentArtifactRecord,
            canonicalRecoveryTransactionID: witness.canonicalTransactionID,
            canonicalRecoveryLockIdentity: witness.canonicalLockIdentity
        )
    }

    private func matchingWitnessArtifactRecord(
        witness: UpdateCanonicalRecoveryWitness,
        device: UInt64,
        inode: UInt64,
        proof suppliedProof: UpdateActiveOperationProof? = nil
    ) -> UpdateFinalizationRecord {
        semanticRecord(
            kind: .artifactQuarantine,
            parent: .trash,
            relativeName: UUID().uuidString,
            identity: UpdateFilesystemIdentity(device: device, inode: inode),
            sources: [.manifestQuarantine(
                lockRelativeName: ".transaction-lock",
                recordKey: UUID().uuidString
            )],
            proof: suppliedProof ?? recoveryProof(for: witness)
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

    private func assertMissingRetiredOutcomeResumes(
        _ state: UpdateFinalizationState,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try await makeTwoGenerationRetiredFixture(root: root)
        let canonical = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        let manifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: canonical.appendingPathComponent("manifest.json"))
        )
        let retiredRecord = try XCTUnwrap(manifest.retiredLockRecords.first(where: {
            $0.relativeName == fixture.firstRetired.lastPathComponent
        }), file: file, line: line)
        let witness = UpdateCanonicalRecoveryWitness(
            id: manifest.transactionID,
            canonicalTransactionID: manifest.transactionID,
            canonicalLockIdentity: try filesystemIdentity(at: canonical)
        )
        let artifactRecord = try XCTUnwrap(manifest.quarantineRecords.first, file: file, line: line)
        let sources = try expectedRecoverySources(
            .retiredLock,
            artifactRecord: artifactRecord,
            retiredRecord: retiredRecord,
            retiredURLs: [fixture.firstRetired, fixture.secondRetired]
        )
        let outcome = semanticRecord(
            kind: .retiredLock,
            parent: .updatesRoot,
            relativeName: retiredRecord.relativeName,
            identity: UpdateFilesystemIdentity(
                device: retiredRecord.device,
                inode: retiredRecord.inode
            ),
            sources: sources,
            proof: recoveryProof(for: witness),
            state: state
        )
        try JSONEncoder().encode(UpdateFinalizationJournal(
            records: [outcome], witnesses: [witness]
        )).write(to: root.appendingPathComponent(".update-finalization.json"))
        try FileManager.default.removeItem(at: fixture.firstRetired)

        let report = try await fixture.recovery.recoverAtStartup(
            currentVersion: "3.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(fixture.owner)),
            now: Date(timeIntervalSince1970: 1_700_000_162)
        )

        XCTAssertEqual(report.disposition, .recovered, "\(state)", file: file, line: line)
        XCTAssertFalse(FileManager.default.fileExists(atPath: canonical.path), file: file, line: line)
    }

    private func assertSecondPersistedOutcomePreflight(
        secondState: UpdateFinalizationState,
        wrongIdentity: Bool,
        missingHistoricalSource: Bool,
        targetFixture: PersistedOutcomeTargetFixture = .unchanged,
        expectedDisposition: UpdateStartupRecoveryDisposition,
        expectUnchanged: Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var mountedVolume: MountedSparseImageFixture?
        defer {
            if let mountedVolume {
                do { try mountedVolume.detachAndRemove() }
                catch { XCTFail("mounted fixture cleanup failed: \(error)", file: file, line: line) }
            }
        }
        let staleOwner = UpdateProcessIdentity(pid: 884, startSeconds: 179, startMicroseconds: 180)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: staleOwner,
            identityChecker: RecoveryProcessChecker(statuses: [staleOwner.pid: .live(staleOwner)])
        )
        guard case .new(let lease) = try await coordinator.acquire(
            version: "2.0.0",
            sha: "abc"
        ) else { return XCTFail("expected lease", file: file, line: line) }
        let store = try UpdateArtifactStore(root: root)
        let first = try store.allocate(transactionID: await lease.transactionID)
        let second = try store.allocate(transactionID: UUID())
        try Data("first".utf8).write(to: first.appendingPathComponent("payload"))
        try Data("second".utf8).write(to: second.appendingPathComponent("payload"))
        let records = try await lease.registerOwnedArtifacts([first, second], using: store)
        try await lease.finish()
        _ = try store.quarantineOwnedArtifacts(records)
        let canonical = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        let manifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: canonical.appendingPathComponent("manifest.json"))
        )
        let witness = UpdateCanonicalRecoveryWitness(
            id: manifest.transactionID,
            canonicalTransactionID: manifest.transactionID,
            canonicalLockIdentity: try filesystemIdentity(at: canonical)
        )
        func outcome(
            _ sourceRecord: UpdateArtifactQuarantineRecord,
            identity: UpdateFilesystemIdentity,
            sources: [UpdateFinalizationSource],
            state: UpdateFinalizationState
        ) -> UpdateFinalizationRecord {
            semanticRecord(
                kind: .artifactQuarantine,
                parent: .trash,
                relativeName: sourceRecord.quarantineRelativeName,
                identity: identity,
                sources: sources,
                proof: recoveryProof(for: witness),
                state: state
            )
        }
        let firstSource = UpdateFinalizationSource.manifestQuarantine(
            lockRelativeName: ".transaction-lock",
            recordKey: records[0].originalRelativeName
        )
        let secondSource = UpdateFinalizationSource.manifestQuarantine(
            lockRelativeName: ".transaction-lock",
            recordKey: records[1].originalRelativeName
        )
        var secondSources = [secondSource]
        if missingHistoricalSource {
            secondSources.append(.manifestQuarantine(
                lockRelativeName: ".transaction-candidate-\(UUID().uuidString)",
                recordKey: records[1].originalRelativeName
            ))
        }
        let firstOutcome = outcome(
            records[0],
            identity: UpdateFilesystemIdentity(device: records[0].device, inode: records[0].inode),
            sources: [firstSource],
            state: .prepared
        )
        let secondIdentity = UpdateFilesystemIdentity(
            device: records[1].device,
            inode: wrongIdentity ? records[1].inode + 1 : records[1].inode
        )
        let secondOutcome = outcome(
            records[1],
            identity: secondIdentity,
            sources: secondSources,
            state: secondState
        )
        let secondTarget = root.appendingPathComponent(
            ".Trash/\(records[1].quarantineRelativeName)", isDirectory: true
        )
        var mountedSentinel: (url: URL, data: Data)?
        switch targetFixture {
        case .unchanged:
            if secondState == .deleted {
                try FileManager.default.removeItem(at: secondTarget)
            }
        case .replaced:
            try FileManager.default.removeItem(at: secondTarget)
            try FileManager.default.createDirectory(
                at: secondTarget,
                withIntermediateDirectories: false
            )
            try Data("replacement".utf8).write(
                to: secondTarget.appendingPathComponent("payload")
            )
        case .missing:
            try FileManager.default.removeItem(at: secondTarget)
        case .nestedMount:
            let mountedChild = secondTarget.appendingPathComponent("mounted", isDirectory: true)
            try FileManager.default.createDirectory(
                at: mountedChild,
                withIntermediateDirectories: false
            )
            mountedVolume = try MountedSparseImageFixture.attach(at: mountedChild)
            let sentinel = mountedChild.appendingPathComponent("sentinel")
            let sentinelData = Data("persisted-recovery-mounted-sentinel".utf8)
            try sentinelData.write(to: sentinel)
            mountedSentinel = (sentinel, sentinelData)
        }
        try JSONEncoder().encode(UpdateFinalizationJournal(
            records: [firstOutcome, secondOutcome], witnesses: [witness]
        )).write(to: root.appendingPathComponent(".update-finalization.json"))
        let current = UpdateProcessIdentity(pid: 885, startSeconds: 181, startMicroseconds: 182)
        let recovery = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [staleOwner.pid: .absent])
        )
        let before = try exactTreeSnapshot(root)

        let report = try await recovery.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_163)
        )

        XCTAssertEqual(report.disposition, expectedDisposition, file: file, line: line)
        if let mountedSentinel {
            XCTAssertEqual(
                try Data(contentsOf: mountedSentinel.url),
                mountedSentinel.data,
                file: file,
                line: line
            )
        }
        if expectUnchanged {
            XCTAssertEqual(try exactTreeSnapshot(root), before, file: file, line: line)
        } else {
            XCTAssertFalse(FileManager.default.fileExists(atPath: canonical.path), file: file, line: line)
        }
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

    private func assertNormalWitnessStartupRecovery(
        name: String,
        phase: UpdateTransactionPhase,
        version: String,
        ownerStatus: (UpdateProcessIdentity) -> UpdateProcessStatus,
        mutateManifest: (inout UpdateTransactionManifest) -> Void,
        includeWitness: Bool = true,
        expectedDisposition: UpdateStartupRecoveryDisposition,
        expectUnchangedTree: Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = UpdateProcessIdentity(pid: 880, startSeconds: 171, startMicroseconds: 172)
        let fixture = try await makeTransaction(
            root: root,
            owner: owner,
            phase: phase,
            version: version
        )
        let canonical = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        let manifestURL = canonical.appendingPathComponent("manifest.json")
        var manifest = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: manifestURL)
        )
        mutateManifest(&manifest)
        try JSONEncoder().encode(manifest).write(to: manifestURL, options: .atomic)
        let sourceRecord = try XCTUnwrap(manifest.quarantineRecords.first, file: file, line: line)
        _ = try fixture.store.quarantineOwnedArtifacts([sourceRecord])
        let witness = UpdateCanonicalRecoveryWitness(
            id: manifest.transactionID,
            canonicalTransactionID: manifest.transactionID,
            canonicalLockIdentity: try filesystemIdentity(at: canonical)
        )
        let quarantine = root.appendingPathComponent(
            ".Trash/\(sourceRecord.quarantineRelativeName)", isDirectory: true
        )
        let prepared = semanticRecord(
            kind: .artifactQuarantine,
            parent: .trash,
            relativeName: sourceRecord.quarantineRelativeName,
            identity: try filesystemIdentity(at: quarantine),
            sources: [.manifestQuarantine(
                lockRelativeName: ".transaction-lock",
                recordKey: sourceRecord.originalRelativeName
            )],
            proof: includeWitness ? recoveryProof(for: witness) : proof()
        )
        try JSONEncoder().encode(UpdateFinalizationJournal(
            records: [prepared], witnesses: includeWitness ? [witness] : []
        )).write(to: root.appendingPathComponent(".update-finalization.json"))
        let current = UpdateProcessIdentity(pid: 881, startSeconds: 173, startMicroseconds: 174)
        let coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: current,
            identityChecker: RecoveryProcessChecker(statuses: [owner.pid: ownerStatus(owner)])
        )
        let before = try exactTreeSnapshot(root)

        let report = try await coordinator.recoverAtStartup(
            currentVersion: "2.0.0",
            artifactStore: fixture.store,
            instanceChecker: RecoveryInstanceChecker(status: .exactlyCurrent(current)),
            now: Date(timeIntervalSince1970: 1_700_000_159)
        )
        XCTAssertEqual(report.disposition, expectedDisposition, name, file: file, line: line)
        if expectUnchangedTree {
            XCTAssertEqual(try exactTreeSnapshot(root), before, name, file: file, line: line)
        } else {
            XCTAssertFalse(FileManager.default.fileExists(atPath: quarantine.path), name, file: file, line: line)
            XCTAssertFalse(FileManager.default.fileExists(atPath: canonical.path), name, file: file, line: line)
        }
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

    private func assertRecoveryRootReplacementUnchanged(
        _ replacement: RecoveryRootSourceCASReplacement,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        XCTAssertTrue(replacement.didReplace, file: file, line: line)
        let snapshots = try XCTUnwrap(replacement.snapshots, file: file, line: line)
        XCTAssertEqual(
            try exactTreeSnapshot(replacement.displacedRoot),
            snapshots.displaced,
            file: file,
            line: line
        )
        XCTAssertEqual(
            try exactTreeSnapshot(replacement.root),
            snapshots.current,
            file: file,
            line: line
        )
    }

    private func seedV2FixedAndSuccessor<Payload: Codable & Equatable>(
        fixedURL: URL,
        payload: Payload
    ) throws -> (fixed: Data, successor: Data) {
        let fixedEnvelope = UpdateJournalEnvelopeV2(
            schemaVersion: 2,
            lineageID: UUID(),
            commitID: UUID(),
            generation: 1,
            predecessor: .missing,
            payload: payload
        )
        let fixed = try JSONEncoder().encode(fixedEnvelope)
        try fixed.write(to: fixedURL)
        var info = stat()
        guard fixedURL.path.withCString({ Darwin.lstat($0, &info) }) == 0 else {
            throw POSIXError(.EIO)
        }
        let authority = UpdateJournalProtocolV2.authority(
            for: fixedEnvelope,
            fileIdentity: UpdateJournalDiskIdentity(info),
            data: fixed
        )
        let successor = try UpdateJournalProtocolV2.makeEnvelope(
            payload: payload,
            replacing: authority
        )
        return (fixed, try JSONEncoder().encode(successor))
    }

    private func seedNearMaximumV2Fixed<Payload: Codable & Equatable>(
        fixedURL: URL,
        payload: Payload
    ) throws -> Data {
        var predecessorInfo = stat()
        guard fixedURL.deletingLastPathComponent().path.withCString({
            Darwin.lstat($0, &predecessorInfo)
        }) == 0 else {
            throw POSIXError(.EIO)
        }
        let lineageID = UUID()
        let fixedEnvelope = UpdateJournalEnvelopeV2(
            schemaVersion: 2,
            lineageID: lineageID,
            commitID: UUID(),
            generation: UInt64.max - 1,
            predecessor: .v2Fixed(
                lineageID: lineageID,
                commitID: UUID(),
                generation: UInt64.max - 2,
                fileIdentity: UpdateJournalDiskIdentity(predecessorInfo),
                contentSHA256: String(repeating: "a", count: 64)
            ),
            payload: payload
        )
        let fixed = try JSONEncoder().encode(fixedEnvelope)
        _ = try UpdateJournalProtocolV2.decodeEnvelope(
            Payload.self,
            from: fixed,
            validatePayloadSchema: { _ in }
        )
        try fixed.write(to: fixedURL)
        return fixed
    }

    private func installInvalidTemporary(
        _ invalidCase: InvalidTemporaryJournalCase,
        validSuccessor: Data,
        at temporaryURL: URL
    ) throws {
        switch invalidCase {
        case .malformedRegular:
            try Data("not-json".utf8).write(to: temporaryURL)
        case .symlink:
            let target = temporaryURL.deletingLastPathComponent().appendingPathComponent(
                ".invalid-journal-target-\(UUID().uuidString)"
            )
            try validSuccessor.write(to: target)
            try FileManager.default.createSymbolicLink(
                at: temporaryURL,
                withDestinationURL: target
            )
        case .directory:
            try FileManager.default.createDirectory(
                at: temporaryURL,
                withIntermediateDirectories: false
            )
        case .wrongIdentity, .wrongDigest, .wrongGeneration, .foreignLineage:
            guard var object = try JSONSerialization.jsonObject(with: validSuccessor)
                    as? [String: Any],
                  var predecessor = object["predecessor"] as? [String: Any] else {
                throw RecoveryFixtureError.unexpectedAcquisition
            }
            switch invalidCase {
            case .wrongIdentity:
                guard var identity = predecessor["fileIdentity"]
                        as? [String: Any] else {
                    throw RecoveryFixtureError.unexpectedAcquisition
                }
                identity["inode"] = NSNumber(value: UInt64.max - 1)
                predecessor["fileIdentity"] = identity
            case .wrongDigest:
                predecessor["contentSHA256"] = String(repeating: "a", count: 64)
            case .wrongGeneration:
                object["generation"] = NSNumber(value: UInt64(3))
            case .foreignLineage:
                let foreign = UUID().uuidString
                object["lineageID"] = foreign
                predecessor["lineageID"] = foreign
            case .malformedRegular, .symlink, .directory:
                break
            }
            object["predecessor"] = predecessor
            try JSONSerialization.data(
                withJSONObject: object,
                options: [.sortedKeys]
            ).write(to: temporaryURL)
        }
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-update-recovery-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url.resolvingSymlinksInPath().standardizedFileURL
    }
}

final class UpdateBootstrapRootRecoveryTests: XCTestCase {
    func testLivePersistentIdentityIsAvailableForLocalDirectory() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let descriptor = root.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        defer { _ = Darwin.close(descriptor) }

        let provider = LiveUpdatePersistentFilesystemIdentityProvider()
        let identity = try XCTUnwrap(provider.identity(for: descriptor))

        XCTAssertEqual(identity.volumeUUID.count, 32)
        XCTAssertNotEqual(identity.fileID, 0)
        XCTAssertFalse(try XCTUnwrap(provider.bootSessionID()).isEmpty)
    }

    func testLegacyCompletedInstallingTransactionIsIsolatedWithoutDeletion() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let current = UpdateProcessIdentity(
            pid: 900,
            startSeconds: 100,
            startMicroseconds: 200
        )
        let oldOwner = UpdateProcessIdentity(
            pid: 901,
            startSeconds: 101,
            startMicroseconds: 201
        )
        try writeManifest(
            root: root,
            phase: .installing,
            targetVersion: "1.0.33",
            owner: oldOwner
        )

        let disposition = UpdateBootstrapRootRecovery.prepare(
            root: root,
            currentVersion: "1.0.35",
            currentIdentity: current,
            identityChecker: BootstrapProcessChecker(
                statuses: [oldOwner.pid: .absent]
            ),
            instanceChecker: BootstrapInstanceChecker(identity: current),
            persistentIdentityProvider: BootstrapPersistentIdentityProvider(
                bootSessionID: "boot-current",
                identity: .init(volumeUUID: "volume-a", fileID: 111)
            ),
            currentAppIsTrusted: { true }
        )

        guard case .isolated(let recoveryURL) = disposition else {
            return XCTFail("expected legacy update root isolation")
        }
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: recoveryURL
                .appendingPathComponent(".transaction-lock/manifest.json")
                .path
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".transaction-lock").path
        ))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".root-session.json").path
        ))
    }

    func testMarkerlessCandidateJournalIsAdoptedForSemanticRecovery() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let current = UpdateProcessIdentity(
            pid: 905,
            startSeconds: 105,
            startMicroseconds: 205
        )
        let journal = root.appendingPathComponent(".transaction-candidates.json")
        let journalData = Data(#"{"records":[],"lockRetirementRecords":[]}"#.utf8)
        try journalData.write(to: journal)

        let disposition = UpdateBootstrapRootRecovery.prepare(
            root: root,
            currentVersion: "1.0.35",
            currentIdentity: current,
            identityChecker: BootstrapProcessChecker(statuses: [:]),
            instanceChecker: BootstrapInstanceChecker(identity: current),
            persistentIdentityProvider: BootstrapPersistentIdentityProvider(
                bootSessionID: "boot-current",
                identity: .init(volumeUUID: "volume-a", fileID: 112)
            ),
            currentAppIsTrusted: { true }
        )

        XCTAssertEqual(disposition, .ready)
        XCTAssertEqual(try Data(contentsOf: journal), journalData)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".root-session.json").path
        ))
        XCTAssertTrue(recoveryRoots(nextTo: root).isEmpty)
    }

    func testMarkerlessNonInstallingTransactionWithDeadOwnerIsAdopted() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let current = UpdateProcessIdentity(
            pid: 906,
            startSeconds: 106,
            startMicroseconds: 206
        )
        let oldOwner = UpdateProcessIdentity(
            pid: 907,
            startSeconds: 107,
            startMicroseconds: 207
        )
        try writeManifest(
            root: root,
            phase: .ready,
            targetVersion: "1.0.36",
            owner: oldOwner
        )

        let disposition = UpdateBootstrapRootRecovery.prepare(
            root: root,
            currentVersion: "1.0.35",
            currentIdentity: current,
            identityChecker: BootstrapProcessChecker(
                statuses: [oldOwner.pid: .absent]
            ),
            instanceChecker: BootstrapInstanceChecker(identity: current),
            persistentIdentityProvider: BootstrapPersistentIdentityProvider(
                bootSessionID: "boot-current",
                identity: .init(volumeUUID: "volume-a", fileID: 113)
            ),
            currentAppIsTrusted: { true }
        )

        XCTAssertEqual(disposition, .ready)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".transaction-lock/manifest.json").path
        ))
        XCTAssertTrue(recoveryRoots(nextTo: root).isEmpty)
    }

    func testMarkerlessNonInstallingTransactionWithLiveOwnerStaysBlocked() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let current = UpdateProcessIdentity(
            pid: 908,
            startSeconds: 108,
            startMicroseconds: 208
        )
        let owner = UpdateProcessIdentity(
            pid: 909,
            startSeconds: 109,
            startMicroseconds: 209
        )
        try writeManifest(
            root: root,
            phase: .downloading,
            targetVersion: "1.0.36",
            owner: owner
        )

        let disposition = UpdateBootstrapRootRecovery.prepare(
            root: root,
            currentVersion: "1.0.35",
            currentIdentity: current,
            identityChecker: BootstrapProcessChecker(
                statuses: [owner.pid: .live(owner)]
            ),
            instanceChecker: BootstrapInstanceChecker(identity: current),
            persistentIdentityProvider: BootstrapPersistentIdentityProvider(
                bootSessionID: "boot-current",
                identity: .init(volumeUUID: "volume-a", fileID: 114)
            ),
            currentAppIsTrusted: { true }
        )

        XCTAssertEqual(disposition, .blocked)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".root-session.json").path
        ))
        XCTAssertTrue(recoveryRoots(nextTo: root).isEmpty)
    }

    func testMarkerlessMalformedManifestStaysBlocked() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let current = UpdateProcessIdentity(
            pid: 919,
            startSeconds: 119,
            startMicroseconds: 219
        )
        let lock = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        try FileManager.default.createDirectory(
            at: lock,
            withIntermediateDirectories: false
        )
        try Data("not-json".utf8).write(
            to: lock.appendingPathComponent("manifest.json")
        )

        let disposition = UpdateBootstrapRootRecovery.prepare(
            root: root,
            currentVersion: "1.0.35",
            currentIdentity: current,
            identityChecker: BootstrapProcessChecker(statuses: [:]),
            instanceChecker: BootstrapInstanceChecker(identity: current),
            persistentIdentityProvider: BootstrapPersistentIdentityProvider(
                bootSessionID: "boot-current",
                identity: .init(volumeUUID: "volume-a", fileID: 115)
            ),
            currentAppIsTrusted: { true }
        )

        XCTAssertEqual(disposition, .blocked)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".root-session.json").path
        ))
        XCTAssertTrue(recoveryRoots(nextTo: root).isEmpty)
    }

    func testCrossBootTransactionWithUnchangedRuntimeIdentityIsPreserved() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let current = UpdateProcessIdentity(
            pid: 910,
            startSeconds: 110,
            startMicroseconds: 210
        )
        let persistentIdentity = UpdatePersistentFilesystemIdentity(
            volumeUUID: "volume-a",
            fileID: 222
        )
        let first = UpdateBootstrapRootRecovery.prepare(
            root: root,
            currentVersion: "1.0.35",
            currentIdentity: current,
            identityChecker: BootstrapProcessChecker(statuses: [:]),
            instanceChecker: BootstrapInstanceChecker(identity: current),
            persistentIdentityProvider: BootstrapPersistentIdentityProvider(
                bootSessionID: "boot-a",
                identity: persistentIdentity
            ),
            currentAppIsTrusted: { true }
        )
        XCTAssertEqual(first, .ready)

        let oldOwner = UpdateProcessIdentity(
            pid: 911,
            startSeconds: 111,
            startMicroseconds: 211
        )
        try writeManifest(
            root: root,
            phase: .downloading,
            targetVersion: "1.0.36",
            owner: oldOwner
        )
        let second = UpdateBootstrapRootRecovery.prepare(
            root: root,
            currentVersion: "1.0.35",
            currentIdentity: current,
            identityChecker: BootstrapProcessChecker(
                statuses: [oldOwner.pid: .absent]
            ),
            instanceChecker: BootstrapInstanceChecker(identity: current),
            persistentIdentityProvider: BootstrapPersistentIdentityProvider(
                bootSessionID: "boot-b",
                identity: persistentIdentity
            ),
            currentAppIsTrusted: { true }
        )

        XCTAssertEqual(second, .ready)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".transaction-lock/manifest.json").path
        ))
        XCTAssertTrue(recoveryRoots(nextTo: root).isEmpty)
        let marker = try JSONDecoder().decode(
            UpdateRootSessionMarker.self,
            from: Data(contentsOf: root.appendingPathComponent(".root-session.json"))
        )
        XCTAssertEqual(marker.bootSessionID, "boot-b")
    }

    func testCrossBootTransactionWithChangedRuntimeIdentityIsIsolated() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let current = UpdateProcessIdentity(
            pid: 915,
            startSeconds: 115,
            startMicroseconds: 215
        )
        let persistentIdentity = UpdatePersistentFilesystemIdentity(
            volumeUUID: "volume-a",
            fileID: 223
        )
        XCTAssertEqual(
            UpdateBootstrapRootRecovery.prepare(
                root: root,
                currentVersion: "1.0.35",
                currentIdentity: current,
                identityChecker: BootstrapProcessChecker(statuses: [:]),
                instanceChecker: BootstrapInstanceChecker(identity: current),
                persistentIdentityProvider: BootstrapPersistentIdentityProvider(
                    bootSessionID: "boot-a",
                    identity: persistentIdentity
                ),
                currentAppIsTrusted: { true }
            ),
            .ready
        )
        let oldOwner = UpdateProcessIdentity(
            pid: 916,
            startSeconds: 116,
            startMicroseconds: 216
        )
        try writeManifest(
            root: root,
            phase: .downloading,
            targetVersion: "1.0.36",
            owner: oldOwner
        )
        try replaceRootPreservingContents(root)

        let second = UpdateBootstrapRootRecovery.prepare(
            root: root,
            currentVersion: "1.0.35",
            currentIdentity: current,
            identityChecker: BootstrapProcessChecker(
                statuses: [oldOwner.pid: .absent]
            ),
            instanceChecker: BootstrapInstanceChecker(identity: current),
            persistentIdentityProvider: BootstrapPersistentIdentityProvider(
                bootSessionID: "boot-b",
                identity: persistentIdentity
            ),
            currentAppIsTrusted: { true }
        )

        guard case .isolated(let recoveryURL) = second else {
            return XCTFail("expected changed-runtime update root isolation")
        }
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: recoveryURL
                .appendingPathComponent(".transaction-lock/manifest.json")
                .path
        ))
    }

    func testSameBootRuntimeIdentityChangeStaysBlocked() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let current = UpdateProcessIdentity(
            pid: 917,
            startSeconds: 117,
            startMicroseconds: 217
        )
        let persistentIdentity = UpdatePersistentFilesystemIdentity(
            volumeUUID: "volume-a",
            fileID: 224
        )
        XCTAssertEqual(
            UpdateBootstrapRootRecovery.prepare(
                root: root,
                currentVersion: "1.0.35",
                currentIdentity: current,
                identityChecker: BootstrapProcessChecker(statuses: [:]),
                instanceChecker: BootstrapInstanceChecker(identity: current),
                persistentIdentityProvider: BootstrapPersistentIdentityProvider(
                    bootSessionID: "boot-a",
                    identity: persistentIdentity
                ),
                currentAppIsTrusted: { true }
            ),
            .ready
        )
        let oldOwner = UpdateProcessIdentity(
            pid: 918,
            startSeconds: 118,
            startMicroseconds: 218
        )
        try writeManifest(
            root: root,
            phase: .downloading,
            targetVersion: "1.0.36",
            owner: oldOwner
        )
        try replaceRootPreservingContents(root)

        let disposition = UpdateBootstrapRootRecovery.prepare(
            root: root,
            currentVersion: "1.0.35",
            currentIdentity: current,
            identityChecker: BootstrapProcessChecker(
                statuses: [oldOwner.pid: .absent]
            ),
            instanceChecker: BootstrapInstanceChecker(identity: current),
            persistentIdentityProvider: BootstrapPersistentIdentityProvider(
                bootSessionID: "boot-a",
                identity: persistentIdentity
            ),
            currentAppIsTrusted: { true }
        )

        XCTAssertEqual(disposition, .blocked)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".transaction-lock/manifest.json").path
        ))
        XCTAssertTrue(recoveryRoots(nextTo: root).isEmpty)
    }

    func testPersistentIdentityMismatchStaysBlocked() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let current = UpdateProcessIdentity(
            pid: 920,
            startSeconds: 120,
            startMicroseconds: 220
        )
        let first = UpdateBootstrapRootRecovery.prepare(
            root: root,
            currentVersion: "1.0.35",
            currentIdentity: current,
            identityChecker: BootstrapProcessChecker(statuses: [:]),
            instanceChecker: BootstrapInstanceChecker(identity: current),
            persistentIdentityProvider: BootstrapPersistentIdentityProvider(
                bootSessionID: "boot-a",
                identity: .init(volumeUUID: "volume-a", fileID: 333)
            ),
            currentAppIsTrusted: { true }
        )
        XCTAssertEqual(first, .ready)
        try writeManifest(
            root: root,
            phase: .downloading,
            targetVersion: "1.0.36",
            owner: .init(
                pid: 921,
                startSeconds: 121,
                startMicroseconds: 221
            )
        )

        let second = UpdateBootstrapRootRecovery.prepare(
            root: root,
            currentVersion: "1.0.35",
            currentIdentity: current,
            identityChecker: BootstrapProcessChecker(statuses: [921: .absent]),
            instanceChecker: BootstrapInstanceChecker(identity: current),
            persistentIdentityProvider: BootstrapPersistentIdentityProvider(
                bootSessionID: "boot-b",
                identity: .init(volumeUUID: "volume-b", fileID: 444)
            ),
            currentAppIsTrusted: { true }
        )

        XCTAssertEqual(second, .blocked)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".transaction-lock").path
        ))
        XCTAssertTrue(recoveryRoots(nextTo: root).isEmpty)
    }

    func testLiveHelperPreventsLegacyIsolation() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let current = UpdateProcessIdentity(
            pid: 930,
            startSeconds: 130,
            startMicroseconds: 230
        )
        let helper = UpdateProcessIdentity(
            pid: 931,
            startSeconds: 131,
            startMicroseconds: 231
        )
        try writeManifest(
            root: root,
            phase: .installing,
            targetVersion: "1.0.33",
            owner: helper
        )

        let disposition = UpdateBootstrapRootRecovery.prepare(
            root: root,
            currentVersion: "1.0.35",
            currentIdentity: current,
            identityChecker: BootstrapProcessChecker(
                statuses: [helper.pid: .live(helper)]
            ),
            instanceChecker: BootstrapInstanceChecker(identity: current),
            persistentIdentityProvider: BootstrapPersistentIdentityProvider(
                bootSessionID: "boot-current",
                identity: .init(volumeUUID: "volume-a", fileID: 555)
            ),
            currentAppIsTrusted: { true }
        )

        XCTAssertEqual(disposition, .blocked)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".transaction-lock").path
        ))
        XCTAssertTrue(recoveryRoots(nextTo: root).isEmpty)
    }

    func testCrashAfterIsolationConvergesOnNextLaunchWithoutDeletingBackup() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let current = UpdateProcessIdentity(
            pid: 935,
            startSeconds: 135,
            startMicroseconds: 235
        )
        let persistentIdentity = UpdatePersistentFilesystemIdentity(
            volumeUUID: "volume-a",
            fileID: 777
        )
        XCTAssertEqual(
            UpdateBootstrapRootRecovery.prepare(
                root: root,
                currentVersion: "1.0.35",
                currentIdentity: current,
                identityChecker: BootstrapProcessChecker(statuses: [:]),
                instanceChecker: BootstrapInstanceChecker(identity: current),
                persistentIdentityProvider: BootstrapPersistentIdentityProvider(
                    bootSessionID: "boot-a",
                    identity: persistentIdentity
                ),
                currentAppIsTrusted: { true }
            ),
            .ready
        )
        let oldOwner = UpdateProcessIdentity(
            pid: 936,
            startSeconds: 136,
            startMicroseconds: 236
        )
        try writeManifest(
            root: root,
            phase: .downloading,
            targetVersion: "1.0.36",
            owner: oldOwner
        )
        try replaceRootPreservingContents(root)

        let interrupted = UpdateBootstrapRootRecovery.prepare(
            root: root,
            currentVersion: "1.0.35",
            currentIdentity: current,
            identityChecker: BootstrapProcessChecker(
                statuses: [oldOwner.pid: .absent]
            ),
            instanceChecker: BootstrapInstanceChecker(identity: current),
            persistentIdentityProvider: BootstrapPersistentIdentityProvider(
                bootSessionID: "boot-b",
                identity: persistentIdentity
            ),
            currentAppIsTrusted: { true },
            observe: { event in
                if case .afterIsolationBeforeFreshRootCreation = event {
                    throw BootstrapInjectedFailure()
                }
            }
        )

        XCTAssertEqual(interrupted, .blocked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        let backups = recoveryRoots(nextTo: root)
        XCTAssertEqual(backups.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: backups[0]
                .appendingPathComponent(".transaction-lock/manifest.json")
                .path
        ))

        let retry = UpdateBootstrapRootRecovery.prepare(
            root: root,
            currentVersion: "1.0.35",
            currentIdentity: current,
            identityChecker: BootstrapProcessChecker(statuses: [:]),
            instanceChecker: BootstrapInstanceChecker(identity: current),
            persistentIdentityProvider: BootstrapPersistentIdentityProvider(
                bootSessionID: "boot-b",
                identity: persistentIdentity
            ),
            currentAppIsTrusted: { true }
        )

        XCTAssertEqual(retry, .ready)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".root-session.json").path
        ))
        XCTAssertEqual(recoveryRoots(nextTo: root), backups)
    }

    func testSymlinkRootIsRejectedWithoutTouchingTarget() throws {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "nusto-update-bootstrap-symlink-\(UUID())",
                isDirectory: true
            )
        let outside = parent.appendingPathComponent("Outside", isDirectory: true)
        let root = parent.appendingPathComponent("Updates", isDirectory: true)
        try FileManager.default.createDirectory(
            at: outside,
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            at: root,
            withDestinationURL: outside
        )
        defer { try? FileManager.default.removeItem(at: parent) }
        let sentinel = outside.appendingPathComponent("sentinel")
        try Data("keep".utf8).write(to: sentinel)
        let current = UpdateProcessIdentity(
            pid: 940,
            startSeconds: 140,
            startMicroseconds: 240
        )

        let disposition = UpdateBootstrapRootRecovery.prepare(
            root: root,
            currentVersion: "1.0.35",
            currentIdentity: current,
            identityChecker: BootstrapProcessChecker(statuses: [:]),
            instanceChecker: BootstrapInstanceChecker(identity: current),
            persistentIdentityProvider: BootstrapPersistentIdentityProvider(
                bootSessionID: "boot-current",
                identity: .init(volumeUUID: "volume-a", fileID: 666)
            ),
            currentAppIsTrusted: { true }
        )

        XCTAssertEqual(disposition, .blocked)
        XCTAssertEqual(try Data(contentsOf: sentinel), Data("keep".utf8))
        XCTAssertTrue(recoveryRoots(nextTo: root).isEmpty)
    }

    private func makeRoot() throws -> URL {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "nusto-update-bootstrap-\(UUID())",
                isDirectory: true
            )
        let root = parent.appendingPathComponent("Updates", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        return root.resolvingSymlinksInPath().standardizedFileURL
    }

    private func replaceRootPreservingContents(_ root: URL) throws {
        let previous = root.deletingLastPathComponent()
            .appendingPathComponent("previous-\(UUID())", isDirectory: true)
        try FileManager.default.moveItem(at: root, to: previous)
        try FileManager.default.copyItem(at: previous, to: root)
        try FileManager.default.removeItem(at: previous)
    }

    private func writeManifest(
        root: URL,
        phase: UpdateTransactionPhase,
        targetVersion: String,
        owner: UpdateProcessIdentity
    ) throws {
        let transactionID = UUID()
        let transactionRoot = root.appendingPathComponent(
            transactionID.uuidString,
            isDirectory: true
        )
        let lock = root.appendingPathComponent(
            ".transaction-lock",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: lock,
            withIntermediateDirectories: false
        )
        let manifest = UpdateTransactionManifest(
            transactionID: transactionID,
            owner: owner,
            targetVersion: targetVersion,
            expectedSHA256: "abc",
            phase: phase,
            downloadRoot: transactionRoot,
            archiveURL: transactionRoot.appendingPathComponent("update.zip"),
            stagingRoot: transactionRoot.appendingPathComponent(
                "Staging",
                isDirectory: true
            ),
            installerScriptURL: transactionRoot.appendingPathComponent(
                "install.zsh"
            ),
            startedAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 2)
        )
        try JSONEncoder().encode(manifest).write(
            to: lock.appendingPathComponent("manifest.json")
        )
    }

    private func recoveryRoots(nextTo root: URL) -> [URL] {
        let parent = root.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(
            atPath: parent.path
        )) ?? []
        return names
            .filter { $0.hasPrefix("\(root.lastPathComponent).recovery-") }
            .map {
                parent.appendingPathComponent($0, isDirectory: true)
            }
    }
}

private struct BootstrapPersistentIdentityProvider:
    UpdatePersistentFilesystemIdentityProviding
{
    let bootSessionIDValue: String
    let identityValue: UpdatePersistentFilesystemIdentity

    init(
        bootSessionID: String,
        identity: UpdatePersistentFilesystemIdentity
    ) {
        bootSessionIDValue = bootSessionID
        identityValue = identity
    }

    func bootSessionID() -> String? {
        bootSessionIDValue
    }

    func identity(
        for descriptor: Int32
    ) -> UpdatePersistentFilesystemIdentity? {
        identityValue
    }
}

private struct BootstrapInstanceChecker: UpdateInstanceChecking {
    let identity: UpdateProcessIdentity

    func status(current: UpdateProcessIdentity) -> UpdateInstanceStatus {
        current == identity ? .exactlyCurrent(identity) : .otherInstance
    }
}

private struct BootstrapProcessChecker: UpdateProcessIdentityChecking {
    let statuses: [Int32: UpdateProcessStatus]

    func status(for pid: Int32) -> UpdateProcessStatus {
        statuses[pid] ?? .unknown
    }
}

private struct BootstrapInjectedFailure: Error {}

private final class MountedSparseImageFixture {
    struct CommandResult {
        let status: Int32
        let output: String
    }

    enum FixtureError: Error, CustomStringConvertible {
        case command(arguments: [String], status: Int32, output: String)
        case sameFilesystem
        case stillMounted

        var description: String {
            switch self {
            case .command(let arguments, let status, let output):
                return "hdiutil \(arguments.joined(separator: " ")) failed \(status): \(output)"
            case .sameFilesystem:
                return "sparse image did not mount on a distinct filesystem device"
            case .stillMounted:
                return "sparse image mount remained attached after detach"
            }
        }
    }

    let imageURL: URL
    let mountPoint: URL
    private var attached: Bool

    static func attach(at mountPoint: URL) throws -> MountedSparseImageFixture {
        let imageURL = FileManager.default.temporaryDirectory.appendingPathComponent(
            "nusto-finalization-mount-\(UUID().uuidString).sparseimage"
        )
        let volumeName = "NustoBoundary-\(UUID().uuidString.prefix(8))"
        let createArguments = [
            "create", "-size", "32m", "-fs", "APFS", "-type", "SPARSE",
            "-volname", volumeName, imageURL.path,
        ]
        let created = try runHdiutil(createArguments)
        guard created.status == 0 else {
            throw FixtureError.command(
                arguments: createArguments,
                status: created.status,
                output: created.output
            )
        }
        let fixture = MountedSparseImageFixture(
            imageURL: imageURL,
            mountPoint: mountPoint,
            attached: false
        )
        do {
            let attachArguments = [
                "attach", "-nobrowse", "-owners", "off",
                "-mountpoint", mountPoint.path, imageURL.path,
            ]
            let mounted = try runHdiutil(attachArguments)
            guard mounted.status == 0 else {
                throw FixtureError.command(
                    arguments: attachArguments,
                    status: mounted.status,
                    output: mounted.output
                )
            }
            fixture.attached = true
            guard try device(at: mountPoint) != device(
                at: mountPoint.deletingLastPathComponent()
            ) else {
                throw FixtureError.sameFilesystem
            }
            return fixture
        } catch {
            try? fixture.detachAndRemove()
            throw error
        }
    }

    private init(imageURL: URL, mountPoint: URL, attached: Bool) {
        self.imageURL = imageURL
        self.mountPoint = mountPoint
        self.attached = attached
    }

    deinit {
        if attached {
            _ = try? Self.runHdiutil(["detach", "-force", mountPoint.path])
        }
        try? FileManager.default.removeItem(at: imageURL)
    }

    func detachAndRemove() throws {
        if attached {
            let arguments = ["detach", mountPoint.path]
            let detached = try Self.runHdiutil(arguments)
            if detached.status != 0 {
                let forcedArguments = ["detach", "-force", mountPoint.path]
                let forced = try Self.runHdiutil(forcedArguments)
                guard forced.status == 0 else {
                    throw FixtureError.command(
                        arguments: forcedArguments,
                        status: forced.status,
                        output: forced.output
                    )
                }
            }
            attached = false
        }
        guard try Self.device(at: mountPoint) == Self.device(
            at: mountPoint.deletingLastPathComponent()
        ) else {
            throw FixtureError.stillMounted
        }
        if FileManager.default.fileExists(atPath: imageURL.path) {
            try FileManager.default.removeItem(at: imageURL)
        }
    }

    private static func runHdiutil(_ arguments: [String]) throws -> CommandResult {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(
            data: pipe.fileHandleForReading.readDataToEndOfFile(),
            encoding: .utf8
        ) ?? ""
        return CommandResult(status: process.terminationStatus, output: output)
    }

    private static func device(at url: URL) throws -> UInt64 {
        var info = stat()
        guard url.path.withCString({ Darwin.lstat($0, &info) }) == 0 else {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        return UInt64(bitPattern: Int64(info.st_dev))
    }
}

private enum RecoveryFixtureError: Error {
    case unexpectedAcquisition
}

private enum PersistedOutcomeTargetFixture {
    case unchanged
    case replaced
    case missing
    case nestedMount
}

private enum InvalidTemporaryJournalCase: String, CaseIterable, CustomStringConvertible {
    case malformedRegular
    case symlink
    case directory
    case wrongIdentity
    case wrongDigest
    case wrongGeneration
    case foreignLineage

    var description: String { rawValue }
}

private enum RecoveryRootSourceCASTarget {
    case d4Manifest
    case ordinaryManifest
    case candidateJournal
}

private struct RecoveryRootReplacementSnapshots {
    let displaced: [String: Data]
    let current: [String: Data]
}

private final class RecoveryRootSourceCASReplacement: @unchecked Sendable {
    private let lock = NSLock()
    private let target: RecoveryRootSourceCASTarget
    let root: URL
    let displacedRoot: URL
    private var replacing = false
    private var replaced = false
    private var capturedSnapshots: RecoveryRootReplacementSnapshots?

    init(target: RecoveryRootSourceCASTarget, root: URL, outside: URL) {
        self.target = target
        self.root = root
        displacedRoot = outside.appendingPathComponent("displaced", isDirectory: true)
    }

    var didReplace: Bool { lock.withLock { replaced } }
    var snapshots: RecoveryRootReplacementSnapshots? {
        lock.withLock { capturedSnapshots }
    }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            guard case .beforeRecoverySourceCompaction(let label) = event,
                  matches(label) else { return }
            let shouldReplace = lock.withLock { () -> Bool in
                guard !replacing, !replaced else { return false }
                replacing = true
                return true
            }
            guard shouldReplace else { return }
            do {
                try FileManager.default.moveItem(at: root, to: displacedRoot)
                try FileManager.default.createDirectory(
                    at: root,
                    withIntermediateDirectories: false
                )
                let snapshots = try RecoveryRootReplacementSnapshots(
                    displaced: snapshot(displacedRoot),
                    current: snapshot(root)
                )
                lock.withLock {
                    capturedSnapshots = snapshots
                    replaced = true
                    replacing = false
                }
            } catch {
                lock.withLock { replacing = false }
                throw error
            }
        }
    }

    private func matches(_ label: String) -> Bool {
        switch target {
        case .d4Manifest:
            label.hasPrefix("d4:")
        case .ordinaryManifest:
            label.hasPrefix("manifest-quarantine:.transaction-lock:")
        case .candidateJournal:
            label.hasPrefix("candidate-journal:")
        }
    }

    private func snapshot(_ root: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        let rootPath = root.path
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else { return result }
        for case let url as URL in enumerator {
            let relative = String(url.path.dropFirst(rootPath.count + 1))
            let values = try url.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
            )
            if values.isSymbolicLink == true {
                result[relative] = Data(
                    try FileManager.default.destinationOfSymbolicLink(atPath: url.path).utf8
                )
                enumerator.skipDescendants()
            } else if values.isDirectory == true {
                result[relative] = Data("directory".utf8)
            } else {
                result[relative] = try Data(contentsOf: url)
            }
        }
        return result
    }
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

private struct CanonicalWitnessFixture {
    let root: URL
    let store: UpdatePersistentFinalizationStore
    let witness: UpdateCanonicalRecoveryWitness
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

private final class EmptyCandidateJournalSameInodeRewrite: @unchecked Sendable {
    private let lock = NSLock()
    let journalURL: URL
    private var rewritten = false
    private var capturedIdentity: UpdateFilesystemIdentity?

    init(root: URL) {
        journalURL = root.appendingPathComponent(".transaction-candidates.json")
    }

    var didRewrite: Bool { lock.withLock { rewritten } }
    var originalIdentity: UpdateFilesystemIdentity? { lock.withLock { capturedIdentity } }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            guard case .beforeEmptyCandidateJournalUnlink = event else { return }
            let shouldRewrite = lock.withLock { () -> Bool in
                guard !rewritten else { return false }
                rewritten = true
                return true
            }
            guard shouldRewrite else { return }
            var before = stat()
            guard journalURL.path.withCString({ Darwin.lstat($0, &before) }) == 0 else {
                throw POSIXError(.EIO)
            }
            let descriptor = journalURL.path.withCString {
                Darwin.open($0, O_WRONLY | O_APPEND | O_NOFOLLOW | O_CLOEXEC)
            }
            guard descriptor >= 0 else { throw POSIXError(.EIO) }
            defer { _ = Darwin.close(descriptor) }
            var byte = UInt8(ascii: " ")
            guard Darwin.write(descriptor, &byte, 1) == 1,
                  Darwin.fsync(descriptor) == 0 else {
                throw POSIXError(.EIO)
            }
            var after = stat()
            guard Darwin.fstat(descriptor, &after) == 0,
                  before.st_dev == after.st_dev,
                  before.st_ino == after.st_ino else {
                throw POSIXError(.EIO)
            }
            lock.withLock {
                capturedIdentity = UpdateFilesystemIdentity(
                    device: UInt64(bitPattern: Int64(before.st_dev)),
                    inode: UInt64(before.st_ino)
                )
            }
        }
    }
}

private final class EmptyCandidateFinalCaptureSwap: @unchecked Sendable {
    private let lock = NSLock()
    private let root: URL
    private var swapped = false
    let sentinelBytes = Data("empty-candidate-final-capture-sentinel".utf8)

    init(root: URL) { self.root = root }

    var didSwap: Bool { lock.withLock { swapped } }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            guard case .beforeCandidateJournalCanonicalCapture = event else { return }
            let captureURL = root.appendingPathComponent(".transaction-candidates.capture.json")
            guard let capture = try? Data(contentsOf: captureURL),
                  String(decoding: capture, as: UTF8.self).contains("\"operation\":\"remove\"") else {
                return
            }
            let shouldSwap = lock.withLock { () -> Bool in
                guard !swapped else { return false }
                swapped = true
                return true
            }
            guard shouldSwap else { return }
            let journal = root.appendingPathComponent(".transaction-candidates.json")
            let displaced = root.appendingPathComponent("empty-candidate-final-capture-displaced")
            try sentinelBytes.write(to: displaced)
            let result = journal.path.withCString { journalPath in
                displaced.path.withCString { displacedPath in
                    Darwin.renamex_np(journalPath, displacedPath, UInt32(RENAME_SWAP))
                }
            }
            guard result == 0 else { throw POSIXError(.EIO) }
        }
    }
}

private final class EmptyRecoveryJournalSwap: @unchecked Sendable {
    enum Target: String, CaseIterable {
        case finalization
        case candidate
    }

    private let lock = NSLock()
    private let root: URL
    private let target: Target
    private var started = false
    private var replaced = false
    private var capturedBytes: Data?

    init(root: URL, target: Target) {
        self.root = root
        self.target = target
    }

    var didReplace: Bool { lock.withLock { replaced } }
    var replacementBytes: Data? { lock.withLock { capturedBytes } }
    var journalURL: URL {
        root.appendingPathComponent(
            target == .finalization
                ? ".update-finalization.json"
                : ".transaction-candidates.json"
        )
    }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            let matches = switch (target, event) {
            case (.finalization, .beforeEmptyFinalizationJournalUnlink): true
            case (.candidate, .beforeEmptyCandidateJournalUnlink): true
            default: false
            }
            guard matches else { return }
            let shouldReplace = lock.withLock { () -> Bool in
                guard !started else { return false }
                started = true
                return true
            }
            guard shouldReplace else { return }
            let data = try Data(contentsOf: journalURL)
            try data.write(to: journalURL, options: .atomic)
            lock.withLock {
                capturedBytes = data
                replaced = true
            }
        }
    }
}

private struct InjectedEmptyRecoveryJournalPostUnlinkFailure: Error {}

private final class EmptyRecoveryJournalPostUnlinkFault: @unchecked Sendable {
    enum Point: String, CaseIterable {
        case finalization
        case candidate
    }

    private let lock = NSLock()
    private let point: Point
    private var thrown = false

    init(point: Point) { self.point = point }

    var didThrow: Bool { lock.withLock { thrown } }

    func journalURL(root: URL) -> URL {
        root.appendingPathComponent(
            point == .finalization
                ? ".update-finalization.json"
                : ".transaction-candidates.json"
        )
    }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            let matches = switch (point, event) {
            case (.finalization, .afterEmptyFinalizationJournalUnlinkBeforeSync): true
            case (.candidate, .afterEmptyCandidateJournalUnlinkBeforeSync): true
            default: false
            }
            guard matches else { return }
            let shouldThrow = lock.withLock { () -> Bool in
                guard !thrown else { return false }
                thrown = true
                return true
            }
            if shouldThrow {
                throw InjectedEmptyRecoveryJournalPostUnlinkFailure()
            }
        }
    }
}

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

private final class CanonicalWitnessPromotionFault: @unchecked Sendable {
    private let lock = NSLock()
    private var thrown = false

    var didThrow: Bool { lock.withLock { thrown } }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            guard case .beforeCanonicalWitnessPromotion = event else { return }
            let shouldThrow = lock.withLock { () -> Bool in
                guard !thrown else { return false }
                thrown = true
                return true
            }
            if shouldThrow { throw InjectedRecoverySourceCompactionCrash() }
        }
    }
}

private final class CarriedInstallManifestSyncFault: @unchecked Sendable {
    private let lock = NSLock()
    private var thrown = false

    var didThrow: Bool { lock.withLock { thrown } }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            guard case .manifestDirectorySynced = event else { return }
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

private struct InjectedCandidateCaptureCleanupCrash: Error {}

private final class CandidateCaptureCleanupCrash: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false

    func arm() { lock.withLock { armed = true } }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            guard case .afterCandidateJournalQuarantineCleanupBeforeCaptureCleanup = event else {
                return
            }
            let shouldThrow = lock.withLock { () -> Bool in
                guard armed else { return false }
                armed = false
                return true
            }
            if shouldThrow { throw InjectedCandidateCaptureCleanupCrash() }
        }
    }
}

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
