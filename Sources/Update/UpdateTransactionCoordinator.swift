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

enum UpdateTransactionCoordinatorEvent: Sendable {
    case manifestFileSynced
    case manifestDirectorySynced
    case beforeCandidatePublication(URL)
    case beforeCandidateCleanup(URL)
    case afterCanonicalSwap(URL)
    case beforeRegisteredQuarantineCommit(URL)
    case candidateDescriptorClosed(Int32)
}

enum UpdateTransactionCoordinatorError: Error {
    case invalidRoot(URL)
    case filesystem(URL, Int32)
    case staleLease
    case conflictingQuarantineRecords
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

actor UpdateTransactionLease {
    let transactionID: UUID
    private unowned let coordinator: UpdateTransactionCoordinator

    fileprivate init(transactionID: UUID, coordinator: UpdateTransactionCoordinator) {
        self.transactionID = transactionID
        self.coordinator = coordinator
    }

    func transition(to phase: UpdateTransactionPhase) async throws {
        try await coordinator.transition(transactionID, to: phase)
    }

    func handoff(to owner: UpdateProcessIdentity) async throws {
        try await coordinator.handoff(transactionID, to: owner)
    }

    func finish() async throws {
        try await coordinator.finish(transactionID)
    }

    func quarantineOwnedArtifacts(
        _ urls: [URL],
        using store: UpdateArtifactStore
    ) async throws -> UpdateArtifactQuarantineResult {
        try await coordinator.quarantineOwnedArtifacts(
            transactionID,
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
            urls: urls,
            using: store
        )
    }

    func quarantineRegisteredArtifacts(
        using store: UpdateArtifactStore
    ) async throws -> UpdateArtifactQuarantineResult {
        try await coordinator.quarantineRegisteredArtifacts(
            transactionID,
            using: store
        )
    }

    func recoverPersistedQuarantine(
        using store: UpdateArtifactStore
    ) async throws -> UpdateArtifactQuarantineResult {
        try await coordinator.recoverPersistedQuarantine(
            transactionID,
            using: store
        )
    }
}

actor UpdateTransactionCoordinator {
    let root: URL
    let lockDirectory: URL
    let identityChecker: UpdateProcessIdentityChecking

    private let ownerIdentity: UpdateProcessIdentity
    private let rootDescriptor: Int32
    private let gateDescriptor: Int32
    private let observe: @Sendable (UpdateTransactionCoordinatorEvent) throws -> Void
    private let lockName = ".transaction-lock"
    private let gateName = ".transaction-gate"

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
        self.lockDirectory = root.appendingPathComponent(lockName, isDirectory: true)
        self.ownerIdentity = ownerIdentity
        self.identityChecker = identityChecker
        self.rootDescriptor = descriptor
        self.gateDescriptor = gateDescriptor
        self.observe = observe
    }

    deinit {
        _ = Darwin.close(gateDescriptor)
        _ = Darwin.close(rootDescriptor)
    }

