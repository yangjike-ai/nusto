import XCTest
@testable import Nusto

@MainActor
final class UpdateControllerTests: XCTestCase {
    func testBlockedStartupRecoveryIsVisibleBeforeHeartbeatRuns() throws {
        let fixture = try D3ControllerFixture()
        defer { fixture.removeRoot() }

        fixture.controller.reportStartupRecoveryBlocked()

        XCTAssertEqual(fixture.controller.state, .failed(.localStateBlocked))
    }

    func testTwoControllersSharingOneRootStartExactlyOneDownload() async throws {
        let root = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try XCTUnwrap(UpdateProcessIdentity.current())
        let checker = D3IdentityChecker(identity: identity)
        let downloader = D3Downloader()
        downloader.suspendsDownload = true
        let firstEnvironment = try D3UpdateEnvironment(
            root: root,
            identity: identity,
            checker: checker,
            downloader: downloader
        )
        let secondEnvironment = try D3UpdateEnvironment(
            root: root,
            identity: identity,
            checker: checker,
            downloader: downloader
        )

        let firstController = UpdateController(environment: firstEnvironment)
        let secondController = UpdateController(environment: secondEnvironment)
        let firstTask = Task { await firstController.processHeartbeatUpdate(.fixture()) }
        let secondTask = Task { await secondController.processHeartbeatUpdate(.fixture()) }

        await waitUntil { downloader.isPending }

        XCTAssertEqual(downloader.calls.count, 1)
        downloader.resume()
        await firstTask.value
        await secondTask.value
    }

    func testRegistrationDoubleSyncCompletesBeforeDownloadBegins() async throws {
        let root = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try XCTUnwrap(UpdateProcessIdentity.current())
        let events = D3LifecycleEvents()
        let downloader = D3Downloader(events: events)
        let environment = try D3UpdateEnvironment(
            root: root,
            identity: identity,
            checker: D3IdentityChecker(identity: identity),
            downloader: downloader,
            events: events
        )

        await UpdateController(environment: environment)
            .processHeartbeatUpdate(.fixture())

        guard let downloadIndex = events.snapshot.firstIndex(of: .downloadStarted) else {
            return XCTFail("expected downloader to start")
        }
        XCTAssertEqual(Array(events.snapshot[..<downloadIndex].suffix(3)), [
            .artifactAllocationStarted,
            .manifestFileSynced,
            .manifestDirectorySynced,
        ])
    }

    func testControllerProvidesExactTransactionArchiveDestination() async throws {
        let root = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try XCTUnwrap(UpdateProcessIdentity.current())
        let downloader = D3Downloader()
        let environment = try D3UpdateEnvironment(
            root: root,
            identity: identity,
            checker: D3IdentityChecker(identity: identity),
            downloader: downloader
        )

        await UpdateController(environment: environment)
            .processHeartbeatUpdate(.fixture())

        let call = try XCTUnwrap(downloader.calls.first)
        let destination = try XCTUnwrap(call.destination)
        XCTAssertEqual(call.source, URL(string: "https://downloads.example.test/nusto-0.2.0.zip"))
        XCTAssertEqual(destination.lastPathComponent, "update.zip")
        XCTAssertEqual(destination.deletingLastPathComponent().deletingLastPathComponent(), root)
        XCTAssertNotNil(UUID(uuidString: destination.deletingLastPathComponent().lastPathComponent))
    }

    func testDownloadFailureQuarantinesExactRegisteredRootAndFinishesLease() async throws {
        let fixture = try D3ControllerFixture()
        defer { fixture.removeRoot() }
        fixture.downloader.error = TestError("network down")

        await fixture.controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(fixture.controller.state, .failed(.downloadFailed("network down")))
        try assertD3TransactionWasQuarantined(fixture)
    }

    func testHashFailureQuarantinesExactRegisteredRootAndFinishesLease() async throws {
        let fixture = try D3ControllerFixture()
        defer { fixture.removeRoot() }
        fixture.environment.hasherSpy.error = TestError("hash unavailable")

        await fixture.controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(fixture.controller.state, .failed(.sha256Mismatch))
        try assertD3TransactionWasQuarantined(fixture)
    }

    func testSignatureFailureQuarantinesExactRegisteredRootAndFinishesLease() async throws {
        let fixture = try D3ControllerFixture()
        defer { fixture.removeRoot() }
        fixture.environment.signatureVerifierSpy.error = UpdateFailure.signatureMismatch

        await fixture.controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(fixture.controller.state, .failed(.signatureMismatch))
        try assertD3TransactionWasQuarantined(fixture)
    }

