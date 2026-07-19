// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.

#if D5_EVIDENCE_HARNESS
import Darwin
import Foundation
import XCTest
@testable import Nusto

@MainActor
final class D5EvidenceBootstrapTests: XCTestCase {
    func testXCTestEnvironmentSelectsTestsWithoutRunningBootstrapFactories() throws {
        let fixture = try D5BootstrapFixture.make()
        defer { fixture.remove() }
        var normalFactoryCalls = 0
        var evidenceFactoryCalls = 0

        let resolution = AppLaunchResolution<Int>.resolve(
            environment: ["XCTestConfigurationFilePath": "/private/tmp/nusto.xctestconfiguration"],
            bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
            allowedRoot: fixture.allowedRoot,
            makeNormalBootstrap: {
                normalFactoryCalls += 1
                return 1
            },
            makeEvidenceBootstrap: { _ in
                evidenceFactoryCalls += 1
                return 2
            }
        )

        XCTAssertEqual(resolution.selection, .tests)
        XCTAssertNil(resolution.bootstrap)
        XCTAssertEqual(normalFactoryCalls, 0)
        XCTAssertEqual(evidenceFactoryCalls, 0)
    }

    func testValidD5EnvironmentSelectsEvidenceAndRunsOnlyEvidenceFactory() throws {
        let fixture = try D5BootstrapFixture.make()
        defer { fixture.remove() }
        var normalFactoryCalls = 0
        var evidenceFactoryCalls = 0

        let resolution = AppLaunchResolution<Int>.resolve(
            environment: fixture.environment(),
            bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
            allowedRoot: fixture.allowedRoot,
            makeNormalBootstrap: {
                normalFactoryCalls += 1
                return 1
            },
            makeEvidenceBootstrap: { configuration in
                evidenceFactoryCalls += 1
                XCTAssertEqual(configuration.runRoot, fixture.runRoot)
                return 2
            }
        )

        XCTAssertEqual(resolution.selection, .d5Evidence)
        XCTAssertEqual(resolution.bootstrap, 2)
        XCTAssertEqual(resolution.evidenceConfiguration?.runRoot, fixture.runRoot)
        XCTAssertEqual(normalFactoryCalls, 0)
        XCTAssertEqual(evidenceFactoryCalls, 1)
    }

    func testPartialD5EnvironmentIsRejectedWithoutRunningAnyFactory() throws {
        let fixture = try D5BootstrapFixture.make()
        defer { fixture.remove() }
        var normalFactoryCalls = 0
        var evidenceFactoryCalls = 0
        var environment = fixture.environment()
        environment.removeValue(forKey: "NUSTO_D5_EVIDENCE_MODE")

        let resolution = AppLaunchResolution<Int>.resolve(
            environment: environment,
            bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
            allowedRoot: fixture.allowedRoot,
            makeNormalBootstrap: {
                normalFactoryCalls += 1
                return 1
            },
            makeEvidenceBootstrap: { _ in
                evidenceFactoryCalls += 1
                return 2
            }
        )

        XCTAssertEqual(resolution.selection, .rejectedEvidence)
        XCTAssertNil(resolution.bootstrap)
        XCTAssertEqual(normalFactoryCalls, 0)
        XCTAssertEqual(evidenceFactoryCalls, 0)
    }

    func testEvidenceActivationWithoutAllowedRootIsRejectedWithoutRunningAnyFactory() throws {
        let fixture = try D5BootstrapFixture.make()
        defer { fixture.remove() }
        var normalFactoryCalls = 0
        var evidenceFactoryCalls = 0

        let resolution = AppLaunchResolution<Int>.resolve(
            environment: fixture.environment(),
            bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
            allowedRoot: nil,
            makeNormalBootstrap: {
                normalFactoryCalls += 1
                return 1
            },
            makeEvidenceBootstrap: { _ in
                evidenceFactoryCalls += 1
                return 2
            }
        )

        XCTAssertEqual(resolution.selection, .rejectedEvidence)
        XCTAssertNil(resolution.bootstrap)
        XCTAssertEqual(normalFactoryCalls, 0)
        XCTAssertEqual(evidenceFactoryCalls, 0)
    }