    func acquire(version: String, sha: String) throws -> UpdateAcquisition {
        guard try acquireGate() else { return .busy }
        defer { releaseGate() }

        switch entryKind(named: lockName) {
        case .missing:
            let manifest = makeManifest(version: version, sha: sha)
            let candidate = try makeCandidate(
                name: makeCandidateName(),
                manifest: manifest
            )
            do {
                try observe(.beforeCandidatePublication(candidate.url))
                try renameExclusive(candidate.name, lockName)
            } catch let error as POSIXFailure where error.code == EEXIST {
                cleanupCandidate(candidate)
                return .busy
            } catch {
                cleanupCandidate(candidate)
                throw mapped(error, at: candidate.url)
            }
            closeCandidateDescriptor(candidate)
            return .new(lease(for: manifest.transactionID))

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
            guard let carriedQuarantineRecords = try? mergeQuarantineRecords(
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
                    return .busy
                case .unknown:
                    return .ambiguous
                case .live, .absent:
                    break
                }
            }
            guard staleManifest.phase != .installing else {
                return .needsInstallRecovery(staleManifest)
            }

            var replacement: UpdateTransactionManifest
            if staleManifest.phase == .ready {
                replacement = staleManifest
                replacement.owner = ownerIdentity
                replacement.updatedAt = Date()
            } else {
                replacement = makeManifest(version: version, sha: sha)
            }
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
            let candidate = try makeCandidate(name: candidateName, manifest: replacement)
            do {
                try observe(.beforeCandidatePublication(candidate.url))
                guard isCurrent(canonical, named: lockName) else {
                    cleanupCandidate(candidate)
                    return .ambiguous
                }
                try swap(candidate.name, lockName)
            } catch {
                cleanupCandidate(candidate)
                throw mapped(error, at: candidate.url)
            }
            defer { closeCandidateDescriptor(candidate) }
            try observe(.afterCanonicalSwap(candidate.url))
            let lease = lease(for: replacement.transactionID)
            if staleManifest.phase == .ready {
                if cleanupDirectory(
                    canonical,
                    named: candidate.name,
                    url: candidate.url
                ) {
                    replacement.retiredLockRecords.removeAll { $0 == retiredLock }
                    guard isCurrent(candidate, named: lockName) else {
                        throw UpdateTransactionCoordinatorError.staleLease
                    }
                    try writeManifest(
                        replacement,
                        directoryDescriptor: candidate.descriptor
                    )
                }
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
        to phase: UpdateTransactionPhase
    ) throws {
        try mutateOwnedManifest(transactionID) { manifest in
            manifest.phase = phase
        }
    }

    fileprivate func handoff(
        _ transactionID: UUID,
        to owner: UpdateProcessIdentity
    ) throws {
        try mutateOwnedManifest(transactionID) { manifest in
            manifest.owner = owner
        }
    }

    fileprivate func finish(_ transactionID: UUID) throws {
        try transition(transactionID, to: .finished)
    }

    fileprivate func quarantineOwnedArtifacts(
        _ transactionID: UUID,
        urls: [URL],
        using store: UpdateArtifactStore
    ) throws -> UpdateArtifactQuarantineResult {
        _ = try registerOwnedArtifacts(transactionID, urls: urls, using: store)
        return try quarantineRegisteredArtifacts(transactionID, using: store)
    }

    fileprivate func registerOwnedArtifacts(
        _ transactionID: UUID,
        urls: [URL],
        using store: UpdateArtifactStore
    ) throws -> [UpdateArtifactQuarantineRecord] {
        guard !urls.isEmpty else { return [] }
        let existing = try registeredRecords(transactionID)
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
        try mutateOwnedManifest(transactionID) { manifest in
            manifest.quarantineRecords = try mergeQuarantineRecords(
                manifest.quarantineRecords,
                records
            )
        }
        return records
    }

    func registeredRecords(
        _ transactionID: UUID
    ) throws -> [UpdateArtifactQuarantineRecord] {
        guard try acquireGate() else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        defer { releaseGate() }
        let lock = try openedDirectory(named: lockName)
        defer { _ = Darwin.close(lock.descriptor) }
        let manifest = try loadManifest(from: lock.descriptor)
        guard manifest.transactionID == transactionID else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        return try mergeQuarantineRecords([], manifest.quarantineRecords)
    }

    fileprivate func quarantineRegisteredArtifacts(
        _ transactionID: UUID,
        using store: UpdateArtifactStore
    ) throws -> UpdateArtifactQuarantineResult {
        guard try acquireGate() else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        defer { releaseGate() }
        let lock = try openedDirectory(named: lockName)
        defer { _ = Darwin.close(lock.descriptor) }
        let manifest = try loadManifest(from: lock.descriptor)
        guard manifest.transactionID == transactionID else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        let records = try mergeQuarantineRecords([], manifest.quarantineRecords)
        try observe(.beforeRegisteredQuarantineCommit(lock.url))
        guard isCurrent(lock, named: lockName) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        return try store.quarantineOwnedArtifacts(records)
    }

    fileprivate func recoverPersistedQuarantine(
        _ transactionID: UUID,
        using store: UpdateArtifactStore
    ) throws -> UpdateArtifactQuarantineResult {
        guard try acquireGate() else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        defer { releaseGate() }
        let lock = try openedDirectory(named: lockName)
        defer { _ = Darwin.close(lock.descriptor) }
        let manifest = try loadManifest(from: lock.descriptor)
        guard manifest.transactionID == transactionID else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        let records = try mergeQuarantineRecords([], manifest.quarantineRecords)
        try observe(.beforeRegisteredQuarantineCommit(lock.url))
        guard isCurrent(lock, named: lockName) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        return try store.quarantineOwnedArtifacts(records)
    }
}

private extension UpdateTransactionCoordinator {
    struct POSIXFailure: Error { let code: Int32 }