    func testStaleReclaimQuarantinesOnlyPersistedRootBeforeStartingNewDownload() async throws {
        let root = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staleIdentity = UpdateProcessIdentity(pid: 71_001, startSeconds: 1, startMicroseconds: 2)
        let staleRoot = try await seedD3Transaction(
            root: root,
            identity: staleIdentity,
            phase: .verifying,
            registerRoot: true
        )
        let currentIdentity = try XCTUnwrap(UpdateProcessIdentity.current())
        let downloader = D3Downloader()
        let environment = try D3UpdateEnvironment(
            root: root,
            identity: currentIdentity,
            checker: D3StatusChecker(statuses: [
                staleIdentity.pid: .absent,
                currentIdentity.pid: .live(currentIdentity),
            ]),
            downloader: downloader
        )
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(downloader.calls.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleRoot.path))
        guard case .readyToInstall = controller.state else {
            return XCTFail("expected reclaimed transaction to start a new ready update")
        }
    }

    func testReadyResumeSkipsDownloadAndExtractionAndReverifiesExactStagedApp() async throws {
        let root = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staleIdentity = UpdateProcessIdentity(pid: 71_002, startSeconds: 3, startMicroseconds: 4)
        let transactionRoot = try await seedD3Transaction(
            root: root,
            identity: staleIdentity,
            phase: .ready,
            registerRoot: true
        )
        let currentIdentity = try XCTUnwrap(UpdateProcessIdentity.current())
        let downloader = D3Downloader()
        let environment = try D3UpdateEnvironment(
            root: root,
            identity: currentIdentity,
            checker: D3StatusChecker(statuses: [
                staleIdentity.pid: .absent,
                currentIdentity.pid: .live(currentIdentity),
            ]),
            downloader: downloader
        )
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture())

        let stagedApp = transactionRoot
            .appendingPathComponent("Staging", isDirectory: true)
            .appendingPathComponent("Nusto.app", isDirectory: true)
        XCTAssertEqual(downloader.calls, [])
        XCTAssertEqual(environment.extractorSpy.calls, [])
        XCTAssertEqual(environment.bundleVerifierSpy.calls.map(\.appURL), [stagedApp])
        XCTAssertEqual(environment.signatureVerifierSpy.calls.map(\.appURL), [stagedApp])
        guard case .readyToInstall(let ready) = controller.state else {
            return XCTFail("expected ready payload to be resumed")
        }
        XCTAssertEqual(ready.stagedAppURL, stagedApp)
    }

    func testEmptyRecordStaleManifestDoesNotAuthorizeOldRootCleanup() async throws {
        let root = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staleIdentity = UpdateProcessIdentity(pid: 71_003, startSeconds: 5, startMicroseconds: 6)
        let unregisteredRoot = try await seedD3Transaction(
            root: root,
            identity: staleIdentity,
            phase: .verifying,
            registerRoot: false
        )
        let currentIdentity = try XCTUnwrap(UpdateProcessIdentity.current())
        let downloader = D3Downloader()
        let environment = try D3UpdateEnvironment(
            root: root,
            identity: currentIdentity,
            checker: D3StatusChecker(statuses: [
                staleIdentity.pid: .absent,
                currentIdentity.pid: .live(currentIdentity),
            ]),
            downloader: downloader
        )

        await UpdateController(environment: environment)
            .processHeartbeatUpdate(.fixture())

        XCTAssertEqual(downloader.calls.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: unregisteredRoot.path))
    }

    func testResumeVerificationFailureQuarantinesExactRecordsAndFinishesLease() async throws {
        let root = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staleIdentity = UpdateProcessIdentity(pid: 71_004, startSeconds: 7, startMicroseconds: 8)
        let transactionRoot = try await seedD3Transaction(
            root: root,
            identity: staleIdentity,
            phase: .ready,
            registerRoot: true
        )
        let currentIdentity = try XCTUnwrap(UpdateProcessIdentity.current())
        let environment = try D3UpdateEnvironment(
            root: root,
            identity: currentIdentity,
            checker: D3StatusChecker(statuses: [
                staleIdentity.pid: .absent,
                currentIdentity.pid: .live(currentIdentity),
            ]),
            downloader: D3Downloader()
        )
        environment.signatureVerifierSpy.error = UpdateFailure.signatureMismatch
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(controller.state, .failed(.signatureMismatch))
        XCTAssertEqual(environment.downloaderSpy.calls, [])
        XCTAssertEqual(environment.extractorSpy.calls, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: transactionRoot.path))
        let manifest = try loadD3Manifest(root: root)
        let oldRecord = try XCTUnwrap(manifest.quarantineRecords.first(where: {
            $0.originalRelativeName == transactionRoot.lastPathComponent
        }))
        guard case .quarantine(let quarantinedOldRoot) = try environment.artifactStore
            .locatePersistedArtifact(oldRecord) else {
            return XCTFail("old ready payload was not quarantined")
        }
        XCTAssertEqual(
            try Data(contentsOf: quarantinedOldRoot.appendingPathComponent("update.zip")),
            Data("stale archive".utf8)
        )
    }

    func testReadyResumeMismatchRetiresOldPayloadAndDownloadsNewVersionInSameHeartbeat() async throws {
        let root = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staleIdentity = UpdateProcessIdentity(pid: 71_005, startSeconds: 9, startMicroseconds: 10)
        let transactionRoot = try await seedD3Transaction(
            root: root,
            identity: staleIdentity,
            phase: .ready,
            registerRoot: true
        )
        let currentIdentity = try XCTUnwrap(UpdateProcessIdentity.current())
        let environment = try D3UpdateEnvironment(
            root: root,
            identity: currentIdentity,
            checker: D3StatusChecker(statuses: [
                staleIdentity.pid: .absent,
                currentIdentity.pid: .live(currentIdentity),
            ]),
            downloader: D3Downloader()
        )
        environment.hasherSpy.hash = "DIFFERENT"
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.3.0",
            downloadUrl: "https://downloads.example.test/nusto-0.3.0.zip",
            sha256: "DIFFERENT",
            mandatory: true,
            notes: "new update metadata"
        ))

        XCTAssertEqual(environment.downloaderSpy.calls.count, 1)
        guard case .readyToInstall(let ready) = controller.state else {
            return XCTFail("new version must be downloaded in the same heartbeat")
        }
        XCTAssertEqual(ready.targetVersion, "0.3.0")
        XCTAssertFalse(FileManager.default.fileExists(atPath: transactionRoot.path))
        let manifest = try loadD3Manifest(root: root)
        let oldRecord = try XCTUnwrap(manifest.quarantineRecords.first(where: {
            $0.originalRelativeName == transactionRoot.lastPathComponent
        }))
        guard case .quarantine(let quarantinedOldRoot) = try environment.artifactStore
            .locatePersistedArtifact(oldRecord) else {
            return XCTFail("old ready payload was not quarantined")
        }
        XCTAssertEqual(
            try Data(contentsOf: quarantinedOldRoot.appendingPathComponent("update.zip")),
            Data("stale archive".utf8)
        )
    }

    func testQuarantineFailurePreservesPrimaryFailureAndDurableOriginalRecord() async throws {
        var systemCalls = UpdateArtifactStoreSystemCalls.live
        systemCalls.renameAtExclusive = { _, _, _, _ in
            throw TestError("quarantine unavailable")
        }
        let fixture = try D3ControllerFixture(systemCalls: systemCalls)
        defer { fixture.removeRoot() }
        fixture.environment.hasherSpy.error = TestError("hash unavailable")

        await fixture.controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(fixture.controller.state, .failed(.sha256Mismatch))
        let destination = try XCTUnwrap(fixture.downloader.calls.first?.destination)
        let transactionRoot = destination.deletingLastPathComponent()
        XCTAssertTrue(FileManager.default.fileExists(atPath: transactionRoot.path))
        let manifest = try loadD3Manifest(root: fixture.root)
        XCTAssertEqual(manifest.phase, .finished)
        let record = try XCTUnwrap(manifest.quarantineRecords.last)
        XCTAssertEqual(
            try fixture.environment.artifactStore.locatePersistedArtifact(record),
            .original(transactionRoot)
        )
        XCTAssertEqual(try Data(contentsOf: destination), fixture.downloader.payload)
    }

    func testAllocateFailureFinishesLeaseWithoutPathCleanupOrDownload() async throws {
        var systemCalls = UpdateArtifactStoreSystemCalls.live
        let liveMkdir = systemCalls.mkdirAt
        systemCalls.mkdirAt = { directory, name, mode in
            if UUID(uuidString: name) != nil {
                throw TestError("allocate unavailable")
            }
            try liveMkdir(directory, name, mode)
        }
        let fixture = try D3ControllerFixture(systemCalls: systemCalls)
        defer { fixture.removeRoot() }

        await fixture.controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(fixture.downloader.calls, [])
        guard case .failed(.downloadFailed) = fixture.controller.state else {
            return XCTFail("expected infrastructure failure, got \(fixture.controller.state)")
        }
        XCTAssertEqual(try loadD3Manifest(root: fixture.root).phase, .finished)
    }

    func testRegistrationFailureFinishesLeaseWithoutPathBasedCleanup() async throws {
        let root = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try XCTUnwrap(UpdateProcessIdentity.current())
        let syncFailure = D3RegistrationSyncFailure()
        let downloader = D3Downloader()
        let environment = try D3UpdateEnvironment(
            root: root,
            identity: identity,
            checker: D3IdentityChecker(identity: identity),
            downloader: downloader,
            coordinatorObserve: syncFailure.observe
        )
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(downloader.calls, [])
        guard case .failed(.downloadFailed) = controller.state else {
            return XCTFail("expected registration infrastructure failure, got \(controller.state)")
        }
        let manifest = try loadD3Manifest(root: root)
        XCTAssertEqual(manifest.phase, .finished)
        XCTAssertEqual(manifest.quarantineRecords, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: manifest.downloadRoot.path))
    }

    func testTakenOverLeaseRejectsOlderControllerCallbacks() async throws {
        let root = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let oldIdentity = UpdateProcessIdentity(pid: 71_006, startSeconds: 11, startMicroseconds: 12)
        let newIdentity = UpdateProcessIdentity(pid: 71_007, startSeconds: 13, startMicroseconds: 14)
        let checker = D3MutableStatusChecker(statuses: [
            oldIdentity.pid: .live(oldIdentity),
            newIdentity.pid: .live(newIdentity),
        ])
        let oldDownloader = D3Downloader()
        oldDownloader.suspendsDownload = true
        let oldEnvironment = try D3UpdateEnvironment(
            root: root,
            identity: oldIdentity,
            checker: checker,
            downloader: oldDownloader
        )
        let oldController = UpdateController(environment: oldEnvironment)
        let oldTask = Task {
            await oldController.processHeartbeatUpdate(.fixture())
        }
        await waitUntil { oldDownloader.isPending }

        checker.set(.absent, for: oldIdentity.pid)
        let newDownloader = D3Downloader()
        let newEnvironment = try D3UpdateEnvironment(
            root: root,
            identity: newIdentity,
            checker: checker,
            downloader: newDownloader
        )
        let newController = UpdateController(environment: newEnvironment)
        await newController.processHeartbeatUpdate(.fixture())
        let takenOverManifest = try loadD3Manifest(root: root)
        XCTAssertEqual(takenOverManifest.phase, .ready)

        oldDownloader.resume()
        await oldTask.value

        let finalManifest = try loadD3Manifest(root: root)
        XCTAssertEqual(finalManifest.transactionID, takenOverManifest.transactionID)
        XCTAssertEqual(finalManifest.leaseGeneration, takenOverManifest.leaseGeneration)
        XCTAssertEqual(finalManifest.phase, .ready)
        XCTAssertEqual(newDownloader.calls.count, 1)
        guard case .readyToInstall = newController.state else {
            return XCTFail("new owner must retain the ready transaction")
        }
    }

    func testExtractionFailureQuarantinesExactRegisteredRootAndFinishesLease() async throws {
        let fixture = try D3ControllerFixture()
        defer { fixture.removeRoot() }
        fixture.environment.extractorSpy.error = TestError("bad archive")

        await fixture.controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(fixture.controller.state, .failed(.extractionFailed("bad archive")))
        try assertD3TransactionWasQuarantined(fixture)
    }

    func testBundleFailureQuarantinesExactRegisteredRootAndFinishesLease() async throws {
        let fixture = try D3ControllerFixture()
        defer { fixture.removeRoot() }
        fixture.environment.bundleVerifierSpy.error = UpdateFailure.invalidBundle

        await fixture.controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(fixture.controller.state, .failed(.invalidBundle))
        try assertD3TransactionWasQuarantined(fixture)
    }

    func testRedirectedExtractorResultIsRejectedAndTransactionIsQuarantined() async throws {
        let fixture = try D3ControllerFixture()
        defer { fixture.removeRoot() }
        fixture.environment.extractorSpy.redirectedResultURL = fixture.root
            .deletingLastPathComponent()
            .appendingPathComponent("outside/Nusto.app", isDirectory: true)

        await fixture.controller.processHeartbeatUpdate(.fixture())

        guard case .failed(.extractionFailed) = fixture.controller.state else {
            return XCTFail("expected redirected extraction to fail")
        }
        try assertD3TransactionWasQuarantined(fixture)
    }

    func testStagingReplacementAtExtractorBoundaryNeverBecomesReady() async throws {
        let fixture = try D3ControllerFixture()
        defer { fixture.removeRoot() }
        let outside = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: outside) }
        fixture.environment.extractorSpy.afterExtraction = { stagingRoot in
            try replaceD3StagingWithSymlink(stagingRoot, to: outside)
        }

        await fixture.controller.processHeartbeatUpdate(.fixture())

        guard case .failed = fixture.controller.state else {
            return XCTFail("replaced staging root must not become ready")
        }
        try assertD3TransactionWasQuarantined(fixture)
    }

    func testStagingReplacementAsBundleVerificationBeginsNeverBecomesReady() async throws {
        let fixture = try D3ControllerFixture()
        defer { fixture.removeRoot() }
        let outside = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: outside) }
        fixture.environment.bundleVerifierSpy.beforeVerify = { appURL in
            try replaceD3StagingWithSymlink(
                appURL.deletingLastPathComponent(),
                to: outside
            )
        }

        await fixture.controller.processHeartbeatUpdate(.fixture())

        guard case .failed = fixture.controller.state else {
            return XCTFail("bundle-time staging replacement must not become ready")
        }
        try assertD3TransactionWasQuarantined(fixture)
    }

    func testStagingReplacementAfterBundleVerificationNeverReachesSignature() async throws {
        let fixture = try D3ControllerFixture()
        defer { fixture.removeRoot() }
        let outside = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: outside) }
        fixture.environment.bundleVerifierSpy.afterVerify = { appURL in
            try replaceD3StagingWithSymlink(
                appURL.deletingLastPathComponent(),
                to: outside
            )
        }

        await fixture.controller.processHeartbeatUpdate(.fixture())

        guard case .failed = fixture.controller.state else {
            return XCTFail("post-bundle staging replacement must not become ready")
        }
        XCTAssertEqual(fixture.environment.signatureVerifierSpy.calls, [])
        try assertD3TransactionWasQuarantined(fixture)
    }

    func testStagingReplacementAfterSignatureVerificationNeverBecomesReady() async throws {
        let fixture = try D3ControllerFixture()
        defer { fixture.removeRoot() }
        let outside = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: outside) }
        fixture.environment.signatureVerifierSpy.afterVerify = { appURL in
            try replaceD3StagingWithSymlink(
                appURL.deletingLastPathComponent(),
                to: outside
            )
        }

        await fixture.controller.processHeartbeatUpdate(.fixture())

        guard case .failed = fixture.controller.state else {
            return XCTFail("post-signature staging replacement must not become ready")
        }
        try assertD3TransactionWasQuarantined(fixture)
    }

    func testStagingReplacementDuringReadyManifestSyncIsRejectedBeforeUIApply() async throws {
        let root = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: outside) }
        let marker = outside.appendingPathComponent("must-survive")
        try Data("outside".utf8).write(to: marker)
        let replacement = D3ReadyTransitionStagingReplacement(root: root, outside: outside)
        let identity = try XCTUnwrap(UpdateProcessIdentity.current())
        let downloader = D3Downloader()
        let environment = try D3UpdateEnvironment(
            root: root,
            identity: identity,
            checker: D3IdentityChecker(identity: identity),
            downloader: downloader,
            coordinatorObserve: replacement.observe
        )
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture())

        XCTAssertTrue(replacement.didReplace)
        guard case .failed(.extractionFailed) = controller.state else {
            return XCTFail("ready-sync replacement must be rejected before UI apply")
        }
        XCTAssertEqual(try Data(contentsOf: marker), Data("outside".utf8))
        let manifest = try loadD3Manifest(root: root)
        XCTAssertEqual(manifest.phase, .finished)
        let record = try XCTUnwrap(manifest.quarantineRecords.first)
        guard case .quarantine = try environment.artifactStore.locatePersistedArtifact(record) else {
            return XCTFail("expected exact registered top-level record in quarantine")
        }
    }

    func testNeedsInstallRecoveryDoesNotDownloadOrQuarantineReadyPaths() async throws {
        let root = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staleIdentity = UpdateProcessIdentity(pid: 71_008, startSeconds: 15, startMicroseconds: 16)
        let transactionRoot = try await seedD3Transaction(
            root: root,
            identity: staleIdentity,
            phase: .installing,
            registerRoot: true
        )
        let currentIdentity = try XCTUnwrap(UpdateProcessIdentity.current())
        let downloader = D3Downloader()
        let environment = try D3UpdateEnvironment(
            root: root,
            identity: currentIdentity,
            checker: D3StatusChecker(statuses: [
                staleIdentity.pid: .absent,
                currentIdentity.pid: .live(currentIdentity),
            ]),
            downloader: downloader
        )
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(controller.state, .failed(.installRecoveryRequired))
        XCTAssertEqual(downloader.calls, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: transactionRoot.path))
        XCTAssertEqual(try loadD3Manifest(root: root).phase, .installing)
    }

    func testInstalledVersionSupersedesStaleInstallingTransactionWithoutDeletingEvidence() async throws {
        let root = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staleIdentity = UpdateProcessIdentity(pid: 71_012, startSeconds: 23, startMicroseconds: 24)
        _ = try await seedD3Transaction(
            root: root,
            identity: staleIdentity,
            version: "0.1.0",
            phase: .installing,
            registerRoot: true
        )
        let staleManifest = try loadD3Manifest(root: root)
        let staleLockIdentity = try d3FileIdentity(
            root.appendingPathComponent(".transaction-lock", isDirectory: true)
        )
        let currentIdentity = try XCTUnwrap(UpdateProcessIdentity.current())
        let downloader = D3Downloader()
        let environment = try D3UpdateEnvironment(
            root: root,
            identity: currentIdentity,
            checker: D3StatusChecker(statuses: [
                staleIdentity.pid: .absent,
                currentIdentity.pid: .live(currentIdentity),
            ]),
            downloader: downloader
        )
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(downloader.calls.count, 1)
        guard case .readyToInstall(let ready) = controller.state else {
            return XCTFail("expected the newer update to supersede the completed installing lock")
        }
        XCTAssertEqual(ready.targetVersion, "0.2.0")
        let replacement = try loadD3Manifest(root: root)
        XCTAssertEqual(replacement.phase, .ready)
        XCTAssertEqual(replacement.targetVersion, "0.2.0")
        let retired = try XCTUnwrap(replacement.retiredLockRecords.first(where: {
            $0.device == staleLockIdentity.device && $0.inode == staleLockIdentity.inode
        }))
        let retiredLock = root.appendingPathComponent(retired.relativeName, isDirectory: true)
        XCTAssertEqual(
            try JSONDecoder().decode(
                UpdateTransactionManifest.self,
                from: Data(contentsOf: retiredLock.appendingPathComponent("manifest.json"))
            ),
            staleManifest
        )
    }

    func testInstalledVersionSupersedesStaleInstallingTransactionAfterConsumedArtifact() async throws {
        let root = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staleIdentity = UpdateProcessIdentity(pid: 71_013, startSeconds: 25, startMicroseconds: 26)
        try await seedD3CompletedInstallingTransaction(
            root: root,
            identity: staleIdentity,
            version: "0.1.0"
        )
        let staleManifest = try loadD3Manifest(root: root)
        let currentIdentity = try XCTUnwrap(UpdateProcessIdentity.current())
        let downloader = D3Downloader()
        let environment = try D3UpdateEnvironment(
            root: root,
            identity: currentIdentity,
            checker: D3StatusChecker(statuses: [
                staleIdentity.pid: .absent,
                currentIdentity.pid: .live(currentIdentity),
            ]),
            downloader: downloader
        )
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(downloader.calls.count, 1)
        guard case .readyToInstall(let ready) = controller.state else {
            return XCTFail("expected consumed install artifacts to be retired with their stale lock")
        }
        XCTAssertEqual(ready.targetVersion, "0.2.0")
        let replacement = try loadD3Manifest(root: root)
        XCTAssertFalse(replacement.quarantineRecords.contains(where: {
            $0.originalRelativeName == staleManifest.transactionID.uuidString
        }))
        let retired = try XCTUnwrap(replacement.retiredLockRecords.first)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(
                retired.relativeName,
                isDirectory: true
            ).path
        ))
    }

    func testUnavailableInfrastructureFailsWithoutUsingDownloader() async {
        let environment = FakeUpdateEnvironment(infrastructureAvailable: false)
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(
            controller.state,
            .failed(.downloadFailed("update infrastructure is unavailable"))
        )
        XCTAssertEqual(environment.downloaderSpy.downloadURLs, [])
    }

    func testMismatchedCoordinatorAndArtifactRootsFailBeforeAllocationOrDownload() async throws {
        let coordinatorRoot = try makeD3TemporaryDirectory()
        let artifactRoot = try makeD3TemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: coordinatorRoot)
            try? FileManager.default.removeItem(at: artifactRoot)
        }
        let identity = try XCTUnwrap(UpdateProcessIdentity.current())
        let downloader = D3Downloader()
        let environment = try D3UpdateEnvironment(
            root: coordinatorRoot,
            artifactRoot: artifactRoot,
            identity: identity,
            checker: D3IdentityChecker(identity: identity),
            downloader: downloader
        )
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture())

        guard case .failed(.downloadFailed) = controller.state else {
            return XCTFail("expected root mismatch to fail safely")
        }
        XCTAssertEqual(downloader.calls, [])
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(
                at: artifactRoot,
                includingPropertiesForKeys: nil
            ).filter { UUID(uuidString: $0.lastPathComponent) != nil },
            []
        )
    }

    func testSamePathRootReplacementFailsBeforeAllocationOrDownload() async throws {
        let root = try makeD3TemporaryDirectory()
        let replacedRoot = root.deletingLastPathComponent()
            .appendingPathComponent("\(root.lastPathComponent)-replaced", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: replacedRoot)
        }
        let identity = try XCTUnwrap(UpdateProcessIdentity.current())
        let downloader = D3Downloader()
        let environment = try D3UpdateEnvironment(
            root: root,
            identity: identity,
            checker: D3IdentityChecker(identity: identity),
            downloader: downloader,
            afterArtifactStoreInitialization: {
                try FileManager.default.moveItem(at: root, to: replacedRoot)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            }
        )
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture())

        guard case .failed(.downloadFailed) = controller.state else {
            return XCTFail("expected replaced root identity to fail safely")
        }
        XCTAssertEqual(downloader.calls, [])
        for candidateRoot in [root, replacedRoot] {
            XCTAssertEqual(
                try FileManager.default.contentsOfDirectory(
                    at: candidateRoot,
                    includingPropertiesForKeys: nil
                ).filter { UUID(uuidString: $0.lastPathComponent) != nil },
                []
            )
        }
    }

    func testRootReplacementAfterInfrastructureInitializationFailsBeforeDownload() async throws {
        let root = try makeD3TemporaryDirectory()
        let replacedRoot = root.deletingLastPathComponent()
            .appendingPathComponent("\(root.lastPathComponent)-runtime-replaced", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: replacedRoot)
        }
        let identity = try XCTUnwrap(UpdateProcessIdentity.current())
        let downloader = D3Downloader()
        let environment = try D3UpdateEnvironment(
            root: root,
            identity: identity,
            checker: D3IdentityChecker(identity: identity),
            downloader: downloader
        )
        let controller = UpdateController(environment: environment)
        try FileManager.default.moveItem(at: root, to: replacedRoot)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)

        await controller.processHeartbeatUpdate(.fixture())

        guard case .failed(.downloadFailed) = controller.state else {
            return XCTFail("expected runtime root replacement to fail safely")
        }
        XCTAssertEqual(downloader.calls, [])
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: nil
            ),
            []
        )
    }

    func testIgnoresSameOrOlderVersion() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(version: "0.1.0"))
        XCTAssertEqual(controller.state, .idle)

        await controller.processHeartbeatUpdate(.fixture(version: "0.0.9"))
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(environment.downloaderSpy.downloadURLs, [])
    }

    func testRejectsNonHTTPSDownloadURL() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(downloadUrl: "http://example.test/nusto.zip"))

        XCTAssertEqual(controller.state, .failed(.invalidDownloadURL))
        XCTAssertEqual(environment.downloaderSpy.downloadURLs, [])
    }

    func testRejectsDownloadURLWithoutHost() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(downloadUrl: "https:/nusto.zip"))

        XCTAssertEqual(controller.state, .failed(.invalidDownloadURL))
        XCTAssertEqual(environment.downloaderSpy.downloadURLs, [])
    }

    func testRejectsMissingVersion() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(version: nil))

        XCTAssertEqual(controller.state, .failed(.missingVersion))
        XCTAssertEqual(environment.downloaderSpy.downloadURLs, [])
    }

    func testRejectsInvalidVersionBeforeDownloading() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(version: "1.2/../../escape"))

        XCTAssertEqual(controller.state, .failed(.invalidVersion))
        XCTAssertEqual(environment.downloaderSpy.downloadURLs, [])
        XCTAssertEqual(environment.extractorSpy.calls, [])
    }

    func testRejectsMissingSHA256() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(sha256: " "))

        XCTAssertEqual(controller.state, .failed(.missingSHA256))
        XCTAssertEqual(environment.downloaderSpy.downloadURLs, [])
    }

    func testRejectsSHA256Mismatch() async {
        let environment = FakeUpdateEnvironment()
        environment.hasherSpy.hash = "different"
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(sha256: "ABC123"))

        XCTAssertEqual(controller.state, .failed(.sha256Mismatch))
    }

    func testRejectsBundleIDMismatch() async {
        let environment = FakeUpdateEnvironment()
        environment.bundleVerifierSpy.error = UpdateFailure.bundleIDMismatch
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(controller.state, .failed(.bundleIDMismatch))
    }

    func testRejectsSignatureMismatch() async {
        let environment = FakeUpdateEnvironment()
        environment.signatureVerifierSpy.error = UpdateFailure.signatureMismatch
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(controller.state, .failed(.signatureMismatch))
    }

    func testEntersReadyStateAfterAllValidationPasses() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.2.0",
            sha256: "ABC123",
            mandatory: true,
            minSupportedVersion: "0.1.0",
            notes: "Update notes",
            publishedAt: "2026-05-05T00:00:00Z"
        ))

        XCTAssertEqual(environment.downloaderSpy.downloadURLs, [URL(string: "https://downloads.example.test/nusto-0.2.0.zip")!])
        XCTAssertEqual(environment.hasherSpy.fileURLs, [environment.downloadedZipURL])
        XCTAssertEqual(environment.extractorSpy.calls, [
            FakeArchiveExtractor.Call(zipURL: environment.downloadedZipURL, version: "0.2.0")
        ])
        XCTAssertEqual(environment.bundleVerifierSpy.calls, [
            FakeBundleVerifier.Call(
                appURL: environment.stagedAppURL,
                expectedBundleID: "ai.nusto.Nusto",
                targetVersion: "0.2.0",
                currentVersion: "0.1.0"
            )
        ])
        XCTAssertEqual(environment.signatureVerifierSpy.calls, [
            FakeSignatureVerifier.Call(
                appURL: environment.stagedAppURL,
                requirement: UpdateSigningRequirement(teamID: "TEAM123", commonName: "Developer ID Application: Nusto")
            )
        ])
        XCTAssertEqual(environment.installerSpy.readyUpdates, [])
        XCTAssertEqual(controller.state, .readyToInstall(UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: "Update notes",
            mandatory: true,
            minSupportedVersion: "0.1.0",
            stagedAppURL: environment.stagedAppURL,
            publishedAt: "2026-05-05T00:00:00Z"
        )))
    }

    func testRetriesSameVersionAfterFailedDownload() async {
        let environment = FakeUpdateEnvironment()
        environment.downloaderSpy.error = TestError("network down")
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(version: "0.2.0"))
        XCTAssertEqual(controller.state, .failed(.downloadFailed("network down")))

        environment.downloaderSpy.error = nil
        await controller.processHeartbeatUpdate(.fixture(version: "0.2.0"))

        XCTAssertEqual(environment.downloaderSpy.downloadURLs.count, 2)
        XCTAssertEqual(controller.state, .readyToInstall(UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: nil,
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: environment.stagedAppURL,
            publishedAt: nil
        )))
    }

    func testIgnoresDuplicateInFlightVersion() async {
        let environment = FakeUpdateEnvironment()
        environment.downloaderSpy.suspendsDownloads = true
        let controller = UpdateController(environment: environment)

        let firstTask = Task {
            await controller.processHeartbeatUpdate(.fixture(version: "0.2.0"))
        }
        await waitUntil { environment.downloaderSpy.pendingVersions == ["0.2.0"] }

        let duplicateTask = Task {
            await controller.processHeartbeatUpdate(.fixture(version: "0.2.0"))
        }
        await duplicateTask.value

        XCTAssertEqual(environment.downloaderSpy.downloadURLs.count, 1)

        environment.downloaderSpy.resume(version: "0.2.0", with: environment.downloadedZipURL)
        await firstTask.value
    }

    func testMapsGenericExtractionErrorToExtractionFailed() async {
        let environment = FakeUpdateEnvironment()
        environment.extractorSpy.error = TestError("bad zip")
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(controller.state, .failed(.extractionFailed("bad zip")))
    }

    func testMapsGenericBundleVerifierErrorToInvalidBundle() async {
        let environment = FakeUpdateEnvironment()
        environment.bundleVerifierSpy.error = TestError("missing plist")
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(controller.state, .failed(.invalidBundle))
    }

    func testRejectsBundleTargetVersionMismatchWithoutReadyState() async {
        let environment = FakeUpdateEnvironment()
        environment.bundleVerifierSpy.error = UpdateFailure.bundleVersionMismatch
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(version: "0.2.0"))

        XCTAssertEqual(controller.state, .failed(.bundleVersionMismatch))
        XCTAssertEqual(environment.installerSpy.readyUpdates, [])
    }

    func testMapsGenericSignatureVerifierErrorToSignatureMismatch() async {
        let environment = FakeUpdateEnvironment()
        environment.signatureVerifierSpy.error = TestError("not signed")
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(controller.state, .failed(.signatureMismatch))
    }

    func testActiveTransactionBlocksNewerHeartbeatUntilItBecomesReady() async {
        let environment = FakeUpdateEnvironment()
        environment.downloaderSpy.suspendsDownloads = true
        let controller = UpdateController(environment: environment)

        let olderTask = Task {
            await controller.processHeartbeatUpdate(.fixture(
                version: "0.2.0",
                downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip"
            ))
        }
        await waitUntil { environment.downloaderSpy.pendingVersions == ["0.2.0"] }

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.3.0",
            downloadUrl: "https://downloads.example.test/nusto-0.3.0.zip"
        ))
        XCTAssertEqual(environment.downloaderSpy.pendingVersions, ["0.2.0"])
        XCTAssertEqual(environment.downloaderSpy.downloadURLs.count, 1)
        XCTAssertEqual(controller.state, .downloading(version: "0.2.0"))

        environment.downloaderSpy.resume(version: "0.2.0", with: environment.downloadedZipURL)
        await olderTask.value

        XCTAssertEqual(controller.state, .readyToInstall(UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: nil,
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: environment.stagedAppURL,
            publishedAt: nil
        )))
    }

    func testLowerVersionCanBecomeReadyAfterHigherCandidateFails() async {
        let environment = FakeUpdateEnvironment()
        environment.downloaderSpy.failuresByVersion["0.3.0"] = TestError("network down")
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.3.0",
            downloadUrl: "https://downloads.example.test/nusto-0.3.0.zip"
        ))
        XCTAssertEqual(controller.state, .failed(.downloadFailed("network down")))

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.2.0",
            downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip"
        ))

        XCTAssertEqual(controller.state, .readyToInstall(UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: nil,
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: environment.stagedAppURL,
            publishedAt: nil
        )))
    }

    func testBusyNewerHeartbeatDoesNotInvokeItsDownloaderFailure() async {
        let environment = FakeUpdateEnvironment()
        environment.downloaderSpy.suspendsDownloads = true
        environment.downloaderSpy.failuresByVersion["0.3.0"] = TestError("network down")
        let controller = UpdateController(environment: environment)

        let olderTask = Task {
            await controller.processHeartbeatUpdate(.fixture(
                version: "0.2.0",
                downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip"
            ))
        }
        await waitUntil { environment.downloaderSpy.pendingVersions == ["0.2.0"] }

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.3.0",
            downloadUrl: "https://downloads.example.test/nusto-0.3.0.zip"
        ))
        XCTAssertEqual(controller.state, .downloading(version: "0.2.0"))
        XCTAssertEqual(environment.downloaderSpy.downloadURLs.count, 1)

        environment.downloaderSpy.resume(version: "0.2.0", with: environment.downloadedZipURL)
        await olderTask.value

        XCTAssertEqual(controller.state, .readyToInstall(UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: nil,
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: environment.stagedAppURL,
            publishedAt: nil
        )))
    }

    func testBusyNewerHeartbeatDoesNotDisplaceOlderReadyOutcome() async {
        let environment = FakeUpdateEnvironment()
        environment.downloaderSpy.suspendsDownloads = true
        let controller = UpdateController(environment: environment)

        let olderTask = Task {
            await controller.processHeartbeatUpdate(.fixture(
                version: "0.2.0",
                downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip"
            ))
        }
        await waitUntil { environment.downloaderSpy.pendingVersions == ["0.2.0"] }

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.3.0",
            downloadUrl: "https://downloads.example.test/nusto-0.3.0.zip"
        ))
        XCTAssertEqual(environment.downloaderSpy.downloadURLs.count, 1)

        environment.downloaderSpy.resume(version: "0.2.0", with: environment.downloadedZipURL)
        await olderTask.value
        XCTAssertEqual(controller.state, .readyToInstall(UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: nil,
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: environment.stagedAppURL,
            publishedAt: nil
        )))
    }

    func testVisibleReadyUpdateIsSupersededByStrictlyNewerHeartbeat() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.2.0",
            downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip",
            notes: "Ready 0.2"
        ))
        guard case .readyToInstall(let oldReady) = controller.state else {
            return XCTFail("expected initial ready update")
        }
        XCTAssertEqual(oldReady.targetVersion, "0.2.0")

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.3.0",
            downloadUrl: "https://downloads.example.test/nusto-0.3.0.zip"
        ))

        XCTAssertEqual(environment.downloaderSpy.downloadURLs.count, 2)
        guard case .readyToInstall(let newReady) = controller.state else {
            return XCTFail("strictly newer heartbeat must supersede the owned ready update")
        }
        XCTAssertEqual(newReady.targetVersion, "0.3.0")

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.2.0",
            downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip"
        ))
        XCTAssertEqual(environment.downloaderSpy.downloadURLs.count, 2)
        XCTAssertEqual(controller.state, .readyToInstall(newReady))
    }

    func testFailedNewerCandidateDoesNotRestoreSupersededReadyUpdate() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)
        await controller.processHeartbeatUpdate(.fixture(
            version: "0.2.0",
            downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip"
        ))
        environment.downloaderSpy.failuresByVersion["0.3.0"] = TestError("network down")

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.3.0",
            downloadUrl: "https://downloads.example.test/nusto-0.3.0.zip"
        ))

        XCTAssertEqual(environment.downloaderSpy.downloadURLs.count, 2)
        XCTAssertEqual(controller.state, .failed(.downloadFailed("network down")))
    }

    func testSupersedeTerminalPublicationFailureKeepsOwnedReadyAndStartsNoNewDownload() async throws {
        let root = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try XCTUnwrap(UpdateProcessIdentity.current())
        let fault = D3TerminalPublicationFailure()
        let downloader = D3Downloader()
        let environment = try D3UpdateEnvironment(
            root: root,
            identity: identity,
            checker: D3IdentityChecker(identity: identity),
            downloader: downloader,
            coordinatorObserve: fault.observe
        )
        let controller = UpdateController(environment: environment)
        await controller.processHeartbeatUpdate(.fixture(
            version: "0.2.0",
            downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip"
        ))
        guard case .readyToInstall(let oldReady) = controller.state else {
            return XCTFail("expected initial ready update")
        }
        fault.arm()

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.3.0",
            downloadUrl: "https://downloads.example.test/nusto-0.3.0.zip"
        ))

        XCTAssertEqual(downloader.calls.count, 1)
        XCTAssertEqual(controller.state, .readyToInstall(oldReady))
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldReady.stagedAppURL.path))
        XCTAssertEqual(try loadD3Manifest(root: root).phase, .ready)
    }

    func testSupersedeCanonicalLockABAKeepsOwnedReadyAndStartsNoNewDownload() async throws {
        let root = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try XCTUnwrap(UpdateProcessIdentity.current())
        let fault = D3FailedCleanupCanonicalABA(root: root)
        let downloader = D3Downloader()
        let environment = try D3UpdateEnvironment(
            root: root,
            identity: identity,
            checker: D3IdentityChecker(identity: identity),
            downloader: downloader,
            coordinatorObserve: fault.observe
        )
        let controller = UpdateController(environment: environment)
        await controller.processHeartbeatUpdate(.fixture(
            version: "0.2.0",
            downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip"
        ))
        guard case .readyToInstall(let oldReady) = controller.state else {
            return XCTFail("expected initial ready update")
        }
        try fault.arm()

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.3.0",
            downloadUrl: "https://downloads.example.test/nusto-0.3.0.zip"
        ))

        XCTAssertTrue(fault.didSwap)
        XCTAssertEqual(downloader.calls.count, 1)
        XCTAssertEqual(controller.state, .readyToInstall(oldReady))
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldReady.stagedAppURL.path))
        let manifest = try loadD3Manifest(root: root)
        XCTAssertEqual(manifest.phase, .ready)
        let record = try XCTUnwrap(manifest.quarantineRecords.first)
        guard case .original = try environment.artifactStore.locatePersistedArtifact(record) else {
            return XCTFail("canonical ABA before quarantine must retain the original payload")
        }
    }

    func testSupersedePostRenameCanonicalABADropsMovedReadyWithoutNewDownload() async throws {
        let root = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try XCTUnwrap(UpdateProcessIdentity.current())
        let fault = D3FailedCleanupPostRenameCanonicalABA(root: root)
        var systemCalls = UpdateArtifactStoreSystemCalls.live
        systemCalls.observe = fault.observe
        let downloader = D3Downloader()
        let environment = try D3UpdateEnvironment(
            root: root,
            identity: identity,
            checker: D3IdentityChecker(identity: identity),
            downloader: downloader,
            systemCalls: systemCalls
        )
        let controller = UpdateController(environment: environment)
        await controller.processHeartbeatUpdate(.fixture(
            version: "0.2.0",
            downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip"
        ))
        guard case .readyToInstall(let oldReady) = controller.state else {
            return XCTFail("expected initial ready update")
        }
        try fault.arm()

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.3.0",
            downloadUrl: "https://downloads.example.test/nusto-0.3.0.zip"
        ))

        XCTAssertTrue(fault.didSwap)
        XCTAssertEqual(downloader.calls.count, 1)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldReady.stagedAppURL.path))
        let manifest = try loadD3Manifest(root: root)
        let record = try XCTUnwrap(manifest.quarantineRecords.first)
        guard case .quarantine = try environment.artifactStore.locatePersistedArtifact(record) else {
            return XCTFail("exact record must locate the moved payload")
        }
    }

    func testSupersedeContinuesRecoveryWhenQuarantineFailsAfterTerminalPublication() async throws {
        let root = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try XCTUnwrap(UpdateProcessIdentity.current())
        var calls = UpdateArtifactStoreSystemCalls.live
        let liveRename = calls.renameAtExclusive
        var shouldFailRename = true
        calls.renameAtExclusive = { sourceDirectory, source, destinationDirectory, destination in
            if shouldFailRename {
                shouldFailRename = false
                throw TestError("first quarantine unavailable")
            }
            try liveRename(sourceDirectory, source, destinationDirectory, destination)
        }
        let downloader = D3Downloader()
        let environment = try D3UpdateEnvironment(
            root: root,
            identity: identity,
            checker: D3IdentityChecker(identity: identity),
            downloader: downloader,
            systemCalls: calls
        )
        let controller = UpdateController(environment: environment)
        await controller.processHeartbeatUpdate(.fixture(
            version: "0.2.0",
            downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip"
        ))

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.3.0",
            downloadUrl: "https://downloads.example.test/nusto-0.3.0.zip"
        ))

        XCTAssertEqual(downloader.calls.count, 2)
        guard case .readyToInstall(let ready) = controller.state else {
            return XCTFail("terminal publication must allow exact-record recovery and reacquire")
        }
        XCTAssertEqual(ready.targetVersion, "0.3.0")
    }

    func testForeignLiveReadyOwnerRemainsBusyAndUntouched() async throws {
        let root = try makeD3TemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let foreignIdentity = UpdateProcessIdentity(pid: 71_011, startSeconds: 21, startMicroseconds: 22)
        let transactionRoot = try await seedD3Transaction(
            root: root,
            identity: foreignIdentity,
            phase: .ready,
            registerRoot: true
        )
        let currentIdentity = try XCTUnwrap(UpdateProcessIdentity.current())
        let downloader = D3Downloader()
        let environment = try D3UpdateEnvironment(
            root: root,
            identity: currentIdentity,
            checker: D3StatusChecker(statuses: [
                foreignIdentity.pid: .live(foreignIdentity),
                currentIdentity.pid: .live(currentIdentity),
            ]),
            downloader: downloader
        )
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.3.0",
            downloadUrl: "https://downloads.example.test/nusto-0.3.0.zip"
        ))

        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(downloader.calls, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: transactionRoot.path))
        XCTAssertEqual(try loadD3Manifest(root: root).phase, .ready)
    }

    func testVisibleReadyUpdateRemainsVisibleWhenHeartbeatOmitsVersion() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.2.0",
            downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip",
            notes: "Ready 0.2"
        ))
        let ready = UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: "Ready 0.2",
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: environment.stagedAppURL,
            publishedAt: nil
        )
        XCTAssertEqual(controller.state, .readyToInstall(ready))

        await controller.processHeartbeatUpdate(.fixture(version: nil))
        XCTAssertEqual(controller.state, .readyToInstall(ready))

        await controller.processHeartbeatUpdate(.fixture(version: " "))
        XCTAssertEqual(controller.state, .readyToInstall(ready))
    }

    func testInstallFailureRestoresReadyUpdateAndRecordsAttempt() async {
        let environment = FakeUpdateEnvironment()
        environment.installerSpy.error = TestError("permission denied")
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.2.0",
            downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip",
            notes: "Ready 0.2"
        ))
        let ready = UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: "Ready 0.2",
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: environment.stagedAppURL,
            publishedAt: nil
        )
        XCTAssertEqual(controller.state, .readyToInstall(ready))

        controller.installReadyUpdate()
        XCTAssertEqual(controller.state, .installing(version: ready.targetVersion))
        await environment.installerSpy.waitForInstallAttempt()

        XCTAssertEqual(environment.installerSpy.readyUpdates, [ready])
        XCTAssertEqual(environment.installerSpy.transactionIDs.count, 1)
        XCTAssertEqual(controller.state, .readyToInstall(ready))
    }

    func testMissingStagedAppInstallFailureKeepsReadyLeaseForD4Recovery() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)

        await controller.processHeartbeatUpdate(.fixture(
            version: "0.2.0",
            downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip",
            notes: "Ready 0.2"
        ))
        let ready = UpdateReady(
            currentVersion: "0.1.0",
            targetVersion: "0.2.0",
            notes: "Ready 0.2",
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: environment.stagedAppURL,
            publishedAt: nil
        )
        XCTAssertEqual(controller.state, .readyToInstall(ready))

        environment.installerSpy.error = UpdateInstallerError.missingStagedApp(environment.stagedAppURL)
        controller.installReadyUpdate()
        await environment.installerSpy.waitForInstallAttempt()

        XCTAssertEqual(environment.installerSpy.readyUpdates, [ready])
        guard case .failed(.installFailed) = controller.state else {
            return XCTFail("Expected missing staged app to fail instead of restoring ready state, got \(controller.state)")
        }

        environment.installerSpy.error = nil
        await controller.processHeartbeatUpdate(.fixture(
            version: "0.2.0",
            downloadUrl: "https://downloads.example.test/nusto-0.2.0.zip",
            notes: "Ready 0.2"
        ))

        XCTAssertEqual(environment.downloaderSpy.downloadURLs.count, 1)
        guard case .failed(.installFailed) = controller.state else {
            return XCTFail("D3 must retain the ready lease for D4 recovery")
        }
    }

    func testCreationCleanupFailureDoesNotRestoreReadyUIOrRedownload() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)
        await controller.processHeartbeatUpdate(.fixture())
        guard case .readyToInstall = controller.state else {
            return XCTFail("expected ready update")
        }
        environment.installerSpy.error = UpdateInstallerError.installStateUncertain(
            "script creation failed and cleanup fsync was uncertain"
        )

        controller.installReadyUpdate()
        await environment.installerSpy.waitForInstallAttempt()

        guard case .failed(.installFailed) = controller.state else {
            return XCTFail("uncertain state must not be presented as retryable ready")
        }

        await controller.processHeartbeatUpdate(.fixture())

        XCTAssertEqual(environment.downloaderSpy.downloadURLs.count, 1)
        guard case .failed(.installFailed) = controller.state else {
            return XCTFail("retained lease must remain hidden pending recovery")
        }
    }

    func testInstallReadyUpdateWithoutInfrastructureDoesNotLaunchInstaller() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)
        await controller.processHeartbeatUpdate(.fixture())
        guard case .readyToInstall(let ready) = controller.state else {
            return XCTFail("expected ready update")
        }

        environment.updateInfrastructure = nil
        controller.installReadyUpdate()
        await Task.yield()

        XCTAssertEqual(environment.installerSpy.readyUpdates, [])
        XCTAssertEqual(controller.state, .readyToInstall(ready))
    }

    func testInstallReadyUpdateWithoutMatchingLeaseDoesNotLaunchInstaller() async {
        let environment = FakeUpdateEnvironment()
        let controller = UpdateController(environment: environment)
        await controller.processHeartbeatUpdate(.fixture())
        guard case .readyToInstall(let ready) = controller.state else {
            return XCTFail("expected ready update")
        }

        controller.installReadyUpdateForTesting(lease: nil)
        await Task.yield()

        XCTAssertNotNil(environment.updateInfrastructure)
        XCTAssertEqual(environment.installerSpy.readyUpdates, [])
        XCTAssertEqual(controller.state, .readyToInstall(ready))
    }
}

