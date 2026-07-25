import Darwin
import Foundation

// D1 serializes ownership mutations with `ownershipLock`; its retained directory
// descriptors are immutable and safe to use from a coordinator actor.
extension UpdateArtifactStore: @unchecked Sendable {}

enum UpdateProcessStatus: Sendable {
    case live(UpdateProcessIdentity)
    case absent
    case unknown
}

protocol UpdateProcessIdentityChecking: Sendable {
    func status(for pid: Int32) -> UpdateProcessStatus
}

enum UpdateInstanceStatus: Sendable {
    case exactlyCurrent(UpdateProcessIdentity)
    case otherInstance
    case unknown
}

protocol UpdateInstanceChecking: Sendable {
    func status(current: UpdateProcessIdentity) -> UpdateInstanceStatus
}

enum UpdateStartupRecoveryDisposition: Equatable, Sendable {
    case recovered
    case retainedNewerReady
    case needsInstallRecovery
    case skippedAmbiguous
}

struct UpdateStartupRecoveryReport: Equatable, Sendable {
    let disposition: UpdateStartupRecoveryDisposition
    let finalizedObjects: Int
}

enum UpdateTransactionCoordinatorEvent: Sendable {
    case manifestFileSynced
    case manifestDirectorySynced
    case beforeCandidatePublication(URL)
    case afterCanonicalSwap(URL)
    case beforeRegisteredQuarantineCommit(URL)
    case candidateDescriptorClosed(Int32)
    case rootDirectorySynced
    case afterGateValidation(URL)
    case beforeRootNamespaceMutation(URL)
    case candidateIntentPersisted(URL)
    case candidateDirectoryCreated(URL)
    case candidateOwnershipPersisted(URL)
    case candidateJournalFileSynced
    case candidateJournalRootSynced
    case beforeCandidateJournalCanonicalCapture
    case afterCandidateJournalCanonicalCapture
    case afterCandidateJournalQuarantineCleanupBeforeCaptureCleanup
    case beforeCandidateJournalRemoval(URL)
    case lockRetirementRecordPersisted(URL)
    case beforeLockRetirementRename(URL)
    case afterLockRetirementRename(URL)
    case beforeInstallerScriptRemoval
    case afterInstallerScriptRemoval
    case beforeRecoveryFinalizationPublication(String, Int)
    case afterRecoveryFinalizationPublication(String, Int)
    case beforeRecoverySourceCompaction(String)
    case recoverySourceCompacted(String)
    case d4AfterObjectRemovalBeforeOutcome
    case d4AfterDeletedOutcomeBeforeJournalCompaction
    case d4AfterJournalCompactionBeforeOutcomeRemoval
    case beforeD4PreparedProofUpgrade
    case afterD4PreparedProofUpgrade
    case beforeCanonicalWitnessPromotion
    case beforeEmptyCandidateJournalUnlink
    case afterEmptyCandidateJournalUnlinkBeforeSync
    case beforeEmptyFinalizationJournalUnlink
    case afterEmptyFinalizationJournalUnlinkBeforeSync
}

enum UpdateTransactionCoordinatorError: Error {
    case invalidRoot(URL)
    case filesystem(URL, Int32)
    case staleLease
    case conflictingQuarantineRecords
    case invalidTerminalTransition
    case malformedCandidateJournal
    case invalidInstallHandoff
}

enum UpdateFailedCleanupError: Error, @unchecked Sendable {
    case terminalPublished(Error)
}

enum UpdateAcquisition: Sendable {
    case new(UpdateTransactionLease)
    case resumeReady(UpdateTransactionLease, UpdateTransactionManifest)
    case reclaimStale(
        UpdateTransactionLease,
        UpdateTransactionManifest,
        quarantinedLock: URL
    )
    case needsInstallRecovery(UpdateTransactionManifest)
    case busy
    case ambiguous
}

struct UpdateReadyInstallContext: Sendable {
    let manifest: UpdateTransactionManifest
    let canonicalManifestURL: URL
    let canonicalLockIdentity: UpdateFilesystemIdentity
    let candidateJournalURL: URL
    let candidateJournalIdentity: UpdateFilesystemIdentity?
    let hasUnresolvedCandidateRecords: Bool
    let updatesRootIdentity: UpdateFilesystemIdentity
}

actor UpdateTransactionLease {
    let transactionID: UUID
    let leaseGeneration: UUID
    private unowned let coordinator: UpdateTransactionCoordinator

    fileprivate init(
        transactionID: UUID,
        leaseGeneration: UUID,
        coordinator: UpdateTransactionCoordinator
    ) {
        self.transactionID = transactionID
        self.leaseGeneration = leaseGeneration
        self.coordinator = coordinator
    }

    func transition(to phase: UpdateTransactionPhase) async throws {
        try await coordinator.transition(transactionID, leaseGeneration, to: phase)
    }

    func handoff(to owner: UpdateProcessIdentity) async throws {
        try await coordinator.handoff(transactionID, leaseGeneration, to: owner)
    }

    func readyInstallContext() async throws -> UpdateReadyInstallContext {
        try await coordinator.readyInstallContext(transactionID, leaseGeneration)
    }

    func handoffForInstall(
        to owner: UpdateProcessIdentity,
        token: UUID,
        transactionRootIdentity: UpdateFilesystemIdentity,
        stagingRootIdentity: UpdateFilesystemIdentity,
        stagedAppIdentity: UpdateFilesystemIdentity,
        originalAppIdentity: UpdateFilesystemIdentity? = nil,
        installerScriptIdentity: UpdateFilesystemIdentity,
        updatesRootIdentity: UpdateFilesystemIdentity,
        canonicalLockIdentity: UpdateFilesystemIdentity,
        lockRetirementDestination: String
    ) async throws {
        try await coordinator.handoffForInstall(
            transactionID,
            leaseGeneration,
            to: owner,
            token: token,
            transactionRootIdentity: transactionRootIdentity,
            stagingRootIdentity: stagingRootIdentity,
            stagedAppIdentity: stagedAppIdentity,
            originalAppIdentity: originalAppIdentity,
            installerScriptIdentity: installerScriptIdentity,
            updatesRootIdentity: updatesRootIdentity,
            canonicalLockIdentity: canonicalLockIdentity,
            lockRetirementDestination: lockRetirementDestination
        )
    }

    func removeInstallerScriptIfStillReady(
        identity: UpdateFilesystemIdentity,
        descriptors: UpdateInstallerScriptDescriptors? = nil,
        systemCalls: UpdateInstallerScriptSystemCalls = .live
    ) async throws {
        try await coordinator.removeInstallerScriptIfStillReady(
            transactionID,
            leaseGeneration,
            identity: identity,
            descriptors: descriptors,
            systemCalls: systemCalls
        )
    }

    func finish() async throws {
        try await coordinator.finish(transactionID, leaseGeneration)
    }

    func quarantineOwnedArtifacts(
        _ urls: [URL],
        using store: UpdateArtifactStore
    ) async throws -> UpdateArtifactQuarantineResult {
        try await coordinator.quarantineOwnedArtifacts(
            transactionID,
            leaseGeneration,
            urls: urls,
            using: store
        )
    }

    func registerOwnedArtifacts(
        _ urls: [URL],
        using store: UpdateArtifactStore
    ) async throws -> [UpdateArtifactQuarantineRecord] {
        try await coordinator.registerOwnedArtifacts(
            transactionID,
            leaseGeneration,
            urls: urls,
            using: store
        )
    }

    func quarantineRegisteredArtifacts(
        using store: UpdateArtifactStore
    ) async throws -> UpdateArtifactQuarantineResult {
        try await coordinator.quarantineRegisteredArtifacts(
            transactionID,
            leaseGeneration,
            using: store
        )
    }

    func recoverPersistedQuarantine(
        using store: UpdateArtifactStore
    ) async throws -> UpdateArtifactQuarantineResult {
        try await coordinator.recoverPersistedQuarantine(
            transactionID,
            leaseGeneration,
            using: store
        )
    }

    func failAndQuarantineRegisteredArtifacts(
        using store: UpdateArtifactStore
    ) async throws -> UpdateArtifactQuarantineResult {
        try await coordinator.failAndQuarantineRegisteredArtifacts(
            transactionID,
            leaseGeneration,
            using: store
        )
    }
}

actor UpdateTransactionCoordinator {
    let root: URL
    let rootIdentity: UpdateFilesystemIdentity
    let lockDirectory: URL
    let identityChecker: UpdateProcessIdentityChecking

    private let ownerIdentity: UpdateProcessIdentity
    private let rootDescriptor: Int32
    private let gateDescriptor: Int32
    private let gateIdentity: UpdateGateIdentity
    private let observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void
    private let lockName = ".transaction-lock"
    private let gateName = ".transaction-gate"
    private let candidateJournalName = ".transaction-candidates.json"
    private let candidateJournalTemporaryPrefix = ".transaction-candidates.tmp-"
    private let candidateJournalCaptureName = ".transaction-candidates.capture.json"
    private let candidateJournalCaptureTemporaryPrefix = ".transaction-candidates.capture.tmp-"
    private let candidateJournalQuarantinePrefix = ".transaction-candidates.quarantine-"
    private let legacyCandidateJournalTemporaryName = ".transaction-candidates.json.tmp"

#if D5_EVIDENCE_HARNESS
    static func validateStrictJSONForEvidenceTest(_ data: Data) throws {
        var validator = StrictJSONKeyValidator(data: data)
        try validator.validate()
    }
#endif

    init(
        root suppliedRoot: URL,
        ownerIdentity: UpdateProcessIdentity,
        identityChecker: UpdateProcessIdentityChecking,
        observe: @escaping @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void = { _ in }
    ) throws {
        let root = suppliedRoot.standardizedFileURL
        guard root.isFileURL, root.path.hasPrefix("/"), root.path != "/" else {
            throw UpdateTransactionCoordinatorError.invalidRoot(root)
        }
        let descriptor = root.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else {
            throw UpdateTransactionCoordinatorError.filesystem(root, errno)
        }
        var rootDescriptorInfo = stat()
        guard Darwin.fstat(descriptor, &rootDescriptorInfo) == 0 else {
            let code = errno
            _ = Darwin.close(descriptor)
            throw UpdateTransactionCoordinatorError.filesystem(root, code)
        }
        guard (rootDescriptorInfo.st_mode & S_IFMT) == S_IFDIR else {
            _ = Darwin.close(descriptor)
            throw UpdateTransactionCoordinatorError.invalidRoot(root)
        }
        let gateDescriptor = gateName.withCString {
            Darwin.openat(
                descriptor,
                $0,
                O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC,
                S_IRUSR | S_IWUSR
            )
        }
        guard gateDescriptor >= 0 else {
            let code = errno
            _ = Darwin.close(descriptor)
            throw UpdateTransactionCoordinatorError.filesystem(
                root.appendingPathComponent(gateName),
                code
            )
        }
        var descriptorInfo = stat()
        var pathInfo = stat()
        let descriptorValid = Darwin.fstat(gateDescriptor, &descriptorInfo) == 0
        let pathValid = gateName.withCString {
            Darwin.fstatat(descriptor, $0, &pathInfo, AT_SYMLINK_NOFOLLOW)
        } == 0
        guard descriptorValid, pathValid,
              (descriptorInfo.st_mode & S_IFMT) == S_IFREG,
              (pathInfo.st_mode & S_IFMT) == S_IFREG,
              descriptorInfo.st_dev == pathInfo.st_dev,
              descriptorInfo.st_ino == pathInfo.st_ino else {
            _ = Darwin.close(gateDescriptor)
            _ = Darwin.close(descriptor)
            throw UpdateTransactionCoordinatorError.invalidRoot(
                root.appendingPathComponent(gateName)
            )
        }
        self.root = root
        self.rootIdentity = UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(rootDescriptorInfo.st_dev)),
            inode: UInt64(rootDescriptorInfo.st_ino)
        )
        self.lockDirectory = root.appendingPathComponent(lockName, isDirectory: true)
        self.ownerIdentity = ownerIdentity
        self.identityChecker = identityChecker
        self.rootDescriptor = descriptor
        self.gateDescriptor = gateDescriptor
        self.gateIdentity = UpdateGateIdentity(
            device: UInt64(bitPattern: Int64(descriptorInfo.st_dev)),
            inode: UInt64(descriptorInfo.st_ino)
        )
        self.observe = observe
    }

#if D5_EVIDENCE_HARNESS
    init(
        evidenceRootDescriptor suppliedDescriptor: Int32,
        displayRoot suppliedRoot: URL,
        ownerIdentity: UpdateProcessIdentity,
        identityChecker: UpdateProcessIdentityChecking,
        observe: @escaping @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void = { _ in }
    ) throws {
        let root = suppliedRoot.standardizedFileURL
        guard root.isFileURL, root.path.hasPrefix("/"), root.path != "/" else {
            throw UpdateTransactionCoordinatorError.invalidRoot(root)
        }
        let descriptor = Darwin.fcntl(suppliedDescriptor, F_DUPFD_CLOEXEC, 0)
        guard descriptor >= 0 else {
            throw UpdateTransactionCoordinatorError.filesystem(root, errno)
        }
        var rootDescriptorInfo = stat()
        guard Darwin.fstat(descriptor, &rootDescriptorInfo) == 0,
              (rootDescriptorInfo.st_mode & S_IFMT) == S_IFDIR else {
            let code = errno
            _ = Darwin.close(descriptor)
            throw UpdateTransactionCoordinatorError.filesystem(root, code)
        }
        let gateName = ".transaction-gate"
        let gateDescriptor = gateName.withCString {
            Darwin.openat(
                descriptor,
                $0,
                O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC,
                S_IRUSR | S_IWUSR
            )
        }
        guard gateDescriptor >= 0 else {
            let code = errno
            _ = Darwin.close(descriptor)
            throw UpdateTransactionCoordinatorError.filesystem(
                root.appendingPathComponent(gateName),
                code
            )
        }
        var descriptorInfo = stat()
        var pathInfo = stat()
        let descriptorValid = Darwin.fstat(gateDescriptor, &descriptorInfo) == 0
        let pathValid = gateName.withCString {
            Darwin.fstatat(descriptor, $0, &pathInfo, AT_SYMLINK_NOFOLLOW)
        } == 0
        guard descriptorValid, pathValid,
              (descriptorInfo.st_mode & S_IFMT) == S_IFREG,
              (pathInfo.st_mode & S_IFMT) == S_IFREG,
              descriptorInfo.st_dev == pathInfo.st_dev,
              descriptorInfo.st_ino == pathInfo.st_ino else {
            _ = Darwin.close(gateDescriptor)
            _ = Darwin.close(descriptor)
            throw UpdateTransactionCoordinatorError.invalidRoot(
                root.appendingPathComponent(gateName)
            )
        }
        self.root = root
        self.rootIdentity = UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(rootDescriptorInfo.st_dev)),
            inode: UInt64(rootDescriptorInfo.st_ino)
        )
        self.lockDirectory = root.appendingPathComponent(lockName, isDirectory: true)
        self.ownerIdentity = ownerIdentity
        self.identityChecker = identityChecker
        self.rootDescriptor = descriptor
        self.gateDescriptor = gateDescriptor
        self.gateIdentity = UpdateGateIdentity(
            device: UInt64(bitPattern: Int64(descriptorInfo.st_dev)),
            inode: UInt64(descriptorInfo.st_ino)
        )
        self.observe = observe
    }