    func testOrdinaryEnvironmentSelectsNormalAndRunsOnlyNormalFactory() throws {
        let fixture = try D5BootstrapFixture.make()
        defer { fixture.remove() }
        var normalFactoryCalls = 0
        var evidenceFactoryCalls = 0

        let resolution = AppLaunchResolution<Int>.resolve(
            environment: [:],
            bundleIdentifier: "com.nusto.app",
            allowedRoot: fixture.allowedRoot,
            makeNormalBootstrap: {
                normalFactoryCalls += 1
                return 1
            },
            makeEvidenceBootstrap: { _ in
                evidenceFactoryCalls += 1
                return 2
            }
        )

        XCTAssertEqual(resolution.selection, .normal)
        XCTAssertEqual(resolution.bootstrap, 1)
        XCTAssertEqual(normalFactoryCalls, 1)
        XCTAssertEqual(evidenceFactoryCalls, 0)
    }

    func testLifecyclePolicyDisablesNormalLifecycleForTestsAndEvidenceSelections() {
        for selection in [AppLaunchSelection.tests, .d5Evidence, .rejectedEvidence] {
            let policy = AppLaunchLifecyclePolicy(selection: selection)
            XCTAssertFalse(policy.allowsNormalUI, "\(selection)")
            XCTAssertFalse(policy.allowsBackgroundServices, "\(selection)")
            XCTAssertFalse(policy.allowsLaunchMaintenance, "\(selection)")
            XCTAssertFalse(policy.allowsGhosttyStartup, "\(selection)")
        }

        let normal = AppLaunchLifecyclePolicy(selection: .normal)
        XCTAssertTrue(normal.allowsNormalUI)
        XCTAssertTrue(normal.allowsBackgroundServices)
        XCTAssertTrue(normal.allowsLaunchMaintenance)
        XCTAssertTrue(normal.allowsGhosttyStartup)
    }

    func testEvidenceBootstrapUsesOnlyD5ManagedRootsAndDisablesSideEffects() throws {
        let fixture = try D5BootstrapFixture.make()
        defer { fixture.remove() }
        let configuration = try XCTUnwrap(D5EvidenceConfiguration.resolve(
            environment: fixture.environment(),
            bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
            allowedRoot: fixture.allowedRoot
        ))
        let suiteName = "nusto-d5-bootstrap-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        XCTAssertNil(defaults.persistentDomain(forName: suiteName))

        let bootstrap = try AppBootstrap.makeForD5Evidence(
            configuration: configuration,
            bundle: .main,
            automaticUserDefaults: defaults
        )

        XCTAssertFalse(bootstrap.startsBackgroundServices)
        XCTAssertFalse(bootstrap.launchPolicy.allowsLaunchMaintenance)
        XCTAssertFalse(bootstrap.launchPolicy.allowsAutomaticUserDefaultsWrites)
        XCTAssertEqual(
            try XCTUnwrap(bootstrap.d5EvidenceConfiguration).runRoot,
            configuration.runRoot
        )
        XCTAssertEqual(
            try XCTUnwrap(bootstrap.d5EvidenceConfiguration).managedRoots,
            configuration.managedRoots
        )
        XCTAssertNil(defaults.persistentDomain(forName: suiteName))
    }

    func testEvidenceBootstrapDoesNotLoadUserConfigurationDefaults() throws {
        let fixture = try D5BootstrapFixture.make()
        defer { fixture.remove() }
        let configuration = try XCTUnwrap(D5EvidenceConfiguration.resolve(
            environment: fixture.environment(),
            bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
            allowedRoot: fixture.allowedRoot
        ))
        let configurationLoader = D5ConfigurationLoaderCounter()

        _ = try AppBootstrap.makeForD5Evidence(
            configuration: configuration,
            configurationDefaultsLoader: { configurationLoader.calls += 1 }
        )

        XCTAssertEqual(configurationLoader.calls, 0)
    }

    func testEvidenceBootstrapDoesNotCallLiveRemoteControllerFactory() throws {
        let fixture = try D5BootstrapFixture.make()
        defer { fixture.remove() }
        let configuration = try XCTUnwrap(D5EvidenceConfiguration.resolve(
            environment: fixture.environment(),
            bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
            allowedRoot: fixture.allowedRoot
        ))
        let liveFactory = D5FactoryCounter()

        _ = try AppBootstrap.makeForD5Evidence(
            configuration: configuration,
            liveRemoteControllerFactory: {
                liveFactory.calls += 1
                fatalError("D5 must not construct the live remote controller")
            }
        )

        XCTAssertEqual(liveFactory.calls, 0)
    }