private extension HeartbeatUpdateInfo {
    static func fixture(
        version: String? = "0.2.0",
        downloadUrl: String? = "https://downloads.example.test/nusto-0.2.0.zip",
        sha256: String? = "ABC123",
        mandatory: Bool = false,
        minSupportedVersion: String? = nil,
        notes: String? = nil,
        publishedAt: String? = nil
    ) -> HeartbeatUpdateInfo {
        HeartbeatUpdateInfo(
            version: version,
            downloadUrl: downloadUrl,
            sha256: sha256,
            mandatory: mandatory,
            minSupportedVersion: minSupportedVersion,
            notes: notes,
            publishedAt: publishedAt
        )
    }
}

@MainActor
private final class FakeUpdateEnvironment: UpdateControllerEnvironment {
    var currentVersion = "0.1.0"
    var expectedBundleID = "ai.nusto.Nusto"
    var signingRequirement = UpdateSigningRequirement(
        teamID: "TEAM123",
        commonName: "Developer ID Application: Nusto"
    )

    var downloadedZipURL: URL {
        downloaderSpy.destinationURLs.last ?? URL(fileURLWithPath: "/tmp/nusto-update.zip")
    }
    var stagedAppURL: URL { extractorSpy.resultURL }

    let downloaderSpy = FakeDownloader()
    let hasherSpy = FakeHasher()
    let extractorSpy = FakeArchiveExtractor()
    let bundleVerifierSpy = FakeBundleVerifier()
    let signatureVerifierSpy = FakeSignatureVerifier()
    let installerSpy = FakeInstaller()
    var updateInfrastructure: UpdateControllerInfrastructure?
    private let infrastructureRoot: URL?

