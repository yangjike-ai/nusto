// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
// GNU Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import Foundation
#if D5_EVIDENCE_HARNESS
import Darwin
#endif

enum PerformanceFixture {
    static func make(root: URL) -> WorkspacePersistenceFile {
        let workspaces = (0..<5).map { index in
            var workspace = Workspace(name: "Perf \(index + 1)", cwd: root)
            let first = WorkspaceTab(
                name: "task-a",
                paneTree: PaneTree(.leaf(Pane(kind: .terminal, cwd: root.path)))
            )
            let second = WorkspaceTab(
                name: "task-b",
                paneTree: PaneTree(.leaf(Pane(kind: .terminal, cwd: root.path)))
            )
            workspace.tabs = [first, second]
            workspace.activeTabId = first.id
            return workspace
        }
        return WorkspacePersistenceFile(workspaces: workspaces, activeId: workspaces.first?.id)
    }
}

struct PerformanceHarnessConfiguration {
    enum Fixture: String {
        case warmTen = "warm-ten"
        case localPipelines = "local-pipelines"
    }

    let fixture: Fixture
    let isolatedRoot: URL

    var workspacePersistence: WorkspacePersistence {
        WorkspacePersistence(directory: isolatedRoot)
    }

    var settingsStore: SettingsStore {
        SettingsStore(directory: isolatedRoot)
    }

    var initialState: WorkspacePersistenceFile {
        switch fixture {
        case .warmTen:
            return PerformanceFixture.make(root: isolatedRoot)
        case .localPipelines:
            var workspace = Workspace(name: "Local pipeline harness", cwd: isolatedRoot)
            var tab = workspace.tabs[0]
            if let paneID = tab.paneTree.focusedPaneId {
                tab.paneTree.close(paneId: paneID)
            }
            workspace.tabs = [tab]
            workspace.activeTabId = tab.id
            return WorkspacePersistenceFile(
                workspaces: [workspace],
                activeId: workspace.id
            )
        }
    }

    static func resolve(environment: [String: String]) -> Self? {
        #if DEBUG || PERFORMANCE_HARNESS
        guard let fixtureName = environment["NUSTO_PERF_FIXTURE"],
              let fixture = Fixture(rawValue: fixtureName),
              let root = environment["NUSTO_PERF_ROOT"] else { return nil }
        return Self(
            fixture: fixture,
            isolatedRoot: URL(fileURLWithPath: root, isDirectory: true)
        )
        #else
        return nil
        #endif
    }
}

struct PerformanceHarnessPolicy {
    let isActive: Bool

    var allowsLaunchMaintenance: Bool { !isActive }
    var allowsAutomaticUserDefaultsWrites: Bool { !isActive }

    static func resolve(environment: [String: String]) -> Self {
        Self(isActive: PerformanceHarnessConfiguration.resolve(environment: environment) != nil)
    }
}

enum AppLaunchSelection: Equatable {
    case normal
    case tests
    #if D5_EVIDENCE_HARNESS
    case d5Evidence
    case rejectedEvidence
    #endif
}

struct AppLaunchLifecyclePolicy {
    let selection: AppLaunchSelection
    private let performancePolicy: PerformanceHarnessPolicy

    init(
        selection: AppLaunchSelection,
        performancePolicy: PerformanceHarnessPolicy = .init(isActive: false)
    ) {
        self.selection = selection
        self.performancePolicy = performancePolicy
    }

    var allowsNormalUI: Bool { selection == .normal }
    var allowsBackgroundServices: Bool { selection == .normal }
    var allowsLaunchMaintenance: Bool {
        selection == .normal && performancePolicy.allowsLaunchMaintenance
    }
    var allowsAutomaticUserDefaultsWrites: Bool {
        selection == .normal && performancePolicy.allowsAutomaticUserDefaultsWrites
    }
    var allowsGhosttyStartup: Bool { selection == .normal }
    var allowsNormalTerminationCleanup: Bool { selection == .normal }
}