#endif

    deinit {
        _ = Darwin.close(gateDescriptor)
        _ = Darwin.close(rootDescriptor)
    }

    func pendingCandidateRecords() throws -> [UpdatePendingCandidateRecord] {
        guard try acquireGate() else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        defer { releaseGate() }
        let records = try loadCandidateJournal().records
        try assertCurrentGate()
        return records
    }

    func pendingLockRetirementRecords() throws -> [UpdateLockRetirementRecord] {
        guard try acquireGate() else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        defer { releaseGate() }
        let records = try loadCandidateJournal().lockRetirementRecords
        try assertCurrentGate()
        return records
    }

    func recoverAtStartup(
        currentVersion: String,
        artifactStore: UpdateArtifactStore,
        instanceChecker: UpdateInstanceChecking,
        now: Date = Date()
    ) throws -> UpdateStartupRecoveryReport {
        guard case .exactlyCurrent(let checkedCurrent) = instanceChecker.status(
            current: ownerIdentity
        ), checkedCurrent == ownerIdentity else {
            return UpdateStartupRecoveryReport(
                disposition: .skippedAmbiguous,
                finalizedObjects: 0
            )
        }
        guard try acquireGate() else {
            return UpdateStartupRecoveryReport(
                disposition: .skippedAmbiguous,
                finalizedObjects: 0
            )
        }
        defer { releaseGate() }
        do {
            try recoverCandidateJournalCaptureIfNeeded()
        } catch {
            return UpdateStartupRecoveryReport(
                disposition: .skippedAmbiguous,
                finalizedObjects: 0
            )
        }
        guard var candidateJournal = try? loadCandidateJournal(),
              artifactStore.rootIdentity == rootIdentity,
              artifactStore.isRootPathCurrent() else {
            return UpdateStartupRecoveryReport(
                disposition: .skippedAmbiguous,
                finalizedObjects: 0
            )
        }
        let initialCanonicalLock: OpenedDirectory?
        switch entryKind(named: lockName) {
        case .other:
            return UpdateStartupRecoveryReport(
                disposition: .skippedAmbiguous,
                finalizedObjects: 0
            )
        case .missing:
            initialCanonicalLock = nil
        case .directory:
            guard let opened = try? openedDirectory(named: lockName),
                  isCurrent(opened, named: lockName) else {
                return UpdateStartupRecoveryReport(
                    disposition: .skippedAmbiguous,
                    finalizedObjects: 0
                )
            }
            initialCanonicalLock = opened
        }
        defer {
            if let initialCanonicalLock {
                _ = Darwin.close(initialCanonicalLock.descriptor)
            }
        }
        let finalizationStore: UpdatePersistentFinalizationStore
        let initialFinalizationSnapshot: UpdatePersistentFinalizationStore.JournalSnapshot
        let persistedD4Finalizations: [UpdateFinalizationRecord]
        let persistedCanonicalWitness: UpdateCanonicalRecoveryWitness?
        do {
            finalizationStore = try makeRecoveryFinalizationStore()
            initialFinalizationSnapshot = try finalizationStore.snapshot()
            persistedD4Finalizations = initialFinalizationSnapshot.records.filter {
                $0.kind == .installedRetiredLock
            }
            persistedCanonicalWitness = initialFinalizationSnapshot.witnesses.first
        } catch {
            return UpdateStartupRecoveryReport(
                disposition: .skippedAmbiguous,
                finalizedObjects: 0
            )
        }
        if let persistedCanonicalWitness {
            guard candidateJournal.records.isEmpty,
                  candidateJournal.lockRetirementRecords.isEmpty,
                  let initialCanonicalLock,
                  persistedCanonicalWitness.canonicalLockIdentity
                    == UpdateFilesystemIdentity(
                        device: initialCanonicalLock.device,
                        inode: initialCanonicalLock.inode
                    ),
                  (try? validateCanonicalWitnessForStartup(
                    persistedCanonicalWitness,
                    canonicalLock: initialCanonicalLock,
                    currentVersion: currentVersion
                  )) == true,
                  (try? validateWitnessRecoveryGraphBeforeResume(
                    initialFinalizationSnapshot,
                    witness: persistedCanonicalWitness,
                    canonicalLock: initialCanonicalLock
                  )) == true else {
                return UpdateStartupRecoveryReport(
                    disposition: .skippedAmbiguous,
                    finalizedObjects: 0
                )
            }
        }
        if !candidateJournal.lockRetirementRecords.isEmpty
            || !persistedD4Finalizations.isEmpty {
            do {
                let report = try recoverLockRetirementJournalAtStartup(
                    candidateJournal,
                    persistedFinalizations: persistedD4Finalizations,
                    finalizationStore: finalizationStore,
                    currentVersion: currentVersion,
                    now: now
                )
                return try finishSuccessfulStartupRecovery(
                    report,
                    finalizationStore: finalizationStore
                )
            } catch {
                return UpdateStartupRecoveryReport(
                    disposition: .skippedAmbiguous,
                    finalizedObjects: 0
                )
            }
        }
        let persistedRecoveryResume: PersistedRecoveryResume
        do {
            persistedRecoveryResume = try resumePersistedRecoveryFinalizations(
                finalizationStore,
                records: initialFinalizationSnapshot.records
            )
            candidateJournal = try loadCandidateJournal()
        } catch {
            return UpdateStartupRecoveryReport(
                disposition: .skippedAmbiguous,
                finalizedObjects: 0
            )
        }
        let resumedFinalizations = persistedRecoveryResume.finalizedObjects
        if initialCanonicalLock == nil {
            guard case .missing = entryKind(named: lockName) else {
                return UpdateStartupRecoveryReport(
                    disposition: .skippedAmbiguous,
                    finalizedObjects: resumedFinalizations
                )
            }
            do {
                let report = try recoverOrphanedJournalAtStartup(
                    candidateJournal,
                    now: now
                )
                return try finishSuccessfulStartupRecovery(
                    UpdateStartupRecoveryReport(
                    disposition: report.disposition,
                    finalizedObjects: resumedFinalizations + report.finalizedObjects
                    ),
                    finalizationStore: finalizationStore
                )
            } catch {
                return UpdateStartupRecoveryReport(
                    disposition: .skippedAmbiguous,
                    finalizedObjects: resumedFinalizations
                )
            }
        }
        guard let lock = initialCanonicalLock else {
            return UpdateStartupRecoveryReport(
                disposition: .skippedAmbiguous,
                finalizedObjects: resumedFinalizations
            )
        }
        guard isCurrent(lock, named: lockName) else {
            let removedIdentity = UpdateFilesystemIdentity(
                device: lock.device,
                inode: lock.inode
            )
            guard case .missing = entryKind(named: lockName),
                  persistedRecoveryResume.removedCanonicalLockIdentity == removedIdentity else {
                return UpdateStartupRecoveryReport(
                    disposition: .skippedAmbiguous,
                    finalizedObjects: resumedFinalizations
                )
            }
            do {
                let report = try recoverOrphanedJournalAtStartup(
                    candidateJournal,
                    now: now
                )
                return try finishSuccessfulStartupRecovery(
                    UpdateStartupRecoveryReport(
                    disposition: report.disposition,
                    finalizedObjects: resumedFinalizations + report.finalizedObjects
                    ),
                    finalizationStore: finalizationStore
                )
            } catch {
                return UpdateStartupRecoveryReport(
                    disposition: .skippedAmbiguous,
                    finalizedObjects: resumedFinalizations
                )
            }
        }
        guard let loadedManifest = try? loadManifest(from: lock.descriptor),
              validateLoadedManifestForFailedCleanup(loadedManifest),
              isCurrent(lock, named: lockName) else {
            return UpdateStartupRecoveryReport(
                disposition: .skippedAmbiguous,
                finalizedObjects: resumedFinalizations
            )
        }
        var manifest = loadedManifest
        let canonicalLockIdentity = UpdateFilesystemIdentity(
            device: lock.device,
            inode: lock.inode
        )
        let hasTransientCanonicalContinuation = persistedRecoveryResume.canonicalContinuation.map {
            $0.transactionID == manifest.transactionID
                && $0.lockIdentity == canonicalLockIdentity
        } ?? false
        let hasDurableCanonicalContinuation = persistedCanonicalWitness.map {
            $0.canonicalTransactionID == manifest.transactionID
                && $0.canonicalLockIdentity == canonicalLockIdentity
        } ?? false
        guard persistedCanonicalWitness == nil || hasDurableCanonicalContinuation else {
            return UpdateStartupRecoveryReport(
                disposition: .skippedAmbiguous,
                finalizedObjects: resumedFinalizations
            )
        }
        let hasCanonicalContinuation = hasTransientCanonicalContinuation
            || hasDurableCanonicalContinuation
        var provenCompletedInstall = false
        var completedInstallProof: UpdateCompletedInstallWitness?
        var activeCanonicalWitness = persistedCanonicalWitness
        if manifest.phase == .installing {
            switch identityChecker.status(for: manifest.owner.pid) {
            case .live(let identity) where identity == manifest.owner:
                return UpdateStartupRecoveryReport(
                    disposition: .needsInstallRecovery,
                    finalizedObjects: resumedFinalizations
                )
            case .unknown:
                return UpdateStartupRecoveryReport(
                    disposition: .needsInstallRecovery,
                    finalizedObjects: resumedFinalizations
                )
            case .live, .absent:
                break
            }
            guard UpdateSemanticVersion(currentVersion)
                    >= UpdateSemanticVersion(manifest.targetVersion),
                  manifest.hasCarriedQuarantineRecords,
                  candidateJournal.lockRetirementRecords.isEmpty,
                  let installHandoffToken = manifest.installHandoffToken,
                  let transactionRootIdentity = manifest.transactionRootIdentity,
                  validRequiredIdentity(transactionRootIdentity),
                  let stagingRootIdentity = manifest.stagingRootIdentity,
                  validRequiredIdentity(stagingRootIdentity),
                  let stagedAppIdentity = manifest.stagedAppIdentity,
                  validRequiredIdentity(stagedAppIdentity),
                  let installerScriptIdentity = manifest.installerScriptIdentity,
                  validRequiredIdentity(installerScriptIdentity),
                  manifest.installUpdatesRootIdentity == rootIdentity,
                  manifest.installCanonicalLockIdentity == UpdateFilesystemIdentity(
                    device: lock.device,
                    inode: lock.inode
                  ),
                  let destination = manifest.installLockRetirementDestination,
                  (try? UpdateLockRetirementRecord(
                    destinationRelativeName: destination,
                    device: lock.device,
                    inode: lock.inode,
                    transactionID: manifest.transactionID,
                    token: installHandoffToken
                  )) != nil,
                  let installingRecords = try? mergeQuarantineRecords(
                    [],
                    manifest.quarantineRecords
                  ) else {
                return UpdateStartupRecoveryReport(
                    disposition: .needsInstallRecovery,
                    finalizedObjects: resumedFinalizations
                )
            }
            let manifestCurrentRecord = installingRecords.first(where: {
                $0.originalRelativeName == manifest.transactionID.uuidString
            })
            let desiredCompletedInstall: UpdateCompletedInstallWitness
            if let manifestCurrentRecord {
                guard installingRecords.count > 1,
                      manifestCurrentRecord.device == transactionRootIdentity.device,
                      manifestCurrentRecord.inode == transactionRootIdentity.inode,
                      persistedArtifactIsMissing(manifestCurrentRecord) else {
                    return UpdateStartupRecoveryReport(
                        disposition: .needsInstallRecovery,
                        finalizedObjects: resumedFinalizations
                    )
                }
                desiredCompletedInstall = UpdateCompletedInstallWitness(
                    transactionID: manifest.transactionID,
                    targetVersion: manifest.targetVersion,
                    handoffToken: installHandoffToken,
                    currentArtifactRecord: manifestCurrentRecord
                )
            } else {
                guard let persistedCompletedInstall
                        = persistedCanonicalWitness?.completedInstall,
                      persistedCompletedInstall.currentArtifactRecord.device
                        == transactionRootIdentity.device,
                      persistedCompletedInstall.currentArtifactRecord.inode
                        == transactionRootIdentity.inode,
                      persistedArtifactIsMissing(
                        persistedCompletedInstall.currentArtifactRecord
                      ) else {
                    return UpdateStartupRecoveryReport(
                        disposition: .needsInstallRecovery,
                        finalizedObjects: resumedFinalizations
                    )
                }
                desiredCompletedInstall = persistedCompletedInstall
            }
            guard desiredCompletedInstall.transactionID == manifest.transactionID,
                  desiredCompletedInstall.targetVersion == manifest.targetVersion,
                  desiredCompletedInstall.handoffToken == installHandoffToken else {
                return UpdateStartupRecoveryReport(
                    disposition: .needsInstallRecovery,
                    finalizedObjects: resumedFinalizations
                )
            }
            do {
                activeCanonicalWitness = try finalizationStore.ensureCanonicalWitness(
                    UpdateCanonicalRecoveryWitness(
                        id: manifest.transactionID,
                        canonicalTransactionID: manifest.transactionID,
                        canonicalLockIdentity: canonicalLockIdentity,
                        completedInstall: desiredCompletedInstall
                    )
                )
                if let manifestCurrentRecord {
                    _ = try compactManifestQuarantineSource(
                        lockRelativeName: lockName,
                        exactRecord: manifestCurrentRecord
                    )
                    manifest = try loadManifest(from: lock.descriptor)
                }
                completedInstallProof = desiredCompletedInstall
                provenCompletedInstall = true
            } catch {
                return UpdateStartupRecoveryReport(
                    disposition: .skippedAmbiguous,
                    finalizedObjects: resumedFinalizations
                )
            }
        } else if persistedCanonicalWitness?.completedInstall != nil {
            return UpdateStartupRecoveryReport(
                disposition: .skippedAmbiguous,
                finalizedObjects: resumedFinalizations
            )
        }
        if manifest.phase != .finished && !provenCompletedInstall {
            switch identityChecker.status(for: manifest.owner.pid) {
            case .live(let identity) where identity == manifest.owner:
                return UpdateStartupRecoveryReport(
                    disposition: .skippedAmbiguous,
                    finalizedObjects: resumedFinalizations
                )
            case .unknown:
                return UpdateStartupRecoveryReport(
                    disposition: .skippedAmbiguous,
                    finalizedObjects: resumedFinalizations
                )
            case .live, .absent:
                break
            }
        }
        if manifest.phase == .ready,
           UpdateSemanticVersion(manifest.targetVersion) > UpdateSemanticVersion(currentVersion) {
            return UpdateStartupRecoveryReport(
                disposition: .retainedNewerReady,
                finalizedObjects: resumedFinalizations
            )
        }
        let hasUnambiguousNonInstallMarkers = hasUnambiguousNonInstallMarkers(manifest)
        guard (provenCompletedInstall || hasUnambiguousNonInstallMarkers),
              manifest.retiredLockRecords.isEmpty || !provenCompletedInstall,
              let records = try? mergeQuarantineRecords([], manifest.quarantineRecords),
              !records.isEmpty
                || !manifest.retiredLockRecords.isEmpty
                || hasCanonicalContinuation else {
            return UpdateStartupRecoveryReport(
                disposition: .skippedAmbiguous,
                finalizedObjects: resumedFinalizations
            )
        }
        let proof = UpdateActiveOperationProof(
            currentInstance: ownerIdentity,
            checkedAt: now,
            completedInstallTransactionID: completedInstallProof?.transactionID,
            completedInstallTargetVersion: completedInstallProof?.targetVersion,
            completedInstallHandoffToken: completedInstallProof?.handoffToken,
            completedInstallCurrentArtifactRecord: completedInstallProof?
                .currentArtifactRecord,
            canonicalRecoveryTransactionID: manifest.transactionID,
            canonicalRecoveryLockIdentity: canonicalLockIdentity
        )
        var finalized = resumedFinalizations
        do {
            let canonicalRetiredRecords = manifest.retiredLockRecords
            let retiredNodes = try canonicalRetiredRecords.map { retired in
                let directory = try openedDirectory(named: retired.relativeName)
                defer { _ = Darwin.close(directory.descriptor) }
                guard directory.device == retired.device,
                      directory.inode == retired.inode,
                      isCurrent(directory, named: retired.relativeName) else {
                    throw UpdateTransactionCoordinatorError.staleLease
                }
                let retiredManifest = try loadManifest(from: directory.descriptor)
                let retiredQuarantineRecords = try mergeQuarantineRecords(
                    [],
                    retiredManifest.quarantineRecords
                )
                guard validateLoadedManifestForFailedCleanup(retiredManifest),
                      retiredQuarantineRecords.allSatisfy(records.contains),
                      retiredManifest.retiredLockRecords.allSatisfy(
                        canonicalRetiredRecords.contains
                      ),
                      !retiredManifest.retiredLockRecords.contains(retired) else {
                    throw UpdateTransactionCoordinatorError.staleLease
                }
                return RetiredRecoveryNode(record: retired, manifest: retiredManifest)
            }
            let orderedRetiredNodes = try orderRetiredRecoveryNodes(retiredNodes)
            let canonicalWitness: UpdateCanonicalRecoveryWitness?
            if provenCompletedInstall {
                guard let activeCanonicalWitness,
                      activeCanonicalWitness.completedInstall == completedInstallProof else {
                    throw UpdateTransactionCoordinatorError.staleLease
                }
                canonicalWitness = activeCanonicalWitness
            } else {
                canonicalWitness = try finalizationStore.ensureCanonicalWitness(
                    UpdateCanonicalRecoveryWitness(
                        id: manifest.transactionID,
                        canonicalTransactionID: manifest.transactionID,
                        canonicalLockIdentity: canonicalLockIdentity
                    )
                )
            }
            for record in records {
                _ = try artifactStore.quarantineOwnedArtifacts([record])
                guard case .quarantine = try artifactStore.locatePersistedArtifact(record) else {
                    throw UpdateTransactionCoordinatorError.staleLease
                }
                let sourceNodes = retiredNodes.sorted(by: {
                    $0.record.relativeName < $1.record.relativeName
                }).filter {
                    $0.manifest.quarantineRecords.contains(record)
                }
                let sources: [UpdateFinalizationSource] = [
                    .manifestQuarantine(
                        lockRelativeName: lockName,
                        recordKey: record.originalRelativeName
                    )
                ] + sourceNodes.map {
                    .manifestQuarantine(
                        lockRelativeName: $0.record.relativeName,
                        recordKey: record.originalRelativeName
                    )
                }
                let publicationLabel = "artifact:\(record.originalRelativeName)"
                try observe(.beforeRecoveryFinalizationPublication(
                    publicationLabel,
                    sources.count
                ))
                let finalization = try finalizationStore.prepare(
                    kind: .artifactQuarantine,
                    parent: .trash,
                    relativeName: record.quarantineRelativeName,
                    identity: UpdateFilesystemIdentity(
                        device: record.device,
                        inode: record.inode
                    ),
                    sources: sources,
                    proof: proof
                )
                try observe(.afterRecoveryFinalizationPublication(
                    publicationLabel,
                    sources.count
                ))
                _ = try finalizationStore.finalize(recordID: finalization.id)
                try finalizationStore.compactDeleted(recordID: finalization.id) {
                    guard try compactManifestQuarantineSource(
                        lockRelativeName: lockName,
                        exactRecord: record
                    ) else { return false }
                    try observe(.recoverySourceCompacted(
                        "artifact:\(record.originalRelativeName):\(lockName)"
                    ))
                    for node in retiredNodes.sorted(by: {
                        $0.record.relativeName < $1.record.relativeName
                    }) where node.manifest.quarantineRecords.contains(record) {
                        guard try compactManifestQuarantineSource(
                            lockRelativeName: node.record.relativeName,
                            exactRecord: record
                        ) else { return false }
                        try observe(.recoverySourceCompacted(
                            "artifact:\(record.originalRelativeName):\(node.record.relativeName)"
                        ))
                    }
                    return true
                }
                finalized += 1
            }
            for node in orderedRetiredNodes {
                let sourceNodes = retiredNodes.sorted(by: {
                    $0.record.relativeName < $1.record.relativeName
                }).filter {
                    $0.manifest.retiredLockRecords.contains(node.record)
                }
                let sources: [UpdateFinalizationSource] = [
                    .manifestRetiredLock(
                        lockRelativeName: lockName,
                        recordKey: node.record.relativeName
                    )
                ] + sourceNodes.map {
                    .manifestRetiredLock(
                        lockRelativeName: $0.record.relativeName,
                        recordKey: node.record.relativeName
                    )
                }
                let publicationLabel = "retired:\(node.record.relativeName)"
                try observe(.beforeRecoveryFinalizationPublication(
                    publicationLabel,
                    sources.count
                ))
                let retiredFinalization = try finalizationStore.prepare(
                    kind: .retiredLock,
                    parent: .updatesRoot,
                    relativeName: node.record.relativeName,
                    identity: UpdateFilesystemIdentity(
                        device: node.record.device,
                        inode: node.record.inode
                    ),
                    sources: sources,
                    proof: proof
                )
                try observe(.afterRecoveryFinalizationPublication(
                    publicationLabel,
                    sources.count
                ))
                _ = try finalizationStore.finalize(recordID: retiredFinalization.id)
                try finalizationStore.compactDeleted(recordID: retiredFinalization.id) {
                    guard try compactManifestRetiredLockSource(
                        lockRelativeName: lockName,
                        exactRecord: node.record
                    ) else { return false }
                    try observe(.recoverySourceCompacted(
                        "retired:\(node.record.relativeName):\(lockName)"
                    ))
                    for sourceNode in sourceNodes {
                        guard try compactManifestRetiredLockSource(
                            lockRelativeName: sourceNode.record.relativeName,
                            exactRecord: node.record
                        ) else { return false }
                        try observe(.recoverySourceCompacted(
                            "retired:\(node.record.relativeName):\(sourceNode.record.relativeName)"
                        ))
                    }
                    return true
                }
                finalized += 1
            }
            guard let currentLock = try? openedDirectory(named: lockName) else {
                throw UpdateTransactionCoordinatorError.staleLease
            }
            defer { _ = Darwin.close(currentLock.descriptor) }
            let lockFinalization: UpdateFinalizationRecord
            if let canonicalWitness {
                let proposedFinalization = UpdateFinalizationRecord(
                    id: UUID(),
                    kind: .retiredLock,
                    parent: .updatesRoot,
                    relativeName: lockName,
                    identity: canonicalLockIdentity,
                    sources: [.canonicalLock(lockRelativeName: lockName)],
                    proof: proof,
                    state: .prepared
                )
                try observe(.beforeCanonicalWitnessPromotion)
                lockFinalization = try finalizationStore.promoteCanonicalWitness(
                    expected: canonicalWitness,
                    canonicalRecord: proposedFinalization
                ) {
                    guard let readyLock = try? openedDirectory(named: lockName) else {
                        return false
                    }
                    defer { _ = Darwin.close(readyLock.descriptor) }
                    guard UpdateFilesystemIdentity(
                        device: readyLock.device,
                        inode: readyLock.inode
                    ) == canonicalLockIdentity,
                    isCurrent(readyLock, named: lockName),
                    let readyManifest = try? loadManifest(from: readyLock.descriptor),
                    validateLoadedManifestForFailedCleanup(readyManifest),
                    readyManifest.transactionID == manifest.transactionID,
                    readyManifest.quarantineRecords.isEmpty,
                    readyManifest.retiredLockRecords.isEmpty else {
                        return false
                    }
                    if let completed = canonicalWitness.completedInstall {
                        guard readyManifest.phase == .installing,
                              readyManifest.targetVersion == completed.targetVersion,
                              readyManifest.installHandoffToken == completed.handoffToken,
                              readyManifest.transactionRootIdentity
                                == UpdateFilesystemIdentity(
                                    device: completed.currentArtifactRecord.device,
                                    inode: completed.currentArtifactRecord.inode
                                ),
                              readyManifest.stagingRootIdentity.map(validRequiredIdentity)
                                == true,
                              readyManifest.stagedAppIdentity.map(validRequiredIdentity)
                                == true,
                              readyManifest.installerScriptIdentity.map(validRequiredIdentity)
                                == true,
                              readyManifest.installUpdatesRootIdentity == rootIdentity,
                              readyManifest.installCanonicalLockIdentity
                                == canonicalLockIdentity,
                              readyManifest.installLockRetirementDestination != nil,
                              readyManifest.hasCarriedQuarantineRecords,
                              persistedArtifactIsMissing(
                                completed.currentArtifactRecord
                              ) else {
                            return false
                        }
                    }
                    return true
                }
            } else {
                lockFinalization = try finalizationStore.prepare(
                    kind: .retiredLock,
                    parent: .updatesRoot,
                    relativeName: lockName,
                    identity: UpdateFilesystemIdentity(
                        device: currentLock.device,
                        inode: currentLock.inode
                    ),
                    source: .canonicalLock(lockRelativeName: lockName),
                    proof: proof
                )
            }
            _ = try finalizationStore.finalize(recordID: lockFinalization.id)
            try finalizationStore.compactDeleted(recordID: lockFinalization.id) { true }
            finalized += 1
            return try finishSuccessfulStartupRecovery(
                UpdateStartupRecoveryReport(
                    disposition: .recovered,
                    finalizedObjects: finalized
                ),
                finalizationStore: finalizationStore
            )
        } catch {
            return UpdateStartupRecoveryReport(
                disposition: .skippedAmbiguous,
                finalizedObjects: finalized
            )
        }
    }

    func sweepLegacyArtifactsAtStartup(
        instanceChecker: UpdateInstanceChecking,
        now: Date = Date(),
        observe: @escaping @Sendable (LegacyUpdateSweepEvent) throws -> Void = { _ in }
    ) throws -> LegacyUpdateSweepReport {
        guard case .exactlyCurrent(let checkedCurrent) = instanceChecker.status(
            current: ownerIdentity
        ), checkedCurrent == ownerIdentity,
        try acquireGate() else {
            return LegacyUpdateSweepReport(
                disposition: .skippedAmbiguous,
                finalizedObjects: 0,
                permanentlyRetainedAmbiguousEntries: 0
            )
        }
        defer { releaseGate() }
        guard entryKind(named: lockName) == .missing,
              let journal = try? loadCandidateJournal(),
              journal.records.isEmpty,
              journal.lockRetirementRecords.isEmpty,
              let finalization = try? makeRecoveryFinalizationStore(),
              let pendingFinalizations = try? finalization.records(),
              pendingFinalizations.allSatisfy({ record in
                  record.sources.allSatisfy { source in
                      if case .legacyJournal = source { return true }
                      return false
                  }
              }) else {
            return LegacyUpdateSweepReport(
                disposition: .skippedAmbiguous,
                finalizedObjects: 0,
                permanentlyRetainedAmbiguousEntries: 0
            )
        }
        let sweeper: LegacyUpdateArtifactSweeper
        do {
            let copiedRootDescriptor = rootDescriptor
            let copiedGateDescriptor = gateDescriptor
            let copiedGateIdentity = gateIdentity
            sweeper = try LegacyUpdateArtifactSweeper(
                root: root,
                proof: UpdateActiveOperationProof(
                    currentInstance: ownerIdentity,
                    checkedAt: now
                ),
                now: now,
                validateGate: {
                    var descriptorInfo = stat()
                    var pathInfo = stat()
                    guard Darwin.fstat(copiedGateDescriptor, &descriptorInfo) == 0,
                          ".transaction-gate".withCString({
                              Darwin.fstatat(
                                  copiedRootDescriptor,
                                  $0,
                                  &pathInfo,
                                  AT_SYMLINK_NOFOLLOW
                              )
                          }) == 0 else { return false }
                    return UInt64(bitPattern: Int64(descriptorInfo.st_dev))
                            == copiedGateIdentity.device
                        && UInt64(descriptorInfo.st_ino) == copiedGateIdentity.inode
                        && UInt64(bitPattern: Int64(pathInfo.st_dev))
                            == copiedGateIdentity.device
                        && UInt64(pathInfo.st_ino) == copiedGateIdentity.inode
                },
                observe: observe
            )
            return try sweeper.run()
        } catch {
            return LegacyUpdateSweepReport(
                disposition: .skippedAmbiguous,
                finalizedObjects: 0,
                permanentlyRetainedAmbiguousEntries: 0
            )
        }
    }

    func retireInstallingLock(
        transactionID: UUID,
        token: UUID,
        helperPID: Int32
    ) throws -> URL {
        guard try acquireGate() else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        defer { releaseGate() }
        var journal = try loadCandidateJournal()
        guard journal.records.isEmpty else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }

        let existing = journal.lockRetirementRecords.first(where: {
            $0.transactionID == transactionID && $0.token == token
        })
        guard journal.lockRetirementRecords.isEmpty
                || (journal.lockRetirementRecords.count == 1 && existing != nil) else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }

        var openedLocation: OpenedDirectory?
        defer {
            if let openedLocation {
                _ = Darwin.close(openedLocation.descriptor)
            }
        }
        let isAlreadyRetired: Bool
        if let existing {
            let source = try openedDirectoryIfPresent(named: lockName)
            let destination = try openedDirectoryIfPresent(
                named: existing.destinationRelativeName
            )
            guard (source == nil) != (destination == nil) else {
                throw UpdateTransactionCoordinatorError.staleLease
            }
            let located = source ?? destination!
            openedLocation = located
            isAlreadyRetired = source == nil
            guard located.device == existing.device,
                  located.inode == existing.inode else {
                throw UpdateTransactionCoordinatorError.staleLease
            }
            let manifest = try loadManifest(from: located.descriptor)
            try validateLockRetirementManifest(
                manifest,
                directory: located,
                transactionID: transactionID,
                token: token,
                helperPID: helperPID,
                destination: existing.destinationRelativeName
            )
        } else {
            let canonical = try openedDirectory(named: lockName)
            openedLocation = canonical
            isAlreadyRetired = false
            let manifest = try loadManifest(from: canonical.descriptor)
            guard let destinationName = manifest.installLockRetirementDestination else {
                throw UpdateTransactionCoordinatorError.invalidInstallHandoff
            }
            try validateLockRetirementManifest(
                manifest,
                directory: canonical,
                transactionID: transactionID,
                token: token,
                helperPID: helperPID,
                destination: destinationName
            )
            guard entryKind(named: destinationName) == .missing else {
                throw UpdateTransactionCoordinatorError.staleLease
            }
            let record = try UpdateLockRetirementRecord(
                destinationRelativeName: destinationName,
                device: canonical.device,
                inode: canonical.inode,
                transactionID: transactionID,
                token: token
            )
            let beforeRecord = journal
            journal.lockRetirementRecords.append(record)
            journal = try writeCandidateJournal(
                journal.records,
                lockRetirementRecords: journal.lockRetirementRecords,
                replacing: beforeRecord
            )
            try observe(.lockRetirementRecordPersisted(
                root.appendingPathComponent(destinationName, isDirectory: true)
            ))
        }
        guard let located = openedLocation,
              let record = journal.lockRetirementRecords.first(where: {
                  $0.transactionID == transactionID && $0.token == token
              }) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        if isAlreadyRetired {
            try syncRootNamespace()
            return located.url
        }
        let destinationURL = root.appendingPathComponent(
            record.destinationRelativeName,
            isDirectory: true
        )
        try observe(.beforeLockRetirementRename(destinationURL))
        try assertCurrentGate()
        guard isCurrent(located, named: lockName),
              entryKind(named: record.destinationRelativeName) == .missing else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        try renameExclusive(lockName, record.destinationRelativeName)
        try observe(.afterLockRetirementRename(destinationURL))
        try syncRootNamespace()
        let retired = try openedDirectory(named: record.destinationRelativeName)
        defer { _ = Darwin.close(retired.descriptor) }
        guard retired.device == record.device,
              retired.inode == record.inode else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        return destinationURL
    }

    func acquire(
        version: String,
        sha: String,
        currentVersion: String? = nil
    ) throws -> UpdateAcquisition {
        guard try acquireGate() else { return .busy }
        defer { releaseGate() }
        var candidateJournal: CandidateJournalSnapshot
        do {
            candidateJournal = try loadCandidateJournal()
        } catch {
            return .ambiguous
        }

        switch entryKind(named: lockName) {
        case .missing:
            let manifest = makeManifest(version: version, sha: sha)
            let candidate = try makeCandidate(
                name: makeCandidateName(),
                manifest: manifest,
                candidateJournal: &candidateJournal
            )
            defer { closeCandidateDescriptor(candidate) }
            do {
                try observe(.beforeCandidatePublication(candidate.url))
                try assertCurrentGate()
                try observe(.beforeRootNamespaceMutation(candidate.url))
                try assertCurrentGate()
                try renameExclusive(candidate.name, lockName)
                try syncRootNamespace()
                try assertCurrentGate()
                try observe(.beforeCandidateJournalRemoval(candidate.url))
                try removePendingCandidate(
                    named: candidate.name,
                    from: &candidateJournal
                )
            } catch let error as POSIXFailure where error.code == EEXIST {
                return .busy
            } catch {
                throw mapped(error, at: candidate.url)
            }
            return .new(lease(for: manifest))

        case .other:
            return .ambiguous

        case .directory:
            guard let canonical = try? openedDirectory(named: lockName) else {
                return .ambiguous
            }
            defer { _ = Darwin.close(canonical.descriptor) }
            guard let staleManifest = try? loadManifest(from: canonical.descriptor) else {
                return .ambiguous
            }
            guard staleManifest.gateIdentity == gateIdentity,
                  validateManifestPaths(staleManifest) else {
                return .ambiguous
            }
            do {
                try assertCurrentGate()
            } catch {
                return .ambiguous
            }
            guard var carriedQuarantineRecords = try? mergeQuarantineRecords(
                [],
                staleManifest.quarantineRecords
            ) else {
                return .ambiguous
            }
            guard let carriedRetiredLocks = try? mergeRetiredLockRecords(
                [],
                staleManifest.retiredLockRecords
            ) else {
                return .ambiguous
            }
            if staleManifest.phase != .finished {
                switch identityChecker.status(for: staleManifest.owner.pid) {
                case .live(let identity) where identity == staleManifest.owner:
                    guard (try? assertCurrentGate()) != nil else { return .ambiguous }
                    return .busy
                case .unknown:
                    return .ambiguous
                case .live, .absent:
                    break
                }
            }
            if staleManifest.phase == .installing {
                guard let currentVersion,
                      UpdateSemanticVersion.isValidNumericDotVersion(currentVersion),
                      UpdateSemanticVersion.isValidNumericDotVersion(staleManifest.targetVersion),
                      UpdateSemanticVersion(currentVersion)
                        >= UpdateSemanticVersion(staleManifest.targetVersion),
                      UpdateSemanticVersion(version)
                        > UpdateSemanticVersion(staleManifest.targetVersion) else {
                    guard (try? assertCurrentGate()) != nil else { return .ambiguous }
                    return .needsInstallRecovery(staleManifest)
                }
                if let currentRecord = carriedQuarantineRecords.first(where: {
                    $0.originalRelativeName == staleManifest.transactionID.uuidString
                        && persistedArtifactIsMissing($0)
                }) {
                    guard let transactionRootIdentity = staleManifest.transactionRootIdentity,
                          currentRecord.device == transactionRootIdentity.device,
                          currentRecord.inode == transactionRootIdentity.inode,
                          let installHandoffToken = staleManifest.installHandoffToken,
                          let stagingRootIdentity = staleManifest.stagingRootIdentity,
                          validRequiredIdentity(stagingRootIdentity),
                          let stagedAppIdentity = staleManifest.stagedAppIdentity,
                          validRequiredIdentity(stagedAppIdentity),
                          let installerScriptIdentity = staleManifest.installerScriptIdentity,
                          validRequiredIdentity(installerScriptIdentity),
                          staleManifest.installUpdatesRootIdentity == rootIdentity,
                          staleManifest.installCanonicalLockIdentity
                            == UpdateFilesystemIdentity(
                                device: canonical.device,
                                inode: canonical.inode
                            ),
                          let destination = staleManifest.installLockRetirementDestination,
                          (try? UpdateLockRetirementRecord(
                            destinationRelativeName: destination,
                            device: canonical.device,
                            inode: canonical.inode,
                            transactionID: staleManifest.transactionID,
                            token: installHandoffToken
                          )) != nil else {
                        guard (try? assertCurrentGate()) != nil else { return .ambiguous }
                        return .needsInstallRecovery(staleManifest)
                    }
                    carriedQuarantineRecords.removeAll { $0 == currentRecord }
                }
            }

            var replacement: UpdateTransactionManifest
            if staleManifest.phase == .ready {
                replacement = staleManifest
                replacement.owner = ownerIdentity
                replacement.leaseGeneration = UUID()
                replacement.updatedAt = Date()
            } else {
                replacement = makeManifest(version: version, sha: sha)
            }
            replacement.gateIdentity = gateIdentity
            replacement.quarantineRecords = carriedQuarantineRecords
            let candidateName = makeCandidateName()
            let retiredLock = try UpdateRetiredLockRecord(
                relativeName: candidateName,
                device: canonical.device,
                inode: canonical.inode
            )
            replacement.retiredLockRecords = try mergeRetiredLockRecords(
                carriedRetiredLocks,
                [retiredLock]
            )
            let candidate = try makeCandidate(
                name: candidateName,
                manifest: replacement,
                candidateJournal: &candidateJournal
            )
            defer { closeCandidateDescriptor(candidate) }
            do {
                try observe(.beforeCandidatePublication(candidate.url))
                guard isCurrent(canonical, named: lockName) else {
                    return .ambiguous
                }
                try assertCurrentGate()
                try observe(.beforeRootNamespaceMutation(candidate.url))
                try assertCurrentGate()
                try swap(candidate.name, lockName)
                try syncRootNamespace()
                try assertCurrentGate()
                try observe(.beforeCandidateJournalRemoval(candidate.url))
                try removePendingCandidate(
                    named: candidate.name,
                    from: &candidateJournal
                )
            } catch {
                throw mapped(error, at: candidate.url)
            }
            try observe(.afterCanonicalSwap(candidate.url))
            try assertCurrentGate()
            let lease = lease(for: replacement)
            if staleManifest.phase == .ready {
                return .resumeReady(lease, staleManifest)
            }
            return .reclaimStale(
                lease,
                staleManifest,
                quarantinedLock: candidate.url
            )
        }
    }

    fileprivate func transition(
        _ transactionID: UUID,
        _ leaseGeneration: UUID,
        to phase: UpdateTransactionPhase
    ) throws {
        try mutateOwnedManifest(transactionID, leaseGeneration) { manifest in
            guard phase != .finished else {
                throw UpdateTransactionCoordinatorError.invalidTerminalTransition
            }
            manifest.phase = phase
        }
    }

    fileprivate func handoff(
        _ transactionID: UUID,
        _ leaseGeneration: UUID,
        to owner: UpdateProcessIdentity
    ) throws {
        let nextGeneration = UUID()
        try mutateOwnedManifest(transactionID, leaseGeneration) { manifest in
            manifest.owner = owner
            manifest.leaseGeneration = nextGeneration
        }
    }

    fileprivate func readyInstallContext(
        _ transactionID: UUID,
        _ leaseGeneration: UUID
    ) throws -> UpdateReadyInstallContext {
        guard try acquireGate() else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        defer { releaseGate() }
        let journal = try loadCandidateJournal()
        let lock = try openedDirectory(named: lockName)
        defer { _ = Darwin.close(lock.descriptor) }
        let manifest = try loadManifest(from: lock.descriptor)
        guard manifest.transactionID == transactionID,
              manifest.leaseGeneration == leaseGeneration,
              manifest.phase == .ready,
              manifest.installHandoffToken == nil,
              validateLoadedManifest(manifest) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        try assertCurrentGate()
        guard isCurrent(lock, named: lockName) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        return UpdateReadyInstallContext(
            manifest: manifest,
            canonicalManifestURL: lock.url.appendingPathComponent("manifest.json"),
            canonicalLockIdentity: UpdateFilesystemIdentity(
                device: lock.device,
                inode: lock.inode
            ),
            candidateJournalURL: root.appendingPathComponent(candidateJournalName),
            candidateJournalIdentity: journal.identity.map {
                UpdateFilesystemIdentity(device: $0.device, inode: $0.inode)
            },
            hasUnresolvedCandidateRecords: !journal.records.isEmpty
                || !journal.lockRetirementRecords.isEmpty,
            updatesRootIdentity: rootIdentity
        )
    }

    fileprivate func handoffForInstall(
        _ transactionID: UUID,
        _ leaseGeneration: UUID,
        to owner: UpdateProcessIdentity,
        token: UUID,
        transactionRootIdentity: UpdateFilesystemIdentity,
        stagingRootIdentity: UpdateFilesystemIdentity,
        stagedAppIdentity: UpdateFilesystemIdentity,
        originalAppIdentity: UpdateFilesystemIdentity?,
        installerScriptIdentity: UpdateFilesystemIdentity,
        updatesRootIdentity: UpdateFilesystemIdentity,
        canonicalLockIdentity: UpdateFilesystemIdentity,
        lockRetirementDestination: String
    ) throws {
        guard owner.pid > 0,
              transactionRootIdentity.inode != 0,
              stagingRootIdentity.inode != 0,
              stagedAppIdentity.inode != 0,
              originalAppIdentity.map(validRequiredIdentity) != false,
              originalAppIdentity != stagedAppIdentity,
              installerScriptIdentity.inode != 0,
              updatesRootIdentity == rootIdentity,
              canonicalLockIdentity.inode != 0,
              (try? UpdateLockRetirementRecord(
                  destinationRelativeName: lockRetirementDestination,
                  device: canonicalLockIdentity.device,
                  inode: canonicalLockIdentity.inode,
                  transactionID: transactionID,
                  token: token
              )) != nil else {
            throw UpdateTransactionCoordinatorError.invalidInstallHandoff
        }
        let nextGeneration = UUID()
        try mutateOwnedManifest(transactionID, leaseGeneration) { manifest in
            let records = try mergeQuarantineRecords([], manifest.quarantineRecords)
            guard manifest.phase == .ready,
                  manifest.installHandoffToken == nil,
                  records.contains(where: {
                      $0.originalRelativeName == manifest.transactionID.uuidString
                        && $0.device == transactionRootIdentity.device
                        && $0.inode == transactionRootIdentity.inode
                  }) else {
                throw UpdateTransactionCoordinatorError.invalidInstallHandoff
            }
            manifest.phase = .installing
            manifest.owner = owner
            manifest.installHandoffToken = token
            manifest.transactionRootIdentity = transactionRootIdentity
            manifest.stagingRootIdentity = stagingRootIdentity
            manifest.stagedAppIdentity = stagedAppIdentity
            manifest.installOriginalAppIdentity = originalAppIdentity
            manifest.installHealthConfirmed = false
            manifest.installerScriptIdentity = installerScriptIdentity
            manifest.installUpdatesRootIdentity = updatesRootIdentity
            manifest.installCanonicalLockIdentity = canonicalLockIdentity
            manifest.installLockRetirementDestination = lockRetirementDestination
            manifest.hasCarriedQuarantineRecords = hasCarriedQuarantineRecords(
                records,
                transactionID: manifest.transactionID,
                transactionRootIdentity: transactionRootIdentity
            )
            manifest.quarantineRecords = records
            manifest.leaseGeneration = nextGeneration
        }
    }

    fileprivate func removeInstallerScriptIfStillReady(
        _ transactionID: UUID,
        _ leaseGeneration: UUID,
        identity: UpdateFilesystemIdentity,
        descriptors: UpdateInstallerScriptDescriptors?,
        systemCalls: UpdateInstallerScriptSystemCalls
    ) throws {
        guard try acquireGate() else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        defer { releaseGate() }
        let lock = try openedDirectory(named: lockName)
        defer { _ = Darwin.close(lock.descriptor) }
        let manifest = try loadManifest(from: lock.descriptor)
        guard manifest.transactionID == transactionID,
              manifest.leaseGeneration == leaseGeneration,
              manifest.phase == .ready,
              manifest.installHandoffToken == nil,
              manifest.owner == ownerIdentity,
              validateLoadedManifest(manifest),
              let ownership = manifest.quarantineRecords.first(where: {
                  $0.originalRelativeName == transactionID.uuidString
              }) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        let transactionRoot = try openedDirectory(named: transactionID.uuidString)
        defer { _ = Darwin.close(transactionRoot.descriptor) }
        guard transactionRoot.device == ownership.device,
              transactionRoot.inode == ownership.inode,
              descriptors?.transactionRootIdentity == nil
                || descriptors?.transactionRootIdentity == UpdateFilesystemIdentity(
                    device: transactionRoot.device,
                    inode: transactionRoot.inode
                ) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        let rootDescriptor = descriptors?.root ?? transactionRoot.descriptor
        guard installerScriptMatches(
            rootDescriptor: rootDescriptor,
            pinnedScriptDescriptor: descriptors?.script,
            transactionRoot: transactionRoot,
            scriptIdentity: identity,
            systemCalls: systemCalls
        ) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        try assertCurrentGate()
        try observe(.beforeInstallerScriptRemoval)
        guard isCurrent(lock, named: lockName),
              isCurrent(transactionRoot, named: transactionID.uuidString),
              try loadManifest(from: lock.descriptor) == manifest,
              installerScriptMatches(
                  rootDescriptor: rootDescriptor,
                  pinnedScriptDescriptor: descriptors?.script,
                  transactionRoot: transactionRoot,
                  scriptIdentity: identity,
                  systemCalls: systemCalls
              ) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        guard "install.zsh".withCString({
            systemCalls.unlinkat(rootDescriptor, $0, 0)
        }) == 0,
        systemCalls.fsync(rootDescriptor) == 0 else {
            throw UpdateTransactionCoordinatorError.filesystem(
                manifest.installerScriptURL,
                errno
            )
        }
        try observe(.afterInstallerScriptRemoval)
        try assertCurrentGate()
        var removedScriptInfo = stat()
        let removedScriptResult = "install.zsh".withCString {
            systemCalls.fstatat(
                rootDescriptor,
                $0,
                &removedScriptInfo,
                AT_SYMLINK_NOFOLLOW
            )
        }
        let removedScriptError = errno
        guard isCurrent(lock, named: lockName),
              isCurrent(transactionRoot, named: transactionID.uuidString),
              try loadManifest(from: lock.descriptor) == manifest,
              descriptorIdentityMatches(
                  rootDescriptor,
                  expected: UpdateFilesystemIdentity(
                      device: transactionRoot.device,
                      inode: transactionRoot.inode
                  ),
                  systemCalls: systemCalls
              ),
              removedScriptResult != 0,
              removedScriptError == ENOENT else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
    }

    fileprivate func finish(
        _ transactionID: UUID,
        _ leaseGeneration: UUID
    ) throws {
        try mutateOwnedManifest(transactionID, leaseGeneration) { manifest in
            manifest.phase = .finished
            manifest.leaseGeneration = UUID()
        }
    }

    fileprivate func quarantineOwnedArtifacts(
        _ transactionID: UUID,
        _ leaseGeneration: UUID,
        urls: [URL],
        using store: UpdateArtifactStore
    ) throws -> UpdateArtifactQuarantineResult {
        _ = try registerOwnedArtifacts(
            transactionID,
            leaseGeneration,
            urls: urls,
            using: store
        )
        return try quarantineRegisteredArtifacts(
            transactionID,
            leaseGeneration,
            using: store
        )
    }

    fileprivate func registerOwnedArtifacts(
        _ transactionID: UUID,
        _ leaseGeneration: UUID,
        urls: [URL],
        using store: UpdateArtifactStore
    ) throws -> [UpdateArtifactQuarantineRecord] {
        let existing = try registeredRecords(transactionID, leaseGeneration)
        guard !urls.isEmpty else { return [] }
        let byOriginal = Dictionary(
            uniqueKeysWithValues: existing.map { ($0.originalRelativeName, $0) }
        )
        var requestedNames: Set<String> = []
        var records: [UpdateArtifactQuarantineRecord] = []
        var unregistered: [URL] = []
        for url in urls {
            let name = url.lastPathComponent
            guard requestedNames.insert(name).inserted else {
                throw UpdateTransactionCoordinatorError.conflictingQuarantineRecords
            }
            if let record = byOriginal[name] {
                let expected = store.root.appendingPathComponent(name).standardizedFileURL
                guard url.isFileURL, url.standardizedFileURL == expected else {
                    throw UpdateArtifactStoreError.invalidArtifact(url)
                }
                _ = try store.locatePersistedArtifact(record)
                records.append(record)
            } else {
                unregistered.append(url)
            }
        }
        records.append(contentsOf: try store.prepareQuarantineOwnedArtifacts(unregistered))
        try mutateOwnedManifest(transactionID, leaseGeneration) { manifest in
            manifest.quarantineRecords = try mergeQuarantineRecords(
                manifest.quarantineRecords,
                records
            )
        }
        return records
    }

    func registeredRecords(
        _ transactionID: UUID,
        _ leaseGeneration: UUID
    ) throws -> [UpdateArtifactQuarantineRecord] {
        guard try acquireGate() else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        defer { releaseGate() }
        _ = try loadCandidateJournal()
        let lock = try openedDirectory(named: lockName)
        defer { _ = Darwin.close(lock.descriptor) }
        let manifest = try loadManifest(from: lock.descriptor)
        guard manifest.transactionID == transactionID,
              manifest.leaseGeneration == leaseGeneration,
              validateLoadedManifest(manifest) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        try assertCurrentGate()
        guard isCurrent(lock, named: lockName) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        return try mergeQuarantineRecords([], manifest.quarantineRecords)
    }

    fileprivate func quarantineRegisteredArtifacts(
        _ transactionID: UUID,
        _ leaseGeneration: UUID,
        using store: UpdateArtifactStore
    ) throws -> UpdateArtifactQuarantineResult {
        guard try acquireGate() else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        defer { releaseGate() }
        _ = try loadCandidateJournal()
        let lock = try openedDirectory(named: lockName)
        defer { _ = Darwin.close(lock.descriptor) }
        let manifest = try loadManifest(from: lock.descriptor)
        guard manifest.transactionID == transactionID,
              manifest.leaseGeneration == leaseGeneration,
              validateLoadedManifest(manifest) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        let records = try mergeQuarantineRecords([], manifest.quarantineRecords)
        try assertCurrentGate()
        try observe(.beforeRegisteredQuarantineCommit(lock.url))
        try assertCurrentGate()
        guard isCurrent(lock, named: lockName) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        let result = try store.quarantineOwnedArtifacts(records)
        try assertCurrentGate()
        guard isCurrent(lock, named: lockName) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        return result
    }

    fileprivate func recoverPersistedQuarantine(
        _ transactionID: UUID,
        _ leaseGeneration: UUID,
        using store: UpdateArtifactStore
    ) throws -> UpdateArtifactQuarantineResult {
        guard try acquireGate() else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        defer { releaseGate() }
        _ = try loadCandidateJournal()
        let lock = try openedDirectory(named: lockName)
        defer { _ = Darwin.close(lock.descriptor) }
        let manifest = try loadManifest(from: lock.descriptor)
        guard manifest.transactionID == transactionID,
              manifest.leaseGeneration == leaseGeneration,
              validateLoadedManifest(manifest) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        let records = try mergeQuarantineRecords([], manifest.quarantineRecords)
        try assertCurrentGate()
        try observe(.beforeRegisteredQuarantineCommit(lock.url))
        try assertCurrentGate()
        guard isCurrent(lock, named: lockName) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        let result = try store.quarantineOwnedArtifacts(records)
        try assertCurrentGate()
        guard isCurrent(lock, named: lockName) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        return result
    }

    fileprivate func failAndQuarantineRegisteredArtifacts(
        _ transactionID: UUID,
        _ leaseGeneration: UUID,
        using store: UpdateArtifactStore
    ) throws -> UpdateArtifactQuarantineResult {
        guard try acquireGate() else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        defer { releaseGate() }
        _ = try loadCandidateJournal()
        let lock = try openedDirectory(named: lockName)
        defer { _ = Darwin.close(lock.descriptor) }
        var manifest = try loadManifest(from: lock.descriptor)
        guard manifest.transactionID == transactionID,
              manifest.leaseGeneration == leaseGeneration,
              validateLoadedManifestForFailedCleanup(manifest) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        let records = try mergeQuarantineRecords([], manifest.quarantineRecords)
        try assertCurrentGate()
        try observe(.beforeRegisteredQuarantineCommit(lock.url))
        try assertCurrentGate()
        guard isCurrent(lock, named: lockName) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }

        manifest.phase = .finished
        manifest.leaseGeneration = UUID()
        manifest.updatedAt = Date()
        try assertCurrentGate()
        guard isCurrent(lock, named: lockName) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        do {
            try writeManifest(manifest, directoryDescriptor: lock.descriptor)
        } catch {
            if isCanonicalTerminalPublication(manifest, pinnedLock: lock) {
                throw UpdateFailedCleanupError.terminalPublished(error)
            }
            throw error
        }

        var exactQuarantineSucceeded = false
        do {
            try assertCurrentGate()
            guard isCurrent(lock, named: lockName) else {
                throw UpdateTransactionCoordinatorError.staleLease
            }
            let result = try store.quarantineOwnedArtifacts(records)
            exactQuarantineSucceeded = true
            try assertCurrentGate()
            guard isCurrent(lock, named: lockName) else {
                throw UpdateTransactionCoordinatorError.staleLease
            }
            return result
        } catch {
            if exactQuarantineSucceeded
                || !allRegisteredArtifactsRemainOriginal(records, using: store)
                || isCanonicalTerminalPublication(manifest, pinnedLock: lock) {
                throw UpdateFailedCleanupError.terminalPublished(error)
            }
            throw error
        }
    }
}

