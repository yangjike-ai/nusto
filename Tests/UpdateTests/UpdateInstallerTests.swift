import Darwin
import Foundation
import XCTest
@testable import Nusto

@MainActor
final class UpdateInstallerTests: XCTestCase {
    func testInstallHealthArgumentsRequireCanonicalTransactionAndToken() {
        let root = URL(fileURLWithPath: "/tmp/Updates", isDirectory: true)
        let transactionID = UUID()
        let token = UUID()

        XCTAssertEqual(
            UpdateInstallHealthConfirmationRequest.parse(arguments: [
                "Nusto",
                UpdateInstallHealthConfirmationRequest.argument,
                root.path,
                transactionID.uuidString,
                token.uuidString,
            ]),
            UpdateInstallHealthConfirmationRequest(
                root: root,
                transactionID: transactionID,
                token: token
            )
        )
        XCTAssertNil(UpdateInstallHealthConfirmationRequest.parse(arguments: [
            "Nusto",
            UpdateInstallHealthConfirmationRequest.argument,
            root.path,
            transactionID.uuidString.lowercased(),
            token.uuidString,
        ]))
        XCTAssertNil(UpdateInstallHealthConfirmationRequest.parse(arguments: [
            "Nusto",
            UpdateInstallHealthConfirmationRequest.argument,
            "relative",
            transactionID.uuidString,
            token.uuidString,
        ]))
    }

    func testInstallHealthMarkerRequiresExactTransactionTokenVersionAndPID() {
        let transactionID = UUID()
        let token = UUID()
        let marker = UpdateInstallHealthMarker(
            transactionID: transactionID,
            token: token,
            targetVersion: "2.0.0",
            processIdentity: UpdateProcessIdentity(
                pid: 4321,
                startSeconds: 5,
                startMicroseconds: 6
            )
        )

        XCTAssertTrue(marker.matches(
            transactionID: transactionID,
            token: token,
            targetVersion: "2.0.0",
            processID: 4321
        ))
        XCTAssertFalse(marker.matches(
            transactionID: transactionID,
            token: UUID(),
            targetVersion: "2.0.0",
            processID: 4321
        ))
        XCTAssertFalse(marker.matches(
            transactionID: transactionID,
            token: token,
            targetVersion: "2.0.1",
            processID: 4321
        ))
        XCTAssertFalse(marker.matches(
            transactionID: transactionID,
            token: token,
            targetVersion: "2.0.0",
            processID: 4322
        ))
    }

    func testHealthyLaunchedAppWritesExclusiveTransactionBoundMarker() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        helper.arguments = ["30"]
        try helper.run()
        defer {
            if helper.isRunning { helper.terminate() }
            helper.waitUntilExit()
        }
        let helperIdentity = try XCTUnwrap(
            UpdateProcessIdentity.lookup(pid: helper.processIdentifier)
        )
        try sandbox.writeInstallingManifest(owner: helperIdentity)
        let launchedIdentity = UpdateProcessIdentity(
            pid: 8765,
            startSeconds: 7,
            startMicroseconds: 8
        )
        let request = UpdateInstallHealthConfirmationRequest(
            root: sandbox.updatesRoot,
            transactionID: sandbox.manifest.transactionID,
            token: sandbox.token
        )