struct AppLaunchResolution<Bootstrap> {
    let selection: AppLaunchSelection
    let bootstrap: Bootstrap?
    #if D5_EVIDENCE_HARNESS
    let evidenceConfiguration: D5EvidenceConfiguration?

    static func resolve(
        environment: [String: String],
        bundleIdentifier: String?,
        allowedRoot: URL?,
        makeNormalBootstrap: () -> Bootstrap,
        makeEvidenceBootstrap: (D5EvidenceConfiguration) -> Bootstrap?
    ) -> Self {
        guard environment["XCTestConfigurationFilePath"] == nil else {
            return Self(selection: .tests, bootstrap: nil, evidenceConfiguration: nil)
        }
        guard let allowedRoot else {
            if hasEvidenceActivation(environment: environment, bundleIdentifier: bundleIdentifier) {
                return Self(selection: .rejectedEvidence, bootstrap: nil, evidenceConfiguration: nil)
            }
            return Self(selection: .normal, bootstrap: makeNormalBootstrap(), evidenceConfiguration: nil)
        }
        do {
            guard let configuration = try D5EvidenceConfiguration.resolve(
                environment: environment,
                bundleIdentifier: bundleIdentifier,
                allowedRoot: allowedRoot
            ) else {
                return Self(selection: .normal, bootstrap: makeNormalBootstrap(), evidenceConfiguration: nil)
            }
            guard let bootstrap = makeEvidenceBootstrap(configuration) else {
                return Self(selection: .rejectedEvidence, bootstrap: nil, evidenceConfiguration: nil)
            }
            return Self(selection: .d5Evidence, bootstrap: bootstrap, evidenceConfiguration: configuration)
        } catch {
            return Self(selection: .rejectedEvidence, bootstrap: nil, evidenceConfiguration: nil)
        }
    }

    private static func hasEvidenceActivation(
        environment: [String: String],
        bundleIdentifier: String?
    ) -> Bool {
        bundleIdentifier == D5EvidenceConfiguration.requiredBundleIdentifier
            || [
                "NUSTO_D5_EVIDENCE_MODE",
                "NUSTO_D5_EVIDENCE_RUN_ID",
                "NUSTO_D5_EVIDENCE_ROOT",
                "NUSTO_D5_EVIDENCE_SCENARIO",
                "NUSTO_D5_EVIDENCE_ROLE",
                "NUSTO_D5_EVIDENCE_OUTPUT",
                "NUSTO_D5_EVIDENCE_START_GATE",
                "NUSTO_D5_EVIDENCE_CONTINUE_GATE",
            ].contains { environment[$0] != nil }
    }
    #else
    static func resolve(
        environment: [String: String],
        makeNormalBootstrap: () -> Bootstrap
    ) -> Self {
        if environment["XCTestConfigurationFilePath"] != nil {
            return Self(selection: .tests, bootstrap: nil)
        }
        return Self(selection: .normal, bootstrap: makeNormalBootstrap())
    }
    #endif
}

#if D5_EVIDENCE_HARNESS
enum D5EvidenceLifecycle {
    static let unavailableExitStatus: Int32 = 69

    static func run(
        selection: AppLaunchSelection,
        configuration: D5EvidenceConfiguration?,
        operation: (D5EvidenceConfiguration) async -> Int32,
        terminate: (Int32) -> Void
    ) async {
        switch selection {
        case .d5Evidence:
            guard let configuration else {
                terminate(unavailableExitStatus)
                return
            }
            let status = await operation(configuration)
            terminate(status)
        case .rejectedEvidence:
            terminate(unavailableExitStatus)
        case .normal, .tests:
            return
        }
    }
}
#endif

