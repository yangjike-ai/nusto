import Darwin
import Foundation
import XCTest
@testable import Nusto

@MainActor
final class UpdateInstallerTests: XCTestCase {
    func testLiveLauncherReturnsExactPIDAndStartIdentity() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-installer-launcher-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let scriptURL = root.appendingPathComponent("sleep.zsh")
        try "#!/bin/zsh\nsleep 30\n".write(to: scriptURL, atomically: false, encoding: .utf8)

        let helper = try ZshUpdateInstallProcessLauncher().launch(scriptURL: scriptURL)
        defer {
            helper.terminate()
            helper.waitUntilExit()
        }

        XCTAssertEqual(UpdateProcessIdentity.lookup(pid: helper.identity.pid), helper.identity)
    }

    func testLauncherIdentityLookupFailureTerminatesAndWaitsForProcess() {
        let process = RecordingInstallProcess(pid: 4321)
        let launcher = ZshUpdateInstallProcessLauncher(
            processFactory: { process },
            identityLookup: { _ in nil }
        )

        XCTAssertThrowsError(try launcher.launch(scriptURL: URL(fileURLWithPath: "/tmp/install.zsh")))
        XCTAssertTrue(process.didRun)
        XCTAssertTrue(process.didTerminate)
        XCTAssertTrue(process.didWaitUntilExit)
    }

    func testInstallerLaunchesThenDurablyHandsOffThenTerminates() async throws {
        let events = InstallerEvents()
        let fixture = try await InstallerTransactionFixture(events: events)
        defer { fixture.remove() }
        let helper = RecordingLaunchedHelper()
        let launcher = RecordingProcessLauncher(helper: helper) {
            events.append(.helperLaunched)
        }
        let installer = HelperScriptUpdateInstaller(
            currentAppURLProvider: { fixture.currentAppURL },
            processIDProvider: { 8_765 },
            processLauncher: launcher,
            appTerminator: { events.append(.appTerminated) }
        )
        events.arm()

        try await installer.installAndRelaunch(ready: fixture.ready, lease: fixture.lease)

        XCTAssertEqual(events.values, [.helperLaunched, .ownershipHandedOff, .appTerminated])
        XCTAssertEqual(launcher.launchedScriptURLs, [fixture.manifest.installerScriptURL])
        let attributes = try FileManager.default.attributesOfItem(
            atPath: fixture.manifest.installerScriptURL.path
        )
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        let handedOff = try fixture.loadManifest()
        XCTAssertEqual(handedOff.phase, .installing)
        XCTAssertEqual(handedOff.owner, helper.identity)
        XCTAssertNotNil(handedOff.installHandoffToken)
        XCTAssertNotNil(handedOff.stagingRootIdentity)
        XCTAssertNotNil(handedOff.stagedAppIdentity)
        XCTAssertNotNil(handedOff.installerScriptIdentity)
    }

    func testHandoffFailureTerminatesAndWaitsHelperWithoutTerminatingAppOrMovingReadyPayload() async throws {
        let events = InstallerEvents()
        let fault = HandoffWriteFault(events: events)
        let fixture = try await InstallerTransactionFixture(events: events) { event in
            try fault.observe(event)
        }
        defer { fixture.remove() }
        let helper = RecordingLaunchedHelper()
        let launcher = RecordingProcessLauncher(helper: helper) {
            events.append(.helperLaunched)
            fault.arm()
        }
        let installer = HelperScriptUpdateInstaller(
            currentAppURLProvider: { fixture.currentAppURL },
            processLauncher: launcher,
            appTerminator: { events.append(.appTerminated) }
        )
        events.arm()

        await XCTAssertThrowsErrorAsync {
            try await installer.installAndRelaunch(ready: fixture.ready, lease: fixture.lease)
        }

        XCTAssertEqual(events.values, [.helperLaunched])
        XCTAssertTrue(helper.didTerminate)
        XCTAssertTrue(helper.didWaitUntilExit)
        XCTAssertEqual(try fixture.loadManifest().phase, .ready)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.ready.stagedAppURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.manifest.downloadRoot.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.lockURL.path))
    }

    func testExistingTransactionScriptFailsClosedWithoutLaunchingOrTerminating() async throws {
        let events = InstallerEvents()
        let fixture = try await InstallerTransactionFixture(events: events)
        defer { fixture.remove() }
        try Data("replacement".utf8).write(to: fixture.manifest.installerScriptURL)
        let launcher = RecordingProcessLauncher(helper: RecordingLaunchedHelper()) {}
        let installer = HelperScriptUpdateInstaller(
            currentAppURLProvider: { fixture.currentAppURL },
            processLauncher: launcher,
            appTerminator: { events.append(.appTerminated) }
        )
        events.arm()

        await XCTAssertThrowsErrorAsync {
            try await installer.installAndRelaunch(ready: fixture.ready, lease: fixture.lease)
        }

        XCTAssertEqual(launcher.launchedScriptURLs, [])
        XCTAssertEqual(events.values, [])
        XCTAssertEqual(try Data(contentsOf: fixture.manifest.installerScriptURL), Data("replacement".utf8))
        XCTAssertEqual(try fixture.loadManifest().phase, .ready)
    }

    func testMismatchedReadyLeaseDoesNotLaunchOrTerminate() async throws {
        let events = InstallerEvents()
        let visible = try await InstallerTransactionFixture(events: events)
        let unrelated = try await InstallerTransactionFixture(events: InstallerEvents())
        defer {
            visible.remove()
            unrelated.remove()
        }
        let launcher = RecordingProcessLauncher(helper: RecordingLaunchedHelper()) {}
        let installer = HelperScriptUpdateInstaller(
            currentAppURLProvider: { visible.currentAppURL },
            processLauncher: launcher,
            appTerminator: { events.append(.appTerminated) }
        )
        events.arm()

        await XCTAssertThrowsErrorAsync {
            try await installer.installAndRelaunch(ready: visible.ready, lease: unrelated.lease)
        }

        XCTAssertEqual(launcher.launchedScriptURLs, [])
        XCTAssertEqual(events.values, [])
        XCTAssertEqual(try visible.loadManifest().phase, .ready)
        XCTAssertTrue(FileManager.default.fileExists(atPath: visible.ready.stagedAppURL.path))
    }

    func testScriptOpenFailureRestoresOldAppAndPreservesTransactionArtifacts() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }

        let result = try sandbox.run(openExit: 7)

        XCTAssertNotEqual(result, 0)
        XCTAssertEqual(try sandbox.currentVersion(), "old")
        XCTAssertEqual(try sandbox.stagedVersion(), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.backupAppURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.manifest.archiveURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.manifest.installerScriptURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.manifest.downloadRoot.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.context.canonicalManifestURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.lockURL.path))
        let trace = try String(contentsOf: sandbox.traceURL, encoding: .utf8)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.openLogURL.path), trace)
        XCTAssertEqual(try String(contentsOf: sandbox.openLogURL, encoding: .utf8), "open\n")
    }

    func testScriptReplacementFailureRestoresOldAppAndPreservesArtifacts() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }

        let result = try sandbox.run(openExit: 0, failMoveAt: 2)

        XCTAssertNotEqual(result, 0)
        XCTAssertEqual(try sandbox.currentVersion(), "old")
        XCTAssertEqual(try sandbox.stagedVersion(), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.backupAppURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.manifest.downloadRoot.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.context.canonicalManifestURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.openLogURL.path))
    }

    func testScriptRejectsMissingMalformedAndMismatchedManifestProofWithoutMutation() throws {
        let mutations: [ScriptProofMutation] = [
            .missingManifest,
            .malformedManifest,
            .readyPhase,
            .wrongToken,
            .wrongTransaction,
            .wrongHelperPID,
        ]
        for mutation in mutations {
            let sandbox = try InstallScriptSandbox()
            defer { sandbox.remove() }

            let result = try sandbox.run(openExit: 0, proofMutation: mutation)

            XCTAssertNotEqual(result, 0, "\(mutation)")
            XCTAssertEqual(try sandbox.currentVersion(), "old", "\(mutation)")
            XCTAssertEqual(try sandbox.stagedVersion(), "new", "\(mutation)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.manifest.downloadRoot.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.openLogURL.path))
        }
    }

    func testScriptRejectsStagingSymlinkAndAncestorReplacementBeforeCurrentMutation() throws {
        for replaceAncestor in [false, true] {
            let sandbox = try InstallScriptSandbox()
            defer { sandbox.remove() }

            let result = try sandbox.run(openExit: 0) { fixture in
                if replaceAncestor {
                    let displaced = fixture.root.appendingPathComponent("displaced-staging", isDirectory: true)
                    try FileManager.default.moveItem(at: fixture.manifest.stagingRoot, to: displaced)
                    try FileManager.default.createSymbolicLink(
                        at: fixture.manifest.stagingRoot,
                        withDestinationURL: displaced
                    )
                } else {
                    let displaced = fixture.root.appendingPathComponent("displaced-app", isDirectory: true)
                    try FileManager.default.moveItem(at: fixture.stagedAppURL, to: displaced)
                    try FileManager.default.createSymbolicLink(
                        at: fixture.stagedAppURL,
                        withDestinationURL: displaced
                    )
                }
            }

            XCTAssertNotEqual(result, 0)
            XCTAssertEqual(try sandbox.currentVersion(), "old")
            XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.backupAppURL.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.openLogURL.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.lockURL.path))
        }
    }

    func testScriptSuccessOpensBeforeCleaningAndDeletesOnlyExactTransactionArtifacts() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }

        let result = try sandbox.run(openExit: 0)

        let trace = try String(contentsOf: sandbox.traceURL, encoding: .utf8)
        XCTAssertEqual(result, 0, trace)
        XCTAssertEqual(try sandbox.currentVersion(), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.backupAppURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.manifest.downloadRoot.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.lockURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.context.candidateJournalURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.unrelatedBackupURL.path))
        XCTAssertEqual(try String(contentsOf: sandbox.openLogURL, encoding: .utf8), "open\n")
    }

    func testScriptSuccessPreservesLockAndUnresolvedRetiredRecordForD5() throws {
        let sandbox = try InstallScriptSandbox(hasUnresolvedRetiredRecord: true)
        defer { sandbox.remove() }

        let result = try sandbox.run(openExit: 0)

        let trace = try String(contentsOf: sandbox.traceURL, encoding: .utf8)
        XCTAssertEqual(result, 0, trace)
        XCTAssertEqual(try sandbox.currentVersion(), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.manifest.downloadRoot.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.context.canonicalManifestURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.lockURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(sandbox.retiredLockURL).path))
    }

    func testScriptWaitsForLiveParentBeforeInstallingOrCleaning() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }

        let result = try sandbox.run(openExit: 0, holdParentFor: 0.5)

        XCTAssertEqual(result, 0)
        XCTAssertEqual(try sandbox.currentVersion(), "new")
    }

    func testScriptSuccessPreservesLockWhenCandidateJournalBecomesUnresolved() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }
        let candidateName = ".transaction-candidate-\(UUID().uuidString)"

        let result = try sandbox.run(openExit: 0) { fixture in
            let object: [String: Any] = [
                "records": [[
                    "candidateRelativeName": candidateName,
                    "state": "intent",
                ]],
            ]
            try JSONSerialization.data(withJSONObject: object).write(
                to: fixture.context.candidateJournalURL
            )
        }

        XCTAssertEqual(result, 0)
        XCTAssertEqual(try sandbox.currentVersion(), "new")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.context.canonicalManifestURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.lockURL.path))
    }

    func testScriptAcceptsCurrentTransactionRecordAfterCarriedRecords() throws {
        let sandbox = try InstallScriptSandbox(hasCarriedQuarantineRecord: true)
        defer { sandbox.remove() }

        let result = try sandbox.run(openExit: 0)
        let trace = try String(contentsOf: sandbox.traceURL, encoding: .utf8)

        XCTAssertEqual(result, 0, trace)
        XCTAssertEqual(try sandbox.currentVersion(), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.manifest.downloadRoot.path))
    }

    func testScriptRejectsReplacedCanonicalLockBeforeMutation() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }

        let result = try sandbox.run(openExit: 0) { fixture in
            let displaced = fixture.root.appendingPathComponent("displaced-lock", isDirectory: true)
            try FileManager.default.moveItem(at: fixture.lockURL, to: displaced)
            try FileManager.default.createDirectory(at: fixture.lockURL, withIntermediateDirectories: false)
            try FileManager.default.copyItem(
                at: displaced.appendingPathComponent("manifest.json"),
                to: fixture.context.canonicalManifestURL
            )
        }

        XCTAssertNotEqual(result, 0)
        XCTAssertEqual(try sandbox.currentVersion(), "old")
        XCTAssertEqual(try sandbox.stagedVersion(), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.openLogURL.path))
    }
}