    func testEvidenceBootstrapPassesOnlyManagedRootsToMemoryStoreFactory() throws {
        let fixture = try D5BootstrapFixture.make()
        defer { fixture.remove() }
        let configuration = try XCTUnwrap(D5EvidenceConfiguration.resolve(
            environment: fixture.environment(),
            bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
            allowedRoot: fixture.allowedRoot
        ))
        let factory = D5MemoryStoreFactoryRecorder()

        let bootstrap = try AppBootstrap.makeForD5Evidence(
            configuration: configuration,
            memoryStoreFactory: { home, layoutDirectory in
                factory.homes.append(home)
                factory.layoutDirectories.append(layoutDirectory)
                return MemoryStore(
                    homeDirectory: home,
                    layoutStore: LayoutPersistence(directory: layoutDirectory),
                    startsBackgroundServices: false,
                    initialScope: .init(
                        enabledSources: [:],
                        customPaths: [],
                        obsidianVaultPath: nil,
                        customPathExtensions: [],
                        workspaceCwds: []
                    ),
                    watchScopeResolver: { _, resolvedHome in
                        factory.resolvedHomes.append(resolvedHome)
                        return AtlasWatchFilter.resolve(
                            scope: .init(
                                enabledSources: [:],
                                customPaths: [],
                                obsidianVaultPath: nil,
                                customPathExtensions: [],
                                workspaceCwds: []
                            ),
                            home: resolvedHome
                        )
                    }
                )
            }
        )

        XCTAssertEqual(factory.homes, [configuration.settingsRoot])
        XCTAssertEqual(factory.layoutDirectories, [configuration.settingsRoot])
        XCTAssertFalse(factory.resolvedHomes.isEmpty)
        XCTAssertTrue(factory.resolvedHomes.allSatisfy { $0 == configuration.settingsRoot })
        XCTAssertTrue(bootstrap.appModel.memoryStore.homeDirectory.path.hasPrefix(configuration.runRoot.path + "/"))
    }

    func testEvidenceLifecycleRunsValidOperationOnceAndNormalizesZeroStatus() async throws {
        let fixture = try D5BootstrapFixture.make()
        defer { fixture.remove() }
        let configuration = try XCTUnwrap(D5EvidenceConfiguration.resolve(
            environment: fixture.environment(),
            bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
            allowedRoot: fixture.allowedRoot
        ))
        let recorder = D5LifecycleRecorder()

        await D5EvidenceLifecycle.run(
            selection: .d5Evidence,
            configuration: configuration,
            operation: { _ in recorder.operationCalls += 1; return 0 },
            terminate: { recorder.statuses.append($0) }
        )

        XCTAssertEqual(recorder.operationCalls, 1)
        XCTAssertEqual(recorder.statuses, [D5EvidenceLifecycle.unavailableExitStatus])
    }

    func testEvidenceLifecyclePreservesNonzeroAndSkipsNonEvidenceSelections() async throws {
        let fixture = try D5BootstrapFixture.make()
        defer { fixture.remove() }
        let configuration = try XCTUnwrap(D5EvidenceConfiguration.resolve(
            environment: fixture.environment(),
            bundleIdentifier: D5EvidenceConfiguration.requiredBundleIdentifier,
            allowedRoot: fixture.allowedRoot
        ))
        let recorder = D5LifecycleRecorder()

        await D5EvidenceLifecycle.run(
            selection: .d5Evidence,
            configuration: configuration,
            operation: { _ in recorder.operationCalls += 1; return 75 },
            terminate: { recorder.statuses.append($0) }
        )
        for selection in [AppLaunchSelection.rejectedEvidence, .normal, .tests] {
            await D5EvidenceLifecycle.run(
                selection: selection,
                configuration: configuration,
                operation: { _ in recorder.operationCalls += 1; return 1 },
                terminate: { recorder.statuses.append($0) }
            )
        }

        XCTAssertEqual(recorder.operationCalls, 1)
        XCTAssertEqual(recorder.statuses, [75, D5EvidenceLifecycle.unavailableExitStatus])
    }

    func testUpdateInfrastructureRejectsUpdatesDirectoryReplacement() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let updates = root.appendingPathComponent("Updates", isDirectory: true)
        let displaced = root.appendingPathComponent("Updates-displaced", isDirectory: true)
        try FileManager.default.createDirectory(at: updates, withIntermediateDirectories: false)
        let expectedIdentity = try filesystemIdentity(of: updates)

        let pinnedEnvironment = LiveUpdateEnvironment(
            updatesRoot: updates,
            expectedUpdatesRootIdentity: expectedIdentity
        )
        XCTAssertNotNil(pinnedEnvironment.updateInfrastructure)

        try FileManager.default.moveItem(at: updates, to: displaced)
        try FileManager.default.createDirectory(at: updates, withIntermediateDirectories: false)