@MainActor
struct AppBootstrap {
    let appModel: AppModel
    let settingsStore: SettingsStore
    let launchPolicy: AppLaunchLifecyclePolicy
    let startsBackgroundServices: Bool
    let updateBootstrapDisposition: UpdateBootstrapRootRecoveryDisposition
    #if D5_EVIDENCE_HARNESS
    let d5EvidenceConfiguration: D5EvidenceConfiguration?
    #endif

    var startupLanguageOverride: String {
        settingsStore.load().general.languageOverride
    }

    static func make(
        environment: [String: String],
        defaultWorkspacePersistence: WorkspacePersistence = WorkspacePersistence(),
        defaultSettingsStore: SettingsStore = SettingsStore(),
        startsBackgroundServices: Bool? = nil,
        automaticUserDefaults: UserDefaults = .standard
    ) -> Self {
        let harness = PerformanceHarnessConfiguration.resolve(environment: environment)
        let performancePolicy = PerformanceHarnessPolicy.resolve(environment: environment)
        let launchPolicy = AppLaunchLifecyclePolicy(
            selection: .normal,
            performancePolicy: performancePolicy
        )
        let persistence = harness?.workspacePersistence ?? defaultWorkspacePersistence
        let settingsStore = harness?.settingsStore ?? defaultSettingsStore
        let resolvedStartsBackgroundServices = startsBackgroundServices
            ?? (performancePolicy.isActive ? false : AppModel.defaultStartsBackgroundServices)
        let shouldPrepareUpdates = UpdateStartupMaintenanceScheduler.shouldSchedule(
            allowsLaunchMaintenance: launchPolicy.allowsLaunchMaintenance
                && resolvedStartsBackgroundServices,
            environment: environment
        )
        let updateBootstrapDisposition: UpdateBootstrapRootRecoveryDisposition
        if shouldPrepareUpdates, let currentIdentity = UpdateProcessIdentity.current() {
            let bundle = Bundle.main
            let currentVersion = bundle.infoDictionary?[
                "CFBundleShortVersionString"
            ] as? String ?? "dev"
            let requirement = MacCodeSignatureVerifier
                .requirementForCurrentApp(at: bundle.bundleURL)
            updateBootstrapDisposition = UpdateBootstrapRootRecovery.prepare(
                root: UpdateDirectories.defaultUpdatesDirectory(),
                currentVersion: currentVersion,
                currentIdentity: currentIdentity,
                identityChecker: LiveUpdateProcessIdentityChecker(),
                instanceChecker: LiveUpdateInstanceChecker(
                    bundleIdentifier: bundle.bundleIdentifier
                ),
                persistentIdentityProvider:
                    LiveUpdatePersistentFilesystemIdentityProvider(),
                currentAppIsTrusted: {
                    (try? MacCodeSignatureVerifier().verifySignature(
                        at: bundle.bundleURL,
                        requirement: requirement
                    )) != nil
                }
            )
        } else if shouldPrepareUpdates {
            updateBootstrapDisposition = .blocked
        } else {
            updateBootstrapDisposition = .ready
        }
        let appModel = AppModel(
            persistence: persistence,
            settingsStore: settingsStore,
            startsBackgroundServices: resolvedStartsBackgroundServices,
            initialState: harness?.initialState,
            automaticUserDefaults: automaticUserDefaults,
            allowsAutomaticUserDefaultsWrites: launchPolicy.allowsAutomaticUserDefaultsWrites,
            startsHeartbeatAutomatically:
                resolvedStartsBackgroundServices && !shouldPrepareUpdates
        )
        #if D5_EVIDENCE_HARNESS
        return Self(
            appModel: appModel,
            settingsStore: settingsStore,
            launchPolicy: launchPolicy,
            startsBackgroundServices: resolvedStartsBackgroundServices,
            updateBootstrapDisposition: updateBootstrapDisposition,
            d5EvidenceConfiguration: nil
        )
        #else
        return Self(
            appModel: appModel,
            settingsStore: settingsStore,
            launchPolicy: launchPolicy,
            startsBackgroundServices: resolvedStartsBackgroundServices,
            updateBootstrapDisposition: updateBootstrapDisposition
        )
        #endif
    }