private enum InstallerEvent: Equatable {
    case helperLaunched
    case ownershipHandedOff
    case appTerminated
}

private final class InstallerEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var isArmed = false
    private var storage: [InstallerEvent] = []

    var values: [InstallerEvent] {
        lock.withLock { storage }
    }

    func arm() {
        lock.withLock {
            storage.removeAll()
            isArmed = true
        }
    }

    func append(_ event: InstallerEvent) {
        lock.withLock {
            if isArmed { storage.append(event) }
        }
    }
}

private final class HandoffWriteFault: @unchecked Sendable {
    private let lock = NSLock()
    private var isArmed = false
    private let events: InstallerEvents

    init(events: InstallerEvents) {
        self.events = events
    }

    func arm() {
        lock.withLock { isArmed = true }
    }

    func observe(_ event: UpdateTransactionCoordinatorEvent) throws {
        guard case .manifestFileSynced = event else { return }
        let shouldFail = lock.withLock { isArmed }
        if shouldFail { throw TestError("handoff sync failed") }
        events.append(.ownershipHandedOff)
    }
}

@MainActor
private final class InstallerTransactionFixture {
    let root: URL
    let lockURL: URL
    let currentAppURL: URL
    let ready: UpdateReady
    let lease: UpdateTransactionLease
    let manifest: UpdateTransactionManifest
    private let coordinator: UpdateTransactionCoordinator

