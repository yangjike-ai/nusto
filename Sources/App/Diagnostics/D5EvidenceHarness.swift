// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.

#if D5_EVIDENCE_HARNESS
import Foundation

enum D5EvidenceHarness {
    static let successExitStatus: Int32 = 0
    static let scenarioFailureExitStatus: Int32 = 70
    static let publicationFailureExitStatus: Int32 = 74

    static func execute(configuration: D5EvidenceConfiguration) async -> Int32 {
        await execute(
            configuration: configuration,
            run: { await run(configuration: $0) },
            publish: { try D5EvidenceResultStore.publish($0, configuration: $1) }
        )
    }

    static func execute(
        configuration: D5EvidenceConfiguration,
        run: (D5EvidenceConfiguration) async -> D5EvidenceResult,
        publish: (D5EvidenceResult, D5EvidenceConfiguration) throws -> Void
    ) async -> Int32 {
        let result = await run(configuration)
        do {
            try publish(result, configuration)
        } catch {
            return publicationFailureExitStatus
        }
        switch result.status {
        case .success:
            return successExitStatus
        case .stagedFailure, .failure:
            return scenarioFailureExitStatus
        }
    }

    static func run(configuration: D5EvidenceConfiguration) async -> D5EvidenceResult {
        let processIdentity = UpdateProcessIdentity.current()
            ?? UpdateProcessIdentity(pid: -1, startSeconds: 0, startMicroseconds: 0)
        let bundleIdentifier = Bundle.main.bundleIdentifier ?? ""
        let app = D5EvidenceResult.AppIdentity(
            bundleIdentifier: bundleIdentifier,
            executablePath: Bundle.main.executableURL?.path ?? "",
            processIdentity: processIdentity
        )
        let isolation = D5EvidenceResult.IsolationAssertions(
            rootValidated: (try? configuration.requireCurrentAuthority()) != nil,
            bundleIdentifierValidated: bundleIdentifier == D5EvidenceConfiguration.requiredBundleIdentifier,
            updatesRootIsolated: configuration.updatesRoot.path.hasPrefix(configuration.runRoot.path + "/"),
            defaultUpdatesResolverUnused: true,
            applicationsDirectoryUntouched: true,
            userApplicationSupportUntouched: true,
            currentAppBelowRunRoot: false,
            stagedAppBelowRunRoot: false,
            relaunchExecutableInjected: false
        )
        let pair = "\(configuration.scenario.rawValue)/\(configuration.role.rawValue)"

        switch (configuration.scenario, configuration.role) {
        case (.dualInstance, .owner),
             (.dualInstance, .contender),
             (.interruptedDownload, .owner),
             (.interruptedDownload, .terminator),
             (.interruptedDownload, .recovery),
             (.interruptedStaging, .owner),
             (.interruptedStaging, .terminator),
             (.interruptedStaging, .recovery),
             (.legacySweep, .sweep),
             (.successfulInstall, .install):
            return result(
                configuration: configuration,
                app: app,
                isolation: isolation,
                status: .stagedFailure,
                disposition: nil,
                error: "scenario role staged: \(pair)"
            )
        default:
            return result(
                configuration: configuration,
                app: app,
                isolation: isolation,
                status: .failure,
                disposition: .invalidScenarioRole,
                error: "invalid scenario role: \(pair)"
            )
        }
    }

    private static func result(
        configuration: D5EvidenceConfiguration,
        app: D5EvidenceResult.AppIdentity,
        isolation: D5EvidenceResult.IsolationAssertions,
        status: D5EvidenceResult.Status,
        disposition: D5EvidenceResult.Disposition?,
        error: String
    ) -> D5EvidenceResult {
        D5EvidenceResult(
            configuration: configuration,
            app: app,
            status: status,
            transactionID: nil,
            disposition: disposition,
            sentinelSHA256: [:],
            residuals: .init([:]),
            isolation: isolation,
            error: error
        )
    }
}
#endif