    var downloader: UpdateDownloading { downloaderSpy }
    var hasher: UpdateHashing { hasherSpy }
    var extractor: UpdateArchiveExtracting { extractorSpy }
    var bundleVerifier: UpdateBundleVerifying { bundleVerifierSpy }
    var signatureVerifier: UpdateSignatureVerifying { signatureVerifierSpy }
    var installer: UpdateInstalling { installerSpy }

    init(infrastructureAvailable: Bool = true) {
        hasherSpy.hash = "ABC123"
        guard infrastructureAvailable else {
            infrastructureRoot = nil
            updateInfrastructure = nil
            return
        }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-controller-legacy-\(UUID().uuidString)", isDirectory: true)
        infrastructureRoot = root
        let identity = UpdateProcessIdentity(pid: 79_001, startSeconds: 101, startMicroseconds: 102)
        do {
            let store = try UpdateArtifactStore(root: root)
            let coordinator = try UpdateTransactionCoordinator(
                root: root,
                ownerIdentity: identity,
                identityChecker: D3IdentityChecker(identity: identity)
            )
            updateInfrastructure = UpdateControllerInfrastructure(
                transactionCoordinator: coordinator,
                artifactStore: store
            )
        } catch {
            updateInfrastructure = nil
        }
    }

    deinit {
        if let infrastructureRoot {
            try? FileManager.default.removeItem(at: infrastructureRoot)
        }
    }
}