    init(
        events: InstallerEvents,
        observe suppliedObserve: @escaping @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void = { _ in }
    ) async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-installer-transaction-\(UUID())", isDirectory: true)
        let store = try UpdateArtifactStore(root: root)
        let owner = UpdateProcessIdentity(pid: 31_001, startSeconds: 32, startMicroseconds: 33)
        coordinator = try UpdateTransactionCoordinator(
            root: root,
            ownerIdentity: owner,
            identityChecker: InstallerIdentityChecker(owner: owner),
            observe: { event in
                if case .manifestDirectorySynced = event {
                    events.append(.ownershipHandedOff)
                }
                try suppliedObserve(event)
            }
        )
        guard case .new(let acquiredLease) = try await coordinator.acquire(version: "2.0.0", sha: "abc") else {
            throw TestError("expected new lease")
        }
        lease = acquiredLease
        let transactionRoot = try store.allocate(transactionID: await lease.transactionID)
        _ = try await lease.registerOwnedArtifacts([transactionRoot], using: store)
        let initialManifest = try Self.loadManifest(root: root)
        try Data("archive".utf8).write(to: initialManifest.archiveURL)
        try FileManager.default.createDirectory(
            at: initialManifest.stagingRoot,
            withIntermediateDirectories: false
        )
        let stagedAppURL = initialManifest.stagingRoot
            .appendingPathComponent("Nusto.app", isDirectory: true)
        try FileManager.default.createDirectory(at: stagedAppURL, withIntermediateDirectories: false)
        try Data("new".utf8).write(to: stagedAppURL.appendingPathComponent("version"))
        try await lease.transition(to: .verifying)
        try await lease.transition(to: .staging)
        try await lease.transition(to: .ready)
        manifest = try Self.loadManifest(root: root)
        lockURL = root.appendingPathComponent(".transaction-lock", isDirectory: true)
        currentAppURL = root
            .appendingPathComponent("Installed", isDirectory: true)
            .appendingPathComponent("Nusto.app", isDirectory: true)
        try FileManager.default.createDirectory(at: currentAppURL, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: currentAppURL.appendingPathComponent("version"))
        ready = UpdateReady(
            currentVersion: "1.0.0",
            targetVersion: "2.0.0",
            notes: nil,
            mandatory: false,
            minSupportedVersion: nil,
            stagedAppURL: stagedAppURL,
            publishedAt: nil
        )
    }

    func loadManifest() throws -> UpdateTransactionManifest {
        try Self.loadManifest(root: root)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    private static func loadManifest(root: URL) throws -> UpdateTransactionManifest {
        let url = root.appendingPathComponent(".transaction-lock/manifest.json")
        return try JSONDecoder().decode(UpdateTransactionManifest.self, from: Data(contentsOf: url))
    }
}