        XCTAssertTrue(UpdateInstallHealthConfirmation.confirm(
            request: request,
            currentVersion: sandbox.manifest.targetVersion,
            processIdentity: launchedIdentity
        ))
        let markerURL = sandbox.manifest.downloadRoot.appendingPathComponent(
            UpdateInstallHealthConfirmationRequest.markerName
        )
        let marker = try JSONDecoder().decode(
            UpdateInstallHealthMarker.self,
            from: Data(contentsOf: markerURL)
        )
        XCTAssertTrue(marker.matches(
            transactionID: sandbox.manifest.transactionID,
            token: sandbox.token,
            targetVersion: sandbox.manifest.targetVersion,
            processID: launchedIdentity.pid
        ))
        XCTAssertFalse(UpdateInstallHealthConfirmation.confirm(
            request: request,
            currentVersion: sandbox.manifest.targetVersion,
            processIdentity: launchedIdentity
        ))
    }

    func testHealthConfirmationRejectsMismatchedHandoffToken() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        helper.arguments = ["30"]
        try helper.run()
        defer {
            if helper.isRunning { helper.terminate() }
            helper.waitUntilExit()
        }
        let helperIdentity = try XCTUnwrap(
            UpdateProcessIdentity.lookup(pid: helper.processIdentifier)
        )
        try sandbox.writeInstallingManifest(owner: helperIdentity)

        XCTAssertFalse(UpdateInstallHealthConfirmation.confirm(
            request: UpdateInstallHealthConfirmationRequest(
                root: sandbox.updatesRoot,
                transactionID: sandbox.manifest.transactionID,
                token: UUID()
            ),
            currentVersion: sandbox.manifest.targetVersion,
            processIdentity: UpdateProcessIdentity(
                pid: 8765,
                startSeconds: 7,
                startMicroseconds: 8
            )
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: sandbox.manifest.downloadRoot.appendingPathComponent(
                UpdateInstallHealthConfirmationRequest.markerName
            ).path
        ))
    }

    func testTransactionBoundSwapAtomicallyInstallsAndRollsBack() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        helper.arguments = ["30"]
        try helper.run()
        defer {
            if helper.isRunning { helper.terminate() }
            helper.waitUntilExit()
        }
        let helperIdentity = try XCTUnwrap(
            UpdateProcessIdentity.lookup(pid: helper.processIdentifier)
        )
        try sandbox.writeInstallingManifest(owner: helperIdentity)
        let oldIdentity = try InstallScriptSandbox.identity(
            of: sandbox.currentAppURL,
            directory: true
        )
        let newIdentity = try InstallScriptSandbox.identity(
            of: sandbox.stagedAppURL,
            directory: true
        )
        let install = UpdateInstallAppSwapRequest(
            root: sandbox.updatesRoot,
            transactionID: sandbox.manifest.transactionID,
            token: sandbox.token,
            helperPID: helper.processIdentifier,
            currentAppURL: sandbox.currentAppURL,
            stagedAppURL: sandbox.stagedAppURL,
            expectedCurrentIdentity: oldIdentity,
            expectedStagedIdentity: newIdentity
        )

        XCTAssertEqual(
            UpdateInstallAppSwapCommand(
                request: install,
                runningBundleURL: sandbox.currentAppURL
            ).run(),
            0
        )
        XCTAssertEqual(try sandbox.currentVersion(), "new")
        XCTAssertEqual(try sandbox.stagedVersion(), "old")
        XCTAssertEqual(
            try InstallScriptSandbox.identity(of: sandbox.currentAppURL, directory: true),
            newIdentity
        )

        let rollback = UpdateInstallAppSwapRequest(
            root: sandbox.updatesRoot,
            transactionID: sandbox.manifest.transactionID,
            token: sandbox.token,
            helperPID: helper.processIdentifier,
            currentAppURL: sandbox.currentAppURL,
            stagedAppURL: sandbox.stagedAppURL,
            expectedCurrentIdentity: newIdentity,
            expectedStagedIdentity: oldIdentity
        )
        XCTAssertEqual(
            UpdateInstallAppSwapCommand(
                request: rollback,
                runningBundleURL: sandbox.stagedAppURL
            ).run(),
            0
        )
        XCTAssertEqual(try sandbox.currentVersion(), "old")
        XCTAssertEqual(try sandbox.stagedVersion(), "new")
        XCTAssertEqual(
            try InstallScriptSandbox.identity(of: sandbox.currentAppURL, directory: true),
            oldIdentity
        )
    }

    func testSwapRejectsWrongTokenAndRunningBundleAuthority() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        helper.arguments = ["30"]
        try helper.run()
        defer {
            if helper.isRunning { helper.terminate() }
            helper.waitUntilExit()
        }
        let helperIdentity = try XCTUnwrap(
            UpdateProcessIdentity.lookup(pid: helper.processIdentifier)
        )
        try sandbox.writeInstallingManifest(owner: helperIdentity)
        let request = UpdateInstallAppSwapRequest(
            root: sandbox.updatesRoot,
            transactionID: sandbox.manifest.transactionID,
            token: UUID(),
            helperPID: helper.processIdentifier,
            currentAppURL: sandbox.currentAppURL,
            stagedAppURL: sandbox.stagedAppURL,
            expectedCurrentIdentity: try InstallScriptSandbox.identity(
                of: sandbox.currentAppURL,
                directory: true
            ),
            expectedStagedIdentity: try InstallScriptSandbox.identity(
                of: sandbox.stagedAppURL,
                directory: true
            )
        )

        XCTAssertNotEqual(
            UpdateInstallAppSwapCommand(
                request: request,
                runningBundleURL: sandbox.root
            ).run(),
            0
        )
        XCTAssertEqual(try sandbox.currentVersion(), "old")
        XCTAssertEqual(try sandbox.stagedVersion(), "new")
    }

    func testCompletionCommandDurablyCommitsHealthBeforeOldAppCleanup() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        helper.arguments = ["30"]
        try helper.run()
        defer {
            if helper.isRunning { helper.terminate() }
            helper.waitUntilExit()
        }
        let helperIdentity = try XCTUnwrap(
            UpdateProcessIdentity.lookup(pid: helper.processIdentifier)
        )
        try sandbox.writeInstallingManifest(owner: helperIdentity)
        let oldIdentity = try InstallScriptSandbox.identity(
            of: sandbox.currentAppURL,
            directory: true
        )
        let newIdentity = try InstallScriptSandbox.identity(
            of: sandbox.stagedAppURL,
            directory: true
        )
        XCTAssertEqual(
            UpdateInstallAppSwapCommand(
                request: UpdateInstallAppSwapRequest(
                    root: sandbox.updatesRoot,
                    transactionID: sandbox.manifest.transactionID,
                    token: sandbox.token,
                    helperPID: helper.processIdentifier,
                    currentAppURL: sandbox.currentAppURL,
                    stagedAppURL: sandbox.stagedAppURL,
                    expectedCurrentIdentity: oldIdentity,
                    expectedStagedIdentity: newIdentity
                ),
                runningBundleURL: sandbox.currentAppURL
            ).run(),
            0
        )

        let launched = Process()
        launched.executableURL = URL(fileURLWithPath: "/bin/sleep")
        launched.arguments = ["30"]
        try launched.run()
        defer {
            if launched.isRunning { launched.terminate() }
            launched.waitUntilExit()
        }
        let launchedIdentity = try XCTUnwrap(
            UpdateProcessIdentity.lookup(pid: launched.processIdentifier)
        )
        let marker = UpdateInstallHealthMarker(
            transactionID: sandbox.manifest.transactionID,
            token: sandbox.token,
            targetVersion: sandbox.manifest.targetVersion,
            processIdentity: launchedIdentity
        )
        try JSONEncoder().encode(marker).write(
            to: sandbox.manifest.downloadRoot.appendingPathComponent(
                UpdateInstallHealthConfirmationRequest.markerName
            )
        )

        XCTAssertEqual(
            UpdateInstallCompletionCommand(
                request: UpdateInstallCompletionRequest(
                    root: sandbox.updatesRoot,
                    transactionID: sandbox.manifest.transactionID,
                    token: sandbox.token,
                    helperPID: helper.processIdentifier,
                    launchedPID: launched.processIdentifier
                ),
                runningBundleURL: sandbox.currentAppURL
            ).run(),
            0
        )
        let committed = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: sandbox.context.canonicalManifestURL)
        )
        XCTAssertEqual(committed.phase, .installing)
        XCTAssertTrue(committed.installHealthConfirmed)
        XCTAssertEqual(committed.installOriginalAppIdentity, oldIdentity)
        XCTAssertEqual(committed.stagedAppIdentity, newIdentity)
    }

    func testPreflightRollsBackOrphanedUnconfirmedSwapBeforeAppKit() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        helper.arguments = ["30"]
        try helper.run()
        let helperIdentity = try XCTUnwrap(
            UpdateProcessIdentity.lookup(pid: helper.processIdentifier)
        )
        try sandbox.writeInstallingManifest(owner: helperIdentity)
        let oldIdentity = try InstallScriptSandbox.identity(
            of: sandbox.currentAppURL,
            directory: true
        )
        let newIdentity = try InstallScriptSandbox.identity(
            of: sandbox.stagedAppURL,
            directory: true
        )
        XCTAssertEqual(
            UpdateInstallAppSwapCommand(
                request: UpdateInstallAppSwapRequest(
                    root: sandbox.updatesRoot,
                    transactionID: sandbox.manifest.transactionID,
                    token: sandbox.token,
                    helperPID: helper.processIdentifier,
                    currentAppURL: sandbox.currentAppURL,
                    stagedAppURL: sandbox.stagedAppURL,
                    expectedCurrentIdentity: oldIdentity,
                    expectedStagedIdentity: newIdentity
                ),
                runningBundleURL: sandbox.currentAppURL
            ).run(),
            0
        )
        helper.terminate()
        helper.waitUntilExit()
        var reopenedURL: URL?

        let outcome = UpdateInterruptedInstallRecovery.runBeforeAppStartup(
            root: sandbox.updatesRoot,
            currentAppURL: sandbox.currentAppURL,
            launchRecovery: { _, arguments, token in
                guard let request = UpdateInstallAppSwapRequest.parse(
                    arguments: ["Nusto"] + arguments,
                    token: token
                ) else {
                    return 64
                }
                XCTAssertEqual(UpdateInstallAppSwapCommand(
                    request: request,
                    runningBundleURL: sandbox.stagedAppURL
                ).run(), 0)
                // A recovery subprocess may report failure after completing
                // the namespace swap. The parent must trust the exact layout.
                return 1
            },
            scheduleReopen: { request in
                reopenedURL = request.appURL
                return true
            }
        )

        XCTAssertEqual(outcome, .exitAfterRelaunch)
        XCTAssertEqual(reopenedURL, sandbox.currentAppURL)
        XCTAssertEqual(try sandbox.currentVersion(), "old")
        XCTAssertEqual(try sandbox.stagedVersion(), "new")
        let terminal = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: sandbox.context.canonicalManifestURL)
        )
        XCTAssertEqual(terminal.phase, .finished)
        XCTAssertNil(terminal.installHandoffToken)
        XCTAssertNil(terminal.installOriginalAppIdentity)
        XCTAssertNil(terminal.stagedAppIdentity)
        XCTAssertFalse(terminal.installHealthConfirmed)
    }

    func testPreflightCommitsOrphanedHealthConfirmedInstallWithoutRollback() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        helper.arguments = ["30"]
        try helper.run()
        let helperIdentity = try XCTUnwrap(
            UpdateProcessIdentity.lookup(pid: helper.processIdentifier)
        )
        try sandbox.writeInstallingManifest(owner: helperIdentity)
        let oldIdentity = try InstallScriptSandbox.identity(
            of: sandbox.currentAppURL,
            directory: true
        )
        let newIdentity = try InstallScriptSandbox.identity(
            of: sandbox.stagedAppURL,
            directory: true
        )
        XCTAssertEqual(
            UpdateInstallAppSwapCommand(
                request: UpdateInstallAppSwapRequest(
                    root: sandbox.updatesRoot,
                    transactionID: sandbox.manifest.transactionID,
                    token: sandbox.token,
                    helperPID: helper.processIdentifier,
                    currentAppURL: sandbox.currentAppURL,
                    stagedAppURL: sandbox.stagedAppURL,
                    expectedCurrentIdentity: oldIdentity,
                    expectedStagedIdentity: newIdentity
                ),
                runningBundleURL: sandbox.currentAppURL
            ).run(),
            0
        )
        var committed = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: sandbox.context.canonicalManifestURL)
        )
        committed.installHealthConfirmed = true
        try JSONEncoder().encode(committed).write(
            to: sandbox.context.canonicalManifestURL,
            options: .atomic
        )
        helper.terminate()
        helper.waitUntilExit()
        var didLaunchRecovery = false

        let outcome = UpdateInterruptedInstallRecovery.runBeforeAppStartup(
            root: sandbox.updatesRoot,
            currentAppURL: sandbox.currentAppURL,
            launchRecovery: { _, _, _ in
                didLaunchRecovery = true
                return 1
            },
            scheduleReopen: { _ in false }
        )

        XCTAssertEqual(outcome, .continueStartup)
        XCTAssertFalse(didLaunchRecovery)
        XCTAssertEqual(try sandbox.currentVersion(), "new")
        XCTAssertEqual(try sandbox.stagedVersion(), "old")
        let terminal = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: sandbox.context.canonicalManifestURL)
        )
        XCTAssertEqual(terminal.phase, .finished)
        XCTAssertNil(terminal.installHandoffToken)
        XCTAssertNil(terminal.installOriginalAppIdentity)
        XCTAssertNil(terminal.stagedAppIdentity)
        XCTAssertFalse(terminal.installHealthConfirmed)
    }

    func testPreflightTerminalizesSupersededInstallWhenAppWasReplacedOutOfBand() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        helper.arguments = ["30"]
        try helper.run()
        let deadOwner = try XCTUnwrap(
            UpdateProcessIdentity.lookup(pid: helper.processIdentifier)
        )
        helper.terminate()
        helper.waitUntilExit()
        try sandbox.writeInstallingManifest(owner: deadOwner)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: Data(contentsOf: sandbox.context.canonicalManifestURL)
            ) as? [String: Any]
        )
        object["targetVersion"] = "1.0.0"
        try JSONSerialization.data(withJSONObject: object).write(
            to: sandbox.context.canonicalManifestURL,
            options: .atomic
        )
        // Replace the current bundle with a third, out-of-band bundle whose
        // identity matches neither the original nor the staged app.
        let replacement = sandbox.root.appendingPathComponent("Manual.app", isDirectory: true)
        try FileManager.default.moveItem(at: sandbox.currentAppURL, to: replacement)
        try FileManager.default.createDirectory(at: sandbox.currentAppURL, withIntermediateDirectories: false)
        try Data("manual".utf8).write(
            to: sandbox.currentAppURL.appendingPathComponent("version")
        )

        let outcome = UpdateInterruptedInstallRecovery.runBeforeAppStartup(
            root: sandbox.updatesRoot,
            currentAppURL: sandbox.currentAppURL,
            launchRecovery: { _, _, _ in 1 },
            scheduleReopen: { _ in false }
        )

        XCTAssertEqual(outcome, .continueStartup)
        let terminal = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: sandbox.context.canonicalManifestURL)
        )
        XCTAssertEqual(terminal.phase, .finished)
        XCTAssertNil(terminal.installHandoffToken)
        XCTAssertNil(terminal.installOriginalAppIdentity)
        XCTAssertNil(terminal.stagedAppIdentity)
    }

    func testPreflightKeepsSupersededLayoutBlockedWhenRunningVersionIsLower() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        helper.arguments = ["30"]
        try helper.run()
        let deadOwner = try XCTUnwrap(
            UpdateProcessIdentity.lookup(pid: helper.processIdentifier)
        )
        helper.terminate()
        helper.waitUntilExit()
        try sandbox.writeInstallingManifest(owner: deadOwner)
        let replacement = sandbox.root.appendingPathComponent("Manual.app", isDirectory: true)
        try FileManager.default.moveItem(at: sandbox.currentAppURL, to: replacement)
        try FileManager.default.createDirectory(at: sandbox.currentAppURL, withIntermediateDirectories: false)
        try Data("manual".utf8).write(
            to: sandbox.currentAppURL.appendingPathComponent("version")
        )

        let outcome = UpdateInterruptedInstallRecovery.runBeforeAppStartup(
            root: sandbox.updatesRoot,
            currentAppURL: sandbox.currentAppURL,
            launchRecovery: { _, _, _ in 1 },
            scheduleReopen: { _ in false }
        )

        // targetVersion is 2.0.0 in the sandbox manifest — above the test
        // host's bundle version — so the transaction cannot be superseded.
        XCTAssertEqual(outcome, .blocked)
        let persisted = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: sandbox.context.canonicalManifestURL)
        )
        XCTAssertEqual(persisted.phase, .installing)
    }

    func testInternalRetirementArgumentsBypassNormalAppStartup() throws {
        let root = URL(fileURLWithPath: "/tmp/Updates", isDirectory: true)
        let transactionID = UUID()
        let token = UUID()
        var retiredRequest: UpdateLockRetirementRequest?
        var didStartApp = false
        let arguments = [
            "Nusto",
            "--internal-retire-update-lock",
            root.path,
            transactionID.uuidString,
            "4321",
        ]

        let status = NustoMainRouter.run(
            arguments: arguments,
            readToken: { token.uuidString },
            retire: { request in
                retiredRequest = request
                return 7
            },
            swapApps: { _ in 1 },
            completeInstall: { _ in 1 },
            startApp: { didStartApp = true }
        )

        XCTAssertEqual(status, 7)
        XCTAssertEqual(retiredRequest, UpdateLockRetirementRequest(
            root: root,
            transactionID: transactionID,
            token: token,
            helperPID: 4321
        ))
        XCTAssertFalse(didStartApp)
    }

    func testInternalSwapArgumentsBypassNormalAppStartup() {
        let transactionID = UUID()
        let token = UUID()
        var suppliedRequest: UpdateInstallAppSwapRequest?
        var didStartApp = false
        let status = NustoMainRouter.run(
            arguments: [
                "Nusto",
                UpdateInstallAppSwapRequest.argument,
                "/tmp/Updates",
                transactionID.uuidString,
                "4321",
                "/Applications/Nusto.app",
                "/tmp/Updates/\(transactionID.uuidString)/Staging/Nusto.app",
                "12:34",
                "12:56",
            ],
            readToken: { token.uuidString },
            retire: { _ in 1 },
            swapApps: { request in
                suppliedRequest = request
                return 9
            },
            completeInstall: { _ in 1 },
            startApp: { didStartApp = true }
        )

        XCTAssertEqual(status, 9)
        XCTAssertEqual(suppliedRequest?.transactionID, transactionID)
        XCTAssertEqual(suppliedRequest?.token, token)
        XCTAssertEqual(suppliedRequest?.helperPID, 4321)
        XCTAssertEqual(
            suppliedRequest?.expectedCurrentIdentity,
            UpdateFilesystemIdentity(device: 12, inode: 34)
        )
        XCTAssertFalse(didStartApp)
    }

    func testDeferredRelaunchArgumentsBypassNormalAppStartup() {
        let parent = UpdateProcessIdentity(
            pid: 4_321,
            startSeconds: 98,
            startMicroseconds: 765
        )
        let request = UpdateDeferredRelaunchRequest(
            parent: parent,
            appURL: URL(
                fileURLWithPath: "/Applications/Nusto.app",
                isDirectory: true
            ),
            expectedAppIdentity: UpdateFilesystemIdentity(
                device: 12,
                inode: 34
            )
        )
        var suppliedRequest: UpdateDeferredRelaunchRequest?
        var didStartApp = false

        let status = NustoMainRouter.run(
            arguments: ["Nusto"] + request.arguments,
            readToken: { nil },
            retire: { _ in 1 },
            swapApps: { _ in 1 },
            completeInstall: { _ in 1 },
            deferredRelaunch: {
                suppliedRequest = $0
                return 13
            },
            startApp: { didStartApp = true }
        )

        XCTAssertEqual(status, 13)
        XCTAssertEqual(suppliedRequest, request)
        XCTAssertFalse(didStartApp)
    }

    func testDeferredRelaunchWaitsForExactParentExitBeforeOpening() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }
        let parent = UpdateProcessIdentity(
            pid: 4_321,
            startSeconds: 98,
            startMicroseconds: 765
        )
        let request = UpdateDeferredRelaunchRequest(
            parent: parent,
            appURL: sandbox.currentAppURL,
            expectedAppIdentity: try InstallScriptSandbox.identity(
                of: sandbox.currentAppURL,
                directory: true
            )
        )
        var openedURL: URL?

        XCTAssertEqual(
            UpdateDeferredRelaunchCommand(
                request: request,
                runningBundleURL: sandbox.currentAppURL,
                processChecker: InstallerIdentityChecker(owner: parent),
                attempts: 2,
                intervalMicroseconds: 0,
                open: {
                    openedURL = $0
                    return true
                }
            ).run(),
            1
        )
        XCTAssertNil(openedURL)

        XCTAssertEqual(
            UpdateDeferredRelaunchCommand(
                request: request,
                runningBundleURL: sandbox.currentAppURL,
                processChecker: InstallerIdentityChecker(owner:
                    UpdateProcessIdentity(
                        pid: parent.pid + 1,
                        startSeconds: 1,
                        startMicroseconds: 1
                    )
                ),
                attempts: 1,
                intervalMicroseconds: 0,
                open: {
                    openedURL = $0
                    return true
                }
            ).run(),
            0
        )
        XCTAssertEqual(openedURL, sandbox.currentAppURL)
    }

    func testNormalArgumentsStartAppWithoutRunningRetirementCommand() {
        var didRetire = false
        var didStartApp = false
        var didReadToken = false

        let status = NustoMainRouter.run(
            arguments: ["Nusto"],
            readToken: {
                didReadToken = true
                return nil
            },
            retire: { _ in
                didRetire = true
                return 1
            },
            swapApps: { _ in 1 },
            completeInstall: { _ in 1 },
            startApp: { didStartApp = true }
        )

        XCTAssertNil(status)
        XCTAssertFalse(didRetire)
        XCTAssertFalse(didReadToken)
        XCTAssertTrue(didStartApp)
    }

    func testNativeRetirementCommandReturnsOperationStatusSynchronously() {
        let request = UpdateLockRetirementRequest(
            root: URL(fileURLWithPath: "/tmp/Updates", isDirectory: true),
            transactionID: UUID(),
            token: UUID(),
            helperPID: 4321
        )
        let recorder = RetirementRequestRecorder()
        let command = UpdateLockRetirementCommand(request: request) { supplied in
            recorder.record(supplied)
        }

        XCTAssertEqual(command.run(), 0)
        XCTAssertEqual(recorder.request, request)
    }