@MainActor
private final class FakeDownloader: UpdateDownloading {
    private(set) var downloadURLs: [URL] = []
    private(set) var destinationURLs: [URL] = []
    private(set) var pendingVersions: [String] = []
    private var continuations: [String: CheckedContinuation<Void, Error>] = [:]
    var error: Error?
    var failuresByVersion: [String: Error] = [:]
    var suspendsDownloads = false

    func download(from url: URL, to destination: URL) async throws {
        downloadURLs.append(url)
        destinationURLs.append(destination)
        let version = url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "nusto-", with: "")
        if let versionError = failuresByVersion[version] {
            throw versionError
        }
        if let error {
            throw error
        }
        if suspendsDownloads {
            pendingVersions.append(version)
            return try await withCheckedThrowingContinuation { continuation in
                continuations[version] = continuation
            }
        }
    }

    func resume(version: String, with url: URL) {
        pendingVersions.removeAll { $0 == version }
        continuations.removeValue(forKey: version)?.resume()
    }

    func resume(version: String, throwing error: Error) {
        pendingVersions.removeAll { $0 == version }
        continuations.removeValue(forKey: version)?.resume(throwing: error)
    }
}

private final class FakeHasher: UpdateHashing {
    private(set) var fileURLs: [URL] = []
    var hash = "ABC123"
    var error: Error?