    struct RetiredLockIdentity: Hashable {
        let device: UInt64
        let inode: UInt64
    }

    struct OpenedDirectory {
        let name: String
        let url: URL
        let descriptor: Int32
        let device: UInt64
        let inode: UInt64
    }

    enum EntryKind { case missing, directory, other }

    func lease(for transactionID: UUID) -> UpdateTransactionLease {
        UpdateTransactionLease(transactionID: transactionID, coordinator: self)
    }

    func makeManifest(version: String, sha: String) -> UpdateTransactionManifest {
        let transactionID = UUID()
        let artifactRoot = root.appendingPathComponent(transactionID.uuidString, isDirectory: true)
        let now = Date()
        return UpdateTransactionManifest(
            transactionID: transactionID,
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
        guard let descriptorIdentity = try? statDescriptor(gateDescriptor),
              let pathIdentity = try? statEntry(named: gateName),
              descriptorIdentity == pathIdentity else {
            _ = flock(gateDescriptor, LOCK_UN)
            throw UpdateTransactionCoordinatorError.invalidRoot(
                root.appendingPathComponent(gateName)
            )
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
        manifest: UpdateTransactionManifest
    ) throws -> OpenedDirectory {
        try mkdir(named: name)
        let candidate = try openedDirectory(named: name)
        do {
            try writeManifest(manifest, directoryDescriptor: candidate.descriptor)
            return candidate
        } catch {
            cleanupCandidate(candidate)
            throw error
        }
    }

    func cleanupCandidate(_ candidate: OpenedDirectory) {
        defer { closeCandidateDescriptor(candidate) }
        _ = cleanupDirectory(candidate, named: candidate.name, url: candidate.url)
    }

    func cleanupDirectory(
        _ directory: OpenedDirectory,
        named name: String,
        url: URL
    ) -> Bool {
        do {
            try observe(.beforeCandidateCleanup(url))
        } catch {
            return false
        }
        guard isCurrent(directory, named: name) else {
            return false
        }
        guard unlinkIfPresent("manifest.json.tmp", from: directory.descriptor),
              unlinkIfPresent("manifest.json", from: directory.descriptor) else {
            return false
        }
        guard isCurrent(directory, named: name) else {
            return false
        }
        guard name.withCString({ Darwin.unlinkat(rootDescriptor, $0, AT_REMOVEDIR) }) == 0 else {
            return false
        }
        _ = Darwin.fsync(rootDescriptor)
        return true
    }

    func unlinkIfPresent(_ name: String, from directory: Int32) -> Bool {
        if name.withCString({ Darwin.unlinkat(directory, $0, 0) }) == 0 { return true }
        return errno == ENOENT
    }

    func closeCandidateDescriptor(_ candidate: OpenedDirectory) {
        _ = Darwin.close(candidate.descriptor)
        try? observe(.candidateDescriptorClosed(candidate.descriptor))
    }

    func mutateOwnedManifest(
        _ transactionID: UUID,
        mutation: (inout UpdateTransactionManifest) throws -> Void
    ) throws {
        guard try acquireGate() else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        defer { releaseGate() }
        let lock = try openedDirectory(named: lockName)
        defer { _ = Darwin.close(lock.descriptor) }
        var manifest = try loadManifest(from: lock.descriptor)
        guard manifest.transactionID == transactionID else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        try mutation(&manifest)
        manifest.updatedAt = Date()
        guard isCurrent(lock, named: lockName) else {
            throw UpdateTransactionCoordinatorError.staleLease
        }
        try writeManifest(manifest, directoryDescriptor: lock.descriptor)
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
        let data = try JSONEncoder().encode(manifest)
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
        } catch {
            _ = Darwin.close(descriptor)
            _ = "manifest.json.tmp".withCString { Darwin.unlinkat(directoryDescriptor, $0, 0) }
            throw error
        }
        _ = Darwin.close(descriptor)
        guard "manifest.json.tmp".withCString({ source in
            "manifest.json".withCString { destination in
                Darwin.renameat(directoryDescriptor, source, directoryDescriptor, destination)
            }
        }) == 0 else { throw POSIXFailure(code: errno) }
        guard Darwin.fsync(directoryDescriptor) == 0 else { throw POSIXFailure(code: errno) }
        try observe(.manifestDirectorySynced)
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