#if D5_EVIDENCE_HARNESS
    func testEvidenceBrokerSocketPairNormalizesFixedSpawnTargetSources() throws {
        try withPreservedDescriptors([196, 197]) {
            var rawSockets: [Int32] = [-1, -1]
            XCTAssertEqual(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &rawSockets), 0)
            let highParent = fcntl(rawSockets[0], F_DUPFD_CLOEXEC, 512)
            let highChild = fcntl(rawSockets[1], F_DUPFD_CLOEXEC, 512)
            close(rawSockets[1])
            close(rawSockets[0])
            XCTAssertGreaterThanOrEqual(highParent, 512)
            XCTAssertGreaterThanOrEqual(highChild, 512)
            XCTAssertEqual(dup2(highParent, 196), 196)
            XCTAssertEqual(dup2(highChild, 197), 197)
            close(highChild)
            close(highParent)

            let sockets = try D5UpdateBrokerWire.normalizeSocketPair((196, 197))
            defer {
                close(sockets.child)
                close(sockets.parent)
            }

            XCTAssertGreaterThanOrEqual(sockets.parent, 204)
            XCTAssertGreaterThanOrEqual(sockets.child, 204)
            XCTAssertNotEqual(sockets.parent, sockets.child)
            XCTAssertEqual(fcntl(196, F_GETFD), -1)
            XCTAssertEqual(fcntl(197, F_GETFD), -1)
            var sent: UInt8 = 0xD5
            var received: UInt8 = 0
            XCTAssertEqual(Darwin.write(sockets.parent, &sent, 1), 1)
            XCTAssertEqual(Darwin.read(sockets.child, &received, 1), 1)
            XCTAssertEqual(received, sent)
        }
    }

    func testEvidenceBrokerSocketNormalizationClosesPartialInitialization() throws {
        var rawSockets: [Int32] = [-1, -1]
        XCTAssertEqual(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &rawSockets), 0)
        var partialCopy: Int32 = -1
        var callCount = 0

        XCTAssertThrowsError(try D5UpdateBrokerWire.normalizeSocketPair(
            (rawSockets[0], rawSockets[1]),
            duplicate: { source in
                callCount += 1
                if callCount == 1 {
                    partialCopy = fcntl(source, F_DUPFD_CLOEXEC, 204)
                    return partialCopy
                }
                errno = EMFILE
                return -1
            }
        ))

        XCTAssertEqual(callCount, 2)
        XCTAssertGreaterThanOrEqual(partialCopy, 204)
        XCTAssertEqual(fcntl(rawSockets[0], F_GETFD), -1)
        XCTAssertEqual(fcntl(rawSockets[1], F_GETFD), -1)
        XCTAssertEqual(fcntl(partialCopy, F_GETFD), -1)
    }

    func testEvidenceMainRouterRejectsLegacyDirectAuthorityEntries() {
        XCTAssertNil(D5EvidenceMainRouter.run(arguments: [
            "Nusto", "--internal-d5-update-fs", "remove-staging", "1:2",
        ]))
        XCTAssertNil(D5EvidenceMainRouter.run(arguments: [
            "Nusto", "--internal-d5-retire-update-lock", UUID().uuidString, "1234",
        ]))
    }

    func testEvidenceInstallScriptUsesBrokerBuiltinWithoutMutableExecutablePath() async throws {
        let fixture = try await InstallerTransactionFixture(events: InstallerEvents())
        defer { fixture.remove() }
        let context = try await fixture.lease.readyInstallContext()
        let mutableExecutable = URL(fileURLWithPath: "/tmp/mutable/Nusto")
        let script = InstallScriptBuilder.script(
            currentPID: 4321,
            currentAppURL: fixture.currentAppURL,
            backupAppURL: fixture.currentAppURL.deletingLastPathComponent()
                .appendingPathComponent("Nusto.backup.app"),
            context: context,
            token: UUID(),
            lockRetirementDestination: ".transaction-lock-retired-test",
            descriptorOperations: InstallScriptDescriptorOperations(),
            descriptorArchiveIdentity: .init(device: 12, inode: 34)
        )

        XCTAssertTrue(script.contains("d5_broker_request"))
        XCTAssertFalse(script.contains(mutableExecutable.path))
        XCTAssertFalse(script.contains("--internal-d5-update-fs"))
        XCTAssertFalse(script.contains("--internal-d5-retire-update-lock"))
    }

    func testEvidenceDescriptorRetirementFailsClosedWhenScheduledWorkNeverSignals() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-retirement-timeout-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let descriptor = root.path.withCString {
            open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        defer { close(descriptor) }

        let status = UpdateLockRetirementCommand.runEvidenceDescriptorBound(
            rootDescriptor: descriptor,
            displayRoot: root,
            transactionID: UUID(),
            token: UUID(),
            helperPID: 123,
            timeout: .milliseconds(10),
            schedule: { _ in }
        )

        XCTAssertEqual(status, 1)
    }