    func sha256Hex(of fileURL: URL) throws -> String {
        fileURLs.append(fileURL)
        if let error {
            throw error
        }
        return hash
    }
}

private final class FakeArchiveExtractor: UpdateArchiveExtracting {
    struct Call: Equatable {
        let zipURL: URL
        let version: String
    }

    private(set) var calls: [Call] = []
    var resultURL = URL(fileURLWithPath: "/tmp/Nusto.app")
    var error: Error?

    func extractApp(from zipURL: URL, version: String, stagingRoot: URL) throws -> URL {
        calls.append(Call(zipURL: zipURL, version: version))
        if let error {
            throw error
        }
        resultURL = stagingRoot.appendingPathComponent("Nusto.app", isDirectory: true)
        try FileManager.default.createDirectory(
            at: resultURL,
            withIntermediateDirectories: false
        )
        return resultURL
    }
}

private final class FakeBundleVerifier: UpdateBundleVerifying {
    struct Call: Equatable {
        let appURL: URL
        let expectedBundleID: String
        let targetVersion: String
        let currentVersion: String
    }

    private(set) var calls: [Call] = []
    var error: Error?
    var beforeVerify: ((URL) throws -> Void)?
    var afterVerify: ((URL) throws -> Void)?

    func verifyBundle(
        at appURL: URL,
        expectedBundleID: String,
        targetVersion: String,
        currentVersion: String
    ) throws {
        try beforeVerify?(appURL)
        calls.append(Call(
            appURL: appURL,
            expectedBundleID: expectedBundleID,
            targetVersion: targetVersion,
            currentVersion: currentVersion
        ))
        if let error {
            throw error
        }
        try afterVerify?(appURL)
    }
}

