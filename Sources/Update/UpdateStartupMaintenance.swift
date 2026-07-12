import AppKit
import Foundation

enum UpdateStartupMaintenanceScheduler {
    static func shouldSchedule(
        allowsLaunchMaintenance: Bool,
        environment: [String: String]
    ) -> Bool {
        allowsLaunchMaintenance
            && environment["XCTestConfigurationFilePath"] == nil
            && environment["NUSTO_PERF_FIXTURE"] == nil
            && environment["NUSTO_PERF_ROOT"] == nil
    }

    @MainActor
    static func scheduleIfAllowed(
        allowsLaunchMaintenance: Bool,
        environment: [String: String],
        bundle: Bundle = .main
    ) {
        guard shouldSchedule(
            allowsLaunchMaintenance: allowsLaunchMaintenance,
            environment: environment
        ), let current = UpdateProcessIdentity.current() else { return }
        let currentVersion = bundle.infoDictionary?["CFBundleShortVersionString"] as? String
            ?? "dev"
        let bundleIdentifier = bundle.bundleIdentifier

        Task.detached(priority: .utility) {
            let root = UpdateDirectories.defaultUpdatesDirectory()
            guard let store = try? UpdateArtifactStore(root: root),
                  let coordinator = try? UpdateTransactionCoordinator(
                    root: store.root,
                    ownerIdentity: current,
                    identityChecker: LiveUpdateProcessIdentityChecker()
                  ) else { return }
            let instanceChecker = LiveUpdateInstanceChecker(
                bundleIdentifier: bundleIdentifier
            )
            _ = try? await coordinator.recoverAtStartup(
                currentVersion: currentVersion,
                artifactStore: store,
                instanceChecker: instanceChecker
            )
            _ = try? await coordinator.sweepLegacyArtifactsAtStartup(
                instanceChecker: instanceChecker
            )
        }
    }
}

struct LiveUpdateInstanceChecker: UpdateInstanceChecking {
    let bundleIdentifier: String?

    func status(current: UpdateProcessIdentity) -> UpdateInstanceStatus {
        guard let bundleIdentifier else { return .unknown }
        let applications = NSRunningApplication.runningApplications(
            withBundleIdentifier: bundleIdentifier
        )
        guard applications.count == 1,
              applications[0].processIdentifier == current.pid else {
            return applications.isEmpty ? .unknown : .otherInstance
        }
        guard UpdateProcessIdentity.lookup(pid: current.pid) == current else {
            return .unknown
        }
        return .exactlyCurrent(current)
    }
}