#endif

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
            appTerminator: { events.append(.appTerminated) },
            installationAuthorityCheck: { true }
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
        XCTAssertNotNil(handedOff.installOriginalAppIdentity)
        XCTAssertNotNil(handedOff.installerScriptIdentity)
        XCTAssertEqual(
            try String(
                contentsOf: fixture.currentAppURL.appendingPathComponent("version"),
                encoding: .utf8
            ),
            "new",
            "the in-app swap must place the staged app at the current app path"
        )
        XCTAssertEqual(
            try String(
                contentsOf: fixture.ready.stagedAppURL.appendingPathComponent("version"),
                encoding: .utf8
            ),
            "old",
            "the in-app swap must retain the old app under staging"
        )
    }

    func testInstallerSwapFailureTerminatesHelperWithoutTerminatingAppOrMutatingLayout() async throws {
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
            appTerminator: { events.append(.appTerminated) },
            installationAuthorityCheck: { true }
        )
        let currentParent = fixture.currentAppURL.deletingLastPathComponent()
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500],
            ofItemAtPath: currentParent.path
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: currentParent.path
            )
        }
        events.arm()

        var caught: Error?
        do {
            try await installer.installAndRelaunch(ready: fixture.ready, lease: fixture.lease)
        } catch {
            caught = error
        }

        guard case .swapFailed = caught as? UpdateInstallerError else {
            return XCTFail("expected swapFailed, got \(String(describing: caught))")
        }
        XCTAssertTrue(helper.didTerminate)
        XCTAssertTrue(helper.didWaitUntilExit)
        XCTAssertEqual(events.values, [.helperLaunched, .ownershipHandedOff])
        XCTAssertEqual(try fixture.loadManifest().phase, .installing)
        XCTAssertEqual(
            try String(
                contentsOf: fixture.currentAppURL.appendingPathComponent("version"),
                encoding: .utf8
            ),
            "old"
        )
        XCTAssertEqual(
            try String(
                contentsOf: fixture.ready.stagedAppURL.appendingPathComponent("version"),
                encoding: .utf8
            ),
            "new"
        )
    }

    func testInstallerRejectsNonAuthoritativeInstanceBeforeLaunchingOrTerminating() async throws {
        let events = InstallerEvents()
        let fixture = try await InstallerTransactionFixture(events: events)
        defer { fixture.remove() }
        let launcher = RecordingProcessLauncher(
            helper: RecordingLaunchedHelper()
        ) {}
        let installer = HelperScriptUpdateInstaller(
            currentAppURLProvider: { fixture.currentAppURL },
            processLauncher: launcher,
            appTerminator: { events.append(.appTerminated) },
            installationAuthorityCheck: { false }
        )
        events.arm()

        await XCTAssertThrowsErrorAsync {
            try await installer.installAndRelaunch(
                ready: fixture.ready,
                lease: fixture.lease
            )
        }

        XCTAssertEqual(launcher.launchedScriptURLs, [])
        XCTAssertEqual(events.values, [])
        XCTAssertEqual(try fixture.loadManifest().phase, .ready)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: fixture.manifest.installerScriptURL.path
            )
        )
    }

    func testInstallerScriptKeepsProductionExecutableDefaults() async throws {
        let events = InstallerEvents()
        let fixture = try await InstallerTransactionFixture(events: events)
        defer { fixture.remove() }
        let installer = HelperScriptUpdateInstaller(
            currentAppURLProvider: { fixture.currentAppURL },
            processIDProvider: { 8_765 },
            processLauncher: RecordingProcessLauncher(helper: RecordingLaunchedHelper()) {},
            appTerminator: {},
            installationAuthorityCheck: { true }
        )

        try await installer.installAndRelaunch(ready: fixture.ready, lease: fixture.lease)

        let script = try String(contentsOf: fixture.manifest.installerScriptURL, encoding: .utf8)
        let retirementPath = fixture.currentAppURL.appendingPathComponent("Contents/MacOS/Nusto").path
        XCTAssertTrue(script.contains(
            "'\(retirementPath)' '\(UpdateInstallHealthConfirmationRequest.argument)'"
        ))
        XCTAssertTrue(script.contains("'/usr/bin/open' '\(fixture.currentAppURL.path)'"))
        XCTAssertTrue(script.contains("for attempt in {1..300}"))
        XCTAssertTrue(script.contains("sleep 0.2"))
        XCTAssertTrue(script.contains(UpdateInstallAppSwapRequest.argument))
        XCTAssertFalse(script.contains("'/bin/mv' -- '\(fixture.currentAppURL.path)'"))
        XCTAssertTrue(script.contains("| '\(retirementPath)' --internal-retire-update-lock"))
    }

    func testInstallerScriptAcceptsEvidenceRelaunchAndMoveExecutablesWithoutChangingRetirementExecutable() async throws {
        let events = InstallerEvents()
        let fixture = try await InstallerTransactionFixture(events: events)
        defer { fixture.remove() }
        let installer = HelperScriptUpdateInstaller(
            currentAppURLProvider: { fixture.currentAppURL },
            processIDProvider: { 8_765 },
            processLauncher: RecordingProcessLauncher(helper: RecordingLaunchedHelper()) {},
            appTerminator: {},
            openExecutableURL: URL(fileURLWithPath: "/usr/bin/true"),
            moveExecutableURL: URL(fileURLWithPath: "/bin/mv"),
            installationAuthorityCheck: { true }
        )

        try await installer.installAndRelaunch(ready: fixture.ready, lease: fixture.lease)

        let script = try String(contentsOf: fixture.manifest.installerScriptURL, encoding: .utf8)
        let retirementPath = fixture.currentAppURL.appendingPathComponent("Contents/MacOS/Nusto").path
        XCTAssertTrue(script.contains(
            "'\(retirementPath)' '\(UpdateInstallHealthConfirmationRequest.argument)'"
        ))
        XCTAssertTrue(script.contains("'/usr/bin/true' '\(fixture.currentAppURL.path)'"))
        XCTAssertTrue(script.contains(UpdateInstallAppSwapRequest.argument))
        XCTAssertFalse(script.contains("'/bin/mv' -- '\(fixture.currentAppURL.path)'"))
        XCTAssertTrue(script.contains("| '\(retirementPath)' --internal-retire-update-lock"))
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
            appTerminator: { events.append(.appTerminated) },
            installationAuthorityCheck: { true }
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

    func testLaunchFailureCleansExactScriptAndSameReadyLeaseCanRetry() async throws {
        let events = InstallerEvents()
        let fixture = try await InstallerTransactionFixture(events: events)
        defer { fixture.remove() }
        let helper = RecordingLaunchedHelper()
        let launcher = ScriptedProcessLauncher { attempt, _ in
            if attempt == 1 { throw TestError("transient launch failure") }
            return helper
        }
        let installer = HelperScriptUpdateInstaller(
            currentAppURLProvider: { fixture.currentAppURL },
            processLauncher: launcher,
            appTerminator: { events.append(.appTerminated) },
            installationAuthorityCheck: { true }
        )
        let original = try fixture.loadManifest()
        events.arm()

        await XCTAssertThrowsErrorAsync {
            try await installer.installAndRelaunch(ready: fixture.ready, lease: fixture.lease)
        }

        let afterFailure = try fixture.loadManifest()
        XCTAssertEqual(afterFailure.phase, .ready)
        XCTAssertEqual(afterFailure.leaseGeneration, original.leaseGeneration)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.manifest.installerScriptURL.path))
        _ = try await fixture.lease.readyInstallContext()

        try await installer.installAndRelaunch(ready: fixture.ready, lease: fixture.lease)

        XCTAssertEqual(launcher.launchedScriptURLs, [
            fixture.manifest.installerScriptURL,
            fixture.manifest.installerScriptURL,
        ])
        XCTAssertEqual(try fixture.loadManifest().phase, .installing)
        XCTAssertEqual(events.values, [.ownershipHandedOff, .appTerminated])
    }

    func testChmodCreationFailureCleansExactScriptAndSameReadyLeaseCanRetry() async throws {
        try await assertCreationFailureIsContinuouslyRetryable(stage: .chmod)
    }

    func testPartialWriteCreationFailureCleansExactScriptAndSameReadyLeaseCanRetry() async throws {
        try await assertCreationFailureIsContinuouslyRetryable(stage: .partialWrite)
    }

    func testFileSyncCreationFailureCleansExactScriptAndSameReadyLeaseCanRetry() async throws {
        try await assertCreationFailureIsContinuouslyRetryable(stage: .fileSync)
    }

    func testRootSyncCreationFailureCleansExactScriptAndSameReadyLeaseCanRetry() async throws {
        try await assertCreationFailureIsContinuouslyRetryable(stage: .rootSync)
    }

    func testCreationCleanupSyncFailureReportsUncertainAndPreservesEvidence() async throws {
        let events = InstallerEvents()
        let fixture = try await InstallerTransactionFixture(events: events)
        defer { fixture.remove() }
        let fault = InstallerScriptCreationFault(stage: .cleanupSync)
        let launcher = RecordingProcessLauncher(helper: RecordingLaunchedHelper()) {}
        let installer = HelperScriptUpdateInstaller(
            currentAppURLProvider: { fixture.currentAppURL },
            processLauncher: launcher,
            appTerminator: { events.append(.appTerminated) },
            scriptSystemCalls: fault.systemCalls,
            installationAuthorityCheck: { true }
        )
        let original = try fixture.loadManifest()
        events.arm()

        do {
            try await installer.installAndRelaunch(ready: fixture.ready, lease: fixture.lease)
            XCTFail("expected uncertain cleanup failure")
        } catch let error as UpdateInstallerError {
            guard case .installStateUncertain = error else {
                return XCTFail("expected uncertain state, got \(error)")
            }
        }

        let afterFailure = try fixture.loadManifest()
        XCTAssertEqual(afterFailure.phase, .ready)
        XCTAssertEqual(afterFailure.leaseGeneration, original.leaseGeneration)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: fixture.manifest.installerScriptURL.path
        ))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.ready.stagedAppURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.lockURL.path))
        XCTAssertEqual(launcher.launchedScriptURLs, [])
        XCTAssertEqual(events.values, [])
    }

    func testFinalScriptIdentityFailureReportsUncertainWithoutUnlinking() async throws {
        let events = InstallerEvents()
        let fixture = try await InstallerTransactionFixture(events: events)
        defer { fixture.remove() }
        let fault = InstallerScriptCreationFault(stage: .finalIdentity)
        let launcher = RecordingProcessLauncher(helper: RecordingLaunchedHelper()) {}
        let installer = HelperScriptUpdateInstaller(
            currentAppURLProvider: { fixture.currentAppURL },
            processLauncher: launcher,
            appTerminator: { events.append(.appTerminated) },
            scriptSystemCalls: fault.systemCalls,
            installationAuthorityCheck: { true }
        )

        do {
            try await installer.installAndRelaunch(ready: fixture.ready, lease: fixture.lease)
            XCTFail("expected uncertain identity failure")
        } catch let error as UpdateInstallerError {
            guard case .installStateUncertain = error else {
                return XCTFail("expected uncertain state, got \(error)")
            }
        }

        XCTAssertEqual(try fixture.loadManifest().phase, .ready)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: fixture.manifest.installerScriptURL.path
        ))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.ready.stagedAppURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.lockURL.path))
        XCTAssertEqual(launcher.launchedScriptURLs, [])
        XCTAssertEqual(events.values, [])
    }

    private func assertCreationFailureIsContinuouslyRetryable(
        stage: InstallerScriptCreationFault.Stage,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let events = InstallerEvents()
        let fixture = try await InstallerTransactionFixture(events: events)
        defer { fixture.remove() }
        let fault = InstallerScriptCreationFault(stage: stage)
        let helper = RecordingLaunchedHelper()
        let launcher = RecordingProcessLauncher(helper: helper) {}
        let installer = HelperScriptUpdateInstaller(
            currentAppURLProvider: { fixture.currentAppURL },
            processLauncher: launcher,
            appTerminator: { events.append(.appTerminated) },
            scriptSystemCalls: fault.systemCalls,
            installationAuthorityCheck: { true }
        )
        let original = try fixture.loadManifest()
        events.arm()

        do {
            try await installer.installAndRelaunch(ready: fixture.ready, lease: fixture.lease)
            XCTFail("expected primary creation failure", file: file, line: line)
        } catch let error as UpdateInstallerError {
            guard case .scriptLaunchFailed = error else {
                return XCTFail("exact cleanup must preserve the primary error", file: file, line: line)
            }
        }

        let afterFailure = try fixture.loadManifest()
        XCTAssertEqual(afterFailure.phase, .ready, file: file, line: line)
        XCTAssertEqual(
            afterFailure.leaseGeneration,
            original.leaseGeneration,
            file: file,
            line: line
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: fixture.manifest.installerScriptURL.path),
            file: file,
            line: line
        )
        _ = try await fixture.lease.readyInstallContext()

        try await installer.installAndRelaunch(ready: fixture.ready, lease: fixture.lease)

        XCTAssertEqual(launcher.launchedScriptURLs, [
            fixture.manifest.installerScriptURL,
        ], file: file, line: line)
        XCTAssertEqual(try fixture.loadManifest().phase, .installing, file: file, line: line)
        XCTAssertEqual(events.values, [.ownershipHandedOff, .appTerminated], file: file, line: line)
    }

    func testPrePublicationHandoffFailureCleansExactScriptAndSameReadyLeaseCanRetry() async throws {
        let events = InstallerEvents()
        let fault = HandoffWriteFault(events: events)
        let fixture = try await InstallerTransactionFixture(events: events) { event in
            try fault.observe(event)
        }
        defer { fixture.remove() }
        let firstHelper = RecordingLaunchedHelper()
        let secondHelper = RecordingLaunchedHelper()
        let launcher = ScriptedProcessLauncher { attempt, _ in
            if attempt == 1 {
                fault.arm()
                return firstHelper
            }
            return secondHelper
        }
        let installer = HelperScriptUpdateInstaller(
            currentAppURLProvider: { fixture.currentAppURL },
            processLauncher: launcher,
            appTerminator: { events.append(.appTerminated) },
            installationAuthorityCheck: { true }
        )
        let original = try fixture.loadManifest()
        events.arm()

        await XCTAssertThrowsErrorAsync {
            try await installer.installAndRelaunch(ready: fixture.ready, lease: fixture.lease)
        }

        XCTAssertTrue(firstHelper.didTerminate)
        XCTAssertTrue(firstHelper.didWaitUntilExit)
        let afterFailure = try fixture.loadManifest()
        XCTAssertEqual(afterFailure.phase, .ready)
        XCTAssertEqual(afterFailure.leaseGeneration, original.leaseGeneration)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.manifest.installerScriptURL.path))
        _ = try await fixture.lease.readyInstallContext()

        try await installer.installAndRelaunch(ready: fixture.ready, lease: fixture.lease)

        XCTAssertEqual(launcher.launchedScriptURLs.count, 2)
        XCTAssertEqual(try fixture.loadManifest().phase, .installing)
        XCTAssertEqual(events.values, [.ownershipHandedOff, .appTerminated])
    }

    func testPostPublicationHandoffErrorPreservesEvidenceAndReportsUncertainState() async throws {
        let events = InstallerEvents()
        let fault = PostPublicationHandoffFault()
        let fixture = try await InstallerTransactionFixture(events: events) { event in
            try fault.observe(event)
        }
        defer { fixture.remove() }
        let helper = RecordingLaunchedHelper()
        let launcher = RecordingProcessLauncher(helper: helper) {
            fault.arm()
        }
        let installer = HelperScriptUpdateInstaller(
            currentAppURLProvider: { fixture.currentAppURL },
            processLauncher: launcher,
            appTerminator: { events.append(.appTerminated) },
            installationAuthorityCheck: { true }
        )
        events.arm()

        do {
            try await installer.installAndRelaunch(ready: fixture.ready, lease: fixture.lease)
            XCTFail("Expected post-publication handoff error")
        } catch let error as UpdateInstallerError {
            guard case .installStateUncertain = error else {
                return XCTFail("Expected uncertain install state, got \(error)")
            }
        }

        XCTAssertTrue(helper.didTerminate)
        XCTAssertTrue(helper.didWaitUntilExit)
        XCTAssertEqual(events.values, [.ownershipHandedOff])
        XCTAssertEqual(try fixture.loadManifest().phase, .installing)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.manifest.installerScriptURL.path))
        await XCTAssertThrowsErrorAsync {
            _ = try await fixture.lease.readyInstallContext()
        }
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
            appTerminator: { events.append(.appTerminated) },
            installationAuthorityCheck: { true }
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
            appTerminator: { events.append(.appTerminated) },
            installationAuthorityCheck: { true }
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
        XCTAssertEqual(
            try String(contentsOf: sandbox.openLogURL, encoding: .utf8),
            "launch\nrollback-open\n"
        )
        let launchedPID = try sandbox.launchedPID()
        errno = 0
        XCTAssertEqual(Darwin.kill(launchedPID, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testScriptMissingHealthConfirmationRestoresAndRelaunchesOldApp() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }

        let result = try sandbox.run(openExit: 0, healthMode: .missing)

        XCTAssertNotEqual(result, 0)
        XCTAssertEqual(try sandbox.currentVersion(), "old")
        XCTAssertEqual(try sandbox.stagedVersion(), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.backupAppURL.path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: sandbox.context.canonicalManifestURL.path
        ))
        XCTAssertEqual(
            try String(contentsOf: sandbox.openLogURL, encoding: .utf8),
            "launch\nrollback-open\n"
        )
        let launchedPID = try sandbox.launchedPID()
        errno = 0
        XCTAssertEqual(Darwin.kill(launchedPID, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testScriptMismatchedHealthMarkerStopsExactChildAndRestoresOldApp() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }

        let result = try sandbox.run(openExit: 0, healthMode: .wrongToken)

        XCTAssertNotEqual(result, 0)
        XCTAssertEqual(try sandbox.currentVersion(), "old")
        XCTAssertEqual(try sandbox.stagedVersion(), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.backupAppURL.path))
        XCTAssertTrue(
            try String(contentsOf: sandbox.openLogURL, encoding: .utf8)
                .hasSuffix("rollback-open\n")
        )
        let mismatchedMarker = try JSONDecoder().decode(
            UpdateInstallHealthMarker.self,
            from: Data(contentsOf: sandbox.manifest.downloadRoot.appendingPathComponent(
                UpdateInstallHealthConfirmationRequest.markerName
            ))
        )
        XCTAssertNotEqual(mismatchedMarker.token, sandbox.token)
        let launchedPID = try sandbox.launchedPID()
        errno = 0
        XCTAssertEqual(Darwin.kill(launchedPID, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testScriptCrashAfterHealthMarkerStillRollsBackDuringObservationWindow() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }

        let result = try sandbox.run(openExit: 0, healthMode: .crashAfterMarker)

        XCTAssertNotEqual(result, 0)
        XCTAssertEqual(try sandbox.currentVersion(), "old")
        XCTAssertEqual(try sandbox.stagedVersion(), "new")
        XCTAssertTrue(
            try String(contentsOf: sandbox.openLogURL, encoding: .utf8)
                .hasSuffix("rollback-open\n")
        )
    }

    func testScriptRejectsUnswappedLayoutAndPreservesArtifacts() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }

        let result = try sandbox.run(openExit: 0, performInAppSwap: false)

        XCTAssertNotEqual(result, 0)
        XCTAssertEqual(try sandbox.currentVersion(), "old")
        XCTAssertEqual(try sandbox.stagedVersion(), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.backupAppURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.manifest.downloadRoot.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.context.canonicalManifestURL.path))
        XCTAssertTrue(
            try String(contentsOf: sandbox.openLogURL, encoding: .utf8)
                .hasSuffix("rollback-open\n")
        )
    }

    func testScriptRejectsMismatchedStagedIdentityWithoutGuessing() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }

        let result = try sandbox.run(openExit: 0) { fixture in
            let displaced = fixture.root.appendingPathComponent("displaced-staged-app", isDirectory: true)
            try FileManager.default.moveItem(at: fixture.stagedAppURL, to: displaced)
            let replacement = fixture.root.appendingPathComponent("replacement-app", isDirectory: true)
            try FileManager.default.createDirectory(at: replacement, withIntermediateDirectories: false)
            try Data("tampered".utf8).write(to: replacement.appendingPathComponent("version"))
            try FileManager.default.moveItem(at: replacement, to: fixture.stagedAppURL)
        }

        XCTAssertNotEqual(result, 0)
        XCTAssertEqual(try sandbox.currentVersion(), "tampered")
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

            let result = try sandbox.run(
                openExit: 0,
                proofMutation: mutation,
                performInAppSwap: false
            )

            XCTAssertNotEqual(result, 0, "\(mutation)")
            XCTAssertEqual(try sandbox.currentVersion(), "old", "\(mutation)")
            XCTAssertEqual(try sandbox.stagedVersion(), "new", "\(mutation)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.manifest.downloadRoot.path))
            switch mutation {
            case .missingManifest, .malformedManifest:
                XCTAssertFalse(
                    FileManager.default.fileExists(
                        atPath: sandbox.openLogURL.path
                    )
                )
            case .readyPhase, .wrongToken, .wrongTransaction, .wrongHelperPID,
                 .none:
                XCTAssertTrue(
                    try String(
                        contentsOf: sandbox.openLogURL,
                        encoding: .utf8
                    ).hasSuffix("rollback-open\n")
                )
            }
        }
    }

    func testScriptRejectsStagingSymlinkAndAncestorReplacementBeforeCurrentMutation() throws {
        for replaceAncestor in [false, true] {
            let sandbox = try InstallScriptSandbox()
            defer { sandbox.remove() }

            let result = try sandbox.run(
                openExit: 0,
                performInAppSwap: false
            ) { fixture in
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
            XCTAssertTrue(
                try String(contentsOf: sandbox.openLogURL, encoding: .utf8)
                    .hasSuffix("rollback-open\n")
            )
            XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.lockURL.path))
        }
    }

    func testEvidenceParentAssertionsRejectReplacedCurrentParentWithSameAppIdentity() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }
        let assertions = try sandbox.parentIdentityAssertions()

        let result = try sandbox.run(
            openExit: 0,
            parentIdentityAssertions: assertions,
            performInAppSwap: false
        ) { fixture in
            let installed = fixture.currentAppURL.deletingLastPathComponent()
            let displaced = fixture.root.appendingPathComponent("displaced-installed")
            try FileManager.default.moveItem(at: installed, to: displaced)
            try FileManager.default.createSymbolicLink(
                at: installed,
                withDestinationURL: displaced
            )
        }

        XCTAssertNotEqual(result, 0)
        XCTAssertEqual(try sandbox.currentVersion(), "old")
        XCTAssertEqual(try sandbox.stagedVersion(), "new")
        XCTAssertTrue(
            try String(contentsOf: sandbox.openLogURL, encoding: .utf8)
                .hasSuffix("rollback-open\n")
        )
    }

    func testEvidenceParentAssertionsRejectReplacedStagingParentWithSameAppIdentity() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }
        let assertions = try sandbox.parentIdentityAssertions()

        let result = try sandbox.run(
            openExit: 0,
            parentIdentityAssertions: assertions,
            performInAppSwap: false
        ) { fixture in
            let staging = fixture.manifest.stagingRoot
            let displaced = fixture.root.appendingPathComponent("displaced-staging")
            try FileManager.default.moveItem(at: staging, to: displaced)
            try FileManager.default.createSymbolicLink(
                at: staging,
                withDestinationURL: displaced
            )
        }

        XCTAssertNotEqual(result, 0)
        XCTAssertEqual(try sandbox.currentVersion(), "old")
        XCTAssertEqual(try sandbox.stagedVersion(), "new")
        XCTAssertTrue(
            try String(contentsOf: sandbox.openLogURL, encoding: .utf8)
                .hasSuffix("rollback-open\n")
        )
    }

    func testScriptSuccessRetiresWholeLockAndLeavesCompleteEvidenceForD5() async throws {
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
        let record = try XCTUnwrap(sandbox.candidateJournal().lockRetirementRecords.first)
        XCTAssertEqual(record.destinationRelativeName, sandbox.installRetirementDestination)
        let retiredIdentity = try InstallScriptSandbox.identity(
            of: sandbox.installRetiredLockURL,
            directory: true
        )
        XCTAssertEqual(record.device, retiredIdentity.device)
        XCTAssertEqual(record.inode, retiredIdentity.inode)
        let retiredManifestURL = sandbox.installRetiredLockURL
            .appendingPathComponent("manifest.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: retiredManifestURL.path))
        XCTAssertEqual(
            try JSONDecoder().decode(
                UpdateTransactionManifest.self,
                from: Data(contentsOf: retiredManifestURL)
            ).transactionID,
            sandbox.manifest.transactionID
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.unrelatedBackupURL.path))
        XCTAssertEqual(
            try String(contentsOf: sandbox.openLogURL, encoding: .utf8),
            "launch\n"
        )

        let nextOwner = UpdateProcessIdentity(pid: 31_101, startSeconds: 41, startMicroseconds: 42)
        let next = try UpdateTransactionCoordinator(
            root: sandbox.updatesRoot,
            ownerIdentity: nextOwner,
            identityChecker: InstallerIdentityChecker(owner: nextOwner)
        )
        guard case .new = try await next.acquire(version: "3.0.0", sha: "def") else {
            return XCTFail("retired evidence must not make a new acquisition ambiguous")
        }
    }

    func testScriptRetirementFailureBeforeRenameKeepsCanonicalManifestComplete() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }

        let result = try sandbox.run(openExit: 0, retirementExit: 71)

        XCTAssertNotEqual(result, 0)
        XCTAssertEqual(try sandbox.currentVersion(), "new")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: sandbox.context.canonicalManifestURL.path
        ))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.lockURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.installRetiredLockURL.path))
        XCTAssertEqual(try sandbox.candidateJournal().lockRetirementRecords, [])
    }

    func testScriptRetirementFailureAfterRenameLeavesExactJournalEvidence() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }

        let result = try sandbox.run(
            openExit: 0,
            retirementExit: 71,
            retirementMovesBeforeFailure: true
        )

        XCTAssertNotEqual(result, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.lockURL.path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: sandbox.installRetiredLockURL.appendingPathComponent("manifest.json").path
        ))
        let record = try XCTUnwrap(sandbox.candidateJournal().lockRetirementRecords.first)
        XCTAssertEqual(record.destinationRelativeName, sandbox.installRetirementDestination)
        let identity = try InstallScriptSandbox.identity(
            of: sandbox.installRetiredLockURL,
            directory: true
        )
        XCTAssertEqual(record.device, identity.device)
        XCTAssertEqual(record.inode, identity.inode)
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

    func testScriptParentWaitTimeoutDoesNotOpenSecondOldInstance() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }

        let result = try sandbox.run(
            openExit: 0,
            holdParentFor: 0.2,
            parentWaitAttempts: 2,
            parentWaitInterval: 0.01,
            performInAppSwap: false
        )

        XCTAssertNotEqual(result, 0)
        XCTAssertEqual(try sandbox.currentVersion(), "old")
        XCTAssertEqual(try sandbox.stagedVersion(), "new")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: sandbox.openLogURL.path)
        )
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

    func testScriptPreservesCanonicalLockAndOldRecordsWhenQuarantineIsCarried() throws {
        let sandbox = try InstallScriptSandbox(hasCarriedQuarantineRecord: true)
        defer { sandbox.remove() }

        let result = try sandbox.run(openExit: 0)
        let trace = try String(contentsOf: sandbox.traceURL, encoding: .utf8)

        XCTAssertEqual(result, 0, trace)
        XCTAssertEqual(try sandbox.currentVersion(), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.manifest.downloadRoot.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.lockURL.path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: sandbox.context.canonicalManifestURL.path
        ))
        let preserved = try JSONDecoder().decode(
            UpdateTransactionManifest.self,
            from: Data(contentsOf: sandbox.context.canonicalManifestURL)
        )
        XCTAssertEqual(preserved.quarantineRecords, sandbox.manifest.quarantineRecords)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.installRetiredLockURL.path))
        XCTAssertEqual(try sandbox.candidateJournal().lockRetirementRecords, [])
    }

    func testScriptRejectsReplacedCanonicalLockBeforeMutation() throws {
        let sandbox = try InstallScriptSandbox()
        defer { sandbox.remove() }

        let result = try sandbox.run(
            openExit: 0,
            performInAppSwap: false
        ) { fixture in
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
        XCTAssertTrue(
            try String(contentsOf: sandbox.openLogURL, encoding: .utf8)
                .hasSuffix("rollback-open\n")
        )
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

    init(events: InstallerEvents) {}

    func arm() {
        lock.withLock { isArmed = true }
    }

    func observe(_ event: UpdateTransactionCoordinatorEvent) throws {
        guard case .manifestFileSynced = event else { return }
        let shouldFail = lock.withLock {
            defer { isArmed = false }
            return isArmed
        }
        if shouldFail { throw TestError("handoff sync failed") }
    }
}

private final class PostPublicationHandoffFault: @unchecked Sendable {
    private let lock = NSLock()
    private var isArmed = false

    func arm() {
        lock.withLock { isArmed = true }
    }

    func observe(_ event: UpdateTransactionCoordinatorEvent) throws {
        guard case .manifestDirectorySynced = event else { return }
        let shouldFail = lock.withLock {
            defer { isArmed = false }
            return isArmed
        }
        if shouldFail { throw TestError("post-publication handoff fault") }
    }
}

private final class InstallerScriptCreationFault: @unchecked Sendable {
    enum Stage: Equatable {
        case chmod
        case partialWrite
        case fileSync
        case rootSync
        case cleanupSync
        case finalIdentity
    }

    private let lock = NSLock()
    private let stage: Stage
    private var didFailPrimary = false
    private var didFailCleanup = false
    private var didWritePartial = false
    private var syncCallCount = 0
    private var statCallCount = 0

    init(stage: Stage) {
        self.stage = stage
    }

    var systemCalls: UpdateInstallerScriptSystemCalls {
        var calls = UpdateInstallerScriptSystemCalls.live
        calls.fchmod = { [self] descriptor, mode in
            let shouldFail = lock.withLock {
                guard !didFailPrimary,
                      stage == .chmod || stage == .cleanupSync else { return false }
                didFailPrimary = true
                return true
            }
            if shouldFail {
                errno = EIO
                return -1
            }
            return Darwin.fchmod(descriptor, mode)
        }
        calls.write = { [self] descriptor, bytes, count in
            let action: Int = lock.withLock {
                guard stage == .partialWrite, !didFailPrimary else { return 0 }
                if !didWritePartial {
                    didWritePartial = true
                    return 1
                }
                didFailPrimary = true
                return 2
            }
            if action == 1 {
                return Darwin.write(descriptor, bytes, min(count, 17))
            }
            if action == 2 {
                errno = EIO
                return -1
            }
            return Darwin.write(descriptor, bytes, count)
        }
        calls.fsync = { [self] descriptor in
            let shouldFail = lock.withLock {
                syncCallCount += 1
                if stage == .fileSync, !didFailPrimary, syncCallCount == 1 {
                    didFailPrimary = true
                    return true
                }
                if stage == .rootSync, !didFailPrimary, syncCallCount == 2 {
                    didFailPrimary = true
                    return true
                }
                if stage == .cleanupSync, didFailPrimary, !didFailCleanup {
                    didFailCleanup = true
                    return true
                }
                return false
            }
            if shouldFail {
                errno = EIO
                return -1
            }
            return Darwin.fsync(descriptor)
        }
        calls.fstat = { [self] descriptor, info in
            let shouldFail = lock.withLock {
                statCallCount += 1
                return stage == .finalIdentity && statCallCount > 1
            }
            if shouldFail {
                errno = EIO
                return -1
            }
            return Darwin.fstat(descriptor, info)
        }
        return calls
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

private enum ScriptHealthMode: String {
    case crashAfterMarker
    case healthy
    case missing
    case wrongToken
}

private final class InstallScriptSandbox {
    let root: URL
    let updatesRoot: URL
    let lockURL: URL
    let currentAppURL: URL
    let backupAppURL: URL
    let stagedAppURL: URL
    let openLogURL: URL
    let traceURL: URL
    let unrelatedBackupURL: URL
    let retiredLockURL: URL?
    let installRetirementDestination: String
    let installRetiredLockURL: URL
    let manifest: UpdateTransactionManifest
    let context: UpdateReadyInstallContext
    let token = UUID()
    private let launchStubURL: URL
    private let launchPIDURL: URL
    private let swapStubURL: URL
    private let swapCountURL: URL
    private let completionStubURL: URL
    private let openStubURL: URL
    private let moveStubURL: URL
    private let moveCountURL: URL
    private let retirementStubURL: URL

    init(
        hasUnresolvedRetiredRecord: Bool = false,
        hasCarriedQuarantineRecord: Bool = false
    ) throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-install-script-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        updatesRoot = root.appendingPathComponent("Updates", isDirectory: true)
        try FileManager.default.createDirectory(at: updatesRoot, withIntermediateDirectories: false)
        lockURL = updatesRoot.appendingPathComponent(".transaction-lock", isDirectory: true)
        try FileManager.default.createDirectory(at: lockURL, withIntermediateDirectories: false)
        let candidateJournalURL = updatesRoot.appendingPathComponent(".transaction-candidates.json")
        try Data("{\"records\":[]}".utf8).write(to: candidateJournalURL)

        let transactionID = UUID()
        installRetirementDestination = ".transaction-retired-\(UUID().uuidString)"
        installRetiredLockURL = updatesRoot.appendingPathComponent(
            installRetirementDestination,
            isDirectory: true
        )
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
        launchStubURL = root.appendingPathComponent("launch-stub.zsh")
        launchPIDURL = root.appendingPathComponent("launch.pid")
        swapStubURL = root.appendingPathComponent("swap-stub.zsh")
        swapCountURL = root.appendingPathComponent("swap-count")
        completionStubURL = root.appendingPathComponent("completion-stub.zsh")
        openStubURL = root.appendingPathComponent("open-stub.zsh")
        moveStubURL = root.appendingPathComponent("move-stub.zsh")
        moveCountURL = root.appendingPathComponent("move-count")
        retirementStubURL = root.appendingPathComponent("retire-stub.zsh")
        try """
        #!/bin/zsh
        print -r -- launch >> "$OPEN_LOG"
        print -r -- "$$" > "$LAUNCH_PID"
        [[ "$1" == '\(UpdateInstallHealthConfirmationRequest.argument)' ]] || exit 90
        [[ "$2" == "$EXPECTED_UPDATES_ROOT" ]] || exit 91
        [[ "$3" == "$RETIRE_TRANSACTION" ]] || exit 92
        [[ "$4" == "$RETIRE_TOKEN" ]] || exit 93
        [[ "$OPEN_EXIT" == '0' ]] || exit "$OPEN_EXIT"
        marker="$EXPECTED_UPDATES_ROOT/$RETIRE_TRANSACTION/\(UpdateInstallHealthConfirmationRequest.markerName)"
        if [[ "$HEALTH_MODE" != 'missing' ]]; then
          marker_token="$RETIRE_TOKEN"
          [[ "$HEALTH_MODE" != 'wrongToken' ]] || marker_token="$WRONG_HEALTH_TOKEN"
          /usr/bin/printf '{"transactionID":"%s","token":"%s","targetVersion":"2.0.0","processIdentity":{"pid":%s,"startSeconds":1,"startMicroseconds":1}}' "$RETIRE_TRANSACTION" "$marker_token" "$$" > "$marker" || exit 94
        fi
        if [[ "$HEALTH_MODE" == 'crashAfterMarker' ]]; then
          sleep 0.03
          exit 77
        fi
        while [[ -e "$marker" || "$HEALTH_MODE" == 'missing' ]]; do
          sleep 0.02
        done
        exit 0
        """.write(to: launchStubURL, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: launchStubURL.path
        )
        try """
        #!/bin/zsh
        IFS= read -r supplied_token
        [[ "$supplied_token" == "$RETIRE_TOKEN" ]] || exit 95
        [[ "$1" == '\(UpdateInstallAppSwapRequest.argument)' ]] || exit 96
        [[ "$2" == "$EXPECTED_UPDATES_ROOT" ]] || exit 97
        [[ "$3" == "$RETIRE_TRANSACTION" ]] || exit 98
        [[ "$SWAP_EXIT" == '0' ]] || exit "$SWAP_EXIT"
        count=0
        [[ ! -f "$SWAP_COUNT" ]] || count="$(<"$SWAP_COUNT")"
        count=$((count + 1))
        print -r -- "$count" > "$SWAP_COUNT"
        temporary="$EXPECTED_UPDATES_ROOT/swap-\(UUID().uuidString)"
        /bin/mv -- "$5" "$temporary" || exit 100
        /bin/mv -- "$6" "$5" || exit 101
        /bin/mv -- "$temporary" "$6" || exit 102
        [[ "$SWAP_FAIL_AFTER_MUTATION" != '1' || "$count" != '1' ]] || exit 103
        """.write(to: swapStubURL, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: swapStubURL.path
        )
        try """
        #!/bin/zsh
        IFS= read -r supplied_token
        [[ "$supplied_token" == "$RETIRE_TOKEN" ]] || exit 104
        [[ "$1" == '\(UpdateInstallCompletionRequest.argument)' ]] || exit 105
        [[ "$2" == "$EXPECTED_UPDATES_ROOT" ]] || exit 106
        [[ "$3" == "$RETIRE_TRANSACTION" ]] || exit 107
        exit "$COMPLETION_EXIT"
        """.write(to: completionStubURL, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: completionStubURL.path
        )
        try """
        #!/bin/zsh
        print -r -- rollback-open >> "$OPEN_LOG"
        exit 0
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
        try """
        #!/bin/zsh
        [[ "$RETIRE_MOVE_BEFORE_FAILURE" == '1' || "$RETIRE_EXIT" == '0' ]] || exit "$RETIRE_EXIT"
        device="$(/usr/bin/stat -f '%d' -- "$EXPECTED_LOCK")" || exit 81
        inode="$(/usr/bin/stat -f '%i' -- "$EXPECTED_LOCK")" || exit 82
        /usr/bin/printf '{"records":[],"lockRetirementRecords":[{"sourceRelativeName":".transaction-lock","destinationRelativeName":"%s","device":%s,"inode":%s,"transactionID":"%s","token":"%s"}]}' "$RETIRE_DESTINATION" "$device" "$inode" "$RETIRE_TRANSACTION" "$RETIRE_TOKEN" > "$RETIRE_JOURNAL" || exit 83
        /bin/mv -- "$EXPECTED_LOCK" "$EXPECTED_RETIRED" || exit 84
        exit "$RETIRE_EXIT"
        """.write(to: retirementStubURL, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: retirementStubURL.path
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
            hasUnresolvedCandidateRecords: false,
            updatesRootIdentity: try Self.identity(of: updatesRoot, directory: true)
        )
    }

    func writeInstallingManifest(owner: UpdateProcessIdentity) throws {
        var handedOff = manifest
        handedOff.phase = .installing
        handedOff.owner = owner
        handedOff.installHandoffToken = token
        handedOff.transactionRootIdentity = try Self.identity(
            of: handedOff.downloadRoot,
            directory: true
        )
        handedOff.stagingRootIdentity = try Self.identity(
            of: handedOff.stagingRoot,
            directory: true
        )
        handedOff.stagedAppIdentity = try Self.identity(
            of: stagedAppURL,
            directory: true
        )
        handedOff.installOriginalAppIdentity = try Self.identity(
            of: currentAppURL,
            directory: true
        )
        handedOff.installerScriptIdentity = try Self.identity(
            of: handedOff.installerScriptURL,
            directory: false
        )
        handedOff.installUpdatesRootIdentity = context.updatesRootIdentity
        handedOff.installCanonicalLockIdentity = context.canonicalLockIdentity
        handedOff.installLockRetirementDestination = installRetirementDestination
        handedOff.updatedAt = Date()
        try JSONEncoder().encode(handedOff).write(
            to: context.canonicalManifestURL,
            options: .atomic
        )
    }

    func run(
        openExit: Int32,
        healthMode: ScriptHealthMode = .healthy,
        proofMutation: ScriptProofMutation = .none,
        failSwap: Bool = false,
        failSwapAfterMutation: Bool = false,
        failMoveAt: Int? = nil,
        retirementExit: Int = 0,
        retirementMovesBeforeFailure: Bool = false,
        holdParentFor: TimeInterval = 0,
        parentWaitAttempts: Int = 300,
        parentWaitInterval: Double = 0.2,
        parentIdentityAssertions: InstallScriptParentIdentityAssertions? = nil,
        performInAppSwap: Bool = true,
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
            lockRetirementDestination: installRetirementDestination,
            openExecutableURL: openStubURL,
            launchExecutableURL: launchStubURL,
            swapExecutableURL: swapStubURL,
            completionExecutableURL: completionStubURL,
            moveExecutableURL: failMoveAt == nil
                ? URL(fileURLWithPath: "/bin/mv")
                : moveStubURL,
            retirementExecutableURL: retirementStubURL,
            parentIdentityAssertions: parentIdentityAssertions,
            parentWaitAttempts: parentWaitAttempts,
            parentWaitInterval: parentWaitInterval,
            healthCheckAttempts: 25,
            healthCheckInterval: 0.08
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
            "EXPECTED_UPDATES_ROOT": updatesRoot.path,
            "OPEN_LOG": openLogURL.path,
            "LAUNCH_PID": launchPIDURL.path,
            "OPEN_EXIT": String(openExit),
            "HEALTH_MODE": healthMode.rawValue,
            "WRONG_HEALTH_TOKEN": UUID().uuidString,
            "SWAP_EXIT": failSwap ? "70" : "0",
            "SWAP_COUNT": swapCountURL.path,
            "SWAP_FAIL_AFTER_MUTATION": failSwapAfterMutation ? "1" : "0",
            "COMPLETION_EXIT": "0",
            "MOVE_COUNT": moveCountURL.path,
            "FAIL_MOVE_AT": String(failMoveAt ?? -1),
            "RETIRE_EXIT": String(retirementExit),
            "RETIRE_MOVE_BEFORE_FAILURE": retirementMovesBeforeFailure ? "1" : "0",
            "RETIRE_DESTINATION": installRetirementDestination,
            "EXPECTED_RETIRED": installRetiredLockURL.path,
            "RETIRE_JOURNAL": context.candidateJournalURL.path,
            "RETIRE_TRANSACTION": manifest.transactionID.uuidString,
            "RETIRE_TOKEN": token.uuidString,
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
        handedOff.hasCarriedQuarantineRecords = handedOff.quarantineRecords.contains {
            $0.originalRelativeName != handedOff.transactionID.uuidString
                || $0.device != handedOff.transactionRootIdentity?.device
                || $0.inode != handedOff.transactionRootIdentity?.inode
        }
        handedOff.stagingRootIdentity = stagingIdentity
        handedOff.stagedAppIdentity = stagedIdentity
        handedOff.installOriginalAppIdentity = try Self.identity(
            of: currentAppURL,
            directory: true
        )
        handedOff.installerScriptIdentity = scriptIdentity
        handedOff.installUpdatesRootIdentity = context.updatesRootIdentity
        handedOff.installCanonicalLockIdentity = context.canonicalLockIdentity
        handedOff.installLockRetirementDestination = installRetirementDestination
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
        // Production swaps current<->staged inside the app process after the
        // durable handoff and before the parent exits; mirror that here so the
        // script sees the post-swap layout it now only verifies.
        if performInAppSwap {
            let temporary = root.appendingPathComponent(
                "in-app-swap-\(UUID().uuidString)",
                isDirectory: true
            )
            try FileManager.default.moveItem(at: currentAppURL, to: temporary)
            try FileManager.default.moveItem(at: stagedAppURL, to: currentAppURL)
            try FileManager.default.moveItem(at: temporary, to: stagedAppURL)
        }
        if holdParentFor > 0 {
            Thread.sleep(forTimeInterval: holdParentFor)
            let expectedCurrent = performInAppSwap ? "new" : "old"
            let expectedStaged = performInAppSwap ? "old" : "new"
            guard try currentVersion() == expectedCurrent,
                  try stagedVersion() == expectedStaged,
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

    func launchedPID() throws -> Int32 {
        let value = try String(contentsOf: launchPIDURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return try XCTUnwrap(Int32(value))
    }

    func stagedVersion() throws -> String {
        try String(contentsOf: stagedAppURL.appendingPathComponent("version"), encoding: .utf8)
    }

    func candidateJournal() throws -> UpdateCandidateJournal {
        try JSONDecoder().decode(
            UpdateCandidateJournal.self,
            from: Data(contentsOf: context.candidateJournalURL)
        )
    }

    func parentIdentityAssertions() throws -> InstallScriptParentIdentityAssertions {
        InstallScriptParentIdentityAssertions(
            currentRootURL: root,
            currentRootIdentity: try Self.identity(of: root, directory: true),
            currentParentURL: currentAppURL.deletingLastPathComponent(),
            currentParentIdentity: try Self.identity(
                of: currentAppURL.deletingLastPathComponent(),
                directory: true
            ),
            updatesRootURL: updatesRoot,
            updatesRootIdentity: try Self.identity(of: updatesRoot, directory: true),
            stagingParentURL: manifest.downloadRoot,
            stagingParentIdentity: try Self.identity(of: manifest.downloadRoot, directory: true)
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    static func identity(of url: URL, directory: Bool) throws -> UpdateFilesystemIdentity {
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

private final class ScriptedProcessLauncher: UpdateInstallProcessLaunching {
    private(set) var launchedScriptURLs: [URL] = []
    private let launch: (Int, URL) throws -> any LaunchedUpdateHelper

    init(launch: @escaping (Int, URL) throws -> any LaunchedUpdateHelper) {
        self.launch = launch
    }

    func launch(scriptURL: URL) throws -> any LaunchedUpdateHelper {
        launchedScriptURLs.append(scriptURL)
        return try launch(launchedScriptURLs.count, scriptURL)
    }
}

private final class RecordingLaunchedHelper: LaunchedUpdateHelper {
    let identity: UpdateProcessIdentity
    private(set) var didTerminate = false
    private(set) var didWaitUntilExit = false

    /// Defaults to the live identity of the test host process: the in-app
    /// swap validates the helper's authority against a live process, so a
    /// fabricated identity would be rejected.
    init(identity: UpdateProcessIdentity? = nil) {
        self.identity = identity
            ?? UpdateProcessIdentity.current()
            ?? UpdateProcessIdentity(pid: 9_876, startSeconds: 10, startMicroseconds: 11)
    }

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

private final class RetirementRequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storedRequest: UpdateLockRetirementRequest?

    var request: UpdateLockRetirementRequest? {
        lock.withLock { storedRequest }
    }

    func record(_ request: UpdateLockRetirementRequest) {
        lock.withLock { storedRequest = request }
    }
}

private struct TestError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private func withPreservedDescriptors<T>(
    _ descriptors: [Int32],
    _ body: () throws -> T
) throws -> T {
    let preserved = descriptors.map { descriptor -> (Int32, Int32, Int32) in
        let flags = fcntl(descriptor, F_GETFD)
        let backup = flags >= 0 ? fcntl(descriptor, F_DUPFD_CLOEXEC, 768) : -1
        close(descriptor)
        return (descriptor, backup, flags)
    }
    defer {
        for (descriptor, backup, flags) in preserved.reversed() {
            close(descriptor)
            if backup >= 0 {
                _ = dup2(backup, descriptor)
                _ = fcntl(descriptor, F_SETFD, flags)
                close(backup)
            }
        }
    }
    return try body()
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
