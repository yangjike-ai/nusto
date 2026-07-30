import Combine
import Darwin
import Foundation

@MainActor
protocol UpdateControllerEnvironment: AnyObject {
    var currentVersion: String { get }
    var expectedBundleID: String { get }
    var signingRequirement: UpdateSigningRequirement { get }
    var downloader: UpdateDownloading { get }
    var hasher: UpdateHashing { get }
    var extractor: UpdateArchiveExtracting { get }
    var bundleVerifier: UpdateBundleVerifying { get }
    var signatureVerifier: UpdateSignatureVerifying { get }
    var installer: UpdateInstalling { get }
    var updateInfrastructure: UpdateControllerInfrastructure? { get }
}

struct UpdateControllerInfrastructure {
    let transactionCoordinator: UpdateTransactionCoordinator
    let artifactStore: UpdateArtifactStore
}

private enum ReadyResumeDisposition {
    case resumed
    case retired
    case blocked
}

@MainActor
protocol UpdateDownloading: AnyObject {
    func download(from url: URL, to destination: URL) async throws
}

protocol UpdateHashing: AnyObject {
    func sha256Hex(of fileURL: URL) throws -> String
}

protocol UpdateArchiveExtracting: AnyObject {
    func extractApp(from zipURL: URL, version: String, stagingRoot: URL) throws -> URL
}

protocol UpdateBundleVerifying: AnyObject {
    func verifyBundle(at appURL: URL, expectedBundleID: String, targetVersion: String, currentVersion: String) throws
}

protocol UpdateSignatureVerifying: AnyObject {
    func verifySignature(at appURL: URL, requirement: UpdateSigningRequirement) throws
}

@MainActor
protocol UpdateInstalling: AnyObject {
    func installAndRelaunch(
        ready: UpdateReady,
        lease: UpdateTransactionLease
    ) async throws
}

@MainActor
final class UpdateController: ObservableObject, HeartbeatUpdateSink {
    @Published private(set) var state: UpdateState = .idle

    private let environment: UpdateControllerEnvironment
    private var inFlightVersions: Set<String> = []
    private var completedVersions: Set<String> = []
    private var deferredReadyUpdates: [String: UpdateReady] = [:]
    private var currentCandidateVersion: String?
    private var visibleReadyUpdate: UpdateReady?
    private var readyTransactionLeases: [String: UpdateTransactionLease] = [:]

    init(environment: UpdateControllerEnvironment) {
        self.environment = environment
    }

    func heartbeatDidFindUpdate(_ update: HeartbeatUpdateInfo) {
        Task { @MainActor in
            await self.processHeartbeatUpdate(update)
        }
    }

    func processHeartbeatUpdate(_ update: HeartbeatUpdateInfo) async {
        let version = update.version?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await process(update)
        } catch let failure as UpdateFailure {
            applyFailure(failure, for: version)
        } catch {
            applyFailure(.downloadFailed(error.localizedDescription), for: version)
        }
    }

    func installReadyUpdate() {
        guard case .readyToInstall(let ready) = state else {
            return
        }
        beginInstalling(
            ready,
            lease: readyTransactionLeases[ready.targetVersion]
        )
    }

    func reportStartupRecoveryBlocked() {
        guard case .idle = state else { return }
        UpdateDiagnosticsLog.event(
            "update controller entering failed(.localStateBlocked) via startup recovery"
        )
        state = .failed(.localStateBlocked)
    }

#if DEBUG
    func installReadyUpdateForTesting(lease: UpdateTransactionLease?) {
        guard case .readyToInstall(let ready) = state else {
            return
        }
        beginInstalling(ready, lease: lease)
    }