private extension UpdateTransactionCoordinator {
    struct POSIXFailure: Error { let code: Int32 }

    struct CandidateJournalIdentity: Equatable {
        let disk: UpdateJournalDiskIdentity
        let contentSHA256: String

        var device: UInt64 { disk.device }
        var inode: UInt64 { disk.inode }
    }

    struct CandidateJournalSnapshot: Equatable {
        var records: [UpdatePendingCandidateRecord]
        var lockRetirementRecords: [UpdateLockRetirementRecord]
        var identity: CandidateJournalIdentity?
    }

    struct CandidateJournalCaptureFile: Codable, Equatable {
        let relativeName: String
        let disk: UpdateJournalDiskIdentity
        let contentSHA256: String
    }

    struct CandidateJournalCaptureRecord: Codable, Equatable {
        enum Operation: String, Codable { case replace, remove }

        private enum CodingKeys: String, CodingKey {
            case schemaVersion
            case operation
            case expected
            case temporary
            case quarantineRelativeName
        }

        let schemaVersion: Int
        let operation: Operation
        let expected: CandidateJournalCaptureFile?
        let temporary: CandidateJournalCaptureFile?
        let quarantineRelativeName: String

        init(
            schemaVersion: Int,
            operation: Operation,
            expected: CandidateJournalCaptureFile?,
            temporary: CandidateJournalCaptureFile?,
            quarantineRelativeName: String
        ) {
            self.schemaVersion = schemaVersion
            self.operation = operation
            self.expected = expected
            self.temporary = temporary
            self.quarantineRelativeName = quarantineRelativeName
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
            operation = try container.decode(Operation.self, forKey: .operation)
            expected = try container.decodeIfPresent(
                CandidateJournalCaptureFile.self,
                forKey: .expected
            )
            temporary = try container.decodeIfPresent(
                CandidateJournalCaptureFile.self,
                forKey: .temporary
            )
            quarantineRelativeName = try container.decode(
                String.self,
                forKey: .quarantineRelativeName
            )
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(schemaVersion, forKey: .schemaVersion)
            try container.encode(operation, forKey: .operation)
            if let expected {
                try container.encode(expected, forKey: .expected)
            } else {
                try container.encodeNil(forKey: .expected)
            }
            if let temporary {
                try container.encode(temporary, forKey: .temporary)
            } else {
                try container.encodeNil(forKey: .temporary)
            }
            try container.encode(quarantineRelativeName, forKey: .quarantineRelativeName)
        }
    }