        let replacementEnvironment = LiveUpdateEnvironment(
            updatesRoot: updates,
            expectedUpdatesRootIdentity: expectedIdentity
        )
        XCTAssertNil(replacementEnvironment.updateInfrastructure)
    }

    func testUpdateInfrastructureRejectsWrongExpectedIdentityWithoutFallback() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let updates = root.appendingPathComponent("Updates", isDirectory: true)
        try FileManager.default.createDirectory(at: updates, withIntermediateDirectories: false)

        let environment = LiveUpdateEnvironment(
            updatesRoot: updates,
            expectedUpdatesRootIdentity: UpdateFilesystemIdentity(device: 0, inode: 0)
        )

        XCTAssertNil(environment.updateInfrastructure)
    }

    // Intentionally not invoked: this is a RED compile assertion without
    // constructing a live update controller or selecting a user directory.
    private func assertAppModelAcceptsInjectedUpdateController(
        _ updateController: UpdateController
    ) {
        let root = URL(fileURLWithPath: "/private/tmp/nusto-d5-unused", isDirectory: true)
        _ = AppModel(
            persistence: WorkspacePersistence(directory: root),
            settingsStore: SettingsStore(directory: root),
            startsBackgroundServices: false,
            updateController: updateController
        )
    }

    private func filesystemIdentity(of directory: URL) throws -> UpdateFilesystemIdentity {
        let descriptor = directory.path.withCString {
            open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        defer { close(descriptor) }
        var metadata = stat()
        XCTAssertEqual(fstat(descriptor, &metadata), 0)
        return UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(metadata.st_dev)),
            inode: UInt64(metadata.st_ino)
        )
    }

    private func makeTemporaryDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-d5-bootstrap-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }
}

@MainActor
private final class D5ConfigurationLoaderCounter {
    var calls = 0
}

@MainActor
private final class D5FactoryCounter {
    var calls = 0
}

@MainActor
private final class D5MemoryStoreFactoryRecorder {
    var homes: [URL] = []
    var layoutDirectories: [URL] = []
    var resolvedHomes: [URL] = []
}

@MainActor
private final class D5LifecycleRecorder {
    var operationCalls = 0
    var statuses: [Int32] = []
}

private struct D5BootstrapFixture {
    let allowedRoot: URL
    let runID: String
    let runRoot: URL
    let outputURL: URL
    let startGateURL: URL
    let continueGateURL: URL

    static func make() throws -> Self {
        let allowedRoot = physicalTemporaryDirectory
            .appendingPathComponent("nusto-d5-bootstrap-\(UUID().uuidString)", isDirectory: true)
        let runID = "A2D67B39-63E8-4CA7-A62E-3B37D7E9B55A"
        let runRoot = allowedRoot.appendingPathComponent("runs", isDirectory: true)
            .appendingPathComponent(runID, isDirectory: true)
        let outputDirectory = runRoot.appendingPathComponent("Output", isDirectory: true)
        let gatesDirectory = runRoot.appendingPathComponent("Gates", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: gatesDirectory, withIntermediateDirectories: true)
        for name in ["Updates", "Workspace", "Settings"] {
            try FileManager.default.createDirectory(
                at: runRoot.appendingPathComponent(name, isDirectory: true),
                withIntermediateDirectories: false
            )
        }
        try runID.data(using: .utf8)!.write(
            to: runRoot.appendingPathComponent(".nusto-d5-evidence-root")
        )

        return Self(
            allowedRoot: allowedRoot,
            runID: runID,
            runRoot: runRoot,
            outputURL: outputDirectory.appendingPathComponent("evidence.json"),
            startGateURL: gatesDirectory.appendingPathComponent("start.gate"),
            continueGateURL: gatesDirectory.appendingPathComponent("continue.gate")
        )
    }

    func environment() -> [String: String] {
        [
            "NUSTO_D5_EVIDENCE_MODE": "1",
            "NUSTO_D5_EVIDENCE_RUN_ID": runID,
            "NUSTO_D5_EVIDENCE_ROOT": runRoot.path,
            "NUSTO_D5_EVIDENCE_SCENARIO": "dualInstance",
            "NUSTO_D5_EVIDENCE_ROLE": "owner",
            "NUSTO_D5_EVIDENCE_OUTPUT": outputURL.path,
            "NUSTO_D5_EVIDENCE_START_GATE": startGateURL.path,
            "NUSTO_D5_EVIDENCE_CONTINUE_GATE": continueGateURL.path,
        ]
    }

    func remove() {
        try? FileManager.default.removeItem(at: allowedRoot)
    }

    private static var physicalTemporaryDirectory: URL {
        let path = FileManager.default.temporaryDirectory.path
        let physicalPath = path.hasPrefix("/var/") ? "/private" + path : path
        return URL(fileURLWithPath: physicalPath, isDirectory: true)
    }
}
#endif