private struct InstallerIdentityChecker: UpdateProcessIdentityChecking {
    let owner: UpdateProcessIdentity

    func status(for pid: Int32) -> UpdateProcessStatus {
        pid == owner.pid ? .live(owner) : .absent
    }
}

private enum ScriptProofMutation {
    case none
    case missingManifest
    case malformedManifest
    case readyPhase
    case wrongToken
    case wrongTransaction
    case wrongHelperPID

}

private final class InstallScriptSandbox {
    let root: URL
    let lockURL: URL
    let currentAppURL: URL
    let backupAppURL: URL
    let stagedAppURL: URL
    let openLogURL: URL
    let traceURL: URL
    let unrelatedBackupURL: URL
    let retiredLockURL: URL?
    let manifest: UpdateTransactionManifest
    let context: UpdateReadyInstallContext
    let token = UUID()
    private let openStubURL: URL
    private let moveStubURL: URL
    private let moveCountURL: URL

    init(
        hasUnresolvedRetiredRecord: Bool = false,
        hasCarriedQuarantineRecord: Bool = false
    ) throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-install-script-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let updatesRoot = root.appendingPathComponent("Updates", isDirectory: true)
        try FileManager.default.createDirectory(at: updatesRoot, withIntermediateDirectories: false)
        lockURL = updatesRoot.appendingPathComponent(".transaction-lock", isDirectory: true)
        try FileManager.default.createDirectory(at: lockURL, withIntermediateDirectories: false)
        let candidateJournalURL = updatesRoot.appendingPathComponent(".transaction-candidates.json")
        try Data("{\"records\":[]}".utf8).write(to: candidateJournalURL)