    struct LoadedCandidateJournalCaptureRecord {
        let record: CandidateJournalCaptureRecord
        let file: CandidateJournalCaptureFile
    }

    struct RetiredLockIdentity: Hashable {
        let device: UInt64
        let inode: UInt64
    }

    struct RetiredRecoveryNode {
        let record: UpdateRetiredLockRecord
        let manifest: UpdateTransactionManifest
    }

    struct WitnessArtifactSourceGraphEntry {
        let record: UpdateArtifactQuarantineRecord
        var requiredSources: [UpdateFinalizationSource]
        var canonical: Bool
    }

    struct WitnessRetiredSourceGraphEntry {
        let record: UpdateRetiredLockRecord
        var requiredSources: [UpdateFinalizationSource]
        var canonical: Bool
    }

    struct CanonicalRecoveryContinuation: Equatable {
        let transactionID: UUID
        let lockIdentity: UpdateFilesystemIdentity
    }

    struct PersistedRecoveryResume {
        let finalizedObjects: Int
        let canonicalContinuation: CanonicalRecoveryContinuation?
        let removedCanonicalLockIdentity: UpdateFilesystemIdentity?
    }

    struct OpenedDirectory {
        let name: String
        let url: URL
        let descriptor: Int32
        let device: UInt64
        let inode: UInt64
    }

    enum EntryKind { case missing, directory, other }

    func makeRecoveryFinalizationStore() throws -> UpdatePersistentFinalizationStore {
        let copiedRootDescriptor = rootDescriptor
        let copiedGateDescriptor = gateDescriptor
        let copiedGateIdentity = gateIdentity
        let copiedObserve = observe
        return try UpdatePersistentFinalizationStore(
            root: root,
            validateGate: {
                var descriptorInfo = stat()
                var pathInfo = stat()
                guard Darwin.fstat(copiedGateDescriptor, &descriptorInfo) == 0,
                      ".transaction-gate".withCString({
                          Darwin.fstatat(
                              copiedRootDescriptor,
                              $0,
                              &pathInfo,
                              AT_SYMLINK_NOFOLLOW
                          )
                      }) == 0 else { return false }
                return UInt64(bitPattern: Int64(descriptorInfo.st_dev))
                        == copiedGateIdentity.device
                    && UInt64(descriptorInfo.st_ino) == copiedGateIdentity.inode
                    && UInt64(bitPattern: Int64(pathInfo.st_dev))
                        == copiedGateIdentity.device
                    && UInt64(pathInfo.st_ino) == copiedGateIdentity.inode
            },
            observe: { event in
                switch event {
                case .beforeEmptyJournalUnlink:
                    try copiedObserve(.beforeEmptyFinalizationJournalUnlink)
                case .afterEmptyJournalUnlinkBeforeSync:
                    try copiedObserve(.afterEmptyFinalizationJournalUnlinkBeforeSync)
                default:
                    break
                }
            }
        )
    }

    func finishSuccessfulStartupRecovery(
        _ report: UpdateStartupRecoveryReport,
        finalizationStore: UpdatePersistentFinalizationStore
    ) throws -> UpdateStartupRecoveryReport {
        guard report.disposition == .recovered else { return report }
        try assertCurrentGate()
        try assertLiveRootBinding()
        let finalizationSnapshot = try finalizationStore.snapshot()
        if finalizationSnapshot.records.isEmpty,
           finalizationSnapshot.witnesses.isEmpty {
            _ = try finalizationStore.removeJournalIfStrictlyEmpty()
        }
        let candidateSnapshot = try loadCandidateJournal()
        if candidateSnapshot.records.isEmpty,
           candidateSnapshot.lockRetirementRecords.isEmpty {
            _ = try removeCandidateJournalIfStrictlyEmpty(candidateSnapshot)
        }
        try assertCurrentGate()
        try assertLiveRootBinding()
        return report
    }

    @discardableResult
    func removeCandidateJournalIfStrictlyEmpty(
        _ fixed: CandidateJournalSnapshot
    ) throws -> Bool {
        guard fixed.records.isEmpty,
              fixed.lockRetirementRecords.isEmpty else { return false }
        guard let expectedIdentity = fixed.identity else { return false }
        try observe(.beforeEmptyCandidateJournalUnlink)
        try assertCurrentGate()
        try assertLiveRootBinding()
        guard try loadCandidateJournal() == fixed,
              let currentIdentity = try? regularFileDiskIdentity(
                named: candidateJournalName
              ), currentIdentity == expectedIdentity.disk else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        guard try candidateJournalCaptureArtifacts().isEmpty else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        let expectedFile = CandidateJournalCaptureFile(
            relativeName: candidateJournalName,
            disk: expectedIdentity.disk,
            contentSHA256: expectedIdentity.contentSHA256
        )
        let quarantineName = candidateJournalQuarantinePrefix + UUID().uuidString
        let capture = try persistCandidateJournalCaptureRecord(
            CandidateJournalCaptureRecord(
                schemaVersion: 1,
                operation: .remove,
                expected: expectedFile,
                temporary: nil,
                quarantineRelativeName: quarantineName
            )
        )
        let opened = try openedCandidateJournalCaptureFile(named: candidateJournalName)
        defer { _ = Darwin.close(opened.descriptor) }
        guard opened.file == expectedFile else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        try observe(.beforeCandidateJournalCanonicalCapture)
        try renameExclusive(candidateJournalName, quarantineName)
        guard Darwin.fsync(rootDescriptor) == 0 else {
            throw UpdateTransactionCoordinatorError.filesystem(root, errno)
        }
        guard Darwin.lseek(opened.descriptor, 0, SEEK_SET) == 0,
              UpdateJournalProtocolV2.digest(try readAll(from: opened.descriptor))
                == expectedFile.contentSHA256 else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        let captured = try openedCandidateJournalCaptureFile(named: quarantineName)
        defer { _ = Darwin.close(captured.descriptor) }
        guard captured.file == CandidateJournalCaptureFile(
            relativeName: quarantineName,
            disk: expectedFile.disk,
            contentSHA256: expectedFile.contentSHA256
        ) else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        try observe(.afterCandidateJournalCanonicalCapture)
        guard try candidateJournalCaptureFileIfPresent(named: candidateJournalName) == nil else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        try observe(.afterEmptyCandidateJournalUnlinkBeforeSync)
        try assertCurrentGate()
        try assertLiveRootBinding()
        try removeExactCandidateJournalCaptureFile(captured.file)
        try observe(.afterCandidateJournalQuarantineCleanupBeforeCaptureCleanup)
        try removeExactCandidateJournalCaptureFile(capture.file)
        guard try loadCandidateJournal() == CandidateJournalSnapshot(
            records: [],
            lockRetirementRecords: [],
            identity: nil
        ) else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        return true
    }

    func resumePersistedRecoveryFinalizations(
        _ finalizationStore: UpdatePersistentFinalizationStore,
        records: [UpdateFinalizationRecord]
    ) throws -> PersistedRecoveryResume {
        let recoveryRecords = records.filter { record in
            record.kind != .installedRetiredLock
                && record.sources.allSatisfy { source in
                if case .legacyJournal = source { return false }
                return true
            }
        }
        let d4Records = records.filter { $0.kind == .installedRetiredLock }
        guard records.count == recoveryRecords.count
                + d4Records.count
                + records.filter({ record in
                    record.sources.allSatisfy { source in
                        if case .legacyJournal = source { return true }
                        return false
                    }
                }).count else {
            throw UpdateTransactionCoordinatorError.staleLease
        }

        for record in recoveryRecords {
            try validatePersistedFinalizationSources(
                record,
                requirePresent: record.state == .prepared
            )
            _ = try canonicalRecoveryContinuation(for: record)
        }
        try finalizationStore.preflightPreparedTargets(recoveryRecords)

        var resumed = 0
        var canonicalContinuation: CanonicalRecoveryContinuation?
        var removedCanonicalLockIdentity: UpdateFilesystemIdentity?
        for record in recoveryRecords.sorted(by: { lhs, rhs in
            let lhsCanonical = lhs.sources.contains { source in
                if case .canonicalLock = source { return true }
                return false
            }
            let rhsCanonical = rhs.sources.contains { source in
                if case .canonicalLock = source { return true }
                return false
            }
            return !lhsCanonical && rhsCanonical
        }) {
            if record.state == .prepared {
                try validatePersistedFinalizationSources(record, requirePresent: true)
            } else {
                try validatePersistedFinalizationSources(record, requirePresent: false)
            }
            let recordContinuation = try canonicalRecoveryContinuation(for: record)
            _ = try finalizationStore.finalize(recordID: record.id)
            try finalizationStore.compactDeleted(recordID: record.id) {
                try compactPersistedFinalizationSources(record)
            }
            if let recordContinuation {
                guard canonicalContinuation == nil
                        || canonicalContinuation == recordContinuation else {
                    throw UpdateTransactionCoordinatorError.staleLease
                }
                canonicalContinuation = recordContinuation
            }
            if record.sources.contains(where: { source in
                if case .canonicalLock(let lockRelativeName) = source {
                    return lockRelativeName == lockName
                }
                return false
            }) {
                guard removedCanonicalLockIdentity == nil
                        || removedCanonicalLockIdentity == record.identity else {
                    throw UpdateTransactionCoordinatorError.staleLease
                }
                removedCanonicalLockIdentity = record.identity
            }
            resumed += 1
        }
        return PersistedRecoveryResume(
            finalizedObjects: resumed,
            canonicalContinuation: canonicalContinuation,
            removedCanonicalLockIdentity: removedCanonicalLockIdentity
        )
    }

    func validateCanonicalWitnessForStartup(
        _ witness: UpdateCanonicalRecoveryWitness,
        canonicalLock: OpenedDirectory,
        currentVersion: String
    ) throws -> Bool {
        let manifest = try loadManifest(from: canonicalLock.descriptor)
        let lockIdentity = UpdateFilesystemIdentity(
            device: canonicalLock.device,
            inode: canonicalLock.inode
        )
        guard validateLoadedManifestForFailedCleanup(manifest),
              isCurrent(canonicalLock, named: lockName),
              witness.canonicalTransactionID == manifest.transactionID,
              witness.canonicalLockIdentity == lockIdentity else {
            return false
        }
        guard let completed = witness.completedInstall else {
            return validateNormalCanonicalWitnessForStartup(
                manifest,
                currentVersion: currentVersion
            )
        }
        switch identityChecker.status(for: manifest.owner.pid) {
        case .live(let identity) where identity == manifest.owner:
            return false
        case .unknown:
            return false
        case .live, .absent:
            break
        }
        guard manifest.phase == .installing,
              completed.transactionID == manifest.transactionID,
              completed.targetVersion == manifest.targetVersion,
              completed.handoffToken == manifest.installHandoffToken,
              UpdateSemanticVersion(currentVersion)
                >= UpdateSemanticVersion(manifest.targetVersion),
              manifest.hasCarriedQuarantineRecords,
              manifest.retiredLockRecords.isEmpty,
              let transactionRootIdentity = manifest.transactionRootIdentity,
              transactionRootIdentity.device == completed.currentArtifactRecord.device,
              transactionRootIdentity.inode == completed.currentArtifactRecord.inode,
              manifest.stagingRootIdentity.map(validRequiredIdentity) == true,
              manifest.stagedAppIdentity.map(validRequiredIdentity) == true,
              manifest.installerScriptIdentity.map(validRequiredIdentity) == true,
              manifest.installUpdatesRootIdentity == rootIdentity,
              manifest.installCanonicalLockIdentity == lockIdentity,
              let destination = manifest.installLockRetirementDestination,
              (try? UpdateLockRetirementRecord(
                destinationRelativeName: destination,
                device: canonicalLock.device,
                inode: canonicalLock.inode,
                transactionID: manifest.transactionID,
                token: completed.handoffToken
              )) != nil,
              let records = try? mergeQuarantineRecords([], manifest.quarantineRecords)
        else { return false }
        if let current = records.first(where: {
            $0.originalRelativeName == manifest.transactionID.uuidString
        }) {
            guard records.count > 1, current == completed.currentArtifactRecord else {
                return false
            }
        }
        return persistedArtifactIsMissing(completed.currentArtifactRecord)
    }