#endif

    private func beginInstalling(
        _ ready: UpdateReady,
        lease: UpdateTransactionLease?
    ) {
        guard environment.updateInfrastructure != nil,
              let lease else { return }

        state = .installing(version: ready.targetVersion)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await environment.installer.installAndRelaunch(
                    ready: ready,
                    lease: lease
                )
            } catch {
                if isNonRetryableInstallFailure(error) {
                    clearReadyUpdate(for: ready.targetVersion)
                    state = .failed(.installFailed(error.localizedDescription))
                } else {
                    state = .readyToInstall(ready)
                }
            }
        }
    }

    private func process(_ update: HeartbeatUpdateInfo) async throws {
        guard let rawVersion = update.version?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawVersion.isEmpty else {
            throw UpdateFailure.missingVersion
        }

        guard UpdateSemanticVersion.isValidNumericDotVersion(rawVersion) else {
            throw UpdateFailure.invalidVersion
        }

        guard UpdateSemanticVersion(rawVersion) > UpdateSemanticVersion(environment.currentVersion) else {
            return
        }

        guard !completedVersions.contains(rawVersion),
              !inFlightVersions.contains(rawVersion),
              deferredReadyUpdates[rawVersion] == nil,
              !isOlderThanReadyVersion(rawVersion) else {
            return
        }

        guard let rawDownloadURL = update.downloadUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              let downloadURL = URL(string: rawDownloadURL),
              downloadURL.scheme?.lowercased() == "https",
              let downloadHost = downloadURL.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !downloadHost.isEmpty else {
            throw UpdateFailure.invalidDownloadURL
        }

        guard let expectedSHA256 = update.sha256?.trimmingCharacters(in: .whitespacesAndNewlines),
              !expectedSHA256.isEmpty else {
            throw UpdateFailure.missingSHA256
        }

        guard let infrastructure = environment.updateInfrastructure else {
            throw UpdateFailure.downloadFailed("update infrastructure is unavailable")
        }
        try await processTransactionUpdate(
            update,
            version: rawVersion,
            downloadURL: downloadURL,
            expectedSHA256: expectedSHA256,
            infrastructure: infrastructure
        )
    }

    private func processTransactionUpdate(
        _ update: HeartbeatUpdateInfo,
        version: String,
        downloadURL: URL,
        expectedSHA256: String,
        infrastructure: UpdateControllerInfrastructure
    ) async throws {
        let coordinatorRoot = infrastructure.transactionCoordinator.root
        let coordinatorRootIdentity = infrastructure.transactionCoordinator.rootIdentity
        let artifactRoot = infrastructure.artifactStore.root
        let artifactRootIdentity = infrastructure.artifactStore.rootIdentity
        guard coordinatorRoot.isFileURL,
              artifactRoot.isFileURL,
              coordinatorRoot.path == coordinatorRoot.standardizedFileURL.path,
              artifactRoot.path == artifactRoot.standardizedFileURL.path,
              coordinatorRoot.standardizedFileURL == artifactRoot.standardizedFileURL,
              coordinatorRootIdentity == artifactRootIdentity,
              infrastructure.artifactStore.isRootPathCurrent() else {
            throw UpdateFailure.downloadFailed("update infrastructure roots did not match")
        }
        guard await supersedeOwnedReadyIfNeeded(
            with: version,
            using: infrastructure.artifactStore
        ) else { return }
        let lease: UpdateTransactionLease
        acquisitionLoop: while true {
            let acquisition = try await infrastructure.transactionCoordinator.acquire(
                version: version,
                sha: expectedSHA256,
                currentVersion: environment.currentVersion
            )
            switch acquisition {
            case .new(let acquiredLease):
                lease = acquiredLease
                break acquisitionLoop
            case .reclaimStale(let acquiredLease, _, _):
                do {
                    _ = try await acquiredLease.recoverPersistedQuarantine(
                        using: infrastructure.artifactStore
                    )
                } catch {
                    try? await acquiredLease.finish()
                    throw error
                }
                lease = acquiredLease
                break acquisitionLoop
            case .resumeReady(let acquiredLease, let manifest):
                let disposition = try await resumeReadyTransaction(
                    update,
                    requestedVersion: version,
                    expectedSHA256: expectedSHA256,
                    lease: acquiredLease,
                    manifest: manifest,
                    infrastructure: infrastructure
                )
                switch disposition {
                case .resumed, .blocked:
                    return
                case .retired:
                    continue acquisitionLoop
                }
            case .needsInstallRecovery:
                throw UpdateFailure.installRecoveryRequired
            case .busy:
                return
            case .ambiguous:
                throw UpdateFailure.localStateBlocked
            }
        }

        let transactionRoot: URL
        let ownershipRecord: UpdateArtifactQuarantineRecord
        do {
            let transactionID = lease.transactionID
            transactionRoot = try infrastructure.artifactStore.allocate(
                transactionID: transactionID
            )
            let expectedRoot = infrastructure.artifactStore.root
                .appendingPathComponent(transactionID.uuidString, isDirectory: true)
                .standardizedFileURL
            guard transactionRoot.standardizedFileURL == expectedRoot else {
                throw UpdateFailure.downloadFailed("update transaction root did not match its manifest")
            }
            let ownershipRecords = try await lease.registerOwnedArtifacts(
                [transactionRoot],
                using: infrastructure.artifactStore
            )
            ownershipRecord = try transactionOwnershipRecord(
                for: transactionRoot,
                records: ownershipRecords
            )
        } catch {
            await quarantineFailedTransaction(
                lease,
                using: infrastructure.artifactStore
            )
            throw error
        }

        do {
            inFlightVersions.insert(version)
            updateCurrentCandidate(with: version)
            defer { inFlightVersions.remove(version) }

            if shouldApplyProgress(for: version) {
                state = .downloading(version: version)
            }
            let archiveURL = transactionRoot.appendingPathComponent("update.zip")
            try assertOriginalTransactionRoot(
                transactionRoot,
                record: ownershipRecord,
                store: infrastructure.artifactStore
            )
            try await environment.downloader.download(from: downloadURL, to: archiveURL)

            try await lease.transition(to: .verifying)
            if shouldApplyProgress(for: version) {
                state = .verifying(version: version)
            }
            try assertOriginalTransactionRoot(
                transactionRoot,
                record: ownershipRecord,
                store: infrastructure.artifactStore
            )
            let actualSHA256 = try hash(archiveURL)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard actualSHA256.lowercased() == expectedSHA256.lowercased() else {
                throw UpdateFailure.sha256Mismatch
            }

            try await lease.transition(to: .staging)
            let stagingRoot = transactionRoot.appendingPathComponent("Staging", isDirectory: true)
            try assertOriginalTransactionRoot(
                transactionRoot,
                record: ownershipRecord,
                store: infrastructure.artifactStore
            )
            let stagingBinding = try infrastructure.artifactStore.createOwnedDirectory(
                named: "Staging",
                under: ownershipRecord
            )
            try assertOwnedDirectory(
                stagingBinding,
                record: ownershipRecord,
                store: infrastructure.artifactStore
            )
            let appURL = try extractApp(
                from: archiveURL,
                version: version,
                stagingRoot: stagingRoot
            )
            let expectedAppURL = stagingRoot.appendingPathComponent("Nusto.app", isDirectory: true)
            guard appURL.standardizedFileURL == expectedAppURL.standardizedFileURL else {
                throw UpdateFailure.extractionFailed("extractor returned an unexpected app location")
            }
            try assertOriginalTransactionRoot(
                transactionRoot,
                record: ownershipRecord,
                store: infrastructure.artifactStore
            )
            try assertOwnedDirectory(
                stagingBinding,
                record: ownershipRecord,
                store: infrastructure.artifactStore
            )
            let appBinding = try infrastructure.artifactStore.bindOwnedDirectory(
                named: "Nusto.app",
                under: stagingBinding,
                ownedBy: ownershipRecord
            )
            try assertOwnedDirectory(
                appBinding,
                record: ownershipRecord,
                store: infrastructure.artifactStore
            )
            try verifyBundle(at: appURL, targetVersion: version)
            try assertOriginalTransactionRoot(
                transactionRoot,
                record: ownershipRecord,
                store: infrastructure.artifactStore
            )
            try assertOwnedDirectory(
                appBinding,
                record: ownershipRecord,
                store: infrastructure.artifactStore
            )
            try verifySignature(at: appURL)
            try assertOriginalTransactionRoot(
                transactionRoot,
                record: ownershipRecord,
                store: infrastructure.artifactStore
            )
            try assertOwnedDirectory(
                appBinding,
                record: ownershipRecord,
                store: infrastructure.artifactStore
            )
            try await lease.transition(to: .ready)
            try assertOriginalTransactionRoot(
                transactionRoot,
                record: ownershipRecord,
                store: infrastructure.artifactStore
            )
            try assertOwnedDirectory(
                appBinding,
                record: ownershipRecord,
                store: infrastructure.artifactStore
            )

            let ready = UpdateReady(
                currentVersion: environment.currentVersion,
                targetVersion: version,
                notes: update.notes,
                mandatory: update.mandatory,
                minSupportedVersion: update.minSupportedVersion,
                stagedAppURL: appURL,
                publishedAt: update.publishedAt
            )
            readyTransactionLeases[version] = lease
            applyReady(ready)
        } catch {
            await quarantineFailedTransaction(
                lease,
                using: infrastructure.artifactStore
            )
            throw error
        }
    }

    private func resumeReadyTransaction(
        _ update: HeartbeatUpdateInfo,
        requestedVersion: String,
        expectedSHA256: String,
        lease: UpdateTransactionLease,
        manifest: UpdateTransactionManifest,
        infrastructure: UpdateControllerInfrastructure
    ) async throws -> ReadyResumeDisposition {
        let transactionRoot = manifest.downloadRoot.standardizedFileURL
        guard manifest.targetVersion == requestedVersion,
              manifest.expectedSHA256.caseInsensitiveCompare(expectedSHA256) == .orderedSame else {
            return await retireReadyLease(lease, using: infrastructure.artifactStore)
                ? .retired
                : .blocked
        }
        do {
            let ownershipRecord = try transactionOwnershipRecord(
                for: transactionRoot,
                records: manifest.quarantineRecords
            )
            let stagedAppURL = manifest.stagingRoot
                .appendingPathComponent("Nusto.app", isDirectory: true)
                .standardizedFileURL
            try assertOriginalTransactionRoot(
                transactionRoot,
                record: ownershipRecord,
                store: infrastructure.artifactStore
            )
            let stagingBinding = try infrastructure.artifactStore.bindOwnedDirectory(
                named: "Staging",
                under: ownershipRecord
            )
            try assertOwnedDirectory(
                stagingBinding,
                record: ownershipRecord,
                store: infrastructure.artifactStore
            )
            let appBinding = try infrastructure.artifactStore.bindOwnedDirectory(
                named: "Nusto.app",
                under: stagingBinding,
                ownedBy: ownershipRecord
            )
            try assertOwnedDirectory(
                appBinding,
                record: ownershipRecord,
                store: infrastructure.artifactStore
            )
            try verifyBundle(at: stagedAppURL, targetVersion: manifest.targetVersion)
            try assertOriginalTransactionRoot(
                transactionRoot,
                record: ownershipRecord,
                store: infrastructure.artifactStore
            )
            try assertOwnedDirectory(
                appBinding,
                record: ownershipRecord,
                store: infrastructure.artifactStore
            )
            try verifySignature(at: stagedAppURL)
            try assertOriginalTransactionRoot(
                transactionRoot,
                record: ownershipRecord,
                store: infrastructure.artifactStore
            )
            try assertOwnedDirectory(
                appBinding,
                record: ownershipRecord,
                store: infrastructure.artifactStore
            )

            let ready = UpdateReady(
                currentVersion: environment.currentVersion,
                targetVersion: manifest.targetVersion,
                notes: update.notes,
                mandatory: update.mandatory,
                minSupportedVersion: update.minSupportedVersion,
                stagedAppURL: stagedAppURL,
                publishedAt: update.publishedAt
            )
            readyTransactionLeases[manifest.targetVersion] = lease
            updateCurrentCandidate(with: manifest.targetVersion)
            applyReady(ready)
            return .resumed
        } catch {
            await quarantineFailedTransaction(
                lease,
                using: infrastructure.artifactStore
            )
            throw error
        }
    }

    private func supersedeOwnedReadyIfNeeded(
        with version: String,
        using store: UpdateArtifactStore
    ) async -> Bool {
        guard let ready = visibleReadyUpdate,
              UpdateSemanticVersion(version) > UpdateSemanticVersion(ready.targetVersion) else {
            return true
        }
        guard let lease = readyTransactionLeases[ready.targetVersion] else { return true }

        guard await retireReadyLease(lease, using: store) else { return false }
        readyTransactionLeases.removeValue(forKey: ready.targetVersion)
        clearReadyUpdate(for: ready.targetVersion)
        state = .idle
        return true
    }

    private func retireReadyLease(
        _ lease: UpdateTransactionLease,
        using store: UpdateArtifactStore
    ) async -> Bool {
        do {
            _ = try await lease.failAndQuarantineRegisteredArtifacts(using: store)
            return true
        } catch is UpdateFailedCleanupError {
            return true
        } catch {
            return false
        }
    }

    private func transactionOwnershipRecord(
        for transactionRoot: URL,
        records: [UpdateArtifactQuarantineRecord]
    ) throws -> UpdateArtifactQuarantineRecord {
        guard let record = records.first(where: {
            $0.originalRelativeName == transactionRoot.lastPathComponent
        }) else {
            throw UpdateFailure.downloadFailed("update transaction ownership was not registered")
        }
        return record
    }

    private func assertOriginalTransactionRoot(
        _ transactionRoot: URL,
        record: UpdateArtifactQuarantineRecord,
        store: UpdateArtifactStore
    ) throws {
        guard store.isRootPathCurrent(),
              case .original(let locatedRoot) = try store.locatePersistedArtifact(record),
              locatedRoot.standardizedFileURL == transactionRoot.standardizedFileURL else {
            throw UpdateFailure.downloadFailed("update transaction ownership changed")
        }
    }

    private func assertOwnedDirectory(
        _ binding: UpdateOwnedDirectoryBinding,
        record: UpdateArtifactQuarantineRecord,
        store: UpdateArtifactStore
    ) throws {
        guard store.validateOwnedDirectory(binding, ownedBy: record) else {
            throw UpdateFailure.extractionFailed("update staging identity changed")
        }
    }

    private func quarantineFailedTransaction(
        _ lease: UpdateTransactionLease,
        using store: UpdateArtifactStore
    ) async {
        _ = try? await lease.failAndQuarantineRegisteredArtifacts(using: store)
    }

    private func hash(_ fileURL: URL) throws -> String {
        do {
            return try environment.hasher.sha256Hex(of: fileURL)
        } catch let failure as UpdateFailure {
            throw failure
        } catch {
            throw UpdateFailure.sha256Mismatch
        }
    }

    private func extractApp(
        from zipURL: URL,
        version: String,
        stagingRoot: URL
    ) throws -> URL {
        do {
            return try environment.extractor.extractApp(
                from: zipURL,
                version: version,
                stagingRoot: stagingRoot
            )
        } catch let failure as UpdateFailure {
            throw failure
        } catch {
            throw UpdateFailure.extractionFailed(error.localizedDescription)
        }
    }

    private func verifyBundle(at appURL: URL, targetVersion: String) throws {
        do {
            try environment.bundleVerifier.verifyBundle(
                at: appURL,
                expectedBundleID: environment.expectedBundleID,
                targetVersion: targetVersion,
                currentVersion: environment.currentVersion
            )
        } catch let failure as UpdateFailure {
            throw failure
        } catch {
            throw UpdateFailure.invalidBundle
        }
    }

    private func verifySignature(at appURL: URL) throws {
        do {
            try environment.signatureVerifier.verifySignature(at: appURL, requirement: environment.signingRequirement)
        } catch let failure as UpdateFailure {
            throw failure
        } catch {
            throw UpdateFailure.signatureMismatch
        }
    }

    private func applyReady(_ ready: UpdateReady) {
        guard !isOlderThanReadyVersion(ready.targetVersion) else {
            return
        }

        guard shouldApplyTerminalState(for: ready.targetVersion) else {
            deferredReadyUpdates[ready.targetVersion] = ready
            return
        }

        promoteReady(ready)
    }

    private func promoteReady(_ ready: UpdateReady) {
        completedVersions.insert(ready.targetVersion)
        deferredReadyUpdates.removeValue(forKey: ready.targetVersion)
        removeDeferredReadyUpdates(olderThan: ready.targetVersion)
        currentCandidateVersion = ready.targetVersion
        visibleReadyUpdate = ready
        state = .readyToInstall(ready)
    }

    private func applyFailure(_ failure: UpdateFailure, for version: String?) {
        guard let version, !version.isEmpty else {
            state = .failed(failure)
            restoreBestReadyAfterFailure()
            return
        }
        guard shouldApplyFailure(for: version) else {
            return
        }

        state = .failed(failure)
        demoteCandidateAfterFinishing(version)
        restoreBestReadyAfterFailure()
    }

    private func updateCurrentCandidate(with version: String) {
        guard let currentCandidateVersion else {
            self.currentCandidateVersion = version
            return
        }

        if UpdateSemanticVersion(version) > UpdateSemanticVersion(currentCandidateVersion) {
            self.currentCandidateVersion = version
        }
    }

    private func shouldApplyFailure(for version: String) -> Bool {
        guard !isOlderThanReadyVersion(version) else {
            return false
        }
        guard let currentCandidateVersion else {
            return true
        }
        return currentCandidateVersion == version
    }

    private func shouldApplyTerminalState(for version: String) -> Bool {
        guard !isOlderThanReadyVersion(version) else {
            return false
        }
        return currentCandidateVersion == version
    }

    private func shouldApplyProgress(for version: String) -> Bool {
        currentCandidateVersion == version && !isOlderThanReadyVersion(version)
    }

    private func demoteCandidateAfterFinishing(_ version: String) {
        guard currentCandidateVersion == version else {
            return
        }

        currentCandidateVersion = highestInFlightVersion()
    }

    private func restoreBestReadyAfterFailure() {
        if let ready = highestDeferredReady(),
           !isOlderThanReadyVersion(ready.targetVersion),
           !isOlderThanCurrentCandidate(ready.targetVersion) {
            promoteReady(ready)
            return
        }

        guard let ready = visibleReadyUpdate,
              !isOlderThanCurrentCandidate(ready.targetVersion) else {
            return
        }

        state = .readyToInstall(ready)
    }

    private func highestDeferredReady() -> UpdateReady? {
        deferredReadyUpdates.values.max { lhs, rhs in
            UpdateSemanticVersion(lhs.targetVersion) < UpdateSemanticVersion(rhs.targetVersion)
        }
    }

    private func highestInFlightVersion() -> String? {
        inFlightVersions.max { lhs, rhs in
            UpdateSemanticVersion(lhs) < UpdateSemanticVersion(rhs)
        }
    }

    private func removeDeferredReadyUpdates(olderThan version: String) {
        deferredReadyUpdates = deferredReadyUpdates.filter { candidateVersion, _ in
            UpdateSemanticVersion(candidateVersion) >= UpdateSemanticVersion(version)
        }
    }

    private func clearReadyUpdate(for version: String) {
        completedVersions.remove(version)
        deferredReadyUpdates.removeValue(forKey: version)
        if visibleReadyUpdate?.targetVersion == version {
            visibleReadyUpdate = nil
        }
        if currentCandidateVersion == version {
            currentCandidateVersion = highestInFlightVersion()
        }
    }

    private func isNonRetryableInstallFailure(_ error: Error) -> Bool {
        guard let installerError = error as? UpdateInstallerError else {
            return false
        }
        if case .missingStagedApp = installerError {
            return true
        }
        if case .installStateUncertain = installerError {
            return true
        }
        return false
    }

    private func isOlderThanCurrentCandidate(_ version: String) -> Bool {
        guard let currentCandidateVersion else {
            return false
        }
        return UpdateSemanticVersion(version) < UpdateSemanticVersion(currentCandidateVersion)
    }

    private func isOlderThanReadyVersion(_ version: String) -> Bool {
        guard let ready = visibleReadyUpdate else {
            return false
        }
        return UpdateSemanticVersion(version) < UpdateSemanticVersion(ready.targetVersion)
    }
}