        let transactionID = UUID()
        let transactionRoot = updatesRoot.appendingPathComponent(
            transactionID.uuidString,
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: transactionRoot, withIntermediateDirectories: false)
        let archiveURL = transactionRoot.appendingPathComponent("update.zip")
        try Data("archive".utf8).write(to: archiveURL)
        let stagingRoot = transactionRoot.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: false)
        stagedAppURL = stagingRoot.appendingPathComponent("Nusto.app", isDirectory: true)
        try FileManager.default.createDirectory(at: stagedAppURL, withIntermediateDirectories: false)
        try Data("new".utf8).write(to: stagedAppURL.appendingPathComponent("version"))
        let scriptURL = transactionRoot.appendingPathComponent("install.zsh")
        try Data().write(to: scriptURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: scriptURL.path
        )

        currentAppURL = root
            .appendingPathComponent("Installed", isDirectory: true)
            .appendingPathComponent("Nusto.app", isDirectory: true)
        try FileManager.default.createDirectory(at: currentAppURL, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: currentAppURL.appendingPathComponent("version"))
        backupAppURL = root.appendingPathComponent("Nusto.app.backup-unique", isDirectory: true)
        unrelatedBackupURL = root.appendingPathComponent("Nusto.app.backup-unrelated", isDirectory: true)
        try FileManager.default.createDirectory(at: unrelatedBackupURL, withIntermediateDirectories: false)
        try Data("unrelated".utf8).write(to: unrelatedBackupURL.appendingPathComponent("marker"))
        openLogURL = root.appendingPathComponent("open.log")
        traceURL = root.appendingPathComponent("trace.log")
        openStubURL = root.appendingPathComponent("open-stub.zsh")
        moveStubURL = root.appendingPathComponent("move-stub.zsh")
        moveCountURL = root.appendingPathComponent("move-count")
        try """
        #!/bin/zsh
        [[ -d "$EXPECTED_BACKUP" ]] || exit 91
        [[ -d "$EXPECTED_LOCK" ]] || exit 92
        print -r -- open >> "$OPEN_LOG"
        exit "$OPEN_EXIT"
        """.write(to: openStubURL, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: openStubURL.path
        )
        try """
        #!/bin/zsh
        count=0
        [[ ! -f "$MOVE_COUNT" ]] || count="$(<"$MOVE_COUNT")"
        count=$((count + 1))
        print -r -- "$count" > "$MOVE_COUNT"
        [[ "$count" != "$FAIL_MOVE_AT" ]] || exit 71
        exec /bin/mv "$@"
        """.write(to: moveStubURL, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: moveStubURL.path
        )

        let rootIdentity = try Self.identity(of: transactionRoot, directory: true)
        let ownership = try UpdateArtifactQuarantineRecord(
            originalRelativeName: transactionID.uuidString,
            quarantineRelativeName: UUID().uuidString,
            device: rootIdentity.device,
            inode: rootIdentity.inode
        )
        let retiredRecord: UpdateRetiredLockRecord?
        if hasUnresolvedRetiredRecord {
            let relativeName = ".transaction-candidate-\(UUID().uuidString)"
            let url = updatesRoot.appendingPathComponent(relativeName, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            let identity = try Self.identity(of: url, directory: true)
            retiredRecord = try UpdateRetiredLockRecord(
                relativeName: relativeName,
                device: identity.device,
                inode: identity.inode
            )
            retiredLockURL = url
        } else {
            retiredRecord = nil
            retiredLockURL = nil
        }
        let carriedRecord: UpdateArtifactQuarantineRecord?
        if hasCarriedQuarantineRecord {
            carriedRecord = try UpdateArtifactQuarantineRecord(
                originalRelativeName: UUID().uuidString,
                quarantineRelativeName: UUID().uuidString,
                device: rootIdentity.device,
                inode: rootIdentity.inode + 1
            )
        } else {
            carriedRecord = nil
        }
        manifest = UpdateTransactionManifest(
            transactionID: transactionID,
            leaseGeneration: UUID(),
            gateIdentity: nil,
            owner: UpdateProcessIdentity(pid: 1, startSeconds: 1, startMicroseconds: 1),
            targetVersion: "2.0.0",
            expectedSHA256: "abc",
            phase: .ready,
            downloadRoot: transactionRoot,
            archiveURL: archiveURL,
            stagingRoot: stagingRoot,
            installerScriptURL: scriptURL,
            startedAt: Date(),
            updatedAt: Date(),
            quarantineRecords: carriedRecord.map { [$0, ownership] } ?? [ownership],
            retiredLockRecords: retiredRecord.map { [$0] } ?? []
        )
        context = UpdateReadyInstallContext(
            manifest: manifest,
            canonicalManifestURL: lockURL.appendingPathComponent("manifest.json"),
            canonicalLockIdentity: try Self.identity(of: lockURL, directory: true),
            candidateJournalURL: candidateJournalURL,
            candidateJournalIdentity: try Self.identity(of: candidateJournalURL, directory: false),
            hasUnresolvedCandidateRecords: false
        )
    }

    func run(
        openExit: Int32,
        proofMutation: ScriptProofMutation = .none,
        failMoveAt: Int? = nil,
        holdParentFor: TimeInterval = 0,
        beforeParentExit: (InstallScriptSandbox) throws -> Void = { _ in }
    ) throws -> Int32 {
        let parent = Process()
        parent.executableURL = URL(fileURLWithPath: "/bin/sleep")
        parent.arguments = ["30"]
        try parent.run()
        defer {
            if parent.isRunning { parent.terminate() }
            parent.waitUntilExit()
        }
        let script = InstallScriptBuilder.script(
            currentPID: parent.processIdentifier,
            currentAppURL: currentAppURL,
            backupAppURL: backupAppURL,
            context: context,
            token: token,
            openExecutableURL: openStubURL,
            moveExecutableURL: failMoveAt == nil
                ? URL(fileURLWithPath: "/bin/mv")
                : moveStubURL
        )
        try script.write(
            to: manifest.installerScriptURL,
            atomically: false,
            encoding: .utf8
        )
        let scriptIdentity = try Self.identity(
            of: manifest.installerScriptURL,
            directory: false
        )
        let stagingIdentity = try Self.identity(of: manifest.stagingRoot, directory: true)
        let stagedIdentity = try Self.identity(of: stagedAppURL, directory: true)

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/zsh")
        helper.arguments = ["-x", manifest.installerScriptURL.path]
        helper.environment = ProcessInfo.processInfo.environment.merging([
            "EXPECTED_BACKUP": backupAppURL.path,
            "EXPECTED_LOCK": lockURL.path,
            "OPEN_LOG": openLogURL.path,
            "OPEN_EXIT": String(openExit),
            "MOVE_COUNT": moveCountURL.path,
            "FAIL_MOVE_AT": String(failMoveAt ?? -1),
        ]) { _, supplied in supplied }
        FileManager.default.createFile(atPath: traceURL.path, contents: nil)
        let traceHandle = try FileHandle(forWritingTo: traceURL)
        helper.standardError = traceHandle
        try helper.run()
        let helperIdentity = try XCTUnwrap(
            UpdateProcessIdentity.lookup(pid: helper.processIdentifier)
        )
        var handedOff = manifest
        handedOff.phase = .installing
        handedOff.owner = helperIdentity
        handedOff.installHandoffToken = token
        handedOff.transactionRootIdentity = try Self.identity(
            of: handedOff.downloadRoot,
            directory: true
        )
        handedOff.stagingRootIdentity = stagingIdentity
        handedOff.stagedAppIdentity = stagedIdentity
        handedOff.installerScriptIdentity = scriptIdentity
        handedOff.leaseGeneration = UUID()
        handedOff.updatedAt = Date()
        switch proofMutation {
        case .none:
            try JSONEncoder().encode(handedOff).write(to: context.canonicalManifestURL, options: .atomic)
        case .missingManifest:
            break
        case .malformedManifest:
            try Data("{".utf8).write(to: context.canonicalManifestURL)
        case .readyPhase, .wrongToken, .wrongTransaction, .wrongHelperPID:
            var object = try XCTUnwrap(
                JSONSerialization.jsonObject(with: JSONEncoder().encode(handedOff)) as? [String: Any]
            )
            switch proofMutation {
            case .readyPhase:
                object["phase"] = "ready"
            case .wrongToken:
                object["installHandoffToken"] = UUID().uuidString
            case .wrongTransaction:
                object["transactionID"] = UUID().uuidString
            case .wrongHelperPID:
                var owner = try XCTUnwrap(object["owner"] as? [String: Any])
                owner["pid"] = Int(helper.processIdentifier) + 1
                object["owner"] = owner
            default:
                break
            }
            try JSONSerialization.data(withJSONObject: object).write(
                to: context.canonicalManifestURL,
                options: .atomic
            )
        }
        try beforeParentExit(self)
        if holdParentFor > 0 {
            Thread.sleep(forTimeInterval: holdParentFor)
            guard try currentVersion() == "old",
                  try stagedVersion() == "new",
                  !FileManager.default.fileExists(atPath: openLogURL.path) else {
                throw TestError("helper mutated files while the parent was live")
            }
        }
        parent.terminate()
        parent.waitUntilExit()
        helper.waitUntilExit()
        try traceHandle.close()
        return helper.terminationStatus
    }

    func currentVersion() throws -> String {
        try String(contentsOf: currentAppURL.appendingPathComponent("version"), encoding: .utf8)
    }

    func stagedVersion() throws -> String {
        try String(contentsOf: stagedAppURL.appendingPathComponent("version"), encoding: .utf8)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    private static func identity(of url: URL, directory: Bool) throws -> UpdateFilesystemIdentity {
        var info = stat()
        guard url.path.withCString({ Darwin.lstat($0, &info) }) == 0,
              (info.st_mode & S_IFMT) == (directory ? S_IFDIR : S_IFREG) else {
            throw TestError("identity unavailable for \(url.path)")
        }
        return UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino)
        )
    }
}