    func validateWitnessRecoveryGraphBeforeResume(
        _ snapshot: UpdatePersistentFinalizationStore.JournalSnapshot,
        witness: UpdateCanonicalRecoveryWitness,
        canonicalLock: OpenedDirectory
    ) throws -> Bool {
        let canonicalManifest = try loadManifest(from: canonicalLock.descriptor)
        let canonicalIdentity = UpdateFilesystemIdentity(
            device: canonicalLock.device,
            inode: canonicalLock.inode
        )
        guard validateLoadedManifestForFailedCleanup(canonicalManifest),
              canonicalManifest.transactionID == witness.canonicalTransactionID,
              canonicalIdentity == witness.canonicalLockIdentity,
              isCurrent(canonicalLock, named: lockName) else {
            return false
        }
        if witness.completedInstall != nil {
            return canonicalManifest.retiredLockRecords.isEmpty
        }

        let canonicalArtifacts = try mergeQuarantineRecords(
            [],
            canonicalManifest.quarantineRecords
        )
        let canonicalRetired = try mergeRetiredLockRecords(
            [],
            canonicalManifest.retiredLockRecords
        )
        var knownRetired = Dictionary(
            uniqueKeysWithValues: canonicalRetired.map { ($0.relativeName, $0) }
        )
        var pendingRetired = canonicalRetired
        var retiredNodes: [RetiredRecoveryNode] = []
        while let retiredRecord = pendingRetired.popLast() {
            guard let directory = try openedDirectoryIfPresent(
                named: retiredRecord.relativeName
            ) else {
                guard snapshot.records.contains(where: { record in
                    record.kind == .retiredLock
                        && record.parent == .updatesRoot
                        && record.relativeName == retiredRecord.relativeName
                        && record.identity == UpdateFilesystemIdentity(
                            device: retiredRecord.device,
                            inode: retiredRecord.inode
                        )
                        && witnessProof(record.proof, matches: witness)
                        && record.sources.contains(.manifestRetiredLock(
                            lockRelativeName: lockName,
                            recordKey: retiredRecord.relativeName
                        ))
                }) else { return false }
                continue
            }
            defer { _ = Darwin.close(directory.descriptor) }
            guard directory.device == retiredRecord.device,
                  directory.inode == retiredRecord.inode,
                  isCurrent(directory, named: retiredRecord.relativeName) else {
                return false
            }
            let manifest = try loadManifest(from: directory.descriptor)
            guard validateLoadedManifestForFailedCleanup(manifest) else { return false }
            _ = try mergeQuarantineRecords([], manifest.quarantineRecords)
            let nestedRetired = try mergeRetiredLockRecords([], manifest.retiredLockRecords)
            retiredNodes.append(RetiredRecoveryNode(record: retiredRecord, manifest: manifest))
            for nested in nestedRetired {
                if let existing = knownRetired[nested.relativeName] {
                    guard existing == nested else { return false }
                } else {
                    knownRetired[nested.relativeName] = nested
                    pendingRetired.append(nested)
                }
            }
        }
        _ = try orderRetiredRecoveryNodes(retiredNodes)

        var artifactEntries: [WitnessArtifactSourceGraphEntry] = []
        func addArtifact(
            _ record: UpdateArtifactQuarantineRecord,
            source: UpdateFinalizationSource,
            canonical: Bool
        ) throws {
            if let index = artifactEntries.firstIndex(where: {
                $0.record.originalRelativeName == record.originalRelativeName
            }) {
                guard artifactEntries[index].record == record else {
                    throw UpdateTransactionCoordinatorError.staleLease
                }
                if !artifactEntries[index].requiredSources.contains(source) {
                    artifactEntries[index].requiredSources.append(source)
                }
                artifactEntries[index].canonical = artifactEntries[index].canonical || canonical
            } else {
                artifactEntries.append(WitnessArtifactSourceGraphEntry(
                    record: record,
                    requiredSources: [source],
                    canonical: canonical
                ))
            }
        }
        for record in canonicalArtifacts {
            try addArtifact(
                record,
                source: .manifestQuarantine(
                    lockRelativeName: lockName,
                    recordKey: record.originalRelativeName
                ),
                canonical: true
            )
        }
        for node in retiredNodes {
            let records = try mergeQuarantineRecords([], node.manifest.quarantineRecords)
            for record in records {
                try addArtifact(
                    record,
                    source: .manifestQuarantine(
                        lockRelativeName: node.record.relativeName,
                        recordKey: record.originalRelativeName
                    ),
                    canonical: false
                )
            }
        }

        var retiredEntries: [WitnessRetiredSourceGraphEntry] = []
        func addRetired(
            _ record: UpdateRetiredLockRecord,
            source: UpdateFinalizationSource,
            canonical: Bool
        ) throws {
            if let index = retiredEntries.firstIndex(where: {
                $0.record.relativeName == record.relativeName
            }) {
                guard retiredEntries[index].record == record else {
                    throw UpdateTransactionCoordinatorError.staleLease
                }
                if !retiredEntries[index].requiredSources.contains(source) {
                    retiredEntries[index].requiredSources.append(source)
                }
                retiredEntries[index].canonical = retiredEntries[index].canonical || canonical
            } else {
                retiredEntries.append(WitnessRetiredSourceGraphEntry(
                    record: record,
                    requiredSources: [source],
                    canonical: canonical
                ))
            }
        }
        for record in canonicalRetired {
            try addRetired(
                record,
                source: .manifestRetiredLock(
                    lockRelativeName: lockName,
                    recordKey: record.relativeName
                ),
                canonical: true
            )
        }
        for node in retiredNodes {
            let records = try mergeRetiredLockRecords([], node.manifest.retiredLockRecords)
            for record in records {
                try addRetired(
                    record,
                    source: .manifestRetiredLock(
                        lockRelativeName: node.record.relativeName,
                        recordKey: record.relativeName
                    ),
                    canonical: false
                )
            }
        }

        for entry in artifactEntries {
            let canonicalSource = UpdateFinalizationSource.manifestQuarantine(
                lockRelativeName: lockName,
                recordKey: entry.record.originalRelativeName
            )
            let matches = snapshot.records.filter { record in
                record.kind == .artifactQuarantine
                    && record.parent == .trash
                    && record.relativeName == entry.record.quarantineRelativeName
                    && record.identity == UpdateFilesystemIdentity(
                        device: entry.record.device,
                        inode: entry.record.inode
                    )
                    && witnessProof(record.proof, matches: witness)
                    && record.sources.contains(canonicalSource)
            }
            guard matches.count <= 1 else { return false }
            guard let outcome = matches.first else {
                if !entry.canonical { return false }
                continue
            }
            guard entry.requiredSources.allSatisfy(outcome.sources.contains) else {
                return false
            }
        }
        for entry in retiredEntries {
            let canonicalSource = UpdateFinalizationSource.manifestRetiredLock(
                lockRelativeName: lockName,
                recordKey: entry.record.relativeName
            )
            let matches = snapshot.records.filter { record in
                record.kind == .retiredLock
                    && record.parent == .updatesRoot
                    && record.relativeName == entry.record.relativeName
                    && record.identity == UpdateFilesystemIdentity(
                        device: entry.record.device,
                        inode: entry.record.inode
                    )
                    && witnessProof(record.proof, matches: witness)
                    && record.sources.contains(canonicalSource)
            }
            guard matches.count <= 1 else { return false }
            guard let outcome = matches.first else {
                if !entry.canonical { return false }
                continue
            }
            guard entry.requiredSources.allSatisfy(outcome.sources.contains) else {
                return false
            }
        }
        return isCurrent(canonicalLock, named: lockName)
    }

    func witnessProof(
        _ proof: UpdateActiveOperationProof,
        matches witness: UpdateCanonicalRecoveryWitness
    ) -> Bool {
        guard proof.canonicalRecoveryTransactionID == witness.canonicalTransactionID,
              proof.canonicalRecoveryLockIdentity == witness.canonicalLockIdentity else {
            return false
        }
        guard let completed = witness.completedInstall else {
            return proof.completedInstallTransactionID == nil
                && proof.completedInstallTargetVersion == nil
                && proof.completedInstallHandoffToken == nil
                && proof.completedInstallCurrentArtifactRecord == nil
        }
        return proof.completedInstallTransactionID == completed.transactionID
            && proof.completedInstallTargetVersion == completed.targetVersion
            && proof.completedInstallHandoffToken == completed.handoffToken
            && proof.completedInstallCurrentArtifactRecord == completed.currentArtifactRecord
    }

    func validateNormalCanonicalWitnessForStartup(
        _ manifest: UpdateTransactionManifest,
        currentVersion: String
    ) -> Bool {
        guard manifest.phase != .installing,
              hasUnambiguousNonInstallMarkers(manifest),
              manifest.phase != .ready
                || UpdateSemanticVersion(manifest.targetVersion)
                    <= UpdateSemanticVersion(currentVersion) else {
            return false
        }
        guard manifest.phase != .finished else { return true }
        switch identityChecker.status(for: manifest.owner.pid) {
        case .live(let identity) where identity == manifest.owner:
            return false
        case .unknown:
            return false
        case .live, .absent:
            return true
        }
    }

    func hasUnambiguousNonInstallMarkers(_ manifest: UpdateTransactionManifest) -> Bool {
        manifest.installHandoffToken == nil
            && manifest.transactionRootIdentity == nil
            && manifest.stagingRootIdentity == nil
            && manifest.stagedAppIdentity == nil
            && manifest.installOriginalAppIdentity == nil
            && !manifest.installHealthConfirmed
            && manifest.installerScriptIdentity == nil
            && manifest.installUpdatesRootIdentity == nil
            && manifest.installCanonicalLockIdentity == nil
            && manifest.installLockRetirementDestination == nil
            && !manifest.hasCarriedQuarantineRecords
    }

    func canonicalRecoveryContinuation(
        for record: UpdateFinalizationRecord
    ) throws -> CanonicalRecoveryContinuation? {
        let hasCanonicalManifestSource = record.sources.contains { source in
            switch source {
            case .manifestQuarantine(let lockRelativeName, _),
                 .manifestRetiredLock(let lockRelativeName, _):
                return lockRelativeName == lockName
            case .candidateJournalOwned,
                 .lockRetirementJournal,
                 .legacyJournal,
                 .canonicalLock:
                return false
            }
        }
        guard hasCanonicalManifestSource,
              let transactionID = record.proof.canonicalRecoveryTransactionID,
              let lockIdentity = record.proof.canonicalRecoveryLockIdentity,
              let lock = try openedDirectoryIfPresent(named: lockName) else { return nil }
        defer { _ = Darwin.close(lock.descriptor) }
        let manifest = try loadManifest(from: lock.descriptor)
        guard UpdateFilesystemIdentity(device: lock.device, inode: lock.inode) == lockIdentity,
              validateLoadedManifestForFailedCleanup(manifest),
              manifest.transactionID == transactionID,
              isCurrent(lock, named: lockName) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        return CanonicalRecoveryContinuation(
            transactionID: transactionID,
            lockIdentity: lockIdentity
        )
    }

    func validatePersistedFinalizationSources(
        _ record: UpdateFinalizationRecord,
        requirePresent: Bool
    ) throws {
        for source in record.sources {
            let isPresent: Bool
            switch source {
            case .candidateJournalOwned(let recordKey):
                let journal = try loadCandidateJournal()
                let matches = journal.records.filter {
                    $0.candidateRelativeName == recordKey
                }
                guard matches.count <= 1 else {
                    throw UpdateTransactionCoordinatorError.malformedCandidateJournal
                }
                if let candidate = matches.first {
                    guard candidate.state == .owned,
                          candidate.candidateRelativeName == record.relativeName,
                          candidate.device == record.identity.device,
                          candidate.inode == record.identity.inode else {
                        throw UpdateTransactionCoordinatorError.staleLease
                    }
                    isPresent = true
                } else {
                    isPresent = false
                }
            case .lockRetirementJournal(let recordKey):
                let journal = try loadCandidateJournal()
                let matches = journal.lockRetirementRecords.filter {
                    $0.destinationRelativeName == recordKey
                }
                guard matches.count <= 1 else {
                    throw UpdateTransactionCoordinatorError.malformedCandidateJournal
                }
                if let retirement = matches.first {
                    guard retirement.device == record.identity.device,
                          retirement.inode == record.identity.inode,
                          record.relativeName == retirement.sourceRelativeName
                            || record.relativeName == retirement.destinationRelativeName else {
                        throw UpdateTransactionCoordinatorError.staleLease
                    }
                    isPresent = true
                } else {
                    isPresent = false
                }
            case .manifestQuarantine(let lockRelativeName, let recordKey):
                isPresent = try validateManifestQuarantineSource(
                    lockRelativeName: lockRelativeName,
                    recordKey: recordKey,
                    finalization: record
                )
            case .manifestRetiredLock(let lockRelativeName, let recordKey):
                isPresent = try validateManifestRetiredLockSource(
                    lockRelativeName: lockRelativeName,
                    recordKey: recordKey,
                    finalization: record
                )
            case .canonicalLock(let lockRelativeName):
                guard lockRelativeName == record.relativeName else {
                    throw UpdateTransactionCoordinatorError.staleLease
                }
                // The canonical source is the finalized object itself. A
                // prepared missing object is the durable delete-before-outcome
                // crash window and is retried by the identity-pinned finalizer.
                isPresent = true
            case .legacyJournal:
                throw UpdateTransactionCoordinatorError.staleLease
            }
            if requirePresent && !isPresent {
                throw UpdateTransactionCoordinatorError.staleLease
            }
        }
    }

    func validateManifestQuarantineSource(
        lockRelativeName: String,
        recordKey: String,
        finalization: UpdateFinalizationRecord
    ) throws -> Bool {
        guard let lock = try openedDirectoryIfPresent(named: lockRelativeName) else {
            return false
        }
        defer { _ = Darwin.close(lock.descriptor) }
        let manifest = try loadManifest(from: lock.descriptor)
        guard validateLoadedManifestForFailedCleanup(manifest),
              isCurrent(lock, named: lockRelativeName) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        let matches = manifest.quarantineRecords.filter {
            $0.originalRelativeName == recordKey
        }
        guard matches.count <= 1 else {
            throw UpdateTransactionCoordinatorError.conflictingQuarantineRecords
        }
        guard let exact = matches.first else { return false }
        guard exact.quarantineRelativeName == finalization.relativeName,
              exact.device == finalization.identity.device,
              exact.inode == finalization.identity.inode else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        return true
    }

    func validateManifestRetiredLockSource(
        lockRelativeName: String,
        recordKey: String,
        finalization: UpdateFinalizationRecord
    ) throws -> Bool {
        guard let lock = try openedDirectoryIfPresent(named: lockRelativeName) else {
            return false
        }
        defer { _ = Darwin.close(lock.descriptor) }
        let manifest = try loadManifest(from: lock.descriptor)
        guard validateLoadedManifestForFailedCleanup(manifest),
              isCurrent(lock, named: lockRelativeName) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        let matches = manifest.retiredLockRecords.filter {
            $0.relativeName == recordKey
        }
        guard matches.count <= 1 else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        guard let exact = matches.first else { return false }
        guard exact.relativeName == finalization.relativeName,
              exact.device == finalization.identity.device,
              exact.inode == finalization.identity.inode else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        return true
    }

    func compactPersistedFinalizationSources(
        _ record: UpdateFinalizationRecord
    ) throws -> Bool {
        for source in record.sources {
            switch source {
            case .candidateJournalOwned(let recordKey):
                let exact = try UpdatePendingCandidateRecord(
                    owned: recordKey,
                    device: record.identity.device,
                    inode: record.identity.inode
                )
                guard try compactCandidateJournalSource(exactRecord: exact) else {
                    return false
                }
            case .lockRetirementJournal(let recordKey):
                let journal = try loadCandidateJournal()
                let matches = journal.lockRetirementRecords.filter {
                    $0.destinationRelativeName == recordKey
                }
                guard matches.count <= 1 else {
                    throw UpdateTransactionCoordinatorError.malformedCandidateJournal
                }
                if let exact = matches.first {
                    guard exact.device == record.identity.device,
                          exact.inode == record.identity.inode,
                          record.relativeName == exact.sourceRelativeName
                            || record.relativeName == exact.destinationRelativeName else {
                        throw UpdateTransactionCoordinatorError.staleLease
                    }
                    guard try compactLockRetirementJournalSource(exactRecord: exact) else {
                        return false
                    }
                }
            case .manifestQuarantine(let lockRelativeName, let recordKey):
                guard try compactPersistedManifestQuarantineSource(
                    lockRelativeName: lockRelativeName,
                    recordKey: recordKey,
                    finalization: record
                ) else { return false }
            case .manifestRetiredLock(let lockRelativeName, let recordKey):
                guard try compactPersistedManifestRetiredLockSource(
                    lockRelativeName: lockRelativeName,
                    recordKey: recordKey,
                    finalization: record
                ) else { return false }
            case .canonicalLock(let lockRelativeName):
                guard lockRelativeName == record.relativeName else {
                    throw UpdateTransactionCoordinatorError.staleLease
                }
            case .legacyJournal:
                throw UpdateTransactionCoordinatorError.staleLease
            }
        }
        return true
    }

    func compactPersistedManifestQuarantineSource(
        lockRelativeName: String,
        recordKey: String,
        finalization: UpdateFinalizationRecord
    ) throws -> Bool {
        guard try validateManifestQuarantineSource(
            lockRelativeName: lockRelativeName,
            recordKey: recordKey,
            finalization: finalization
        ) else { return true }
        let exact = try UpdateArtifactQuarantineRecord(
            originalRelativeName: recordKey,
            quarantineRelativeName: finalization.relativeName,
            device: finalization.identity.device,
            inode: finalization.identity.inode
        )
        return try compactManifestQuarantineSource(
            lockRelativeName: lockRelativeName,
            exactRecord: exact
        )
    }

    func compactPersistedManifestRetiredLockSource(
        lockRelativeName: String,
        recordKey: String,
        finalization: UpdateFinalizationRecord
    ) throws -> Bool {
        guard try validateManifestRetiredLockSource(
            lockRelativeName: lockRelativeName,
            recordKey: recordKey,
            finalization: finalization
        ) else { return true }
        let exact = try UpdateRetiredLockRecord(
            relativeName: recordKey,
            device: finalization.identity.device,
            inode: finalization.identity.inode
        )
        return try compactManifestRetiredLockSource(
            lockRelativeName: lockRelativeName,
            exactRecord: exact
        )
    }