extension UpdateController {
    convenience init() {
        self.init(environment: LiveUpdateEnvironment())
    }
}

@MainActor
final class LiveUpdateEnvironment: UpdateControllerEnvironment {
    let currentVersion: String
    let expectedBundleID: String
    let signingRequirement: UpdateSigningRequirement
    let downloader: UpdateDownloading
    let hasher: UpdateHashing
    let extractor: UpdateArchiveExtracting
    let bundleVerifier: UpdateBundleVerifying
    let signatureVerifier: UpdateSignatureVerifying
    let installer: UpdateInstalling
    let updateInfrastructure: UpdateControllerInfrastructure?

    init(
        bundle: Bundle = .main,
        updatesRoot: URL = UpdateDirectories.defaultUpdatesDirectory(),
        installer: UpdateInstalling = HelperScriptUpdateInstaller(),
        expectedUpdatesRootIdentity: UpdateFilesystemIdentity? = nil
    ) {
        currentVersion = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        expectedBundleID = bundle.bundleIdentifier ?? "com.nusto.app"
        signingRequirement = MacCodeSignatureVerifier.requirementForCurrentApp(at: bundle.bundleURL)
        downloader = URLSessionUpdateDownloader()
        hasher = CryptoKitUpdateHasher()
        extractor = ZipUpdateArchiveExtractor()
        bundleVerifier = BundleUpdateVerifier()
        signatureVerifier = MacCodeSignatureVerifier()
        self.installer = installer
        if let identity = UpdateProcessIdentity.current(),
           let store = try? UpdateArtifactStore(root: updatesRoot),
           let coordinator = try? UpdateTransactionCoordinator(
               root: store.root,
               ownerIdentity: identity,
               identityChecker: LiveUpdateProcessIdentityChecker()
           ),
           expectedUpdatesRootIdentity == nil || (
               store.rootIdentity == expectedUpdatesRootIdentity
                   && coordinator.rootIdentity == expectedUpdatesRootIdentity
           ) {
            updateInfrastructure = UpdateControllerInfrastructure(
                transactionCoordinator: coordinator,
                artifactStore: store
            )
        } else {
            updateInfrastructure = nil
        }
    }
}

struct LiveUpdateProcessIdentityChecker: UpdateProcessIdentityChecking {
    func status(for pid: Int32) -> UpdateProcessStatus {
        guard pid > 0 else { return .unknown }
        if let identity = UpdateProcessIdentity.lookup(pid: pid) {
            return .live(identity)
        }

        errno = 0
        if Darwin.kill(pid, 0) == 0 || errno == EPERM {
            return .unknown
        }
        return errno == ESRCH ? .absent : .unknown
    }
}