private final class FakeSignatureVerifier: UpdateSignatureVerifying {
    struct Call: Equatable {
        let appURL: URL
        let requirement: UpdateSigningRequirement
    }

    private(set) var calls: [Call] = []
    var error: Error?
    var beforeVerify: ((URL) throws -> Void)?
    var afterVerify: ((URL) throws -> Void)?

    func verifySignature(at appURL: URL, requirement: UpdateSigningRequirement) throws {
        try beforeVerify?(appURL)
        calls.append(Call(appURL: appURL, requirement: requirement))
        if let error {
            throw error
        }
        try afterVerify?(appURL)
    }
}

private final class FakeInstaller: UpdateInstalling {
    private(set) var readyUpdates: [UpdateReady] = []
    private(set) var transactionIDs: [UUID] = []
    var error: Error?
    private var installWaiters: [CheckedContinuation<Void, Never>] = []

    func installAndRelaunch(ready: UpdateReady, lease: UpdateTransactionLease) async throws {
        readyUpdates.append(ready)
        transactionIDs.append(await lease.transactionID)
        let waiters = installWaiters
        installWaiters.removeAll()
        waiters.forEach { $0.resume() }
        if let error {
            throw error
        }
    }

    func waitForInstallAttempt() async {
        if !readyUpdates.isEmpty { return }
        await withCheckedContinuation { continuation in
            installWaiters.append(continuation)
        }
    }
}

@MainActor
private final class D3UpdateEnvironment: UpdateControllerEnvironment {
    let currentVersion = "0.1.0"
    let expectedBundleID = "ai.nusto.Nusto"
    let signingRequirement = UpdateSigningRequirement(
        teamID: "TEAM123",
        commonName: "Developer ID Application: Nusto"
    )
    let transactionCoordinator: UpdateTransactionCoordinator
    let artifactStore: UpdateArtifactStore
    let downloaderSpy: D3Downloader
    let hasherSpy = FakeHasher()
    let extractorSpy = D3ArchiveExtractor()
    let bundleVerifierSpy = FakeBundleVerifier()
    let signatureVerifierSpy = FakeSignatureVerifier()
    let installerSpy = FakeInstaller()

    var downloader: UpdateDownloading { downloaderSpy }
    var hasher: UpdateHashing { hasherSpy }
    var extractor: UpdateArchiveExtracting { extractorSpy }
    var bundleVerifier: UpdateBundleVerifying { bundleVerifierSpy }
    var signatureVerifier: UpdateSignatureVerifying { signatureVerifierSpy }
    var installer: UpdateInstalling { installerSpy }
    var updateInfrastructure: UpdateControllerInfrastructure? {
        UpdateControllerInfrastructure(
            transactionCoordinator: transactionCoordinator,
            artifactStore: artifactStore
        )
    }

    init(
        root: URL,
        artifactRoot: URL? = nil,
        identity: UpdateProcessIdentity,
        checker: UpdateProcessIdentityChecking,
        downloader: D3Downloader,
        events: D3LifecycleEvents? = nil,
        systemCalls suppliedSystemCalls: UpdateArtifactStoreSystemCalls = .live,
        afterArtifactStoreInitialization: (() throws -> Void)? = nil,
        coordinatorObserve: @escaping @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void = { _ in }
    ) throws {
        var systemCalls = suppliedSystemCalls
        let suppliedObserve = systemCalls.observe
        systemCalls.observe = { event in
            try suppliedObserve(event)
            if case .beforeAllocate = event {
                events?.append(.artifactAllocationStarted)
            }
        }
        let artifactStore = try UpdateArtifactStore(
            root: artifactRoot ?? root,
            systemCalls: systemCalls
        )
        try afterArtifactStoreInitialization?()
        let transactionCoordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: identity,
            identityChecker: checker,
            observe: { event in
                try coordinatorObserve(event)
                switch event {
                case .manifestFileSynced:
                    events?.append(.manifestFileSynced)
                case .manifestDirectorySynced:
                    events?.append(.manifestDirectorySynced)
                default:
                    break
                }
            }
        )
        self.artifactStore = artifactStore
        self.transactionCoordinator = transactionCoordinator
        downloaderSpy = downloader
        hasherSpy.hash = "ABC123"
    }
}

@MainActor
private final class D3Downloader: UpdateDownloading {
    struct Call: Equatable {
        let source: URL
        let destination: URL?
    }

    private(set) var calls: [Call] = []
    private let events: D3LifecycleEvents?
    var payload = Data("archive".utf8)
    var error: Error?
    var suspendsDownload = false
    private var continuation: CheckedContinuation<Void, Error>?
    private(set) var isPending = false

    init(events: D3LifecycleEvents? = nil) {
        self.events = events
    }

    func download(from url: URL, to destination: URL) async throws {
        calls.append(Call(source: url, destination: destination))
        events?.append(.downloadStarted)
        try payload.write(to: destination)
        if let error {
            throw error
        }
        if suspendsDownload {
            isPending = true
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
            }
            isPending = false
        }
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }
}

private final class D3ArchiveExtractor: UpdateArchiveExtracting {
    struct Call: Equatable {
        let zipURL: URL
        let version: String
        let stagingRoot: URL
    }

    private(set) var calls: [Call] = []
    var error: Error?
    var redirectedResultURL: URL?
    var afterExtraction: ((URL) throws -> Void)?

    func extractApp(from zipURL: URL, version: String, stagingRoot: URL) throws -> URL {
        calls.append(Call(zipURL: zipURL, version: version, stagingRoot: stagingRoot))
        if let error {
            throw error
        }
        try FileManager.default.createDirectory(
            at: stagingRoot.appendingPathComponent("Nusto.app", isDirectory: true),
            withIntermediateDirectories: false
        )
        try afterExtraction?(stagingRoot)
        return redirectedResultURL
            ?? stagingRoot.appendingPathComponent("Nusto.app", isDirectory: true)
    }
}

private final class D3IdentityChecker: UpdateProcessIdentityChecking, @unchecked Sendable {
    private let identity: UpdateProcessIdentity

    init(identity: UpdateProcessIdentity) {
        self.identity = identity
    }

    func status(for pid: Int32) -> UpdateProcessStatus {
        pid == identity.pid ? .live(identity) : .absent
    }
}

private final class D3StatusChecker: UpdateProcessIdentityChecking, @unchecked Sendable {
    private let statuses: [Int32: UpdateProcessStatus]

    init(statuses: [Int32: UpdateProcessStatus]) {
        self.statuses = statuses
    }

    func status(for pid: Int32) -> UpdateProcessStatus {
        statuses[pid] ?? .unknown
    }
}

private final class D3MutableStatusChecker: UpdateProcessIdentityChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var statuses: [Int32: UpdateProcessStatus]

    init(statuses: [Int32: UpdateProcessStatus]) {
        self.statuses = statuses
    }

    func set(_ status: UpdateProcessStatus, for pid: Int32) {
        lock.withLock { statuses[pid] = status }
    }

    func status(for pid: Int32) -> UpdateProcessStatus {
        lock.withLock { statuses[pid] ?? .unknown }
    }
}

private final class D3TerminalPublicationFailure: @unchecked Sendable {
    private let lock = NSLock()
    private var isArmed = false

    func arm() {
        lock.withLock { isArmed = true }
    }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [weak self] event in
            guard case .manifestFileSynced = event,
                  self?.lock.withLock({ self?.isArmed == true }) == true else {
                return
            }
            throw TestError("terminal publication unavailable")
        }
    }
}

private final class D3ReadyTransitionStagingReplacement: @unchecked Sendable {
    private let root: URL
    private let outside: URL
    private let lock = NSLock()
    private var replaced = false

    init(root: URL, outside: URL) {
        self.root = root
        self.outside = outside
    }

    var didReplace: Bool {
        lock.withLock { replaced }
    }

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [weak self] event in
            guard case .manifestDirectorySynced = event else { return }
            try self?.replaceIfReady()
        }
    }

    private func replaceIfReady() throws {
        try lock.withLock {
            guard !replaced,
                  let manifest = try? loadD3Manifest(root: root),
                  manifest.phase == .ready else {
                return
            }
            try replaceD3StagingWithSymlink(manifest.stagingRoot, to: outside)
            replaced = true
        }
    }
}