    func recoverOrphanedJournalAtStartup(
        _ initialJournal: CandidateJournalSnapshot,
        now: Date
    ) throws -> UpdateStartupRecoveryReport {
        let proof = UpdateActiveOperationProof(
            currentInstance: ownerIdentity,
            checkedAt: now
        )
        let finalizationStore = try makeRecoveryFinalizationStore()
        var finalized = 0

        for record in initialJournal.records where record.state == .owned {
            guard let device = record.device, let inode = record.inode else {
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
            let finalization = try finalizationStore.prepare(
                kind: .ownedCandidate,
                parent: .updatesRoot,
                relativeName: record.candidateRelativeName,
                identity: UpdateFilesystemIdentity(device: device, inode: inode),
                source: .candidateJournalOwned(recordKey: record.candidateRelativeName),
                proof: proof
            )
            _ = try finalizationStore.finalize(recordID: finalization.id)
            try finalizationStore.compactDeleted(recordID: finalization.id) {
                try compactCandidateJournalSource(exactRecord: record)
            }
            finalized += 1
        }

        return UpdateStartupRecoveryReport(
            disposition: .recovered,
            finalizedObjects: finalized
        )
    }

    func recoverLockRetirementJournalAtStartup(
        _ initialJournal: CandidateJournalSnapshot,
        persistedFinalizations: [UpdateFinalizationRecord],
        finalizationStore: UpdatePersistentFinalizationStore,
        currentVersion: String,
        now: Date
    ) throws -> UpdateStartupRecoveryReport {
        guard initialJournal.records.isEmpty,
              initialJournal.lockRetirementRecords.count <= 1,
              persistedFinalizations.count <= 1 else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        let journalRecord = initialJournal.lockRetirementRecords.first
        let persisted = persistedFinalizations.first
        let persistedDestination: String?
        if let persisted {
            guard persisted.kind == .installedRetiredLock,
                  persisted.parent == .updatesRoot,
                  persisted.sources.count == 1,
                  case .lockRetirementJournal(let destination) = persisted.sources[0],
                  persisted.relativeName == lockName || persisted.relativeName == destination else {
                throw UpdateTransactionCoordinatorError.invalidInstallHandoff
            }
            persistedDestination = destination
        } else {
            persistedDestination = nil
        }
        guard journalRecord != nil || persisted != nil else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        if let record = journalRecord, let persisted {
            guard persistedDestination == record.destinationRelativeName,
                  persisted.identity == UpdateFilesystemIdentity(
                    device: record.device,
                    inode: record.inode
                  ),
                  persisted.relativeName == record.sourceRelativeName
                    || persisted.relativeName == record.destinationRelativeName,
                  persisted.proof.completedInstallTransactionID == record.transactionID,
                  persisted.proof.completedInstallHandoffToken == nil
                    || persisted.proof.completedInstallHandoffToken == record.token else {
                throw UpdateTransactionCoordinatorError.invalidInstallHandoff
            }
        }
        guard let destinationName = journalRecord?.destinationRelativeName
                ?? persistedDestination else {
            throw UpdateTransactionCoordinatorError.invalidInstallHandoff
        }
        let source = try openedDirectoryIfPresent(named: lockName)
        let destination: OpenedDirectory?
        do {
            destination = try openedDirectoryIfPresent(named: destinationName)
        } catch {
            if let source { _ = Darwin.close(source.descriptor) }
            throw error
        }
        if source == nil, destination == nil {
            guard var finalization = persisted else {
                throw UpdateTransactionCoordinatorError.staleLease
            }
            guard completeInstalledRetirementProof(finalization.proof) else {
                throw UpdateTransactionCoordinatorError.invalidInstallHandoff
            }
            if let record = journalRecord {
                guard finalization.proof.completedInstallTransactionID == record.transactionID,
                      finalization.proof.completedInstallHandoffToken == record.token else {
                    throw UpdateTransactionCoordinatorError.invalidInstallHandoff
                }
            } else if finalization.state != .deleted {
                throw UpdateTransactionCoordinatorError.invalidInstallHandoff
            }
            if finalization.state == .prepared {
                guard journalRecord != nil else {
                    throw UpdateTransactionCoordinatorError.invalidInstallHandoff
                }
                _ = try finalizationStore.finalize(recordID: finalization.id)
                finalization.state = .deleted
            }
            try finalizationStore.compactDeleted(recordID: finalization.id) {
                if let record = journalRecord {
                    guard try compactLockRetirementJournalSource(exactRecord: record) else {
                        return false
                    }
                }
                return true
            }
            return UpdateStartupRecoveryReport(disposition: .recovered, finalizedObjects: 1)
        }
        guard let record = journalRecord,
              (source == nil) != (destination == nil),
              let located = source ?? destination else {
            if let source { _ = Darwin.close(source.descriptor) }
            if let destination { _ = Darwin.close(destination.descriptor) }
            throw UpdateTransactionCoordinatorError.staleLease
        }
        defer { _ = Darwin.close(located.descriptor) }
        guard located.device == record.device,
              located.inode == record.inode,
              isCurrent(located, named: located.name),
              persisted?.state != .deleted else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        let manifest = try loadManifest(from: located.descriptor)
        switch identityChecker.status(for: manifest.owner.pid) {
        case .live(let identity) where identity == manifest.owner:
            return UpdateStartupRecoveryReport(
                disposition: .needsInstallRecovery,
                finalizedObjects: 0
            )
        case .unknown:
            return UpdateStartupRecoveryReport(
                disposition: .needsInstallRecovery,
                finalizedObjects: 0
            )
        case .live, .absent:
            break
        }
        let records = try mergeQuarantineRecords([], manifest.quarantineRecords)
        let currentRecord: UpdateArtifactQuarantineRecord
        if records.count == 1, let manifestRecord = records.first {
            guard persisted?.proof.completedInstallCurrentArtifactRecord == nil
                    || persisted?.proof.completedInstallCurrentArtifactRecord
                        == manifestRecord else {
                throw UpdateTransactionCoordinatorError.invalidInstallHandoff
            }
            currentRecord = manifestRecord
        } else if records.isEmpty,
                  let persistedRecord = persisted?
                    .proof.completedInstallCurrentArtifactRecord {
            currentRecord = persistedRecord
        } else {
            throw UpdateTransactionCoordinatorError.invalidInstallHandoff
        }
        guard validateLoadedManifestForFailedCleanup(manifest),
              UpdateSemanticVersion(currentVersion) >= UpdateSemanticVersion(manifest.targetVersion),
              manifest.transactionID == record.transactionID,
              manifest.phase == .installing,
              let installHandoffToken = manifest.installHandoffToken,
              installHandoffToken == record.token,
              let transactionRootIdentity = manifest.transactionRootIdentity,
              validRequiredIdentity(transactionRootIdentity),
              let stagingRootIdentity = manifest.stagingRootIdentity,
              validRequiredIdentity(stagingRootIdentity),
              let stagedAppIdentity = manifest.stagedAppIdentity,
              validRequiredIdentity(stagedAppIdentity),
              let installerScriptIdentity = manifest.installerScriptIdentity,
              validRequiredIdentity(installerScriptIdentity),
              manifest.installUpdatesRootIdentity == rootIdentity,
              manifest.installCanonicalLockIdentity == UpdateFilesystemIdentity(
                device: record.device,
                inode: record.inode
              ),
              manifest.installLockRetirementDestination == record.destinationRelativeName,
              !manifest.hasCarriedQuarantineRecords,
              manifest.retiredLockRecords.isEmpty,
              currentRecord.originalRelativeName == manifest.transactionID.uuidString,
              currentRecord.device == transactionRootIdentity.device,
              currentRecord.inode == transactionRootIdentity.inode,
              persistedArtifactIsMissing(currentRecord) else {
            throw UpdateTransactionCoordinatorError.invalidInstallHandoff
        }
        let proof = UpdateActiveOperationProof(
            currentInstance: ownerIdentity,
            checkedAt: now,
            completedInstallTransactionID: manifest.transactionID,
            completedInstallTargetVersion: manifest.targetVersion,
            completedInstallHandoffToken: installHandoffToken,
            completedInstallCurrentArtifactRecord: currentRecord
        )
        var finalization: UpdateFinalizationRecord
        if let persisted {
            guard persisted.kind == .installedRetiredLock,
                  persisted.parent == .updatesRoot,
                  persisted.relativeName == located.name,
                  persisted.identity == UpdateFilesystemIdentity(
                    device: record.device,
                    inode: record.inode
                  ),
                  persisted.sources == [
                    .lockRetirementJournal(recordKey: record.destinationRelativeName)
                  ],
                  persisted.proof.completedInstallTransactionID == manifest.transactionID,
                  persisted.proof.completedInstallTargetVersion == manifest.targetVersion,
                  persisted.proof.completedInstallHandoffToken == nil
                    || persisted.proof.completedInstallHandoffToken
                        == installHandoffToken else {
                throw UpdateTransactionCoordinatorError.invalidInstallHandoff
            }
            if persisted.proof.completedInstallCurrentArtifactRecord == nil
                || persisted.proof.completedInstallHandoffToken == nil {
                try observe(.beforeD4PreparedProofUpgrade)
                finalization = try finalizationStore.upgradePreparedProof(
                    expected: persisted,
                    to: proof
                )
                try observe(.afterD4PreparedProofUpgrade)
            } else {
                finalization = persisted
            }
        } else {
            finalization = try finalizationStore.prepare(
                kind: .installedRetiredLock,
                parent: .updatesRoot,
                relativeName: located.name,
                identity: UpdateFilesystemIdentity(device: record.device, inode: record.inode),
                source: .lockRetirementJournal(recordKey: record.destinationRelativeName),
                proof: proof
            )
        }
        guard finalization.proof.completedInstallHandoffToken
                == installHandoffToken else {
            throw UpdateTransactionCoordinatorError.invalidInstallHandoff
        }
        let sourceLabel = "d4:\(currentRecord.originalRelativeName):\(located.name)"
        try observe(.beforeRecoverySourceCompaction(sourceLabel))
        guard try compactManifestQuarantineSource(
            lockRelativeName: located.name,
            exactRecord: currentRecord
        ) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        try observe(.recoverySourceCompacted(sourceLabel))
        _ = try finalizationStore.finalize(recordID: finalization.id) {
            try observe(.d4AfterObjectRemovalBeforeOutcome)
        }
        try observe(.d4AfterDeletedOutcomeBeforeJournalCompaction)
        try finalizationStore.compactDeleted(recordID: finalization.id) {
            guard try compactLockRetirementJournalSource(exactRecord: record) else {
                return false
            }
            try observe(.d4AfterJournalCompactionBeforeOutcomeRemoval)
            return true
        }
        return UpdateStartupRecoveryReport(disposition: .recovered, finalizedObjects: 1)
    }

    func orderRetiredRecoveryNodes(
        _ supplied: [RetiredRecoveryNode]
    ) throws -> [RetiredRecoveryNode] {
        var remaining = supplied
        var ordered: [RetiredRecoveryNode] = []
        while !remaining.isEmpty {
            let remainingNames = remaining.map(\.record.relativeName)
            let ready = remaining.filter { node in
                node.manifest.retiredLockRecords.allSatisfy {
                    !remainingNames.contains($0.relativeName)
                }
            }.sorted { $0.record.relativeName < $1.record.relativeName }
            guard let next = ready.first,
                  let index = remaining.firstIndex(where: {
                    $0.record == next.record
                  }) else {
                throw UpdateTransactionCoordinatorError.staleLease
            }
            ordered.append(next)
            remaining.remove(at: index)
        }
        return ordered
    }

    func validRequiredIdentity(_ identity: UpdateFilesystemIdentity) -> Bool {
        identity.device != 0 && identity.inode != 0
    }

    func completeInstalledRetirementProof(
        _ proof: UpdateActiveOperationProof
    ) -> Bool {
        guard let transactionID = proof.completedInstallTransactionID,
              proof.completedInstallTargetVersion != nil,
              proof.completedInstallHandoffToken != nil,
              let artifact = proof.completedInstallCurrentArtifactRecord else {
            return false
        }
        return artifact.originalRelativeName == transactionID.uuidString
    }

    func compactCandidateJournalSource(
        exactRecord: UpdatePendingCandidateRecord
    ) throws -> Bool {
        try observe(.beforeRecoverySourceCompaction(
            "candidate-journal:\(exactRecord.candidateRelativeName)"
        ))
        try assertLiveRootBinding()
        var journal = try loadCandidateJournal()
        guard journal.records.contains(exactRecord) else { return true }
        let expected = journal
        journal.records.removeAll { $0 == exactRecord }
        guard journal.records.count + 1 == expected.records.count else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        try assertLiveRootBinding()
        _ = try writeCandidateJournal(
            journal.records,
            lockRetirementRecords: journal.lockRetirementRecords,
            replacing: expected
        )
        try assertLiveRootBinding()
        return true
    }

    func compactLockRetirementJournalSource(
        exactRecord: UpdateLockRetirementRecord
    ) throws -> Bool {
        try observe(.beforeRecoverySourceCompaction(
            "lock-retirement-journal:\(exactRecord.destinationRelativeName)"
        ))
        try assertLiveRootBinding()
        var journal = try loadCandidateJournal()
        guard journal.lockRetirementRecords.contains(exactRecord) else { return true }
        let expected = journal
        journal.lockRetirementRecords.removeAll { $0 == exactRecord }
        guard journal.lockRetirementRecords.count + 1
                == expected.lockRetirementRecords.count else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        try assertLiveRootBinding()
        _ = try writeCandidateJournal(
            journal.records,
            lockRetirementRecords: journal.lockRetirementRecords,
            replacing: expected
        )
        try assertLiveRootBinding()
        return true
    }

    func lease(for manifest: UpdateTransactionManifest) -> UpdateTransactionLease {
        UpdateTransactionLease(
            transactionID: manifest.transactionID,
            leaseGeneration: manifest.leaseGeneration,
            coordinator: self
        )
    }

    func makeManifest(version: String, sha: String) -> UpdateTransactionManifest {
        let transactionID = UUID()
        let artifactRoot = root.appendingPathComponent(transactionID.uuidString, isDirectory: true)
        let now = Date()
        return UpdateTransactionManifest(
            transactionID: transactionID,
            leaseGeneration: UUID(),
            gateIdentity: gateIdentity,
            owner: ownerIdentity,
            targetVersion: version,
            expectedSHA256: sha,
            phase: .downloading,
            downloadRoot: artifactRoot,
            archiveURL: artifactRoot.appendingPathComponent("update.zip"),
            stagingRoot: artifactRoot.appendingPathComponent("Staging", isDirectory: true),
            installerScriptURL: artifactRoot.appendingPathComponent("install.zsh"),
            startedAt: now,
            updatedAt: now
        )
    }

    func acquireGate() throws -> Bool {
        guard flock(gateDescriptor, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK || errno == EAGAIN { return false }
            throw UpdateTransactionCoordinatorError.filesystem(
                root.appendingPathComponent(gateName),
                errno
            )
        }
        do {
            try assertCurrentGate()
            try observe(.afterGateValidation(root.appendingPathComponent(gateName)))
            try assertCurrentGate()
        } catch {
            _ = flock(gateDescriptor, LOCK_UN)
            throw error
        }
        return true
    }

    func releaseGate() {
        _ = flock(gateDescriptor, LOCK_UN)
    }

    func makeCandidateName() -> String {
        ".transaction-candidate-\(UUID().uuidString)"
    }

    func makeCandidate(
        name: String,
        manifest: UpdateTransactionManifest,
        candidateJournal: inout CandidateJournalSnapshot
    ) throws -> OpenedDirectory {
        let intent = try UpdatePendingCandidateRecord(intent: name)
        let beforeIntent = candidateJournal
        candidateJournal.records.append(intent)
        candidateJournal.records = try validateCandidateRecords(candidateJournal.records)
        candidateJournal = try writeCandidateJournal(
            candidateJournal.records,
            replacing: beforeIntent
        )
        let candidateURL = root.appendingPathComponent(name, isDirectory: true)
        try observe(.candidateIntentPersisted(candidateURL))
        try assertCurrentGate()
        try observe(.beforeRootNamespaceMutation(candidateURL))
        try assertCurrentGate()
        try mkdir(named: name)
        try assertCurrentGate()
        try observe(.candidateDirectoryCreated(candidateURL))
        let candidate = try openedDirectory(named: name)
        do {
            let owned = try UpdatePendingCandidateRecord(
                owned: name,
                device: candidate.device,
                inode: candidate.inode
            )
            guard let recordIndex = candidateJournal.records.firstIndex(where: {
                $0.candidateRelativeName == name
            }) else {
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
            let beforeOwnership = candidateJournal
            candidateJournal.records[recordIndex] = owned
            candidateJournal.records = try validateCandidateRecords(
                candidateJournal.records
            )
            candidateJournal = try writeCandidateJournal(
                candidateJournal.records,
                replacing: beforeOwnership
            )
            try observe(.candidateOwnershipPersisted(candidateURL))
            try writeManifest(manifest, directoryDescriptor: candidate.descriptor)
            try assertCurrentGate()
            guard isCurrent(candidate, named: name) else {
                throw UpdateTransactionCoordinatorError.staleLease
            }
            return candidate
        } catch {
            closeCandidateDescriptor(candidate)
            throw error
        }
    }

    func closeCandidateDescriptor(_ candidate: OpenedDirectory) {
        _ = Darwin.close(candidate.descriptor)
        try? observe(.candidateDescriptorClosed(candidate.descriptor))
    }

    func mutateOwnedManifest(
        _ transactionID: UUID,
        _ leaseGeneration: UUID,
        mutation: (inout UpdateTransactionManifest) throws -> Void
    ) throws {
        guard try acquireGate() else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        defer { releaseGate() }
        _ = try loadCandidateJournal()
        let lock = try openedDirectory(named: lockName)
        defer { _ = Darwin.close(lock.descriptor) }
        var manifest = try loadManifest(from: lock.descriptor)
        guard manifest.transactionID == transactionID,
              manifest.leaseGeneration == leaseGeneration,
              validateLoadedManifest(manifest) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        try mutation(&manifest)
        manifest.updatedAt = Date()
        try assertCurrentGate()
        guard isCurrent(lock, named: lockName) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        try writeManifest(manifest, directoryDescriptor: lock.descriptor)
        try assertCurrentGate()
        guard isCurrent(lock, named: lockName) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
    }

    func mergeQuarantineRecords(
        _ existing: [UpdateArtifactQuarantineRecord],
        _ additions: [UpdateArtifactQuarantineRecord]
    ) throws -> [UpdateArtifactQuarantineRecord] {
        var merged: [UpdateArtifactQuarantineRecord] = []
        var byOriginal: [String: UpdateArtifactQuarantineRecord] = [:]
        var byQuarantine: [String: UpdateArtifactQuarantineRecord] = [:]
        for record in existing + additions {
            if let prior = byOriginal[record.originalRelativeName], prior != record {
                throw UpdateTransactionCoordinatorError.conflictingQuarantineRecords
            }
            if let prior = byQuarantine[record.quarantineRelativeName], prior != record {
                throw UpdateTransactionCoordinatorError.conflictingQuarantineRecords
            }
            if byOriginal[record.originalRelativeName] == nil {
                merged.append(record)
                byOriginal[record.originalRelativeName] = record
                byQuarantine[record.quarantineRelativeName] = record
            }
        }
        return merged
    }

    func hasCarriedQuarantineRecords(
        _ records: [UpdateArtifactQuarantineRecord],
        transactionID: UUID,
        transactionRootIdentity: UpdateFilesystemIdentity
    ) -> Bool {
        records.contains {
            $0.originalRelativeName != transactionID.uuidString
                || $0.device != transactionRootIdentity.device
                || $0.inode != transactionRootIdentity.inode
        }
    }

    func mergeRetiredLockRecords(
        _ existing: [UpdateRetiredLockRecord],
        _ additions: [UpdateRetiredLockRecord]
    ) throws -> [UpdateRetiredLockRecord] {
        var merged: [UpdateRetiredLockRecord] = []
        var byName: [String: UpdateRetiredLockRecord] = [:]
        var byIdentity: [RetiredLockIdentity: UpdateRetiredLockRecord] = [:]
        for record in existing + additions {
            if let prior = byName[record.relativeName], prior != record {
                throw UpdateTransactionCoordinatorError.conflictingQuarantineRecords
            }
            let identity = RetiredLockIdentity(device: record.device, inode: record.inode)
            if let prior = byIdentity[identity], prior != record {
                throw UpdateTransactionCoordinatorError.conflictingQuarantineRecords
            }
            if byName[record.relativeName] == nil {
                merged.append(record)
                byName[record.relativeName] = record
                byIdentity[identity] = record
            }
        }
        return merged
    }

    func validateCandidateRecords(
        _ records: [UpdatePendingCandidateRecord]
    ) throws -> [UpdatePendingCandidateRecord] {
        var names: Set<String> = []
        var ownedIdentities: Set<RetiredLockIdentity> = []
        for record in records {
            guard names.insert(record.candidateRelativeName).inserted else {
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
            if record.state == .owned {
                guard let device = record.device, let inode = record.inode,
                      ownedIdentities.insert(
                        RetiredLockIdentity(device: device, inode: inode)
                      ).inserted else {
                    throw UpdateTransactionCoordinatorError.malformedCandidateJournal
                }
            }
        }
        return records
    }

    func validateLockRetirementRecords(
        _ records: [UpdateLockRetirementRecord]
    ) throws -> [UpdateLockRetirementRecord] {
        var names: Set<String> = []
        var identities: Set<RetiredLockIdentity> = []
        var transactions: Set<UUID> = []
        for record in records {
            guard names.insert(record.destinationRelativeName).inserted,
                  identities.insert(RetiredLockIdentity(
                      device: record.device,
                      inode: record.inode
                  )).inserted,
                  transactions.insert(record.transactionID).inserted else {
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
        }
        return records
    }

    func validateCandidateJournalSchema(_ data: Data) throws {
        var keyValidator = StrictJSONKeyValidator(data: data)
        try keyValidator.validate()
        let object = try JSONSerialization.jsonObject(with: data)
        guard let journal = object as? [String: Any],
              Set(journal.keys).isSubset(of: ["records", "lockRetirementRecords"]),
              journal.keys.contains("records"),
              let records = journal["records"] as? [Any] else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        for rawRecord in records {
            guard let record = rawRecord as? [String: Any],
                  let state = record["state"] as? String else {
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
            let keys = Set(record.keys)
            switch state {
            case "intent":
                guard keys == ["candidateRelativeName", "state"],
                      record["candidateRelativeName"] is String else {
                    throw UpdateTransactionCoordinatorError.malformedCandidateJournal
                }
            case "owned":
                guard keys == ["candidateRelativeName", "state", "device", "inode"],
                      record["candidateRelativeName"] is String,
                      record["device"] is NSNumber,
                      record["inode"] is NSNumber else {
                    throw UpdateTransactionCoordinatorError.malformedCandidateJournal
                }
            default:
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
        }
        if let rawRetirements = journal["lockRetirementRecords"] {
            guard let retirements = rawRetirements as? [Any] else {
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
            let retirementKeys: Set<String> = [
                "sourceRelativeName", "destinationRelativeName", "device", "inode",
                "transactionID", "token",
            ]
            for rawRetirement in retirements {
                guard let retirement = rawRetirement as? [String: Any],
                      Set(retirement.keys) == retirementKeys else {
                    throw UpdateTransactionCoordinatorError.malformedCandidateJournal
                }
            }
        }
    }

    struct StrictJSONKeyValidator {
        static let maximumDepth = 64
        static let maximumNodes = 100_000

        let bytes: [UInt8]
        var index = 0
        var nodeCount = 0

        init(data: Data) { bytes = Array(data) }

        mutating func validate() throws {
            try value(depth: 0)
            whitespace()
            guard index == bytes.count else { throw UpdateTransactionCoordinatorError.malformedCandidateJournal }
        }

        mutating func value(depth: Int) throws {
            guard depth <= Self.maximumDepth,
                  nodeCount < Self.maximumNodes else {
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
            nodeCount += 1
            whitespace()
            guard index < bytes.count else { throw UpdateTransactionCoordinatorError.malformedCandidateJournal }
            switch bytes[index] {
            case 0x7B: try object(depth: depth)
            case 0x5B: try array(depth: depth)
            case 0x22: _ = try string()
            default: try primitive()
            }
        }

        mutating func object(depth: Int) throws {
            index += 1
            whitespace()
            var keys = Set<String>()
            if consume(0x7D) { return }
            while true {
                whitespace()
                let key = try string()
                guard keys.insert(key).inserted else {
                    throw UpdateTransactionCoordinatorError.malformedCandidateJournal
                }
                whitespace()
                guard consume(0x3A) else { throw UpdateTransactionCoordinatorError.malformedCandidateJournal }
                try value(depth: depth + 1)
                whitespace()
                if consume(0x7D) { return }
                guard consume(0x2C) else { throw UpdateTransactionCoordinatorError.malformedCandidateJournal }
            }
        }

        mutating func array(depth: Int) throws {
            index += 1
            whitespace()
            if consume(0x5D) { return }
            while true {
                try value(depth: depth + 1)
                whitespace()
                if consume(0x5D) { return }
                guard consume(0x2C) else { throw UpdateTransactionCoordinatorError.malformedCandidateJournal }
            }
        }

        mutating func string() throws -> String {
            whitespace()
            guard index < bytes.count, bytes[index] == 0x22 else {
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
            let start = index
            index += 1
            var escaped = false
            while index < bytes.count {
                let byte = bytes[index]
                index += 1
                if escaped {
                    escaped = false
                    continue
                }
                if byte == 0x5C {
                    escaped = true
                } else if byte == 0x22 {
                    let data = Data(bytes[start..<index])
                    return try JSONDecoder().decode(String.self, from: data)
                } else if byte < 0x20 {
                    throw UpdateTransactionCoordinatorError.malformedCandidateJournal
                }
            }
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }

        mutating func primitive() throws {
            let start = index
            while index < bytes.count,
                  ![0x20, 0x09, 0x0A, 0x0D, 0x2C, 0x5D, 0x7D].contains(bytes[index]) {
                index += 1
            }
            guard index > start else { throw UpdateTransactionCoordinatorError.malformedCandidateJournal }
        }

        mutating func whitespace() {
            while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) {
                index += 1
            }
        }

        mutating func consume(_ byte: UInt8) -> Bool {
            guard index < bytes.count, bytes[index] == byte else { return false }
            index += 1
            return true
        }
    }

    func stableCandidateJournalMetadata(_ before: stat, _ after: stat) -> Bool {
        before.st_dev == after.st_dev
            && before.st_ino == after.st_ino
            && before.st_gen == after.st_gen
            && before.st_mode == after.st_mode
            && before.st_uid == after.st_uid
            && before.st_size == after.st_size
            && before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec
            && before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec
            && before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec
            && before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec
    }

    func isCandidateJournalCaptureName(
        _ name: String,
        hasPrefix prefix: String
    ) -> Bool {
        guard name.hasPrefix(prefix) else { return false }
        let suffix = String(name.dropFirst(prefix.count))
        guard let uuid = UUID(uuidString: suffix) else { return false }
        return uuid.uuidString == suffix
    }

    func openedCandidateJournalCaptureFile(
        named name: String
    ) throws -> (descriptor: Int32, file: CandidateJournalCaptureFile) {
        let descriptor = name.withCString {
            Darwin.openat(
                rootDescriptor,
                $0,
                O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC
            )
        }
        guard descriptor >= 0 else { throw POSIXFailure(code: errno) }
        do {
            var before = stat()
            guard Darwin.fstat(descriptor, &before) == 0,
                  (before.st_mode & S_IFMT) == S_IFREG,
                  before.st_size >= 0,
                  before.st_size <= 1_048_576 else {
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
            let disk = UpdateJournalDiskIdentity(before)
            guard let pathDisk = try? regularFileDiskIdentity(named: name),
                  pathDisk == disk else {
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
            let data = try readAll(from: descriptor)
            var after = stat()
            guard Darwin.fstat(descriptor, &after) == 0,
                  stableCandidateJournalMetadata(before, after),
                  let finalPathDisk = try? regularFileDiskIdentity(named: name),
                  finalPathDisk == disk else {
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
            return (
                descriptor,
                CandidateJournalCaptureFile(
                    relativeName: name,
                    disk: disk,
                    contentSHA256: UpdateJournalProtocolV2.digest(data)
                )
            )
        } catch {
            _ = Darwin.close(descriptor)
            throw error
        }
    }

    func validateCandidateJournalCaptureSchema(_ data: Data) throws {
        var keyValidator = StrictJSONKeyValidator(data: data)
        try keyValidator.validate()
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == [
                  "schemaVersion", "operation", "expected", "temporary",
                  "quarantineRelativeName",
              ],
              object["schemaVersion"] as? Int == 1,
              let operation = object["operation"] as? String,
              ["replace", "remove"].contains(operation),
              object["quarantineRelativeName"] is String else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        func validFile(_ raw: Any) -> Bool {
            guard let file = raw as? [String: Any],
                  Set(file.keys) == ["relativeName", "disk", "contentSHA256"],
                  file["relativeName"] is String,
                  let digest = file["contentSHA256"] as? String,
                  digest.count == 64,
                  digest.allSatisfy({ $0.isHexDigit && !$0.isUppercase }),
                  let disk = file["disk"] as? [String: Any],
                  Set(disk.keys) == ["device", "inode", "generation"],
                  disk["device"] is NSNumber,
                  disk["inode"] is NSNumber,
                  disk["generation"] is NSNumber else { return false }
            return true
        }
        guard let expectedValue = object["expected"],
              let temporaryValue = object["temporary"] else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        let expectedIsValid = expectedValue is NSNull || validFile(expectedValue)
        let temporaryIsValid = temporaryValue is NSNull || validFile(temporaryValue)
        guard expectedIsValid, temporaryIsValid else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
    }

    func loadCandidateJournalCaptureRecord() throws -> LoadedCandidateJournalCaptureRecord? {
        let opened: (descriptor: Int32, file: CandidateJournalCaptureFile)
        do {
            opened = try openedCandidateJournalCaptureFile(named: candidateJournalCaptureName)
        } catch let error as POSIXFailure where error.code == ENOENT {
            return nil
        }
        defer { _ = Darwin.close(opened.descriptor) }
        guard Darwin.lseek(opened.descriptor, 0, SEEK_SET) == 0 else {
            throw POSIXFailure(code: errno)
        }
        let data = try readAll(from: opened.descriptor)
        try validateCandidateJournalCaptureSchema(data)
        let record: CandidateJournalCaptureRecord
        do {
            record = try JSONDecoder().decode(CandidateJournalCaptureRecord.self, from: data)
        } catch {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        guard record.schemaVersion == 1,
              isCandidateJournalCaptureName(
                  record.quarantineRelativeName,
                  hasPrefix: candidateJournalQuarantinePrefix
              ),
              record.expected.map({ $0.relativeName == candidateJournalName }) ?? true,
              record.temporary.map({
                  isCandidateJournalCaptureName(
                      $0.relativeName,
                      hasPrefix: candidateJournalTemporaryPrefix
                  )
              }) ?? true,
              (record.operation == .replace) == (record.temporary != nil),
              record.operation == .replace || record.expected != nil else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        return LoadedCandidateJournalCaptureRecord(record: record, file: opened.file)
    }

    func persistCandidateJournalCaptureRecord(
        _ record: CandidateJournalCaptureRecord
    ) throws -> LoadedCandidateJournalCaptureRecord {
        let encoded = try JSONEncoder().encode(record)
        try validateCandidateJournalCaptureSchema(encoded)
        let temporaryName = candidateJournalCaptureTemporaryPrefix + UUID().uuidString
        let descriptor = temporaryName.withCString {
            Darwin.openat(
                rootDescriptor,
                $0,
                O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                S_IRUSR | S_IWUSR
            )
        }
        guard descriptor >= 0 else { throw POSIXFailure(code: errno) }
        do {
            try writeAll(encoded, to: descriptor)
            guard Darwin.fsync(descriptor) == 0 else { throw POSIXFailure(code: errno) }
            var syncedInfo = stat()
            guard Darwin.fstat(descriptor, &syncedInfo) == 0 else {
                throw POSIXFailure(code: errno)
            }
            let syncedDisk = UpdateJournalDiskIdentity(syncedInfo)
            guard let pathDisk = try? regularFileDiskIdentity(named: temporaryName),
                  pathDisk == syncedDisk,
                  Darwin.lseek(descriptor, 0, SEEK_SET) == 0,
                  try readAll(from: descriptor) == encoded else {
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
            var readInfo = stat()
            guard Darwin.fstat(descriptor, &readInfo) == 0,
                  stableCandidateJournalMetadata(syncedInfo, readInfo),
                  let finalPathDisk = try? regularFileDiskIdentity(named: temporaryName),
                  finalPathDisk == syncedDisk else {
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
        } catch {
            _ = Darwin.close(descriptor)
            throw error
        }
        _ = Darwin.close(descriptor)
        try assertCurrentGate()
        try assertLiveRootBinding()
        try renameExclusive(temporaryName, candidateJournalCaptureName)
        guard Darwin.fsync(rootDescriptor) == 0 else { throw POSIXFailure(code: errno) }
        guard let loaded = try loadCandidateJournalCaptureRecord(),
              loaded.record == record else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        return loaded
    }

    func removeExactCandidateJournalCaptureFile(
        _ expected: CandidateJournalCaptureFile
    ) throws {
        // Every Nusto mutator of this namespace holds the transaction gate. Once an
        // object has an unpredictable quarantine name, exact cleanup is serialized
        // here; any observed mismatch is retained for startup ambiguity handling.
        try assertCurrentGate()
        try assertLiveRootBinding()
        let opened = try openedCandidateJournalCaptureFile(named: expected.relativeName)
        defer { _ = Darwin.close(opened.descriptor) }
        guard opened.file == expected,
              expected.relativeName.withCString({
                  Darwin.unlinkat(rootDescriptor, $0, 0)
              }) == 0 else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        guard Darwin.fsync(rootDescriptor) == 0 else { throw POSIXFailure(code: errno) }
    }

    func candidateJournalCaptureArtifacts() throws -> [String] {
        try assertLiveRootBinding()
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
            .filter {
                $0 == candidateJournalCaptureName
                    || $0 == legacyCandidateJournalTemporaryName
                    || $0.hasPrefix(candidateJournalCaptureTemporaryPrefix)
                    || $0.hasPrefix(candidateJournalTemporaryPrefix)
                    || $0.hasPrefix(candidateJournalQuarantinePrefix)
            }
        try assertLiveRootBinding()
        return names.sorted()
    }

    func candidateJournalCaptureFileIfPresent(
        named name: String
    ) throws -> CandidateJournalCaptureFile? {
        do {
            let opened = try openedCandidateJournalCaptureFile(named: name)
            defer { _ = Darwin.close(opened.descriptor) }
            return opened.file
        } catch let error as POSIXFailure where error.code == ENOENT {
            return nil
        }
    }

    func projectedCandidateJournalCaptureFile(
        _ file: CandidateJournalCaptureFile,
        named name: String
    ) -> CandidateJournalCaptureFile {
        CandidateJournalCaptureFile(
            relativeName: name,
            disk: file.disk,
            contentSHA256: file.contentSHA256
        )
    }

    func captureCandidateJournal(
        _ expected: CandidateJournalCaptureFile,
        as quarantineName: String
    ) throws -> CandidateJournalCaptureFile {
        let opened = try openedCandidateJournalCaptureFile(named: candidateJournalName)
        defer { _ = Darwin.close(opened.descriptor) }
        guard opened.file == expected else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        try observe(.beforeCandidateJournalCanonicalCapture)
        try renameExclusive(candidateJournalName, quarantineName)
        guard Darwin.fsync(rootDescriptor) == 0,
              Darwin.lseek(opened.descriptor, 0, SEEK_SET) == 0,
              UpdateJournalProtocolV2.digest(try readAll(from: opened.descriptor))
                == expected.contentSHA256 else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        let captured = try openedCandidateJournalCaptureFile(named: quarantineName)
        defer { _ = Darwin.close(captured.descriptor) }
        let quarantined = projectedCandidateJournalCaptureFile(
            expected,
            named: quarantineName
        )
        guard captured.file == quarantined else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        try observe(.afterCandidateJournalCanonicalCapture)
        return quarantined
    }

    func publishCapturedCandidateJournal(
        _ temporary: CandidateJournalCaptureFile
    ) throws -> CandidateJournalCaptureFile {
        let opened = try openedCandidateJournalCaptureFile(named: temporary.relativeName)
        defer { _ = Darwin.close(opened.descriptor) }
        guard opened.file == temporary else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        try renameExclusive(temporary.relativeName, candidateJournalName)
        guard Darwin.fsync(rootDescriptor) == 0 else { throw POSIXFailure(code: errno) }
        let published = projectedCandidateJournalCaptureFile(
            temporary,
            named: candidateJournalName
        )
        let canonical = try openedCandidateJournalCaptureFile(named: candidateJournalName)
        defer { _ = Darwin.close(canonical.descriptor) }
        guard canonical.file == published else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        return published
    }

    func recoverCandidateJournalCaptureIfNeeded() throws {
        let artifacts = try candidateJournalCaptureArtifacts()
        guard !artifacts.isEmpty else { return }
        guard let loaded = try loadCandidateJournalCaptureRecord() else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        let record = loaded.record
        var allowedArtifacts: Set<String> = [candidateJournalCaptureName]
        allowedArtifacts.insert(record.quarantineRelativeName)
        if let temporary = record.temporary {
            allowedArtifacts.insert(temporary.relativeName)
        }
        guard Set(artifacts).isSubset(of: allowedArtifacts) else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        let canonical = try candidateJournalCaptureFileIfPresent(named: candidateJournalName)
        let quarantine = try candidateJournalCaptureFileIfPresent(
            named: record.quarantineRelativeName
        )
        let expectedQuarantine = record.expected.map {
            projectedCandidateJournalCaptureFile($0, named: record.quarantineRelativeName)
        }
        let temporary = try record.temporary.map {
            try candidateJournalCaptureFileIfPresent(named: $0.relativeName)
        } ?? nil
        if let temporary, temporary != record.temporary {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }

        switch record.operation {
        case .replace:
            guard let desired = record.temporary else {
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
            let publishedDesired = projectedCandidateJournalCaptureFile(
                desired,
                named: candidateJournalName
            )
            if let expected = record.expected {
                if canonical == expected,
                   quarantine == nil,
                   temporary == desired {
                    _ = try captureCandidateJournal(
                        expected,
                        as: record.quarantineRelativeName
                    )
                    _ = try publishCapturedCandidateJournal(desired)
                } else if canonical == nil,
                          quarantine == expectedQuarantine,
                          temporary == desired {
                    _ = try publishCapturedCandidateJournal(desired)
                } else if canonical == publishedDesired,
                          temporary == nil,
                          quarantine == expectedQuarantine || quarantine == nil {
                    // Publication completed. A missing quarantine is the exact
                    // post-cleanup/pre-record-cleanup crash state.
                } else {
                    throw UpdateTransactionCoordinatorError.malformedCandidateJournal
                }
                if let expectedQuarantine, quarantine == expectedQuarantine {
                    try removeExactCandidateJournalCaptureFile(expectedQuarantine)
                }
            } else {
                guard quarantine == nil else {
                    throw UpdateTransactionCoordinatorError.malformedCandidateJournal
                }
                if canonical == nil, temporary == desired {
                    _ = try publishCapturedCandidateJournal(desired)
                } else if canonical != publishedDesired || temporary != nil {
                    throw UpdateTransactionCoordinatorError.malformedCandidateJournal
                }
            }
            try removeExactCandidateJournalCaptureFile(loaded.file)
        case .remove:
            guard let expected = record.expected,
                  record.temporary == nil,
                  temporary == nil else {
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
            if canonical == expected, quarantine == nil {
                _ = try captureCandidateJournal(
                    expected,
                    as: record.quarantineRelativeName
                )
                guard try candidateJournalCaptureFileIfPresent(
                    named: candidateJournalName
                ) == nil else {
                    throw UpdateTransactionCoordinatorError.malformedCandidateJournal
                }
            } else if canonical != nil || quarantine != expectedQuarantine {
                if canonical == nil, quarantine == nil {
                    try removeExactCandidateJournalCaptureFile(loaded.file)
                    break
                }
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
            if let expectedQuarantine {
                try removeExactCandidateJournalCaptureFile(expectedQuarantine)
            }
            try removeExactCandidateJournalCaptureFile(loaded.file)
        }
        guard try candidateJournalCaptureArtifacts().isEmpty else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
    }

    func loadCandidateJournal() throws -> CandidateJournalSnapshot {
        try assertLiveRootBinding()
        let descriptor = candidateJournalName.withCString {
            Darwin.openat(
                rootDescriptor,
                $0,
                O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC
            )
        }
        guard descriptor >= 0 else {
            let code = errno
            if code == ENOENT {
                try assertLiveRootBinding()
                return CandidateJournalSnapshot(
                    records: [],
                    lockRetirementRecords: [],
                    identity: nil
                )
            }
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        defer { _ = Darwin.close(descriptor) }
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0,
              info.st_size <= 1_048_576 else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        let descriptorDiskIdentity = UpdateJournalDiskIdentity(info)
        guard let pathIdentity = try? regularFileDiskIdentity(named: candidateJournalName),
              pathIdentity == descriptorDiskIdentity else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        let data = try readAll(from: descriptor)
        var finalInfo = stat()
        guard Darwin.fstat(descriptor, &finalInfo) == 0,
              stableCandidateJournalMetadata(info, finalInfo),
              let finalPathIdentity = try? regularFileDiskIdentity(
                named: candidateJournalName
              ), finalPathIdentity == descriptorDiskIdentity else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        let journal: UpdateCandidateJournal
        do {
            try validateCandidateJournalSchema(data)
            journal = try JSONDecoder().decode(UpdateCandidateJournal.self, from: data)
        } catch {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        try assertLiveRootBinding()
        return CandidateJournalSnapshot(
            records: try validateCandidateRecords(journal.records),
            lockRetirementRecords: try validateLockRetirementRecords(
                journal.lockRetirementRecords
            ),
            identity: CandidateJournalIdentity(
                disk: descriptorDiskIdentity,
                contentSHA256: UpdateJournalProtocolV2.digest(data)
            )
        )
    }

    func writeCandidateJournal(
        _ suppliedRecords: [UpdatePendingCandidateRecord],
        lockRetirementRecords suppliedLockRetirementRecords: [UpdateLockRetirementRecord]? = nil,
        replacing expectedSnapshot: CandidateJournalSnapshot
    ) throws -> CandidateJournalSnapshot {
        try assertLiveRootBinding()
        let records = try validateCandidateRecords(suppliedRecords)
        let lockRetirementRecords = try validateLockRetirementRecords(
            suppliedLockRetirementRecords ?? expectedSnapshot.lockRetirementRecords
        )
        guard try loadCandidateJournal() == expectedSnapshot else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        try assertCurrentGate()
        try assertLiveRootBinding()
        guard try candidateJournalCaptureArtifacts().isEmpty else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        let encoded = try JSONEncoder().encode(UpdateCandidateJournal(
            records: records,
            lockRetirementRecords: lockRetirementRecords
        ))
        let temporaryName = candidateJournalTemporaryPrefix + UUID().uuidString
        let descriptor = temporaryName.withCString {
            Darwin.openat(
                rootDescriptor,
                $0,
                O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                S_IRUSR | S_IWUSR
            )
        }
        guard descriptor >= 0 else { throw POSIXFailure(code: errno) }
        defer { _ = Darwin.close(descriptor) }
        let temporaryFile: CandidateJournalCaptureFile
        do {
            try writeAll(encoded, to: descriptor)
            guard Darwin.fsync(descriptor) == 0 else { throw POSIXFailure(code: errno) }
            var syncedTemporaryInfo = stat()
            guard Darwin.fstat(descriptor, &syncedTemporaryInfo) == 0 else {
                throw POSIXFailure(code: errno)
            }
            let syncedTemporaryIdentity = UpdateJournalDiskIdentity(syncedTemporaryInfo)
            try observe(.candidateJournalFileSynced)
            try assertCurrentGate()
            try assertLiveRootBinding()
            var observedTemporaryInfo = stat()
            guard Darwin.fstat(descriptor, &observedTemporaryInfo) == 0,
                  stableCandidateJournalMetadata(syncedTemporaryInfo, observedTemporaryInfo),
                  let currentTemporaryIdentity = try? regularFileDiskIdentity(
                      named: temporaryName
                  ), currentTemporaryIdentity == syncedTemporaryIdentity,
                  Darwin.lseek(descriptor, 0, SEEK_SET) == 0 else {
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
            let persisted = try readAll(from: descriptor)
            var readTemporaryInfo = stat()
            guard persisted == encoded,
                  Darwin.fstat(descriptor, &readTemporaryInfo) == 0,
                  stableCandidateJournalMetadata(observedTemporaryInfo, readTemporaryInfo) else {
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
            temporaryFile = CandidateJournalCaptureFile(
                relativeName: temporaryName,
                disk: syncedTemporaryIdentity,
                contentSHA256: UpdateJournalProtocolV2.digest(encoded)
            )
        }
        guard try loadCandidateJournal() == expectedSnapshot else {
            try removeExactCandidateJournalCaptureFile(temporaryFile)
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        guard let currentTemporaryIdentity = try? regularFileDiskIdentity(
            named: temporaryName
        ), currentTemporaryIdentity == temporaryFile.disk else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        try assertCurrentGate()
        try assertLiveRootBinding()
        let expectedFile = expectedSnapshot.identity.map {
            CandidateJournalCaptureFile(
                relativeName: candidateJournalName,
                disk: $0.disk,
                contentSHA256: $0.contentSHA256
            )
        }
        let quarantineName = candidateJournalQuarantinePrefix + UUID().uuidString
        let capture = try persistCandidateJournalCaptureRecord(
            CandidateJournalCaptureRecord(
                schemaVersion: 1,
                operation: .replace,
                expected: expectedFile,
                temporary: temporaryFile,
                quarantineRelativeName: quarantineName
            )
        )
        let expectedDescriptor: Int32?
        if let expectedFile {
            let opened = try openedCandidateJournalCaptureFile(named: candidateJournalName)
            guard opened.file == expectedFile else {
                _ = Darwin.close(opened.descriptor)
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
            expectedDescriptor = opened.descriptor
        } else {
            expectedDescriptor = nil
        }
        defer {
            if let expectedDescriptor { _ = Darwin.close(expectedDescriptor) }
        }
        try observe(.beforeCandidateJournalCanonicalCapture)
        if let expectedFile, let expectedDescriptor {
            try renameExclusive(candidateJournalName, quarantineName)
            guard Darwin.fsync(rootDescriptor) == 0 else { throw POSIXFailure(code: errno) }
            guard Darwin.lseek(expectedDescriptor, 0, SEEK_SET) == 0,
                  UpdateJournalProtocolV2.digest(try readAll(from: expectedDescriptor))
                    == expectedFile.contentSHA256 else {
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
            let captured = try openedCandidateJournalCaptureFile(named: quarantineName)
            defer { _ = Darwin.close(captured.descriptor) }
            guard captured.file == CandidateJournalCaptureFile(
                relativeName: quarantineName,
                disk: expectedFile.disk,
                contentSHA256: expectedFile.contentSHA256
            ) else {
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
        }
        try observe(.afterCandidateJournalCanonicalCapture)
        try assertCurrentGate()
        try assertLiveRootBinding()
        try renameExclusive(temporaryName, candidateJournalName)
        guard let publishedIdentity = try? regularFileDiskIdentity(named: candidateJournalName),
              publishedIdentity == temporaryFile.disk else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        guard Darwin.fsync(rootDescriptor) == 0 else { throw POSIXFailure(code: errno) }
        try observe(.candidateJournalRootSynced)
        try assertCurrentGate()
        try assertLiveRootBinding()
        let publishedSnapshot = CandidateJournalSnapshot(
            records: records,
            lockRetirementRecords: lockRetirementRecords,
            identity: CandidateJournalIdentity(
                disk: temporaryFile.disk,
                contentSHA256: UpdateJournalProtocolV2.digest(encoded)
            )
        )
        guard let syncedIdentity = try? regularFileDiskIdentity(named: candidateJournalName),
              syncedIdentity == temporaryFile.disk,
              try loadCandidateJournal() == publishedSnapshot else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        if let expectedFile {
            try removeExactCandidateJournalCaptureFile(CandidateJournalCaptureFile(
                relativeName: quarantineName,
                disk: expectedFile.disk,
                contentSHA256: expectedFile.contentSHA256
            ))
            try observe(.afterCandidateJournalQuarantineCleanupBeforeCaptureCleanup)
        }
        try removeExactCandidateJournalCaptureFile(capture.file)
        return publishedSnapshot
    }

    func removePendingCandidate(
        named name: String,
        from snapshot: inout CandidateJournalSnapshot
    ) throws {
        guard snapshot.records.contains(where: { $0.candidateRelativeName == name }) else {
            throw UpdateTransactionCoordinatorError.malformedCandidateJournal
        }
        let beforeRemoval = snapshot
        snapshot.records.removeAll { $0.candidateRelativeName == name }
        snapshot = try writeCandidateJournal(
            snapshot.records,
            replacing: beforeRemoval
        )
    }

    func readAll(from descriptor: Int32) throws -> Data {
        let maximumBytes = 1_048_576
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count == 0 { return data }
            if count < 0 {
                if errno == EINTR { continue }
                throw POSIXFailure(code: errno)
            }
            guard data.count <= maximumBytes - count else {
                throw UpdateTransactionCoordinatorError.malformedCandidateJournal
            }
            data.append(buffer, count: count)
        }
    }

    func writeAll(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            var offset = 0
            while offset < rawBuffer.count {
                let count = Darwin.write(
                    descriptor,
                    rawBuffer.baseAddress!.advanced(by: offset),
                    rawBuffer.count - offset
                )
                if count < 0 {
                    if errno == EINTR { continue }
                    throw POSIXFailure(code: errno)
                }
                offset += count
            }
        }
    }

    func loadManifest(from directory: Int32) throws -> UpdateTransactionManifest {
        let descriptor = "manifest.json".withCString {
            Darwin.openat(directory, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw POSIXFailure(code: errno) }
        defer { _ = Darwin.close(descriptor) }
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG else {
            throw POSIXFailure(code: errno == 0 ? EINVAL : errno)
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw POSIXFailure(code: errno)
            }
            data.append(buffer, count: count)
        }
        return try JSONDecoder().decode(UpdateTransactionManifest.self, from: data)
    }

    func isCurrent(_ directory: OpenedDirectory, named name: String) -> Bool {
        guard let identity = try? statEntry(named: name) else { return false }
        return identity.device == directory.device && identity.inode == directory.inode
    }

    func writeManifest(
        _ manifest: UpdateTransactionManifest,
        directoryDescriptor: Int32
    ) throws {
        try assertCurrentGate()
        try assertLiveRootBinding()
        let data = try JSONEncoder().encode(manifest)
        try assertLiveRootBinding()
        _ = "manifest.json.tmp".withCString { Darwin.unlinkat(directoryDescriptor, $0, 0) }
        let descriptor = "manifest.json.tmp".withCString {
            Darwin.openat(
                directoryDescriptor,
                $0,
                O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                S_IRUSR | S_IWUSR
            )
        }
        guard descriptor >= 0 else { throw POSIXFailure(code: errno) }
        do {
            try data.withUnsafeBytes { rawBuffer in
                var offset = 0
                while offset < rawBuffer.count {
                    let count = Darwin.write(
                        descriptor,
                        rawBuffer.baseAddress!.advanced(by: offset),
                        rawBuffer.count - offset
                    )
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw POSIXFailure(code: errno)
                    }
                    offset += count
                }
            }
            guard Darwin.fsync(descriptor) == 0 else { throw POSIXFailure(code: errno) }
            try observe(.manifestFileSynced)
            try assertCurrentGate()
            try assertLiveRootBinding()
        } catch {
            _ = Darwin.close(descriptor)
            if (try? assertLiveRootBinding()) != nil {
                _ = "manifest.json.tmp".withCString {
                    Darwin.unlinkat(directoryDescriptor, $0, 0)
                }
            }
            throw error
        }
        _ = Darwin.close(descriptor)
        try assertLiveRootBinding()
        guard "manifest.json.tmp".withCString({ source in
            "manifest.json".withCString { destination in
                Darwin.renameat(directoryDescriptor, source, directoryDescriptor, destination)
            }
        }) == 0 else { throw POSIXFailure(code: errno) }
        guard Darwin.fsync(directoryDescriptor) == 0 else { throw POSIXFailure(code: errno) }
        try observe(.manifestDirectorySynced)
        try assertCurrentGate()
        try assertLiveRootBinding()
    }

    func syncRootNamespace() throws {
        try assertLiveRootBinding()
        guard Darwin.fsync(rootDescriptor) == 0 else { throw POSIXFailure(code: errno) }
        try observe(.rootDirectorySynced)
        try assertLiveRootBinding()
    }

    func assertLiveRootBinding() throws {
        let descriptor = root.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        defer { _ = Darwin.close(descriptor) }
        var liveInfo = stat()
        var pinnedInfo = stat()
        guard Darwin.fstat(descriptor, &liveInfo) == 0,
              Darwin.fstat(rootDescriptor, &pinnedInfo) == 0,
              (liveInfo.st_mode & S_IFMT) == S_IFDIR,
              (pinnedInfo.st_mode & S_IFMT) == S_IFDIR,
              UpdateFilesystemIdentity(
                device: UInt64(bitPattern: Int64(liveInfo.st_dev)),
                inode: UInt64(liveInfo.st_ino)
              ) == rootIdentity,
              UpdateFilesystemIdentity(
                device: UInt64(bitPattern: Int64(pinnedInfo.st_dev)),
                inode: UInt64(pinnedInfo.st_ino)
              ) == rootIdentity else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
    }

    func assertCurrentGate() throws {
        try assertLiveRootBinding()
        let descriptorIdentity = try statDescriptor(gateDescriptor)
        var pathInfo = stat()
        guard gateName.withCString({
            Darwin.fstatat(rootDescriptor, $0, &pathInfo, AT_SYMLINK_NOFOLLOW)
        }) == 0,
        (pathInfo.st_mode & S_IFMT) == S_IFREG else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        let pathIdentity = (
            device: UInt64(bitPattern: Int64(pathInfo.st_dev)),
            inode: UInt64(pathInfo.st_ino)
        )
        guard descriptorIdentity.device == gateIdentity.device,
              descriptorIdentity.inode == gateIdentity.inode,
              pathIdentity.device == gateIdentity.device,
              pathIdentity.inode == gateIdentity.inode else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
    }

    func validateManifestPaths(_ manifest: UpdateTransactionManifest) -> Bool {
        guard validateManifestURLSchema(manifest) else { return false }
        let transactionComponent = manifest.transactionID.uuidString
        var info = stat()
        let result = transactionComponent.withCString {
            Darwin.fstatat(rootDescriptor, $0, &info, AT_SYMLINK_NOFOLLOW)
        }
        if result != 0 { return errno == ENOENT }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { return false }
        let transactionDescriptor = transactionComponent.withCString {
            Darwin.openat(
                rootDescriptor,
                $0,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            )
        }
        guard transactionDescriptor >= 0 else { return false }
        defer { _ = Darwin.close(transactionDescriptor) }
        guard let openedIdentity = try? statDescriptor(transactionDescriptor),
              openedIdentity.device == UInt64(bitPattern: Int64(info.st_dev)),
              openedIdentity.inode == UInt64(info.st_ino) else {
            return false
        }
        return entry(named: "update.zip", in: transactionDescriptor, allows: S_IFREG)
            && entry(named: "Staging", in: transactionDescriptor, allows: S_IFDIR)
            && entry(named: "install.zsh", in: transactionDescriptor, allows: S_IFREG)
    }

    func validateManifestURLSchema(_ manifest: UpdateTransactionManifest) -> Bool {
        let transactionComponent = manifest.transactionID.uuidString
        let artifactRoot = root.appendingPathComponent(
            transactionComponent,
            isDirectory: true
        ).standardizedFileURL
        guard exactFileURL(manifest.downloadRoot, artifactRoot),
              exactFileURL(
                manifest.archiveURL,
                artifactRoot.appendingPathComponent("update.zip").standardizedFileURL
              ),
              exactFileURL(
                manifest.stagingRoot,
                artifactRoot.appendingPathComponent("Staging", isDirectory: true).standardizedFileURL
              ),
              exactFileURL(
                manifest.installerScriptURL,
                artifactRoot.appendingPathComponent("install.zsh").standardizedFileURL
        ) else {
            return false
        }
        return true
    }

    func validateLoadedManifest(_ manifest: UpdateTransactionManifest) -> Bool {
        guard manifest.gateIdentity == gateIdentity,
              validateManifestPaths(manifest),
              (try? mergeQuarantineRecords([], manifest.quarantineRecords)) != nil,
              (try? mergeRetiredLockRecords([], manifest.retiredLockRecords)) != nil else {
            return false
        }
        return true
    }

    func validateLockRetirementManifest(
        _ manifest: UpdateTransactionManifest,
        directory: OpenedDirectory,
        transactionID: UUID,
        token: UUID,
        helperPID: Int32,
        destination: String
    ) throws {
        guard let transactionRootIdentity = manifest.transactionRootIdentity else {
            throw UpdateTransactionCoordinatorError.invalidInstallHandoff
        }
        let records = try mergeQuarantineRecords([], manifest.quarantineRecords)
        let computedCarriedRecords = hasCarriedQuarantineRecords(
            records,
            transactionID: manifest.transactionID,
            transactionRootIdentity: transactionRootIdentity
        )
        guard validateLoadedManifest(manifest),
              manifest.transactionID == transactionID,
              manifest.phase == .installing,
              manifest.hasCarriedQuarantineRecords == computedCarriedRecords,
              !computedCarriedRecords,
              manifest.installHandoffToken == token,
              manifest.owner.pid == helperPID,
              manifest.installUpdatesRootIdentity == rootIdentity,
              manifest.installCanonicalLockIdentity == UpdateFilesystemIdentity(
                  device: directory.device,
                  inode: directory.inode
              ),
              manifest.installLockRetirementDestination == destination,
              case .live(let helperIdentity) = identityChecker.status(for: helperPID),
              helperIdentity == manifest.owner,
              (try? UpdateLockRetirementRecord(
                  destinationRelativeName: destination,
                  device: directory.device,
                  inode: directory.inode,
                  transactionID: transactionID,
                  token: token
              )) != nil else {
            throw UpdateTransactionCoordinatorError.invalidInstallHandoff
        }
    }

    func validateLoadedManifestForFailedCleanup(_ manifest: UpdateTransactionManifest) -> Bool {
        guard manifest.gateIdentity == gateIdentity,
              UpdateSemanticVersion.isValidNumericDotVersion(manifest.targetVersion),
              validateManifestURLSchema(manifest),
              (try? mergeQuarantineRecords([], manifest.quarantineRecords)) != nil,
              (try? mergeRetiredLockRecords([], manifest.retiredLockRecords)) != nil else {
            return false
        }
        return true
    }

    func isCanonicalTerminalPublication(
        _ expected: UpdateTransactionManifest,
        pinnedLock: OpenedDirectory
    ) -> Bool {
        do {
            try assertCurrentGate()
            let canonicalLock = try openedDirectory(named: lockName)
            defer { _ = Darwin.close(canonicalLock.descriptor) }
            guard canonicalLock.device == pinnedLock.device,
                  canonicalLock.inode == pinnedLock.inode else {
                return false
            }
            let canonicalManifest = try loadManifest(from: canonicalLock.descriptor)
            guard validateLoadedManifestForFailedCleanup(canonicalManifest),
                  canonicalManifest.transactionID == expected.transactionID,
                  canonicalManifest.leaseGeneration == expected.leaseGeneration,
                  canonicalManifest.phase == .finished else {
                return false
            }
            try assertCurrentGate()
            return isCurrent(canonicalLock, named: lockName)
        } catch {
            return false
        }
    }

    func allRegisteredArtifactsRemainOriginal(
        _ records: [UpdateArtifactQuarantineRecord],
        using store: UpdateArtifactStore
    ) -> Bool {
        records.allSatisfy { record in
            guard case .original = try? store.locatePersistedArtifact(record) else {
                return false
            }
            return true
        }
    }

    func persistedArtifactIsMissing(_ record: UpdateArtifactQuarantineRecord) -> Bool {
        var originalInfo = stat()
        let originalResult = record.originalRelativeName.withCString {
            Darwin.fstatat(rootDescriptor, $0, &originalInfo, AT_SYMLINK_NOFOLLOW)
        }
        let originalError = errno
        let trashDescriptor = ".Trash".withCString {
            Darwin.openat(
                rootDescriptor,
                $0,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            )
        }
        guard trashDescriptor >= 0 else { return false }
        defer { _ = Darwin.close(trashDescriptor) }
        var quarantineInfo = stat()
        let quarantineResult = record.quarantineRelativeName.withCString {
            Darwin.fstatat(
                trashDescriptor,
                $0,
                &quarantineInfo,
                AT_SYMLINK_NOFOLLOW
            )
        }
        let quarantineError = errno
        return originalResult != 0 && originalError == ENOENT
            && quarantineResult != 0 && quarantineError == ENOENT
    }

    func compactManifestQuarantineSource(
        lockRelativeName: String,
        exactRecord: UpdateArtifactQuarantineRecord
    ) throws -> Bool {
        try observe(.beforeRecoverySourceCompaction(
            "manifest-quarantine:\(lockRelativeName):\(exactRecord.originalRelativeName)"
        ))
        try assertLiveRootBinding()
        let lock = try openedDirectory(named: lockRelativeName)
        defer { _ = Darwin.close(lock.descriptor) }
        let expected = try loadManifest(from: lock.descriptor)
        guard validateLoadedManifestForFailedCleanup(expected),
              isCurrent(lock, named: lockRelativeName) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        guard expected.quarantineRecords.contains(exactRecord) else {
            return true
        }
        var updated = expected
        updated.quarantineRecords.removeAll { $0 == exactRecord }
        guard updated.quarantineRecords.count + 1 == expected.quarantineRecords.count,
              try loadManifest(from: lock.descriptor) == expected,
              isCurrent(lock, named: lockRelativeName) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        try assertLiveRootBinding()
        try writeManifest(updated, directoryDescriptor: lock.descriptor)
        try assertLiveRootBinding()
        guard isCurrent(lock, named: lockRelativeName),
              try loadManifest(from: lock.descriptor) == updated else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        return true
    }

    func compactManifestRetiredLockSource(
        lockRelativeName: String,
        exactRecord: UpdateRetiredLockRecord
    ) throws -> Bool {
        try observe(.beforeRecoverySourceCompaction(
            "manifest-retired:\(lockRelativeName):\(exactRecord.relativeName)"
        ))
        try assertLiveRootBinding()
        let lock = try openedDirectory(named: lockRelativeName)
        defer { _ = Darwin.close(lock.descriptor) }
        let expected = try loadManifest(from: lock.descriptor)
        guard validateLoadedManifestForFailedCleanup(expected),
              isCurrent(lock, named: lockRelativeName) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        guard expected.retiredLockRecords.contains(exactRecord) else { return true }
        var updated = expected
        updated.retiredLockRecords.removeAll { $0 == exactRecord }
        guard updated.retiredLockRecords.count + 1 == expected.retiredLockRecords.count,
              try loadManifest(from: lock.descriptor) == expected,
              isCurrent(lock, named: lockRelativeName) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        try assertLiveRootBinding()
        try writeManifest(updated, directoryDescriptor: lock.descriptor)
        try assertLiveRootBinding()
        guard isCurrent(lock, named: lockRelativeName),
              try loadManifest(from: lock.descriptor) == updated else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        return true
    }

    func exactFileURL(_ supplied: URL, _ expected: URL) -> Bool {
        supplied.isFileURL
            && supplied.path == supplied.standardizedFileURL.path
            && supplied.standardizedFileURL == expected
    }

    func entry(named name: String, in directory: Int32, allows type: mode_t) -> Bool {
        var info = stat()
        let result = name.withCString {
            Darwin.fstatat(directory, $0, &info, AT_SYMLINK_NOFOLLOW)
        }
        if result != 0 { return errno == ENOENT }
        return (info.st_mode & S_IFMT) == type
    }

    func entryKind(named name: String) -> EntryKind {
        var info = stat()
        let result = name.withCString {
            Darwin.fstatat(rootDescriptor, $0, &info, AT_SYMLINK_NOFOLLOW)
        }
        if result != 0 { return errno == ENOENT ? .missing : .other }
        return (info.st_mode & S_IFMT) == S_IFDIR ? .directory : .other
    }

    func mkdir(named name: String) throws {
        guard name.withCString({ Darwin.mkdirat(rootDescriptor, $0, S_IRWXU) }) == 0 else {
            throw POSIXFailure(code: errno)
        }
    }

    func openDirectory(named name: String) throws -> Int32 {
        let descriptor = name.withCString {
            Darwin.openat(rootDescriptor, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw POSIXFailure(code: errno) }
        return descriptor
    }

    func openedDirectory(named name: String) throws -> OpenedDirectory {
        let descriptor = try openDirectory(named: name)
        do {
            let descriptorIdentity = try statDescriptor(descriptor)
            let pathIdentity = try statEntry(named: name)
            guard descriptorIdentity == pathIdentity else { throw POSIXFailure(code: EAGAIN) }
            return OpenedDirectory(
                name: name,
                url: root.appendingPathComponent(name, isDirectory: true),
                descriptor: descriptor,
                device: descriptorIdentity.device,
                inode: descriptorIdentity.inode
            )
        } catch {
            _ = Darwin.close(descriptor)
            throw error
        }
    }

    func openedDirectoryIfPresent(named name: String) throws -> OpenedDirectory? {
        switch entryKind(named: name) {
        case .missing:
            return nil
        case .directory:
            return try openedDirectory(named: name)
        case .other:
            throw UpdateTransactionCoordinatorError.staleLease
        }
    }

    func installerScriptMatches(
        rootDescriptor: Int32,
        pinnedScriptDescriptor: Int32?,
        transactionRoot: OpenedDirectory,
        scriptIdentity: UpdateFilesystemIdentity,
        systemCalls: UpdateInstallerScriptSystemCalls
    ) -> Bool {
        let rootIdentity = UpdateFilesystemIdentity(
            device: transactionRoot.device,
            inode: transactionRoot.inode
        )
        guard isCurrent(transactionRoot, named: transactionRoot.name),
        descriptorIdentityMatches(
            rootDescriptor,
            expected: rootIdentity,
            systemCalls: systemCalls
        ) else {
            return false
        }
        if let pinnedScriptDescriptor,
           !descriptorIdentityMatches(
               pinnedScriptDescriptor,
               expected: scriptIdentity,
               regularFile: true,
               systemCalls: systemCalls
           ) {
            return false
        }
        var pathInfo = stat()
        guard "install.zsh".withCString({
            systemCalls.fstatat(
                rootDescriptor,
                $0,
                &pathInfo,
                AT_SYMLINK_NOFOLLOW
            )
        }) == 0,
        (pathInfo.st_mode & S_IFMT) == S_IFREG else {
            return false
        }
        return UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(pathInfo.st_dev)),
            inode: UInt64(pathInfo.st_ino)
        ) == scriptIdentity
    }

    func descriptorIdentityMatches(
        _ descriptor: Int32,
        expected: UpdateFilesystemIdentity,
        regularFile: Bool = false,
        systemCalls: UpdateInstallerScriptSystemCalls
    ) -> Bool {
        var info = stat()
        guard systemCalls.fstat(descriptor, &info) == 0,
              !regularFile || (info.st_mode & S_IFMT) == S_IFREG else {
            return false
        }
        return UpdateFilesystemIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)),
            inode: UInt64(info.st_ino)
        ) == expected
    }

    func statDescriptor(_ descriptor: Int32) throws -> (device: UInt64, inode: UInt64) {
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0 else { throw POSIXFailure(code: errno) }
        return (UInt64(bitPattern: Int64(info.st_dev)), UInt64(info.st_ino))
    }

    func statEntry(named name: String) throws -> (device: UInt64, inode: UInt64) {
        var info = stat()
        guard name.withCString({ Darwin.fstatat(rootDescriptor, $0, &info, AT_SYMLINK_NOFOLLOW) }) == 0 else {
            throw POSIXFailure(code: errno)
        }
        return (UInt64(bitPattern: Int64(info.st_dev)), UInt64(info.st_ino))
    }

    func regularFileDiskIdentity(named name: String) throws -> UpdateJournalDiskIdentity {
        var info = stat()
        guard name.withCString({
            Darwin.fstatat(rootDescriptor, $0, &info, AT_SYMLINK_NOFOLLOW)
        }) == 0,
        (info.st_mode & S_IFMT) == S_IFREG else {
            throw POSIXFailure(code: errno == 0 ? EINVAL : errno)
        }
        return UpdateJournalDiskIdentity(info)
    }

    func renameExclusive(_ source: String, _ destination: String) throws {
        let result = source.withCString { sourceName in
            destination.withCString { destinationName in
                Darwin.renameatx_np(
                    rootDescriptor,
                    sourceName,
                    rootDescriptor,
                    destinationName,
                    UInt32(RENAME_EXCL)
                )
            }
        }
        guard result == 0 else { throw POSIXFailure(code: errno) }
    }

    func swap(_ first: String, _ second: String) throws {
        let result = first.withCString { firstName in
            second.withCString { secondName in
                Darwin.renameatx_np(
                    rootDescriptor,
                    firstName,
                    rootDescriptor,
                    secondName,
                    UInt32(RENAME_SWAP)
                )
            }
        }
        guard result == 0 else { throw POSIXFailure(code: errno) }
    }

    func mapped(_ error: Error, at url: URL) -> Error {
        if let error = error as? UpdateTransactionCoordinatorError { return error }
        if let error = error as? POSIXFailure {
            return UpdateTransactionCoordinatorError.filesystem(url, error.code)
        }
        return error
    }
}