    #if D5_EVIDENCE_HARNESS
    static func makeForD5Evidence(
        configuration: D5EvidenceConfiguration,
        bundle: Bundle = .main,
        automaticUserDefaults: UserDefaults? = nil,
        configurationDefaultsLoader: @escaping @MainActor @Sendable () -> Void = {},
        liveRemoteControllerFactory: @escaping @MainActor () -> RemoteController = { RemoteController() },
        memoryStoreFactory: @escaping @MainActor (URL, URL) -> MemoryStore = { home, layoutDirectory in
            MemoryStore(
                homeDirectory: home,
                layoutStore: LayoutPersistence(directory: layoutDirectory),
                startsBackgroundServices: false,
                initialScope: AtlasScanInput(
                    enabledSources: [:],
                    customPaths: [],
                    obsidianVaultPath: nil,
                    customPathExtensions: [],
                    workspaceCwds: []
                )
            )
        }
    ) throws -> Self {
        try configuration.requireCurrentAuthority()
        let updatesIdentity = try configuration.withRunRootFileDescriptor { runRootDescriptor in
            let descriptor = "Updates".withCString {
                openat(runRootDescriptor, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            guard descriptor >= 0 else { throw D5EvidenceBootstrapError.invalid }
            defer { close(descriptor) }
            var metadata = stat()
            guard fstat(descriptor, &metadata) == 0,
                  (metadata.st_mode & S_IFMT) == S_IFDIR else {
                throw D5EvidenceBootstrapError.invalid
            }
            return UpdateFilesystemIdentity(
                device: UInt64(bitPattern: Int64(metadata.st_dev)),
                inode: UInt64(metadata.st_ino)
            )
        }
        let updateEnvironment = LiveUpdateEnvironment(
            bundle: bundle,
            updatesRoot: configuration.updatesRoot,
            expectedUpdatesRootIdentity: updatesIdentity
        )
        guard let infrastructure = updateEnvironment.updateInfrastructure,
              infrastructure.artifactStore.rootIdentity == updatesIdentity,
              infrastructure.transactionCoordinator.rootIdentity == updatesIdentity else {
            throw D5EvidenceBootstrapError.invalid
        }
        try configuration.requireCurrentAuthority()

        let defaults = automaticUserDefaults ?? UserDefaults(
            suiteName: "nusto-d5-evidence-\(UUID().uuidString)"
        )!
        let policy = AppLaunchLifecyclePolicy(selection: .d5Evidence)
        let memoryStore = memoryStoreFactory(configuration.settingsRoot, configuration.settingsRoot)
        let appModel = AppModel(
            persistence: WorkspacePersistence(directory: configuration.workspaceRoot),
            settingsStore: SettingsStore(directory: configuration.settingsRoot),
            startsBackgroundServices: false,
            initialState: WorkspacePersistenceFile(workspaces: [], activeId: nil),
            automaticUserDefaults: defaults,
            allowsAutomaticUserDefaultsWrites: false,
            loadsConfigurationDefaults: false,
            configurationDefaultsLoader: configurationDefaultsLoader,
            setsUpTaskNotifications: false,
            constructsRemoteController: false,
            liveRemoteControllerFactory: liveRemoteControllerFactory,
            memoryStore: memoryStore,
            updateController: UpdateController(environment: updateEnvironment)
        )
        try configuration.requireCurrentAuthority()
        return Self(
            appModel: appModel,
            settingsStore: SettingsStore(directory: configuration.settingsRoot),
            launchPolicy: policy,
            startsBackgroundServices: false,
            updateBootstrapDisposition: .ready,
            d5EvidenceConfiguration: configuration
        )
    }
    #endif
}

#if D5_EVIDENCE_HARNESS
private enum D5EvidenceBootstrapError: Error { case invalid }
#endif