private struct D3FailedCleanupCanonicalABAFailure: Error {}

private final class D3FailedCleanupCanonicalABA: @unchecked Sendable {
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
            throw D3FailedCleanupCanonicalABAFailure()
        }
    }
}

private struct D3FailedCleanupPostRenameCanonicalABAFailure: Error {}

private final class D3FailedCleanupPostRenameCanonicalABA: @unchecked Sendable {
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
            throw D3FailedCleanupPostRenameCanonicalABAFailure()
        }
    }
}

private final class D3LifecycleEvents: @unchecked Sendable {
    enum Event: Equatable {
        case artifactAllocationStarted
        case manifestFileSynced
        case manifestDirectorySynced
        case downloadStarted
    }

    private let lock = NSLock()
    private var events: [Event] = []

    var snapshot: [Event] {
        lock.withLock { events }
    }

    func append(_ event: Event) {
        lock.withLock { events.append(event) }
    }
}

private final class D3RegistrationSyncFailure: @unchecked Sendable {
    private let lock = NSLock()
    private var fileSyncCount = 0

    var observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void {
        { [self] event in
            guard case .manifestFileSynced = event else { return }
            let shouldThrow = lock.withLock {
                fileSyncCount += 1
                return fileSyncCount == 2
            }
            if shouldThrow {
                throw TestError("registration sync unavailable")
            }
        }
    }
}

private func makeD3TemporaryDirectory() throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("nusto-controller-d3-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private func d3FileIdentity(_ url: URL) throws -> UpdateFilesystemIdentity {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return UpdateFilesystemIdentity(
        device: try XCTUnwrap((attributes[.systemNumber] as? NSNumber)?.uint64Value),
        inode: try XCTUnwrap((attributes[.systemFileNumber] as? NSNumber)?.uint64Value)
    )
}

private func replaceD3StagingWithSymlink(_ stagingRoot: URL, to outside: URL) throws {
    let outsideApp = outside.appendingPathComponent("Nusto.app", isDirectory: true)
    if !FileManager.default.fileExists(atPath: outsideApp.path) {
        try FileManager.default.createDirectory(at: outsideApp, withIntermediateDirectories: false)
    }
    let displaced = stagingRoot.deletingLastPathComponent()
        .appendingPathComponent("displaced-staging-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.moveItem(at: stagingRoot, to: displaced)
    try FileManager.default.createSymbolicLink(at: stagingRoot, withDestinationURL: outside)
}

private func seedD3Transaction(
    root: URL,
    identity: UpdateProcessIdentity,
    version: String = "0.2.0",
    phase: UpdateTransactionPhase,
    registerRoot: Bool
) async throws -> URL {
    let store = try UpdateArtifactStore(root: root)
    let coordinator = try UpdateTransactionCoordinator(
        root: root,
        ownerIdentity: identity,
        identityChecker: D3StatusChecker(statuses: [identity.pid: .live(identity)])
    )
    guard case .new(let lease) = try await coordinator.acquire(version: version, sha: "ABC123") else {
        throw TestError("expected seed lease")
    }
    let transactionID = await lease.transactionID
    let transactionRoot = try store.allocate(transactionID: transactionID)
    if registerRoot {
        _ = try await lease.registerOwnedArtifacts([transactionRoot], using: store)
    }
    try Data("stale archive".utf8).write(to: transactionRoot.appendingPathComponent("update.zip"))
    let stagedApp = transactionRoot
        .appendingPathComponent("Staging/Nusto.app", isDirectory: true)
    try FileManager.default.createDirectory(at: stagedApp, withIntermediateDirectories: true)
    try await lease.transition(to: phase)
    return transactionRoot
}

private func seedD3CompletedInstallingTransaction(
    root: URL,
    identity: UpdateProcessIdentity,
    version: String
) async throws {
    let store = try UpdateArtifactStore(root: root)
    let coordinator = try UpdateTransactionCoordinator(
        root: root,
        ownerIdentity: identity,
        identityChecker: D3StatusChecker(statuses: [identity.pid: .live(identity)])
    )
    guard case .new(let lease) = try await coordinator.acquire(
        version: version,
        sha: "ABC123"
    ) else {
        throw TestError("expected seed lease")
    }
    let transactionID = await lease.transactionID
    let transactionRoot = try store.allocate(transactionID: transactionID)
    let registered = try await lease.registerOwnedArtifacts([transactionRoot], using: store)
    let transactionRecord = try XCTUnwrap(registered.first)
    try Data("stale archive".utf8).write(
        to: transactionRoot.appendingPathComponent("update.zip")
    )
    let stagingRoot = transactionRoot.appendingPathComponent("Staging", isDirectory: true)
    let stagedApp = stagingRoot.appendingPathComponent("Nusto.app", isDirectory: true)
    try FileManager.default.createDirectory(at: stagedApp, withIntermediateDirectories: true)
    let installerScript = transactionRoot.appendingPathComponent("install.zsh")
    try Data("#!/bin/zsh\n".utf8).write(to: installerScript)
    try await lease.transition(to: .ready)
    let context = try await lease.readyInstallContext()
    try await lease.handoffForInstall(
        to: identity,
        token: UUID(),
        transactionRootIdentity: UpdateFilesystemIdentity(
            device: transactionRecord.device,
            inode: transactionRecord.inode
        ),
        stagingRootIdentity: try d3FileIdentity(stagingRoot),
        stagedAppIdentity: try d3FileIdentity(stagedApp),
        installerScriptIdentity: try d3FileIdentity(installerScript),
        updatesRootIdentity: coordinator.rootIdentity,
        canonicalLockIdentity: context.canonicalLockIdentity,
        lockRetirementDestination: ".transaction-retired-\(UUID().uuidString)"
    )
    try FileManager.default.removeItem(at: transactionRoot)
}

@MainActor
private final class D3ControllerFixture {
    let root: URL
    let downloader: D3Downloader
    let environment: D3UpdateEnvironment
    let controller: UpdateController

    init(systemCalls: UpdateArtifactStoreSystemCalls = .live) throws {
        root = try makeD3TemporaryDirectory()
        let identity = try XCTUnwrap(UpdateProcessIdentity.current())
        downloader = D3Downloader()
        environment = try D3UpdateEnvironment(
            root: root,
            identity: identity,
            checker: D3IdentityChecker(identity: identity),
            downloader: downloader,
            systemCalls: systemCalls
        )
        controller = UpdateController(environment: environment)
    }

    func removeRoot() {
        try? FileManager.default.removeItem(at: root)
    }
}

private func loadD3Manifest(root: URL) throws -> UpdateTransactionManifest {
    try JSONDecoder().decode(
        UpdateTransactionManifest.self,
        from: Data(contentsOf: root
            .appendingPathComponent(".transaction-lock", isDirectory: true)
            .appendingPathComponent("manifest.json"))
    )
}

private func assertD3RootWasQuarantined(
    _ transactionRoot: URL,
    root: URL,
    store: UpdateArtifactStore,
    expectedPayload: Data,
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    XCTAssertFalse(FileManager.default.fileExists(atPath: transactionRoot.path), file: file, line: line)
    let manifest = try loadD3Manifest(root: root)
    XCTAssertEqual(manifest.phase, .finished, file: file, line: line)
    let record = try XCTUnwrap(
        manifest.quarantineRecords.first(where: {
            $0.originalRelativeName == transactionRoot.lastPathComponent
        }),
        file: file,
        line: line
    )
    guard case .quarantine(let quarantineRoot) = try store.locatePersistedArtifact(record) else {
        return XCTFail("expected exact root in quarantine", file: file, line: line)
    }
    XCTAssertEqual(
        try Data(contentsOf: quarantineRoot.appendingPathComponent("update.zip")),
        expectedPayload,
        file: file,
        line: line
    )
}

@MainActor
private func assertD3TransactionWasQuarantined(
    _ fixture: D3ControllerFixture,
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    let destination = try XCTUnwrap(
        fixture.downloader.calls.first?.destination,
        file: file,
        line: line
    )
    let activeRoot = destination.deletingLastPathComponent()
    XCTAssertFalse(FileManager.default.fileExists(atPath: activeRoot.path), file: file, line: line)
    let manifestURL = fixture.root
        .appendingPathComponent(".transaction-lock", isDirectory: true)
        .appendingPathComponent("manifest.json")
    let manifest = try JSONDecoder().decode(
        UpdateTransactionManifest.self,
        from: Data(contentsOf: manifestURL)
    )
    XCTAssertEqual(manifest.phase, .finished, file: file, line: line)
    let record = try XCTUnwrap(manifest.quarantineRecords.last, file: file, line: line)
    guard case .quarantine(let quarantinedRoot) = try fixture.environment.artifactStore.locatePersistedArtifact(record) else {
        return XCTFail("expected exact registered root in quarantine", file: file, line: line)
    }
    XCTAssertEqual(
        try Data(contentsOf: quarantinedRoot.appendingPathComponent("update.zip")),
        fixture.downloader.payload,
        file: file,
        line: line
    )
}

private struct TestError: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? {
        message
    }
}

private func waitUntil(
    timeoutNanoseconds: UInt64 = 1_000_000_000,
    condition: @escaping @MainActor () -> Bool
) async {
    let start = ContinuousClock.now
    while !(await condition()) {
        if start.duration(to: .now) > .nanoseconds(Int64(timeoutNanoseconds)) {
            return
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
}