private final class RecordingProcessLauncher: UpdateInstallProcessLaunching {
    private(set) var launchedScriptURLs: [URL] = []
    private let helper: RecordingLaunchedHelper
    private let onLaunch: () -> Void

    init(helper: RecordingLaunchedHelper, onLaunch: @escaping () -> Void) {
        self.helper = helper
        self.onLaunch = onLaunch
    }

    func launch(scriptURL: URL) throws -> any LaunchedUpdateHelper {
        launchedScriptURLs.append(scriptURL)
        onLaunch()
        return helper
    }
}

private final class RecordingLaunchedHelper: LaunchedUpdateHelper {
    let identity = UpdateProcessIdentity(pid: 9_876, startSeconds: 10, startMicroseconds: 11)
    private(set) var didTerminate = false
    private(set) var didWaitUntilExit = false

    func terminate() { didTerminate = true }
    func waitUntilExit() { didWaitUntilExit = true }
}

private final class RecordingInstallProcess: UpdateInstallProcessRunning {
    var executableURL: URL?
    var arguments: [String]?
    let processIdentifier: Int32
    private(set) var didRun = false
    private(set) var didTerminate = false
    private(set) var didWaitUntilExit = false

    init(pid: Int32) { processIdentifier = pid }
    func run() throws { didRun = true }
    func terminate() { didTerminate = true }
    func waitUntilExit() { didWaitUntilExit = true }
}

private struct TestError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private func XCTAssertThrowsErrorAsync<T>(
    _ expression: () async throws -> T,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        _ = try await expression()
        XCTFail("Expected error", file: file, line: line)
    } catch {}
}
